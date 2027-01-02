// LocalStore.swift
// Core
//
// Created by Vlad Skorinov on 28/06/2026.
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/
//

import Foundation
import GRDB
import EmailAddress
import IMAP
import MIME

/// Basically just interfaces with GRDB, mostly adheres to the spec in `Database.md`
public struct LocalStore {
    private var dbQueue: DatabaseQueue

    public init() throws {
        let directory: URL = try FileManager.default
            .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("Lightningfish", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let defaultDBURL = directory.appendingPathComponent("lightningfish.sqlite").path

        try self.init(dbPath: defaultDBURL)
    }

    public init(dbPath: String) throws {
        let migrator = LocalStoreMigrator()

        dbQueue = try DatabaseQueue(path: dbPath)
        try migrator.applyMigrations(db: dbQueue)
    }

    public func loadPreferences() throws -> UserPreferences? {
        try dbQueue.read { db in
            try UserPreferences.fetchOne(db, id: "1")
        }
    }

    public func savePreferences(_ preferences: UserPreferences) throws {
        try dbQueue.write { db in
            try preferences.insert(db, onConflict: .replace)
        }
    }

    // public func loadMailbox(_ mailbox: String) -> Mailbox {}
}

// MARK: Account DB methods
extension LocalStore {
    public func loadAccounts() throws -> [Account] {
        try dbQueue.read { db in
            try Account.fetchAll(db)
        }
    }

    public func deleteAccount(_ id: UUID) throws {
        let _ = try dbQueue.write { db in
            let accountId: String = id.uuidString
            try db.execute(sql: "DELETE FROM emailSearch WHERE accountId = ?", arguments: [accountId])
            try MailboxRecord.filter(Column("accountId") == accountId).deleteAll(db)
            try MailboxSyncStateRecord.filter(Column("accountId") == accountId).deleteAll(db)
            try PendingOperationRecord.filter(Column("accountId") == accountId).deleteAll(db)
            try OfflineSettingRecord.filter(Column("accountId") == accountId).deleteAll(db)
            try DraftAttachmentRecord.filter(Column("accountId") == accountId).deleteAll(db)
            try DraftRecord.filter(Column("accountId") == accountId).deleteAll(db)
            try EmailLabelRecord.filter(Column("accountId") == accountId).deleteAll(db)
            try LabelRecord.filter(Column("accountId") == accountId).deleteAll(db)
            try EmailAttachmentRecord.filter(Column("accountId") == accountId).deleteAll(db)
            try EmailBodyRecord.filter(Column("accountId") == accountId).deleteAll(db)
            try EmailRecord.filter(Column("accountId") == accountId).deleteAll(db)
            try Account.deleteOne(db, id: id)
        }
    }

    public func deleteAllAccounts() throws {
        let _ = try dbQueue.write { db in
            try db.execute(sql: "DELETE FROM emailSearch")
            try MailboxRecord.deleteAll(db)
            try MailboxSyncStateRecord.deleteAll(db)
            try PendingOperationRecord.deleteAll(db)
            try OfflineSettingRecord.deleteAll(db)
            try DraftAttachmentRecord.deleteAll(db)
            try DraftRecord.deleteAll(db)
            try EmailLabelRecord.deleteAll(db)
            try LabelRecord.deleteAll(db)
            try EmailAttachmentRecord.deleteAll(db)
            try EmailBodyRecord.deleteAll(db)
            try EmailRecord.deleteAll(db)
            try Account.deleteAll(db)
        }
    }

    /// Deletes every cached message and body for one account.
    public func deleteCachedEmails(for accountId: UUID) throws {
        try dbQueue.write { db in
            let accountId: String = accountId.uuidString
            try db.execute(sql: "DELETE FROM emailSearch WHERE accountId = ?", arguments: [accountId])
            try EmailLabelRecord.filter(Column("accountId") == accountId).deleteAll(db)
            try EmailAttachmentRecord.filter(Column("accountId") == accountId).deleteAll(db)
            try EmailBodyRecord.filter(Column("accountId") == accountId).deleteAll(db)
            try EmailRecord.filter(Column("accountId") == accountId).deleteAll(db)
            try db.execute(
                sql: """
                    UPDATE mailboxSyncStateRecord
                    SET downloadsComplete = 0, lastSyncAt = NULL, uidNext = NULL, highestModSeq = NULL
                    WHERE accountId = ?
                    """,
                arguments: [accountId]
            )
        }
    }

