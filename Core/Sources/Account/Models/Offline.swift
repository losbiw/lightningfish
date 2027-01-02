// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Foundation
import GRDB

/// Whether cached mail is fresh, refreshing, or being read offline.
public enum SyncStatus: Equatable, Sendable {
    case idle
    case syncing
    case upToDate
    case offline
    case error(String)
}

/// A cached mailbox definition for offline drawer navigation.
public struct MailboxRecord: Codable, FetchableRecord, PersistableRecord, Sendable {
    public let accountId: String
    public let id: String
    public let name: String
    public let pathSeparator: String?
    public let role: String?
    public let isSubscribed: Bool
    public let unreadEmails: Int?
    public let totalEmails: Int?
    public let parentID: String?
    public let mayCreateChild: Bool
    public let mayRename: Bool
    public let mayDelete: Bool
    public let maySetKeywords: Bool

    public init(accountID: UUID, mailbox: Mailbox) {
        self.accountId = accountID.uuidString
        self.id = mailbox.id
        self.name = mailbox.name
        self.pathSeparator = mailbox.pathSeparator.map(String.init)
        self.role = mailbox.role?.rawValue
        self.isSubscribed = mailbox.isSubscribed
        self.unreadEmails = mailbox.unreadEmails
        self.totalEmails = mailbox.totalEmails
        self.parentID = mailbox.parentID
        self.mayCreateChild = mailbox.rights.mayCreateChild
        self.mayRename = mailbox.rights.mayRename
        self.mayDelete = mailbox.rights.mayDelete
        self.maySetKeywords = mailbox.rights.maySetKeywords
    }

    public var mailbox: Mailbox {
        Mailbox(
            name,
            pathSeparator: pathSeparator?.first,
            role: role.flatMap(Mailbox.Role.init(rawValue:)),
            rights: Mailbox.Rights(
                maySetKeywords: maySetKeywords,
                mayCreateChild: mayCreateChild,
                mayRename: mayRename,
                mayDelete: mayDelete
            ),
            isSubscribed: isSubscribed,
            unreadEmails: unreadEmails,
            totalEmails: totalEmails,
            parentID: parentID,
            id: id
        )
    }
}

/// Per-mailbox synchronization checkpoint.
public struct MailboxSyncStateRecord: Codable, FetchableRecord, PersistableRecord, Sendable {
    public let accountId: String
    public let mailbox: String
    public var uidValidity: UInt32?
    public var uidNext: UInt32?
    public var highestModSeq: UInt64?
    public var lastSyncAt: Date?
    public var lastAttemptAt: Date?
    public var lastError: String?
    public var downloadsComplete: Bool

    public init(accountID: UUID, mailbox: String, uidValidity: UInt32? = nil) {
        self.accountId = accountID.uuidString
        self.mailbox = mailbox
        self.uidValidity = uidValidity
        self.uidNext = nil
        self.highestModSeq = nil
        self.lastSyncAt = nil
        self.lastAttemptAt = nil
        self.lastError = nil
        self.downloadsComplete = false
    }
}

/// Offline queued mutation or send operation.
public struct PendingOperationRecord: Codable, Identifiable, FetchableRecord, PersistableRecord, Sendable {
    public let id: String
    public let accountId: String
    public let mailbox: String?
    public let kind: String
    public let payload: String
    public let createdAt: Date
    public var attemptCount: Int
    public var lastError: String?
    public var state: String

    public init(
        id: UUID = UUID(),
        accountID: UUID,
        mailbox: String? = nil,
        kind: String,
        payload: String,
        createdAt: Date = Date()
    ) {
        self.id = id.uuidString
        self.accountId = accountID.uuidString
        self.mailbox = mailbox
        self.kind = kind
        self.payload = payload
        self.createdAt = createdAt
        self.attemptCount = 0
        self.lastError = nil
        self.state = "pending"
    }
}

/// Per-account offline storage preferences.
public struct OfflineSettingRecord: Codable, FetchableRecord, PersistableRecord, Sendable {
    public let accountId: String
    public var keepMessagesOffline: Bool
    public var downloadAttachments: Bool
    public var updatedAt: Date

    public init(accountID: UUID) {
        self.accountId = accountID.uuidString
        self.keepMessagesOffline = false
        self.downloadAttachments = true
        self.updatedAt = Date()
    }
}

public enum PendingOperationKind: String, Codable, Sendable {
    case flags
    case labels
    case move
    case delete
    case send
}

public struct FlagOperationPayload: Codable, Sendable {
    public let mailbox: String
    public let uids: [UInt32]
    public let flags: [UnifiedFlag]
    public let add: Bool
}

public struct LabelOperationPayload: Codable, Sendable {
    public let mailbox: String
    public let uids: [UInt32]
    public let labels: [MessageLabel]
    public let add: Bool
}

public struct MoveOperationPayload: Codable, Sendable {
    public let fromMailbox: String
    public let toMailbox: String
    public let uids: [UInt32]
}

public struct DeleteOperationPayload: Codable, Sendable {
    public let mailbox: String
    public let uids: [UInt32]
}

public struct SendOperationPayload: Codable, Sendable {
    public let draftId: String
}

extension LocalStore: @unchecked Sendable {}

/// Whether an error looks like a connectivity problem that should be queued for later.
public func isConnectivityFailure(_ error: Error) -> Bool {
    if let error = error as? IMAPError {
        switch error {
        case .notConnected, .serverDisconnected, .timedOut, .serverUnavailable: return true
        case .underlying(let inner): return isConnectivityFailure(inner)
        default:
            return isConnectivityDescription(error.description)
        }
    }
    if let error = error as? URLError {
        switch error.code {
        case .notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost, .timedOut,
            .dnsLookupFailed, .internationalRoamingOff, .dataNotAllowed:
            return true
        default:
            return false
        }
    }
    if let error = error as? SMTPError {
        switch error {
        case .timedOut, .remoteConnectionClosed:
            return true
        case .response(let message):
            return isConnectivityDescription(message)
        default:
            return false
        }
    }
    if let error = error as? AccountError {
        switch error {
        case .imap(let inner): return isConnectivityFailure(inner)
        case .smtp(let inner): return isConnectivityFailure(inner)
        case .underlying(let inner): return isConnectivityFailure(inner)
        default: return false
        }
    }
    return isConnectivityDescription("\(error)")
}

private func isConnectivityDescription(_ text: String) -> Bool {
    let message = text.lowercased()
    let markers = [
        "timed out", "network", "offline", "not connected", "connection refused", "connection closed",
        "connection reset", "no route to host", "host is down", "cannot find host", "could not connect",
        "internet connection appears to be offline", "dns lookup failed", "server disconnected"
    ]
    return markers.contains { message.contains($0) }
}
