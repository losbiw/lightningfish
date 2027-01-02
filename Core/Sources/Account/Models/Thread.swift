// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import EmailAddress
import Foundation

/// A conversation grouping of messages for one account.
public struct MessageThread: Identifiable, Sendable {
    public let id: String
    public let accountID: UUID
    public let messages: [Email]

    public var latest: Email { messages.last ?? messages[0] }
    public var latestDate: Date { latest.received ?? latest.sent ?? .distantPast }
    public var subject: String { latest.subject ?? messages.first?.subject ?? "" }
    public var unreadCount: Int { messages.filter(\.unread).count }
    public var isUnread: Bool { unreadCount > 0 }
    public var hasAttachment: Bool {
        messages.contains { !($0.body?.attachments.isEmpty ?? true) }
    }
    public var participants: [String] {
        var seen: Set<String> = []
        var names: [String] = []
        for email in messages {
            let address = email.from.first?.addresses.first
            let name = address?.label ?? address?.value ?? ""
            if !name.isEmpty, seen.insert(name).inserted {
                names.append(name)
            }
        }
        return names
    }
    public var preview: String? {
        let text = latest.preview ?? latest.body?.preview ?? latest.body?.text ?? latest.body?.html(.stripped)
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed?.isEmpty ?? true) ? nil : trimmed
    }
    public var labels: [MessageLabel] {
        var labels: [String: MessageLabel] = [:]
        for email in messages {
            for label in email.labels {
                let mapped = MessageLabel(gmailLabel: label)
                labels[mapped.id] = mapped
            }
        }
        return labels.values.sorted {
            ($0.sortOrder ?? Int.max, $0.name.lowercased()) < ($1.sortOrder ?? Int.max, $1.name.lowercased())
        }
    }
}

/// Groups messages into local conversations using provider thread ids, reply headers, and stripped subjects.
public enum ThreadResolver {
    public static func threads(for emails: [Email], accountID: UUID) -> [MessageThread] {
        guard !emails.isEmpty else { return [] }
        var parent: [Int] = Array(0..<emails.count)

        func find(_ index: Int) -> Int {
            var current = index
            while parent[current] != current {
                parent[current] = parent[parent[current]]
                current = parent[current]
            }
            return current
        }
        func union(_ a: Int, _ b: Int) {
            let rootA = find(a)
            let rootB = find(b)
            if rootA != rootB { parent[rootB] = rootA }
        }

        var messageIDIndex: [String: Int] = [:]
        for (index, email) in emails.enumerated() {
            for id in email.messageID {
                messageIDIndex[normalizedID(id), default: index] = index
            }
        }
        for (index, email) in emails.enumerated() {
            for reply in email.inReplyTo {
                if let target = messageIDIndex[normalizedID(reply)] {
                    union(index, target)
                }
            }
        }

        var providerGroups: [String: Int] = [:]
        for (index, email) in emails.enumerated() {
            if let provider = email.threadID.first, !provider.isEmpty {
                if let previous = providerGroups[provider] {
                    union(index, previous)
                } else {
                    providerGroups[provider] = index
                }
            }
        }

        var subjectGroups: [String: Int] = [:]
        for (index, email) in emails.enumerated() {
            if !email.threadID.isEmpty { continue }
            // Messages already linked to another loaded message by In-Reply-To stay with their reply chain.
            if email.inReplyTo.contains(where: { messageIDIndex[normalizedID($0)] != nil }) { continue }
            let key = normalizedSubject(email.subject ?? "")
            guard !key.isEmpty else { continue }
            if let previous = subjectGroups[key] {
                union(index, previous)
            } else {
                subjectGroups[key] = index
            }
        }

        var grouped: [Int: [Email]] = [:]
        for (index, email) in emails.enumerated() {
            grouped[find(index), default: []].append(email)
        }

        return grouped.map { root, members in
            let sorted = members.sorted {
                ($0.received ?? $0.sent ?? .distantPast) < ($1.received ?? $1.sent ?? .distantPast)
            }
            let provider = sorted.compactMap { $0.threadID.first }.first
            let id = provider.map { "\(accountID.uuidString):provider:\($0)" }
                ?? "\(accountID.uuidString):root:\(sorted.first?.id ?? UUID().uuidString)"
            return MessageThread(id: id, accountID: accountID, messages: sorted)
        }
        .sorted { $0.latestDate > $1.latestDate }
    }

    private static func normalizedID(_ id: String) -> String {
        id.trimmingCharacters(in: CharacterSet(charactersIn: "<> ")).lowercased()
    }

    static func normalizedSubject(_ subject: String) -> String {
        var value = subject.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let prefixes = ["re:", "fwd:", "fw:", "aw:", "sv:", "re[", "fwd["]
        var changed = true
        while changed {
            changed = false
            for prefix in prefixes where value.hasPrefix(prefix) {
                if prefix.hasSuffix("[") {
                    if let end = value.firstIndex(of: "]") {
                        value = String(value[value.index(after: end)...]).trimmingCharacters(in: .whitespaces)
                        changed = true
                    }
                } else {
                    value = String(value.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                    changed = true
                }
            }
        }
        return value
    }
}