    public func saveAccounts(_ accounts: [Account]) throws {
        try dbQueue.write { db in
            try accounts.forEach { try $0.save(db) }
        }
    }
}

// MARK: Mailbox DB methods
extension LocalStore {
    public func loadEmails(
        for mailbox: String,
        accountId: UUID,
        uidValidity: UIDValidity? = nil,
        cursor: UID? = nil
    ) throws -> [Email] {
        try dbQueue.read { db in
            var request =
                EmailRecord
                .filter(Column("accountId") == accountId.uuidString && Column("mailbox") == mailbox)
                .order(Column("received").desc)

            if let uidValidity {
                request = request.filter(Column("uidValidity") == UInt32(uidValidity))
            }
            if let cursor {
                request = request.filter(Column("uid") < cursor.rawValue)
            }

            return try EmailRecord.fetchAll(db, request).map { record in
                let labels = try loadEmailLabels(
                    db: db,
                    accountId: accountId,
                    mailbox: mailbox,
                    emailId: record.id
                )
                return record.toEmail(labels: labels)
            }
        }
    }

    public func cacheEmails(in mailbox: String, accountId: UUID, emails: [Email]) throws {
        try dbQueue.write { db in
            for email in emails {
                let emailRec = EmailRecord(email, mailbox: mailbox, accountId: accountId)
                try emailRec.save(db)

                try Self.upsertSearchEntry(db: db, email: email, accountId: accountId, mailbox: mailbox)

                try EmailLabelRecord
                    .filter(
                        Column("accountId") == accountId.uuidString && Column("mailbox") == mailbox
                            && Column("emailId") == email.id
                    )
                    .deleteAll(db)
                for label in email.labels.map(MessageLabel.init(gmailLabel:)) {
                    try LabelRecord(accountID: accountId, label: label).save(db)
                    try EmailLabelRecord(
                        accountID: accountId,
                        mailbox: mailbox,
                        emailId: email.id,
                        label: label
                    ).insert(db)
                }

                if let body = email.body {
                    // Keep attachment payloads out of the body JSON so large messages don't bloat list reads.
                    let bodyMetadata = EmailBody(
                        html: body.html(.none),
                        text: body.text,
                        attachments: [],
                        preview: body.preview
                    )
                    let bodyRec = EmailBodyRecord(
                        body: bodyMetadata,
                        emailId: email.id,
                        mailbox: mailbox,
                        accountId: accountId
                    )
                    try bodyRec.save(db)

                    let accountKey: String = accountId.uuidString
                    try EmailAttachmentRecord
                        .filter(
                            Column("accountId") == accountKey && Column("mailbox") == mailbox
                                && Column("emailId") == email.id
                        )
                        .deleteAll(db)
                    for (ordinal, attachment) in body.attachments.enumerated() {
                        let record = EmailAttachmentRecord(
                            attachment,
                            accountId: accountId,
                            mailbox: mailbox,
                            emailId: email.id,
                            ordinal: ordinal
                        )
                        try record.insert(db)
                    }
                }
            }
        }
    }

    private func loadEmailLabels(db: Database, accountId: UUID, mailbox: String, emailId: String) throws -> Set<GmailLabel> {
        let tokens: [String] = try EmailLabelRecord
            .filter(
                Column("accountId") == accountId.uuidString && Column("mailbox") == mailbox
                    && Column("emailId") == emailId
            )
            .fetchAll(db)
            .map(\.rawToken)
        return Set(tokens.map { GmailLabel(Array($0.utf8)) })
    }

    private func loadBody(db: Database, accountId: UUID, mailbox: String, emailId: String) throws -> EmailBody? {
        let accountKey: String = accountId.uuidString
        guard let body = try EmailBodyRecord
            .filter(
                Column("accountId") == accountKey && Column("mailbox") == mailbox
                    && Column("emailId") == emailId
            )
            .fetchOne(db)?.body
        else {
            return nil
        }
        let attachments: [EmailAttachment] = try EmailAttachmentRecord
            .filter(
                Column("accountId") == accountKey && Column("mailbox") == mailbox
                    && Column("emailId") == emailId
            )
            .order(Column("ordinal"))
            .fetchAll(db)
            .map { $0.attachment }
        let resolved: [EmailAttachment] = attachments.isEmpty ? body.attachments : attachments
        return EmailBody(html: body.html(.none), text: body.text, attachments: resolved, preview: body.preview)
    }

    /// Loads one cached message, including its body when it has already been fetched.
    public func loadEmailBody(
        for uid: UID,
        in mailbox: String,
        accountId: UUID,
        uidValidity: UIDValidity? = nil
    ) throws -> Email? {
        try dbQueue.read { db in
            var request =
                EmailRecord
                .filter(
                    Column("accountId") == accountId.uuidString
                        && Column("mailbox") == mailbox
                        && Column("uid") == uid.rawValue
                )
            if let uidValidity {
                request = request.filter(Column("uidValidity") == UInt32(uidValidity))
            }

            guard let record = try request.fetchOne(db) else { return nil }
            let body: EmailBody? = try loadBody(
                db: db,
                accountId: accountId,
                mailbox: mailbox,
                emailId: record.id
            )
            let labels = try loadEmailLabels(
                db: db,
                accountId: accountId,
                mailbox: mailbox,
                emailId: record.id
            )
            return record.toEmail(body: body, labels: labels)
        }
    }

