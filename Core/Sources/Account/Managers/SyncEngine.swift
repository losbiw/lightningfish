// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Foundation

/// Runs queued offline work and optional full-mailbox downloads, serially per account.
public actor SyncEngine {
    public static let shared: SyncEngine = SyncEngine()

    private var runningAccounts: Set<UUID> = []

    /// Flushes pending operations and downloads enabled mailboxes for one account.
    public func sync(account: Account, store: LocalStore) async {
        guard runningAccounts.insert(account.id).inserted else { return }
        defer { runningAccounts.remove(account.id) }

        await flushPendingOperations(account: account, store: store)

        let setting: OfflineSettingRecord? = try? store.loadOfflineSetting(accountId: account.id)
        if setting?.keepMessagesOffline == true {
            await downloadOfflineMail(account: account, store: store)
        }
    }

    private func flushPendingOperations(account: Account, store: LocalStore) async {
        guard let operations: [PendingOperationRecord] = try? store.loadPendingOperations(accountId: account.id) else {
            return
        }
        let decoder: JSONDecoder = JSONDecoder()
        for operation in operations {
            do {
                switch PendingOperationKind(rawValue: operation.kind) {
                case .flags:
                    let payload = try decoder.decode(FlagOperationPayload.self, from: Data(operation.payload.utf8))
                    let emails = Self.stubEmails(uids: payload.uids, mailbox: payload.mailbox)
                    try await account.setFlags(
                        Set(payload.flags),
                        add: payload.add,
                        for: emails,
                        in: Mailbox(payload.mailbox)
                    )
                case .labels:
                    let payload = try decoder.decode(LabelOperationPayload.self, from: Data(operation.payload.utf8))
                    let emails = Self.stubEmails(uids: payload.uids, mailbox: payload.mailbox)
                    try await account.setLabels(
                        payload.labels,
                        add: payload.add,
                        for: emails,
                        in: Mailbox(payload.mailbox)
                    )
                case .move:
                    let payload = try decoder.decode(MoveOperationPayload.self, from: Data(operation.payload.utf8))
                    let emails = Self.stubEmails(uids: payload.uids, mailbox: payload.fromMailbox)
                    try await account.move(
                        emails,
                        from: Mailbox(payload.fromMailbox),
                        to: Mailbox(payload.toMailbox)
                    )
                case .delete:
                    let payload = try decoder.decode(DeleteOperationPayload.self, from: Data(operation.payload.utf8))
                    let emails = Self.stubEmails(uids: payload.uids, mailbox: payload.mailbox)
                    try await account.delete(emails, in: Mailbox(payload.mailbox))
                case .send:
                    let payload = try decoder.decode(SendOperationPayload.self, from: Data(operation.payload.utf8))
                    guard let draftID = UUID(uuidString: payload.draftId),
                        let record = try store.loadDraft(id: draftID, accountId: account.id)
                    else {
                        try store.deletePendingOperation(id: operation.id)
                        continue
                    }
                    let attachments = try store.loadDraftAttachments(id: draftID, accountId: account.id)
                    let draft = record.content.draft(accountID: account.id, draftID: draftID, attachments: attachments)
                    try await account.send(draft)
                    if let mailboxName = record.serverMailbox {
                        try await account.deleteServerDraft(
                            messageID: record.serverMessageID,
                            in: Mailbox(mailboxName),
                            uid: record.serverUID.map { UID(rawValue: $0) },
                            uidValidity: record.uidValidity.flatMap { UIDValidity(exactly: $0) }
                        )
                    }
                    try store.deleteDraft(id: draftID, accountId: account.id)
                case nil:
                    break
                }
                try store.deletePendingOperation(id: operation.id)
            } catch {
                var failed: PendingOperationRecord = operation
                failed.attemptCount += 1
                failed.lastError = "\(error)"
                failed.state = "failed"
                try? store.updatePendingOperation(failed)
                if isConnectivityFailure(error) {
                    break  // Try again when connectivity returns.
                }
            }
        }
    }

    /// Downloads all pages and bodies for mailboxes marked as needing offline access.
    private func downloadOfflineMail(account: Account, store: LocalStore) async {
        guard account.emailProtocol == .imap else { return }
        do {
            let mailboxes: [Mailbox] = try await account.mailboxes()
            try store.saveMailboxes(mailboxes, accountId: account.id)
            for mailbox in mailboxes {
                var state: MailboxSyncStateRecord =
                    try store.loadMailboxSyncState(accountId: account.id, mailbox: mailbox.name)
                    ?? MailboxSyncStateRecord(accountID: account.id, mailbox: mailbox.name)
                state.lastAttemptAt = Date()
                var page = 0
                var lastUIDValidity: UInt32?
                var downloadsComplete = false
                while page < 200 {
                    let result: Account.EmailPage = try await account.emailPage(in: mailbox, page: page)
                    lastUIDValidity = result.emails.compactMap(\.uidValidity).first.map { UInt32($0) } ?? lastUIDValidity
                    if state.uidValidity != nil, let lastUIDValidity, state.uidValidity != lastUIDValidity {
                        try store.deleteEmails(in: mailbox.name, accountId: account.id)
                        state.downloadsComplete = false
                    }
                    state.uidValidity = lastUIDValidity
                    let uidValidity: UIDValidity? = lastUIDValidity.flatMap { UIDValidity(exactly: $0) }
                    var cached: [Email] = []
                    var allMessagesAlreadyCached: Bool = !result.emails.isEmpty
                    for email in result.emails {
                        if let uid = email.uid,
                            let existing = try? store.loadEmailBody(
                                for: uid,
                                in: mailbox.name,
                                accountId: account.id,
                                uidValidity: uidValidity
                            ),
                            existing.body != nil
                        {
                            continue
                        }
                        allMessagesAlreadyCached = false
                        if let full = try? await account.email(email) {
                            cached.append(full)
                        } else {
                            cached.append(email)
                        }
                    }
                    if !cached.isEmpty {
                        try store.cacheEmails(in: mailbox.name, accountId: account.id, emails: cached)
                    }
                    if state.downloadsComplete && allMessagesAlreadyCached {
                        downloadsComplete = true
                        break
                    }
                    if !result.hasMore {
                        downloadsComplete = true
                        break
                    }
                    page += 1
                }
                state.downloadsComplete = downloadsComplete
                state.lastSyncAt = Date()
                state.lastError = nil
                try store.saveMailboxSyncState(state)
            }
        } catch {
            // Offline download is best-effort and resumes on the next connectivity trigger.
        }
    }

    private static func stubEmails(uids: [UInt32], mailbox: String) -> [Email] {
        uids.map { uid in
            Email(uid: UID(rawValue: uid), mailboxName: mailbox, id: "queued-\(uid)")
        }
    }
}
