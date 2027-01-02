// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import EmailAddress
import Foundation
import GRDB
import MIME

/// Whether a local draft has been synchronized with a server Drafts mailbox.
public enum DraftSyncState: String, Codable, Sendable {
    case localOnly
    case synced
    case dirty
    case deleted
}

/// A protocol-neutral serialized form of an ``EmailDraft``.
public struct DraftContent: Codable, Sendable {
    public var from: StoredAddress?
    public var to: [StoredAddress]
    public var cc: [StoredAddress]
    public var bcc: [StoredAddress]
    public var replyTo: [StoredAddress]
    public var subject: String
    public var htmlBody: String
    public var plainTextBody: String?
    public var inReplyTo: [String]
    public var references: [String]

    public init(_ draft: EmailDraft) {
        self.from = draft.from.value.isEmpty ? nil : StoredAddress(draft.from)
        self.to = draft.to.map(StoredAddress.init)
        self.cc = draft.cc.map(StoredAddress.init)
        self.bcc = draft.bcc.map(StoredAddress.init)
        self.replyTo = draft.replyTo.map(StoredAddress.init)
        self.subject = draft.subject
        self.htmlBody = draft.htmlBody
        self.plainTextBody = draft.plainTextBody
        self.inReplyTo = draft.inReplyTo
        self.references = draft.references
    }

    public func draft(accountID: UUID, draftID: UUID, attachments: [EmailAttachment]) -> EmailDraft {
        let from: EmailAddress = (from?.value as? EmailAddress) ?? EmailAddress("")
        return EmailDraft(
            accountID: accountID,
            from: from,
            to: to.map { $0.value as? EmailAddress ?? EmailAddress($0.email ?? "") },
            cc: cc.map { $0.value as? EmailAddress ?? EmailAddress($0.email ?? "") },
            bcc: bcc.map { $0.value as? EmailAddress ?? EmailAddress($0.email ?? "") },
            replyTo: replyTo.map { $0.value as? EmailAddress ?? EmailAddress($0.email ?? "") },
            subject: subject,
            htmlBody: htmlBody,
            plainTextBody: plainTextBody,
            attachments: attachments,
            inReplyTo: inReplyTo,
            references: references,
            draftID: draftID
        )
    }
}

/// A persisted draft row.
public struct DraftRecord: Codable, Identifiable, FetchableRecord, PersistableRecord, Sendable {
    public let id: String
    public let accountId: String
    public let createdAt: Date
    public var updatedAt: Date
    public var revision: Int
    public var syncState: DraftSyncState
    public var serverMailbox: String?
    public var serverUID: UInt32?
    public var uidValidity: UInt32?
    public var serverMessageID: String?
    public var lastError: String?
    public var jmapDraftID: String?
    public var content: DraftContent

    public init(id: UUID, accountId: UUID, createdAt: Date = Date(), content: DraftContent, syncState: DraftSyncState = .localOnly) {
        self.id = id.uuidString
        self.accountId = accountId.uuidString
        self.createdAt = createdAt
        self.updatedAt = createdAt
        self.revision = 1
        self.syncState = syncState
        self.serverMailbox = nil
        self.serverUID = nil
        self.uidValidity = nil
        self.serverMessageID = nil
        self.lastError = nil
        self.jmapDraftID = nil
        self.content = content
    }
}

/// A persisted draft attachment payload.
public struct DraftAttachmentRecord: Codable, FetchableRecord, PersistableRecord, Sendable {
    let accountId: String
    let draftId: String
    let ordinal: Int
    let contentType: ContentType
    let contentDisposition: ContentDisposition
    let contentID: ContentID?
    let data: Data

    init(_ attachment: EmailAttachment, accountId: UUID, draftId: UUID, ordinal: Int) {
        self.accountId = accountId.uuidString
        self.draftId = draftId.uuidString
        self.ordinal = ordinal
        self.contentType = attachment.contentType
        self.contentDisposition = attachment.contentDisposition
        self.contentID = attachment.contentID
        self.data = attachment.data
    }

    var attachment: EmailAttachment {
        EmailAttachment(
            data: data,
            contentType: contentType,
            contentDisposition: contentDisposition,
            contentID: contentID
        )
    }
}