    /// Deletes specific cached messages and their bodies from one account's mailbox.
    public func deleteEmails(withIDs ids: Set<String>, in mailbox: String, accountId: UUID) throws {
        guard !ids.isEmpty else { return }
        try dbQueue.write { db in
            let accountId: String = accountId.uuidString
            for id in ids {
                try db.execute(
                    sql: "DELETE FROM emailSearch WHERE accountId = ? AND mailbox = ? AND emailId = ?",
                    arguments: [accountId, mailbox, id]
                )
                try EmailLabelRecord
                    .filter(
                        Column("accountId") == accountId && Column("mailbox") == mailbox
                            && Column("emailId") == id
                    )
                    .deleteAll(db)
                try EmailAttachmentRecord
                    .filter(
                        Column("accountId") == accountId && Column("mailbox") == mailbox
                            && Column("emailId") == id
                    )
                    .deleteAll(db)
                try EmailBodyRecord
                    .filter(
                        Column("accountId") == accountId && Column("mailbox") == mailbox
                            && Column("emailId") == id
                    )
                    .deleteAll(db)
                try EmailRecord
                    .filter(
                        Column("accountId") == accountId && Column("mailbox") == mailbox
                            && Column("id") == id
                    )
                    .deleteAll(db)
            }
        }
    }

    /// Deletes every cached message and body in one account's mailbox.
    public func deleteEmails(in mailbox: String, accountId: UUID) throws {
        try dbQueue.write { db in
            let accountId: String = accountId.uuidString
            try db.execute(
                sql: "DELETE FROM emailSearch WHERE accountId = ? AND mailbox = ?",
                arguments: [accountId, mailbox]
            )
            try EmailLabelRecord
                .filter(Column("accountId") == accountId && Column("mailbox") == mailbox)
                .deleteAll(db)
            try EmailAttachmentRecord
                .filter(Column("accountId") == accountId && Column("mailbox") == mailbox)
                .deleteAll(db)
            try EmailBodyRecord
                .filter(Column("accountId") == accountId && Column("mailbox") == mailbox)
                .deleteAll(db)
            try EmailRecord
                .filter(Column("accountId") == accountId && Column("mailbox") == mailbox)
                .deleteAll(db)
        }
    }
}

// MARK: Search DB methods
extension LocalStore {
    private static func upsertSearchEntry(db: Database, email: Email, accountId: UUID, mailbox: String) throws {
        let accountKey: String = accountId.uuidString
        let existing: String? = try? String.fetchOne(
            db,
            sql: "SELECT bodyText FROM emailSearch WHERE accountId = ? AND mailbox = ? AND emailId = ?",
            arguments: [accountKey, mailbox, email.id]
        )
        let bodyText: String = email.body.map { body in
            body.text ?? body.html(.stripped) ?? ""
        } ?? (existing ?? "")
        let addresses: String = (email.to + email.cc + email.bcc + email.from + email.sender)
            .flatMap(\.addresses)
            .map { "\($0.label ?? "") \($0.value)" }
            .joined(separator: " ")
        let preview: String = email.preview ?? email.body?.preview ?? String(bodyText.prefix(300))
        try db.execute(
            sql: "DELETE FROM emailSearch WHERE accountId = ? AND mailbox = ? AND emailId = ?",
            arguments: [accountKey, mailbox, email.id]
        )
        try db.execute(
            sql: """
                INSERT INTO emailSearch (accountId, mailbox, emailId, subject, addresses, preview, bodyText)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                """,
            arguments: [
                accountKey, mailbox, email.id, email.subject ?? "", addresses, preview, bodyText
            ]
        )
    }

