// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Foundation
import GRDB
import IMAP

/// A provider-neutral label or keyword that can be attached to messages.
public struct MessageLabel: Codable, Hashable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case system
        case custom
        case keyword
        case mailbox
    }

    public let id: String
    public let name: String
    public let kind: Kind
    /// The exact provider token, kept so a round-trip doesn't rename or drop it.
    public let rawToken: String
    public let color: String?
    public let sortOrder: Int?

    public init(
        id: String? = nil,
        name: String,
        kind: Kind = .custom,
        rawToken: String,
        color: String? = nil,
        sortOrder: Int? = nil
    ) {
        self.rawToken = rawToken
        self.id = id ?? rawToken.lowercased()
        self.name = name
        self.kind = kind
        self.color = color
        self.sortOrder = sortOrder
    }

    /// Map an IMAP/Gmail label token into the shared model.
    public init(gmailLabel: GmailLabel) {
        let raw: String = gmailLabel.description
        let trimmed: String = raw.hasPrefix("\\") ? String(raw.dropFirst()) : raw
        self.init(
            id: raw.lowercased(),
            name: trimmed.isEmpty ? raw : trimmed,
            kind: raw.hasPrefix("\\") ? .system : .custom,
            rawToken: raw
        )
    }

    public var gmailLabel: GmailLabel {
        GmailLabel(Array(rawToken.utf8))
    }
}

/// A persisted label definition for an account.
public struct LabelRecord: Codable, FetchableRecord, PersistableRecord, Sendable {
    public let accountId: String
    public let id: String
    public let name: String
    public let kind: MessageLabel.Kind
    public let rawToken: String
    public let color: String?
    public let sortOrder: Int?

    public init(accountID: UUID, label: MessageLabel) {
        self.accountId = accountID.uuidString
        self.id = label.id
        self.name = label.name
        self.kind = label.kind
        self.rawToken = label.rawToken
        self.color = label.color
        self.sortOrder = label.sortOrder
    }

    public var label: MessageLabel {
        MessageLabel(id: id, name: name, kind: kind, rawToken: rawToken, color: color, sortOrder: sortOrder)
    }
}

/// Joins a message to a label.
public struct EmailLabelRecord: Codable, FetchableRecord, PersistableRecord, Sendable {
    public let accountId: String
    public let mailbox: String
    public let emailId: String
    public let labelId: String
    public let rawToken: String

    public init(accountID: UUID, mailbox: String, emailId: String, label: MessageLabel) {
        self.accountId = accountID.uuidString
        self.mailbox = mailbox
        self.emailId = emailId
        self.labelId = label.id
        self.rawToken = label.rawToken
    }
}

/// Manages label definitions and filtering for an account.
@MainActor
@Observable
public final class LabelManager {
    private let store: LocalStore

    public init(store: LocalStore) {
        self.store = store
    }

    public func labels(for accountID: UUID) throws -> [MessageLabel] {
        try store.loadLabels(accountId: accountID)
    }

    public func save(_ label: MessageLabel, for accountID: UUID) throws {
        try store.saveLabel(label, accountId: accountID)
    }
}