/// A draft with its resolved compose-time value and metadata.
public struct StoredDraft: Identifiable, Sendable {
    public let record: DraftRecord
    public let draft: EmailDraft
    public var id: String { record.id }
    public var draftID: UUID? { UUID(uuidString: record.id) }
}

/// Persists drafts and attachment payloads in the local store.
@MainActor
@Observable
public final class DraftManager {
    private let store: LocalStore

    public init(store: LocalStore) {
        self.store = store
    }

    /// Saves a draft, returning its stable draft ID.
    @discardableResult
    public func save(_ draft: EmailDraft, id: UUID? = nil, accountID: UUID, syncState: DraftSyncState = .localOnly) throws -> UUID {
        let draftID: UUID = id ?? draft.draftID ?? UUID()
        var emailDraft = draft
        emailDraft.draftID = draftID
        let existing: DraftRecord? = try store.loadDraft(id: draftID, accountId: accountID)
        var record = existing ?? DraftRecord(id: draftID, accountId: accountID, content: DraftContent(emailDraft))
        record.content = DraftContent(emailDraft)
        record.updatedAt = Date()
        record.revision = (existing?.revision ?? 0) + 1
        if syncState == .synced {
            record.syncState = .synced
        } else if existing?.syncState == .synced || existing?.syncState == .dirty {
            record.syncState = .dirty
        } else {
            record.syncState = syncState
        }
        try store.saveDraft(record, attachments: emailDraft.attachments)
        return draftID
    }

    /// Loads a draft by ID.
    public func load(id: UUID, accountID: UUID) throws -> StoredDraft? {
        guard let record = try store.loadDraft(id: id, accountId: accountID) else { return nil }
        let attachments: [EmailAttachment] = try store.loadDraftAttachments(id: id, accountId: accountID)
        let draft: EmailDraft = record.content.draft(
            accountID: accountID,
            draftID: id,
            attachments: attachments
        )
        return StoredDraft(record: record, draft: draft)
    }

    /// Lists drafts for an account, newest first.
    public func listDrafts(accountID: UUID) throws -> [StoredDraft] {
        try store.loadDrafts(accountId: accountID).filter { $0.syncState != .deleted }.compactMap { record in
            guard let id = UUID(uuidString: record.id) else { return nil }
            let attachments: [EmailAttachment] = try store.loadDraftAttachments(id: id, accountId: accountID)
            return StoredDraft(
                record: record,
                draft: record.content.draft(accountID: accountID, draftID: id, attachments: attachments)
            )
        }
    }

    /// Deletes a local draft and its attachments.
    public func delete(id: UUID, accountID: UUID) throws {
        try store.deleteDraft(id: id, accountId: accountID)
    }

    /// All draft records, including pending deletions.
    public func allRecords(accountID: UUID) throws -> [DraftRecord] {
        try store.loadDrafts(accountId: accountID)
    }

    /// Updates a draft's server synchronization details.
    public func updateSyncState(
        id: UUID,
        accountID: UUID,
        syncState: DraftSyncState,
        serverMailbox: String?,
        serverUID: UInt32?,
        uidValidity: UInt32?,
        serverMessageID: String? = nil,
        lastError: String? = nil,
        jmapDraftID: String? = nil
    ) throws {
        guard var record = try store.loadDraft(id: id, accountId: accountID) else { return }
        record.syncState = syncState
        record.serverMailbox = serverMailbox
        record.serverUID = serverUID
        record.uidValidity = uidValidity
        if let serverMessageID { record.serverMessageID = serverMessageID }
        record.lastError = lastError
        if let jmapDraftID { record.jmapDraftID = jmapDraftID }
        try store.updateDraft(record)
    }

    /// Records a draft synchronization failure without discarding local edits.
    public func markError(id: UUID, accountID: UUID, error: String) throws {
        guard var record = try store.loadDraft(id: id, accountId: accountID) else { return }
        record.lastError = error
        if record.syncState == .synced || record.syncState == .localOnly {
            record.syncState = .dirty
        }
        try store.updateDraft(record)
    }
}