    /// Searches the local cache. Uses FTS when available and falls back to bounded LIKE matching.
    public func searchEmails(
        query: String,
        accountId: UUID?,
        mailbox: String?,
        limit: Int = 100
    ) throws -> [SearchResult] {
        let tokens: [String] = query
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return [] }
        let matchQuery: String = tokens.map { "\"\($0.replacingOccurrences(of: "\"", with: ""))\"*" }.joined(separator: " AND ")

        return try dbQueue.read { db in
            var sql: String = """
                SELECT emailSearch.accountId AS accountId, emailSearch.mailbox AS mailbox,
                       emailSearch.emailId AS emailId,
                       snippet(emailSearch, 6, '[', ']', '…', 8) AS snippet,
                       bm25(emailSearch) AS rank
                FROM emailSearch
                WHERE emailSearch MATCH ?
                """
            var arguments: [any DatabaseValueConvertible] = [matchQuery]
            if let accountId {
                sql += " AND emailSearch.accountId = ?"
                arguments.append(accountId.uuidString)
            }
            if let mailbox {
                sql += " AND emailSearch.mailbox = ?"
                arguments.append(mailbox)
            }
            sql += " ORDER BY rank LIMIT ?"
            arguments.append(limit)

            func hits(from rows: [Row]) throws -> [SearchResult] {
                var results: [SearchResult] = []
                for row in rows {
                    guard let accountString: String = row["accountId"],
                        let accountUUID = UUID(uuidString: accountString),
                        let mailbox: String = row["mailbox"],
                        let emailId: String = row["emailId"]
                    else { continue }
                    guard let record = try EmailRecord
                        .filter(
                            Column("accountId") == accountString && Column("mailbox") == mailbox
                                && Column("id") == emailId
                        )
                        .fetchOne(db)
                    else { continue }
                    let labels = try loadEmailLabels(db: db, accountId: accountUUID, mailbox: mailbox, emailId: emailId)
                    results.append(
                        SearchResult(
                            accountID: accountUUID,
                            mailboxName: mailbox,
                            emailID: emailId,
                            email: record.toEmail(labels: labels),
                            snippet: (row["snippet"] as String?) ?? record.preview ?? "",
                            rank: (row["rank"] as Double?) ?? 0,
                            source: .local
                        ))
                }
                return results
            }

            do {
                let rows: [Row] = try Row.fetchAll(db, sql: sql, arguments: StatementArguments(arguments))
                return try hits(from: rows)
            } catch {
                // Fallback for builds without FTS5 or malformed FTS queries.
                let pattern: String = "%\(query.replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "_", with: "\\_"))%"
                var fallbackSQL: String = """
                    SELECT accountId, mailbox, emailId, preview AS snippet, 0.0 AS rank
                    FROM emailSearch
                    WHERE (subject LIKE ? ESCAPE '\\' OR addresses LIKE ? ESCAPE '\\'
                           OR preview LIKE ? ESCAPE '\\' OR bodyText LIKE ? ESCAPE '\\')
                    """
                var fallbackArguments: [any DatabaseValueConvertible] = [pattern, pattern, pattern, pattern]
                if let accountId {
                    fallbackSQL += " AND accountId = ?"
                    fallbackArguments.append(accountId.uuidString)
                }
                if let mailbox {
                    fallbackSQL += " AND mailbox = ?"
                    fallbackArguments.append(mailbox)
                }
                fallbackSQL += " LIMIT ?"
                fallbackArguments.append(limit)
                let rows: [Row] = try Row.fetchAll(
                    db,
                    sql: fallbackSQL,
                    arguments: StatementArguments(fallbackArguments)
                )
                return try hits(from: rows)
            }
        }
    }
}

// MARK: Offline DB methods
extension LocalStore {
    public func saveMailboxes(_ mailboxes: [Mailbox], accountId: UUID) throws {
        try dbQueue.write { db in
            try MailboxRecord.filter(Column("accountId") == accountId.uuidString).deleteAll(db)
            for mailbox in mailboxes {
                try MailboxRecord(accountID: accountId, mailbox: mailbox).insert(db)
            }
        }
    }

    public func loadMailboxes(accountId: UUID) throws -> [Mailbox] {
        try dbQueue.read { db in
            try MailboxRecord
                .filter(Column("accountId") == accountId.uuidString)
                .fetchAll(db)
                .map(\.mailbox)
        }
    }

    public func saveMailboxSyncState(_ state: MailboxSyncStateRecord) throws {
        try dbQueue.write { db in
            try state.save(db)
        }
    }

    public func loadMailboxSyncState(accountId: UUID, mailbox: String) throws -> MailboxSyncStateRecord? {
        try dbQueue.read { db in
            try MailboxSyncStateRecord
                .filter(Column("accountId") == accountId.uuidString && Column("mailbox") == mailbox)
                .fetchOne(db)
        }
    }

    public func loadMailboxSyncStates(accountId: UUID) throws -> [MailboxSyncStateRecord] {
        try dbQueue.read { db in
            try MailboxSyncStateRecord
                .filter(Column("accountId") == accountId.uuidString)
                .fetchAll(db)
        }
    }

    public func savePendingOperation(_ operation: PendingOperationRecord) throws {
        try dbQueue.write { db in
            try operation.save(db)
        }
    }

    public func loadPendingOperations(accountId: UUID) throws -> [PendingOperationRecord] {
        try dbQueue.read { db in
            try PendingOperationRecord
                .filter(Column("accountId") == accountId.uuidString)
                .order(Column("createdAt"))
                .fetchAll(db)
        }
    }

    public func deletePendingOperation(id: String) throws {
        try dbQueue.write { db in
            let _ = try PendingOperationRecord.deleteOne(db, id: id)
        }
    }

    public func updatePendingOperation(_ operation: PendingOperationRecord) throws {
        try dbQueue.write { db in
            try operation.update(db)
        }
    }

    public func loadOfflineSetting(accountId: UUID) throws -> OfflineSettingRecord? {
        try dbQueue.read { db in
            try OfflineSettingRecord
                .filter(Column("accountId") == accountId.uuidString)
                .fetchOne(db)
        }
    }

    public func saveOfflineSetting(_ setting: OfflineSettingRecord) throws {
        try dbQueue.write { db in
            try setting.save(db)
        }
    }
}

// MARK: Label DB methods
extension LocalStore {
    public func loadLabels(accountId: UUID) throws -> [MessageLabel] {
        try dbQueue.read { db in
            try LabelRecord
                .filter(Column("accountId") == accountId.uuidString)
                .order(Column("sortOrder"), Column("name"))
                .fetchAll(db)
                .map(\.label)
        }
    }

    public func saveLabel(_ label: MessageLabel, accountId: UUID) throws {
        try dbQueue.write { db in
            try LabelRecord(accountID: accountId, label: label).save(db)
        }
    }
}

// MARK: Draft DB methods
extension LocalStore {
    public func saveDraft(_ record: DraftRecord, attachments: [EmailAttachment]) throws {
        try dbQueue.write { db in
            try record.save(db)
            try DraftAttachmentRecord
                .filter(Column("accountId") == record.accountId && Column("draftId") == record.id)
                .deleteAll(db)
            for (ordinal, attachment) in attachments.enumerated() {
                let attachmentRecord = DraftAttachmentRecord(
                    attachment,
                    accountId: UUID(uuidString: record.accountId) ?? UUID(),
                    draftId: UUID(uuidString: record.id) ?? UUID(),
                    ordinal: ordinal
                )
                try attachmentRecord.insert(db)
            }
        }
    }

    public func loadDraft(id: UUID, accountId: UUID) throws -> DraftRecord? {
        try dbQueue.read { db in
            try DraftRecord
                .filter(Column("id") == id.uuidString && Column("accountId") == accountId.uuidString)
                .fetchOne(db)
        }
    }

    public func loadDrafts(accountId: UUID) throws -> [DraftRecord] {
        try dbQueue.read { db in
            try DraftRecord
                .filter(Column("accountId") == accountId.uuidString)
                .order(Column("updatedAt").desc)
                .fetchAll(db)
        }
    }

    public func loadDraftAttachments(id: UUID, accountId: UUID) throws -> [EmailAttachment] {
        try dbQueue.read { db in
            try DraftAttachmentRecord
                .filter(Column("draftId") == id.uuidString && Column("accountId") == accountId.uuidString)
                .order(Column("ordinal"))
                .fetchAll(db)
                .map(\.attachment)
        }
    }

    public func deleteDraft(id: UUID, accountId: UUID) throws {
        try dbQueue.write { db in
            try DraftAttachmentRecord
                .filter(Column("draftId") == id.uuidString && Column("accountId") == accountId.uuidString)
                .deleteAll(db)
            try DraftRecord
                .filter(Column("id") == id.uuidString && Column("accountId") == accountId.uuidString)
                .deleteAll(db)
        }
    }

    public func updateDraft(_ record: DraftRecord) throws {
        try dbQueue.write { db in
            try record.update(db)
        }
    }
}

/// A single persisted email address.
public struct StoredEmail: Codable, Sendable {
    public let email: String
    public let label: String?
}

/// A persistable representation of an email address or group.
public struct StoredAddress: Codable, Sendable {
    public let email: String?
    public let label: String?
    public let addresses: [StoredEmail]?

    public init(_ address: EmailAddressProtocol) {
        if let group = address as? EmailAddress.Group {
            self.email = nil
            self.label = group.label
            self.addresses = group.addresses.map { StoredEmail(email: $0.value, label: $0.label) }
        } else if let address = address as? EmailAddress {
            self.email = address.value
            self.label = address.label
            self.addresses = nil
        } else {
            self.email = address.addresses.map(\.value).joined(separator: ", ")
            self.label = nil
            self.addresses = nil
        }
    }

    public var value: EmailAddressProtocol {
        if let addresses {
            return EmailAddress.Group(
                addresses.map { EmailAddress($0.email, label: $0.label) as EmailAddressProtocol },
                label: label
            )
        }
        return EmailAddress(email ?? "", label: label)
    }
}

public struct EmailRecord: Codable, Identifiable, FetchableRecord, PersistableRecord {
    public let accountId: String
    public let mailbox: String
    public let from: [StoredAddress]
    public let sender: [StoredAddress]
    public let replyTo: [StoredAddress]
    public let to: [StoredAddress]
    public let bcc: [StoredAddress]
    public let cc: [StoredAddress]
    public let received: Date?
    public let sent: Date?
    public let messageID: [String]
    public let threadID: [String]
    public let inReplyTo: [String]
    public let subject: String?
    public let blobID: String?
    public let uid: UInt32?
    public let mailboxName: String?
    public let uidValidity: UInt32?
    public let preview: String?
    public let flags: Set<UnifiedFlag>?
    public let id: String

    public init(_ email: Email, mailbox: String, accountId: UUID) {
        self.accountId = accountId.uuidString
        self.from = email.from.map(StoredAddress.init)
        self.sender = email.sender.map(StoredAddress.init)
        self.replyTo = email.replyTo.map(StoredAddress.init)
        self.to = email.to.map(StoredAddress.init)
        self.bcc = email.bcc.map(StoredAddress.init)
        self.cc = email.cc.map(StoredAddress.init)
        self.received = email.received
        self.sent = email.sent
        self.messageID = email.messageID
        self.threadID = email.threadID
        self.inReplyTo = email.inReplyTo
        self.subject = email.subject
        self.blobID = email.blobID
        self.uid = email.uid?.rawValue
        self.mailboxName = email.mailboxName
        self.uidValidity = email.uidValidity.map { UInt32($0) }
        self.preview = email.preview
        self.flags = email.flags
        self.id = email.id
        self.mailbox = mailbox
    }

    public func toEmail(body: EmailBody? = nil, labels: Set<GmailLabel> = []) -> Email {
        return Email(self, body: body, labels: labels)
    }
}

extension Email {
    public init(_ record: EmailRecord, body: EmailBody?, labels: Set<GmailLabel> = []) {
        self.init(
            from: record.from.map(\.value),
            sender: record.sender.map(\.value),
            replyTo: record.replyTo.map(\.value),
            to: record.to.map(\.value),
            bcc: record.bcc.map(\.value),
            cc: record.cc.map(\.value),
            received: record.received,
            sent: record.sent,
            messageID: record.messageID,
            threadID: record.threadID,
            inReplyTo: record.inReplyTo,
            subject: record.subject,
            body: body,
            flags: record.flags ?? [],
            labels: labels,
            blobID: record.blobID,
            uid: record.uid.map { UID(rawValue: $0) },
            mailboxName: record.mailboxName,
            uidValidity: record.uidValidity.flatMap { UIDValidity(exactly: $0) },
            preview: record.preview,
            id: record.id
        )
    }
}

public struct EmailBodyRecord: Codable, FetchableRecord, PersistableRecord {
    let accountId: String
    let mailbox: String
    let emailId: String
    let body: EmailBody

    public init(body: EmailBody, emailId: String, mailbox: String, accountId: UUID) {
        self.body = body
        self.emailId = emailId
        self.mailbox = mailbox
        self.accountId = accountId.uuidString
    }
}

/// An attachment payload stored separately from the body metadata.
public struct EmailAttachmentRecord: Codable, FetchableRecord, PersistableRecord {
    let accountId: String
    let mailbox: String
    let emailId: String
    let ordinal: Int
    let contentType: ContentType
    let contentDisposition: ContentDisposition
    let contentID: ContentID?
    let data: Data

    init(
        _ attachment: EmailAttachment,
        accountId: UUID,
        mailbox: String,
        emailId: String,
        ordinal: Int
    ) {
        self.accountId = accountId.uuidString
        self.mailbox = mailbox
        self.emailId = emailId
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

private struct LocalStoreMigrator {
    private var migrator = DatabaseMigrator()

    public init() {
        // Tables mirror the `Codable` records one column per stored property, so GRDB can save and
        // fetch them as-is. Column types are left to SQLite: JSON-encoded values go in as text.
        migrator.registerMigration(
            "Create account table",
            migrate: { db in
                try db.create(table: "account") { t in
                    t.column("id").notNull()
                    t.column("name")
                    t.column("deletePolicy")
                    t.column("identities")
                    t.column("servers")
                    t.column("avatarColor")
                    t.column("authConfig")
                    t.primaryKey(["id"])
                }
            })

        migrator.registerMigration(
            "Add account setup metadata",
            migrate: { db in
                try db.alter(table: "account") { t in
                    t.add(column: "autoconfigured")
                    t.add(column: "authChanged")
                }
            })

        migrator.registerMigration(
            "Create preferences table",
            migrate: { db in
                try db.create(table: "userPreferences") { t in
                    t.column("id").notNull()
                    t.column("selectedAccountId")
                    t.column("selectedMailboxByAccount")
                    t.primaryKey(["id"])
                }
            })

        migrator.registerMigration(
            "Create email cache tables",
            migrate: { db in
                try db.create(table: "emailRecord") { t in
                    t.column("mailbox").notNull()
                    t.column("id").notNull()
                    t.column("from").notNull()
                    t.column("sender").notNull()
                    t.column("replyTo").notNull()
                    t.column("to").notNull()
                    t.column("bcc").notNull()
                    t.column("cc").notNull()
                    t.column("received")
                    t.column("sent")
                    t.column("messageID").notNull()
                    t.column("threadID").notNull()
                    t.column("inReplyTo").notNull()
                    t.column("subject")
                    t.column("blobID")
                    t.column("uid")
                    t.column("mailboxName")
                    t.column("uidValidity")
                    t.column("preview")
                    t.column("flags")
                    t.primaryKey(["mailbox", "id"])
                }
                try db.create(index: "emailRecord_by_mailbox_uid", on: "emailRecord", columns: ["mailbox", "uid"])

                try db.create(table: "emailBodyRecord") { t in
                    t.column("mailbox").notNull()
                    t.column("emailId").notNull()
                    t.column("body").notNull()
                    t.primaryKey(["mailbox", "emailId"])
                    t.foreignKey(["mailbox", "emailId"], references: "emailRecord", columns: ["mailbox", "id"], onDelete: .cascade)
                }
            })

        migrator.registerMigration(
            "Scope email cache by account",
            migrate: { db in
                // The old cache wasn't tied to an account and can't be attributed to one safely, so drop it.
                try db.drop(table: "emailBodyRecord")
                try db.drop(table: "emailRecord")

                try db.create(table: "emailRecord") { t in
                    t.column("accountId").notNull()
                    t.column("mailbox").notNull()
                    t.column("id").notNull()
                    t.column("from").notNull()
                    t.column("sender").notNull()
                    t.column("replyTo").notNull()
                    t.column("to").notNull()
                    t.column("bcc").notNull()
                    t.column("cc").notNull()
                    t.column("received")
                    t.column("sent")
                    t.column("messageID").notNull()
                    t.column("threadID").notNull()
                    t.column("inReplyTo").notNull()
                    t.column("subject")
                    t.column("blobID")
                    t.column("uid")
                    t.column("mailboxName")
                    t.column("uidValidity")
                    t.column("preview")
                    t.column("flags")
                    t.primaryKey(["accountId", "mailbox", "id"])
                }
                try db.create(
                    index: "emailRecord_by_account_mailbox_uid",
                    on: "emailRecord",
                    columns: ["accountId", "mailbox", "uid"]
                )

                try db.create(table: "emailBodyRecord") { t in
                    t.column("accountId").notNull()
                    t.column("mailbox").notNull()
                    t.column("emailId").notNull()
                    t.column("body").notNull()
                    t.primaryKey(["accountId", "mailbox", "emailId"])
                    t.foreignKey(
                        ["accountId", "mailbox", "emailId"],
                        references: "emailRecord",
                        columns: ["accountId", "mailbox", "id"],
                        onDelete: .cascade
                    )
                }
            })

        migrator.registerMigration(
            "Add attachment blob cache and listing indexes",
            migrate: { db in
                try db.create(table: "emailAttachmentRecord") { t in
                    t.column("accountId").notNull()
                    t.column("mailbox").notNull()
                    t.column("emailId").notNull()
                    t.column("ordinal").notNull()
                    t.column("contentType").notNull()
                    t.column("contentDisposition").notNull()
                    t.column("contentID")
                    t.column("data").notNull()
                    t.primaryKey(["accountId", "mailbox", "emailId", "ordinal"])
                    t.foreignKey(
                        ["accountId", "mailbox", "emailId"],
                        references: "emailRecord",
                        columns: ["accountId", "mailbox", "id"],
                        onDelete: .cascade
                    )
                }
                try db.create(
                    index: "emailRecord_by_account_mailbox_received",
                    on: "emailRecord",
                    columns: ["accountId", "mailbox", "received"]
                )
            })

        migrator.registerMigration(
            "Create drafts tables",
            migrate: { db in
                try db.create(table: "draftRecord") { t in
                    t.column("id").notNull().primaryKey()
                    t.column("accountId").notNull()
                    t.column("createdAt").notNull()
                    t.column("updatedAt").notNull()
                    t.column("revision").notNull()
                    t.column("syncState").notNull()
                    t.column("serverMailbox")
                    t.column("serverUID")
                    t.column("uidValidity")
                    t.column("jmapDraftID")
                    t.column("content").notNull()
                }
                try db.create(index: "draftRecord_by_account_updated", on: "draftRecord", columns: ["accountId", "updatedAt"])
                try db.create(index: "draftRecord_by_syncState", on: "draftRecord", columns: ["syncState"])

                try db.create(table: "draftAttachmentRecord") { t in
                    t.column("accountId").notNull()
                    t.column("draftId").notNull()
                    t.column("ordinal").notNull()
                    t.column("contentType").notNull()
                    t.column("contentDisposition").notNull()
                    t.column("contentID")
                    t.column("data").notNull()
                    t.primaryKey(["accountId", "draftId", "ordinal"])
                    t.foreignKey(["draftId"], references: "draftRecord", columns: ["id"], onDelete: .cascade)
                }
            })

        migrator.registerMigration(
            "Create label tables",
            migrate: { db in
                try db.create(table: "labelRecord") { t in
                    t.column("accountId").notNull()
                    t.column("id").notNull()
                    t.column("name").notNull()
                    t.column("kind").notNull()
                    t.column("rawToken").notNull()
                    t.column("color")
                    t.column("sortOrder")
                    t.primaryKey(["accountId", "id"])
                }
                try db.create(table: "emailLabelRecord") { t in
                    t.column("accountId").notNull()
                    t.column("mailbox").notNull()
                    t.column("emailId").notNull()
                    t.column("labelId").notNull()
                    t.column("rawToken").notNull()
                    t.primaryKey(["accountId", "mailbox", "emailId", "labelId"])
                }
                try db.create(
                    index: "emailLabelRecord_by_account_label",
                    on: "emailLabelRecord",
                    columns: ["accountId", "labelId"]
                )
            })

        migrator.registerMigration(
            "Create offline cache and queue tables",
            migrate: { db in
                try db.create(table: "mailboxRecord") { t in
                    t.column("accountId").notNull()
                    t.column("id").notNull()
                    t.column("name").notNull()
                    t.column("pathSeparator")
                    t.column("role")
                    t.column("isSubscribed").notNull()
                    t.column("unreadEmails")
                    t.column("totalEmails")
                    t.column("parentID")
                    t.column("mayCreateChild").notNull()
                    t.column("mayRename").notNull()
                    t.column("mayDelete").notNull()
                    t.column("maySetKeywords").notNull()
                    t.primaryKey(["accountId", "id"])
                }
                try db.create(table: "mailboxSyncStateRecord") { t in
                    t.column("accountId").notNull()
                    t.column("mailbox").notNull()
                    t.column("uidValidity")
                    t.column("uidNext")
                    t.column("highestModSeq")
                    t.column("lastSyncAt")
                    t.column("lastAttemptAt")
                    t.column("lastError")
                    t.column("downloadsComplete").notNull()
                    t.primaryKey(["accountId", "mailbox"])
                }
                try db.create(table: "pendingOperationRecord") { t in
                    t.column("id").notNull().primaryKey()
                    t.column("accountId").notNull()
                    t.column("mailbox")
                    t.column("kind").notNull()
                    t.column("payload").notNull()
                    t.column("createdAt").notNull()
                    t.column("attemptCount").notNull()
                    t.column("lastError")
                    t.column("state").notNull()
                }
                try db.create(index: "pendingOperation_by_account_created", on: "pendingOperationRecord", columns: ["accountId", "createdAt"])
                try db.create(table: "offlineSettingRecord") { t in
                    t.column("accountId").notNull().primaryKey()
                    t.column("keepMessagesOffline").notNull()
                    t.column("downloadAttachments").notNull()
                    t.column("updatedAt").notNull()
                }
            })

        migrator.registerMigration(
            "Add draft server metadata",
            migrate: { db in
                try db.alter(table: "draftRecord") { t in
                    t.add(column: "serverMessageID")
                    t.add(column: "lastError")
                }
            })

        migrator.registerMigration(
            "Create local email search index",
            migrate: { db in
                try db.execute(
                    sql: """
                        CREATE VIRTUAL TABLE emailSearch USING fts5(
                            accountId UNINDEXED,
                            mailbox UNINDEXED,
                            emailId UNINDEXED,
                            subject,
                            addresses,
                            preview,
                            bodyText,
                            tokenize='unicode61'
                        )
                        """
                )
            })
    }

    public func applyMigrations(db: DatabaseQueue) throws {
        try migrator.migrate(db)
    }
}
