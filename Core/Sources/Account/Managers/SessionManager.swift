// StateCoordinator.swift
// Core
//
// Created by Vlad Skorinov on 29.06.2026.
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/
//

import Foundation

@MainActor
@Observable
public final class SessionManager {
    public let accountManager: AccountManager
    private let store: LocalStore
    private let preferences: UserPreferencesManager
    private let unifiedMailboxManager: UnifiedMailboxManager
    public let draftManager: DraftManager
    public let labelManager: LabelManager
    private var syncingDraftIDs: Set<UUID> = []
    private var pendingDraftSyncIDs: Set<UUID> = []

    public var selectedAccount: Account? {
        guard let selectedAccountId = preferences.selectedAccountId else {
            return nil
        }

        return accountManager.allAccounts.first(where: { $0.id == selectedAccountId })
    }

    public var selectedMailbox: Mailbox? {
        guard let account = selectedAccount,
            let mailboxManager = unifiedMailboxManager.mailboxManager(for: account),
            let selectedMailboxName = preferences.selectedMailboxName
        else {
            return nil
        }

        return mailboxManager.mailbox(selectedMailboxName)
            ?? mailboxManager.mailbox("INBOX")
            ?? mailboxManager.mailboxes.first
    }

    /// All per-account mailbox managers, for the account drawer.
    public var mailboxManagers: [MailboxManager] {
        unifiedMailboxManager.mailboxManagers
    }

    public init(store: LocalStore, accountManager: AccountManager) {
        self.accountManager = accountManager
        self.store = store
        self.preferences = UserPreferencesManager(store: store, accounts: accountManager.allAccounts)
        self.unifiedMailboxManager = UnifiedMailboxManager(store: store)
        self.draftManager = DraftManager(store: store)
        self.labelManager = LabelManager(store: store)
    }

    /// Loads persisted session state; call once when the app starts.
    public func load() throws {
        try preferences.load()
        try syncAccounts()
    }

    /// Keeps account selection and mailbox managers in sync with the accounts.
    ///
    /// Call this whenever accounts are added, changed, or removed. The selected account is kept when it still exists,
    /// otherwise the first account is selected (or the selection is cleared when there are no accounts).
    public func syncAccounts() throws {
        try preferences.syncAccounts(accountManager.allAccounts)
        unifiedMailboxManager.update(accounts: accountManager.allAccounts)
    }

    /// Brings the per-account mailbox managers in line with the current accounts.
    public func updateMailboxManagers() {
        try? syncAccounts()
    }

    /// Selects an account and makes it the current one.
    public func selectAccount(_ id: UUID) throws {
        try preferences.selectAccount(id)
        updateMailboxManagers()
    }

    /// Selects a mailbox for the current account.
    public func selectMailbox(_ mailbox: Mailbox) throws {
        guard let account = selectedAccount else {
            throw AccountError.session(.noMailboxExists)
        }
        try preferences.selectMailbox(mailbox.name, for: account.id)
    }

    /// Refreshes the mailbox list for the selected account.
    public func refreshMailboxes() async throws {
        updateMailboxManagers()
        guard let account = selectedAccount,
            let mailboxManager = unifiedMailboxManager.mailboxManager(for: account)
        else {
            return
        }
        try await mailboxManager.refreshMailboxes()
    }

    public func deleteCurrentAccount() throws {
        guard let selectedAccount else { return }

        try accountManager.delete(selectedAccount)
        try syncAccounts()
    }

    /// Clears the current account's stored credential without deleting its settings or cache.
    public func signOutCurrentAccount() throws {
        guard var account = selectedAccount else { return }
        account.authorization = .none
        try accountManager.set(account)
        try syncAccounts()
    }

    /// The current account's sync status.
    public var currentSyncStatus: SyncStatus {
        guard let account = selectedAccount,
            let manager = unifiedMailboxManager.mailboxManager(for: account)
        else { return .idle }
        return manager.syncStatus
    }

    /// Flush queued offline operations, retry unsynced drafts, and run any enabled offline downloads.
    public func syncPendingAndOffline() async {
        for account in accountManager.allAccounts {
            await SyncEngine.shared.sync(account: account, store: store)
            let drafts: [DraftRecord] = (try? draftManager.allRecords(accountID: account.id)) ?? []
            for record in drafts {
                guard let id = UUID(uuidString: record.id) else { continue }
                switch record.syncState {
                case .deleted:
                    await cleanupDeletedDraft(record, account: account)
                case .localOnly, .dirty:
                    try? await syncDraftToServer(id: id, accountID: account.id)
                case .synced:
                    break
                }
            }
        }
    }

    /// Sends a draft, or queues it for later when the network is unavailable.
    ///
    /// - Returns: `true` when the send was queued offline, `false` when it was sent immediately.
    public func sendOrQueue(_ draft: EmailDraft, accountID: UUID, forceQueue: Bool = false) async throws -> Bool {
        guard let account = accountManager.account(for: accountID) else {
            throw AccountError.session(.noMailboxExists)
        }
        if !forceQueue {
            do {
                try await account.send(draft)
                return false
            } catch {
                guard isConnectivityFailure(error) else { throw error }
            }
        }
        let id: UUID = try saveDraft(draft, id: draft.draftID, accountID: accountID)
        let payload = try JSONEncoder().encode(SendOperationPayload(draftId: id.uuidString))
        guard let string = String(data: payload, encoding: .utf8) else {
            throw AccountError.session(.noMailboxExists)
        }
        let alreadyQueued: Bool = try store.loadPendingOperations(accountId: accountID).contains {
            $0.kind == PendingOperationKind.send.rawValue && $0.payload == string
        }
        if !alreadyQueued {
            try store.savePendingOperation(
                PendingOperationRecord(
                    accountID: accountID,
                    kind: PendingOperationKind.send.rawValue,
                    payload: string
                ))
        }
        return true
    }

    /// Whether the account is configured to retain all messages for offline reading.
    public func keepMessagesOffline(accountID: UUID) -> Bool {
        (try? store.loadOfflineSetting(accountId: accountID))?.keepMessagesOffline ?? false
    }

    /// Enables or disables full offline message downloads for an account.
    public func setKeepMessagesOffline(_ enabled: Bool, accountID: UUID) throws {
        var setting: OfflineSettingRecord =
            (try? store.loadOfflineSetting(accountId: accountID))
            ?? OfflineSettingRecord(accountID: accountID)
        setting.keepMessagesOffline = enabled
        setting.updatedAt = Date()
        try store.saveOfflineSetting(setting)
        if enabled, let account = accountManager.account(for: accountID) {
            Task { await SyncEngine.shared.sync(account: account, store: store) }
        }
    }

    /// Clears disposable cached message data for an account.
    public func clearCachedMessages(accountID: UUID) throws {
        try store.deleteCachedEmails(for: accountID)
        if let manager = unifiedMailboxManager.mailboxManagers.first(where: { $0.account.id == accountID }) {
            manager.clearLoadedEmails()
        }
    }

    /// Whether older messages remain in the selected mailbox after the pages loaded so far.
    public var hasMoreEmails: Bool {
        updateMailboxManagers()
        guard let account = selectedAccount,
            let mailboxManager = unifiedMailboxManager.mailboxManager(for: account),
            let mailbox = selectedMailbox
        else {
            return false
        }
        return mailboxManager.hasMore[mailbox.name] ?? false
    }

    /// Loads one page of the selected mailbox, newest first. Page 0 reloads the newest messages.
    public func loadEmails(page: Int = 0) async throws -> [Email] {
        updateMailboxManagers()
        guard let account = selectedAccount else {
            throw AccountError.session(.noMailboxExists)
        }
        guard let mailboxManager = unifiedMailboxManager.mailboxManager(for: account) else {
            throw AccountError.session(.noMailboxExists)
        }
        if mailboxManager.mailboxes.isEmpty {
            try await mailboxManager.refreshMailboxes()
        }
        guard let mailbox = selectedMailbox else {
            throw AccountError.session(.noMailboxExists)
        }

        return try await mailboxManager.loadEmails(in: mailbox, page: page)
    }

    /// Saves a local draft and returns its stable ID.
    @discardableResult
    public func saveDraft(_ draft: EmailDraft, id: UUID? = nil, accountID: UUID? = nil) throws -> UUID {
        guard let accountID = accountID ?? draft.accountID ?? selectedAccount?.id else {
            throw AccountError.session(.noMailboxExists)
        }
        var value = draft
        if value.accountID == nil { value.accountID = accountID }
        return try draftManager.save(value, id: id, accountID: accountID)
    }

    /// Loads a local draft for compose.
    public func loadDraft(id: UUID, accountID: UUID) throws -> StoredDraft? {
        try draftManager.load(id: id, accountID: accountID)
    }

    /// Best-effort synchronization of a draft to the account's Drafts mailbox.
    ///
    /// Multiple autosaves are coalesced per draft so an older save cannot append a second copy after a newer one.
    public func syncDraftToServer(id: UUID, accountID: UUID) async throws {
        if syncingDraftIDs.contains(id) {
            pendingDraftSyncIDs.insert(id)
            return
        }
        syncingDraftIDs.insert(id)
        defer {
            syncingDraftIDs.remove(id)
            pendingDraftSyncIDs.remove(id)
        }
        var lastError: Error?
        repeat {
            pendingDraftSyncIDs.remove(id)
            do {
                try await performDraftSync(id: id, accountID: accountID)
                lastError = nil
            } catch {
                lastError = error
            }
        } while pendingDraftSyncIDs.contains(id) && !Task.isCancelled
        if let lastError { throw lastError }
    }

    private func performDraftSync(id: UUID, accountID: UUID) async throws {
        guard let account = accountManager.account(for: accountID),
            let stored = try draftManager.load(id: id, accountID: accountID)
        else { return }
        guard stored.record.syncState != .synced, stored.record.syncState != .deleted else { return }
        let manager = try mailboxManager(for: accountID)
        if manager.mailboxes.isEmpty { try await manager.refreshMailboxes() }
        guard let draftsMailbox = manager.mailboxes.first(where: { $0.role == .drafts })
            ?? manager.mailboxes.first(where: { $0.name.localizedCaseInsensitiveContains("draft") })
        else {
            try? draftManager.markError(id: id, accountID: accountID, error: "No Drafts mailbox was found on this account.")
            return
        }
        let sender: EmailAddress = stored.draft.from.isEmailAddress
            ? stored.draft.from
            : (account.emailAddress ?? EmailAddress(""))
        let messageID: String = stored.draft.messageID(sender: sender)
        let syncedRevision: Int = stored.record.revision
        do {
            let result = try await account.replaceServerDraft(
                stored.draft,
                in: draftsMailbox,
                oldUID: stored.record.serverUID.map { UID(rawValue: $0) },
                oldUIDValidity: stored.record.uidValidity.flatMap { UIDValidity(exactly: $0) },
                messageID: messageID
            )
            // The draft may have been sent or discarded while the append was in flight.
            guard let current = try draftManager.load(id: id, accountID: accountID) else {
                try? await account.deleteServerDraft(
                    messageID: messageID,
                    in: draftsMailbox,
                    uid: result.uid,
                    uidValidity: result.uidValidity
                )
                return
            }
            if current.record.syncState == .deleted {
                try? await account.deleteServerDraft(
                    messageID: messageID,
                    in: draftsMailbox,
                    uid: result.uid,
                    uidValidity: result.uidValidity
                )
                try? draftManager.delete(id: id, accountID: accountID)
                return
            }
            // If the draft changed while appending, keep it dirty so the coalesced run uploads the newer revision.
            let syncState: DraftSyncState = current.record.revision == syncedRevision ? .synced : .dirty
            try draftManager.updateSyncState(
                id: id,
                accountID: accountID,
                syncState: syncState,
                serverMailbox: draftsMailbox.name,
                serverUID: result.uid?.rawValue,
                uidValidity: result.uidValidity.map { UInt32($0) },
                serverMessageID: messageID,
                lastError: nil
            )
        } catch {
            try? draftManager.markError(id: id, accountID: accountID, error: "\(error)")
            throw error
        }
    }

    private func cleanupDeletedDraft(_ record: DraftRecord, account: Account) async {
        guard let id = UUID(uuidString: record.id) else { return }
        if let mailboxName = record.serverMailbox,
            record.serverUID != nil || record.serverMessageID != nil
        {
            do {
                try await account.deleteServerDraft(
                    messageID: record.serverMessageID,
                    in: Mailbox(mailboxName),
                    uid: record.serverUID.map { UID(rawValue: $0) },
                    uidValidity: record.uidValidity.flatMap { UIDValidity(exactly: $0) }
                )
            } catch {
                try? draftManager.markError(id: id, accountID: account.id, error: "\(error)")
                return
            }
        }
        try? draftManager.delete(id: id, accountID: account.id)
    }

    /// Deletes a local draft and queues/executes cleanup of its server copy.
    public func deleteDraft(id: UUID, accountID: UUID) async throws {
        guard let stored = try draftManager.load(id: id, accountID: accountID) else { return }
        let record = stored.record
        guard let account = accountManager.account(for: accountID),
            record.serverMailbox != nil,
            record.serverUID != nil || record.serverMessageID != nil
        else {
            try draftManager.delete(id: id, accountID: accountID)
            return
        }
        try draftManager.updateSyncState(
            id: id,
            accountID: accountID,
            syncState: .deleted,
            serverMailbox: record.serverMailbox,
            serverUID: record.serverUID,
            uidValidity: record.uidValidity,
            serverMessageID: record.serverMessageID,
            lastError: nil
        )
        if let mailboxName = record.serverMailbox {
            do {
                try await account.deleteServerDraft(
                    messageID: record.serverMessageID,
                    in: Mailbox(mailboxName),
                    uid: record.serverUID.map { UID(rawValue: $0) },
                    uidValidity: record.uidValidity.flatMap { UIDValidity(exactly: $0) }
                )
            } catch {
                try? draftManager.markError(id: id, accountID: accountID, error: "\(error)")
                throw error
            }
        }
        try draftManager.delete(id: id, accountID: accountID)
    }

    /// Creates a folder on an account, optionally inside a parent folder.
    public func createMailbox(named name: String, in parent: Mailbox? = nil, accountID: UUID? = nil) async throws {
        let manager = try mailboxManager(for: accountID)
        try await manager.createMailbox(named: name, in: parent)
    }

    /// Renames a folder and keeps the selected-folder preference in sync.
    public func renameMailbox(_ mailbox: Mailbox, to name: String, accountID: UUID? = nil) async throws {
        let manager = try mailboxManager(for: accountID)
        let oldName: String = mailbox.name
        let newName: String = try await manager.rename(mailbox, to: name)
        try preferences.renameMailbox(from: oldName, to: newName, for: manager.account.id)
    }

    /// Deletes a folder, clears its cache, and updates the selected-folder preference.
    public func deleteMailbox(_ mailbox: Mailbox, accountID: UUID? = nil) async throws {
        let manager = try mailboxManager(for: accountID)
        try await manager.delete(mailbox)
        try preferences.removeMailbox(mailbox.name, for: manager.account.id)
    }

    /// Subscribes to or unsubscribes from a folder.
    public func setSubscribed(_ mailbox: Mailbox, _ isSubscribed: Bool, accountID: UUID? = nil) async throws {
        let manager = try mailboxManager(for: accountID)
        if isSubscribed {
            try await manager.subscribe(mailbox)
        } else {
            try await manager.unsubscribe(mailbox)
        }
    }

    /// Refreshes the mailboxes of one account.
    public func refreshMailboxes(accountID: UUID) async throws {
        let manager = try mailboxManager(for: accountID)
        try await manager.refreshMailboxes()
    }

    /// Searches the local cache synchronously, honoring the requested scope.
    public func searchLocal(_ query: String, scope: SearchScope) throws -> [SearchResult] {
        let trimmed: String = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        switch scope {
        case .currentMailbox:
            guard let account = selectedAccount, let mailbox = selectedMailbox else { return [] }
            return try store.searchEmails(query: trimmed, accountId: account.id, mailbox: mailbox.name)
        case .account:
            guard let account = selectedAccount else { return [] }
            return try store.searchEmails(query: trimmed, accountId: account.id, mailbox: nil)
        case .allAccounts:
            return try store.searchEmails(query: trimmed, accountId: nil, mailbox: nil)
        }
    }

    /// Augments local results with bounded server-side IMAP search.
    public func searchServer(_ query: String, scope: SearchScope) async throws -> [SearchResult] {
        let trimmed: String = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return [] }
        var targets: [(Account, Mailbox)] = []
        switch scope {
        case .currentMailbox:
            if let account = selectedAccount, let mailbox = selectedMailbox {
                targets.append((account, mailbox))
            }
        case .account:
            if let account = selectedAccount,
                let manager = unifiedMailboxManager.mailboxManager(for: account)
            {
                if manager.mailboxes.isEmpty { try? await manager.refreshMailboxes() }
                targets = manager.mailboxes.prefix(10).map { (account, $0) }
            }
        case .allAccounts:
            for manager in unifiedMailboxManager.mailboxManagers {
                if manager.mailboxes.isEmpty { try? await manager.refreshMailboxes() }
                for mailbox in manager.mailboxes.prefix(5) {
                    targets.append((manager.account, mailbox))
                    if targets.count >= 10 { break }
                }
                if targets.count >= 10 { break }
            }
        }
        var results: [SearchResult] = []
        var lastError: Error?
        for (account, mailbox) in targets {
            do {
                let emails: [Email] = try await account.search(trimmed, in: mailbox)
                try? store.cacheEmails(in: mailbox.name, accountId: account.id, emails: emails)
                results.append(contentsOf: emails.map { email in
                    SearchResult(
                        accountID: account.id,
                        mailboxName: mailbox.name,
                        emailID: email.id,
                        email: email,
                        snippet: email.preview ?? email.subject ?? "",
                        rank: 0,
                        source: .server
                    )
                })
            } catch {
                lastError = error
            }
        }
        if results.isEmpty, let lastError { throw lastError }
        return results
    }

    /// Loads a message's full body from a specific account and mailbox.
    public func emailWithBody(for uid: UID, accountID: UUID, mailboxName: String) async throws -> Email? {
        updateMailboxManagers()
        guard let manager = unifiedMailboxManager.mailboxManagers.first(where: { $0.account.id == accountID }) else {
            throw AccountError.session(.noMailboxExists)
        }
        let mailbox: Mailbox = manager.mailbox(mailboxName) ?? Mailbox(mailboxName)
        return try await manager.emailWithBody(for: uid, in: mailbox)
    }

    /// Loads a message's full body for the selected mailbox.
    public func emailWithBody(for uid: UID) async throws -> Email? {
        updateMailboxManagers()
        guard let account = selectedAccount,
            let mailboxManager = unifiedMailboxManager.mailboxManager(for: account),
            let mailbox = selectedMailbox
        else {
            throw AccountError.session(.noMailboxExists)
        }
        return try await mailboxManager.emailWithBody(for: uid, in: mailbox)
    }

    /// Marks messages read on the server and in the local cache.
    public func markAsRead(_ ids: some Sequence<String>) async throws {
        try await setSeen(true, for: ids)
    }

    /// Marks messages unread on the server and in the local cache.
    public func markAsUnread(_ ids: some Sequence<String>) async throws {
        try await setSeen(false, for: ids)
    }

    /// Marks a single opened message as read.
    ///
    /// - Parameters:
    ///   - email: The message to mark read.
    ///   - accountID: The account that owns the message. Defaults to the selected account.
    public func markAsRead(_ email: Email, accountID: UUID? = nil) async throws {
        try await setSeen(true, on: email, accountID: accountID)
    }

    /// Marks a single opened message as unread.
    ///
    /// - Parameters:
    ///   - email: The message to mark unread.
    ///   - accountID: The account that owns the message. Defaults to the selected account.
    public func markAsUnread(_ email: Email, accountID: UUID? = nil) async throws {
        try await setSeen(false, on: email, accountID: accountID)
    }

    /// Lists known labels for an account, defaulting to the selected account.
    public func labels(for accountID: UUID? = nil) throws -> [MessageLabel] {
        guard let id = accountID ?? selectedAccount?.id else { return [] }
        return try labelManager.labels(for: id)
    }

    /// Adds or removes labels on messages in the selected mailbox.
    public func setLabels(_ labels: [MessageLabel], add: Bool, for ids: some Sequence<String>) async throws {
        let (manager, mailbox) = try currentMailbox()
        let emails: [Email] = try emails(withIDs: ids, in: manager, mailbox: mailbox)
        guard !emails.isEmpty else { return }
        try await manager.setLabels(labels, add: add, on: emails, in: mailbox)
    }

    /// Adds or removes labels on one message.
    public func setLabels(_ labels: [MessageLabel], add: Bool, on email: Email, accountID: UUID? = nil) async throws {
        let (manager, mailbox) = try mailboxContext(for: email, accountID: accountID)
        try await manager.setLabels(labels, add: add, on: [email], in: mailbox)
    }

    /// Saves a custom label definition for the selected account.
    public func saveLabel(_ label: MessageLabel, accountID: UUID? = nil) throws {
        guard let id = accountID ?? selectedAccount?.id else {
            throw AccountError.session(.noMailboxExists)
        }
        try labelManager.save(label, for: id)
    }

    /// Adds or removes one flag on messages in the selected mailbox.
    public func setFlag(_ flag: UnifiedFlag, add: Bool, for ids: some Sequence<String>) async throws {
        let (manager, mailbox) = try currentMailbox()
        let emails: [Email] = try emails(withIDs: ids, in: manager, mailbox: mailbox)
        guard !emails.isEmpty else { return }
        try await manager.setFlags([flag], add: add, on: emails, in: mailbox)
    }

    /// Adds or removes one flag on a single message.
    public func setFlag(_ flag: UnifiedFlag, add: Bool, on email: Email, accountID: UUID? = nil) async throws {
        let (manager, mailbox) = try mailboxContext(for: email, accountID: accountID)
        try await manager.setFlags([flag], add: add, on: [email], in: mailbox)
    }

    /// Deletes messages: moves them to the trash mailbox when there is one, otherwise deletes them permanently.
    public func delete(_ ids: some Sequence<String>) async throws {
        let (manager, mailbox) = try currentMailbox()
        let emails = try emails(withIDs: ids, in: manager, mailbox: mailbox)
        try await deleteMessages(emails, from: mailbox, manager: manager)
    }

    /// Deletes one message.
    public func delete(_ email: Email, accountID: UUID? = nil) async throws {
        let (manager, mailbox) = try mailboxContext(for: email, accountID: accountID)
        try await deleteMessages([email], from: mailbox, manager: manager)
    }

    /// Archives messages by moving them to the account's archive mailbox.
    public func archive(_ ids: some Sequence<String>) async throws {
        let (manager, mailbox) = try currentMailbox()
        let emails = try emails(withIDs: ids, in: manager, mailbox: mailbox)
        guard let archive = manager.mailboxes.first(where: { $0.role == .archive })
            ?? manager.mailboxes.first(where: { $0.name.localizedCaseInsensitiveContains("archive") })
        else {
            throw AccountError.session(.noMailboxExists)
        }
        try await manager.move(emails, from: mailbox, to: archive)
    }

    /// Archives one message.
    public func archive(_ email: Email, accountID: UUID? = nil) async throws {
        let (manager, mailbox) = try mailboxContext(for: email, accountID: accountID)
        guard let archive = manager.mailboxes.first(where: { $0.role == .archive })
            ?? manager.mailboxes.first(where: { $0.name.localizedCaseInsensitiveContains("archive") })
        else {
            throw AccountError.session(.noMailboxExists)
        }
        try await manager.move([email], from: mailbox, to: archive)
    }

    /// Moves messages to the junk mailbox, when the account has one.
    public func moveToJunk(_ ids: some Sequence<String>) async throws {
        let (manager, mailbox) = try currentMailbox()
        let emails = try emails(withIDs: ids, in: manager, mailbox: mailbox)
        try await moveToJunk(emails, from: mailbox, manager: manager)
    }

    /// Moves one message to the junk mailbox, when the account has one.
    public func moveToJunk(_ email: Email, accountID: UUID? = nil) async throws {
        let (manager, mailbox) = try mailboxContext(for: email, accountID: accountID)
        try await moveToJunk([email], from: mailbox, manager: manager)
    }

    /// Moves messages to a destination mailbox.
    public func move(_ ids: some Sequence<String>, to destination: Mailbox) async throws {
        let (manager, mailbox) = try currentMailbox()
        let emails = try emails(withIDs: ids, in: manager, mailbox: mailbox)
        try await manager.move(emails, from: mailbox, to: destination)
    }

    /// Moves one message to a destination mailbox.
    public func move(_ email: Email, to destination: Mailbox, accountID: UUID? = nil) async throws {
        let (manager, mailbox) = try mailboxContext(for: email, accountID: accountID)
        try await manager.move([email], from: mailbox, to: destination)
    }

    private func setSeen(_ seen: Bool, on email: Email, accountID: UUID?) async throws {
        let (manager, mailbox) = try mailboxContext(for: email, accountID: accountID)
        if email.flags.contains(.seen) == seen { return }
        try await manager.setFlags([.seen], add: seen, on: [email], in: mailbox)
    }

    private func setSeen(_ seen: Bool, for ids: some Sequence<String>) async throws {
        let (manager, mailbox) = try currentMailbox()
        let emails: [Email] = try emails(withIDs: ids, in: manager, mailbox: mailbox)
        guard !emails.isEmpty else { return }
        try await manager.setFlags([.seen], add: seen, on: emails, in: mailbox)
    }

    private func mailboxManager(for accountID: UUID?) throws -> MailboxManager {
        if let accountID {
            guard let manager = unifiedMailboxManager.mailboxManagers.first(where: { $0.account.id == accountID }) else {
                throw AccountError.session(.noMailboxExists)
            }
            return manager
        }
        guard let account = selectedAccount,
            let mailboxManager = unifiedMailboxManager.mailboxManager(for: account)
        else {
            throw AccountError.session(.noMailboxExists)
        }
        return mailboxManager
    }

    private func currentMailbox() throws -> (MailboxManager, Mailbox) {
        guard let account = selectedAccount,
            let mailboxManager = unifiedMailboxManager.mailboxManager(for: account),
            let mailbox = selectedMailbox
        else {
            throw AccountError.session(.noMailboxExists)
        }
        return (mailboxManager, mailbox)
    }

    /// The manager and mailbox that own an individual message, including search results from another folder or account.
    private func mailboxContext(for email: Email, accountID: UUID? = nil) throws -> (MailboxManager, Mailbox) {
        let manager: MailboxManager = try mailboxManager(for: accountID)
        if let name = email.mailboxName {
            return (manager, manager.mailbox(name) ?? Mailbox(name))
        }
        if manager.account.id == selectedAccount?.id, let selectedMailbox {
            return (manager, selectedMailbox)
        }
        if let inbox = manager.mailbox("INBOX") {
            return (manager, inbox)
        }
        throw AccountError.session(.noMailboxExists)
    }

    private func emails(withIDs ids: some Sequence<String>, in manager: MailboxManager, mailbox: Mailbox) throws -> [Email] {
        let idSet: Set<String> = Set(ids)
        return (manager.emails[mailbox.name] ?? []).filter { idSet.contains($0.id) }
    }

    private func moveToJunk(_ emails: [Email], from mailbox: Mailbox, manager: MailboxManager) async throws {
        guard !emails.isEmpty else { return }
        guard let junk = manager.mailboxes.first(where: { $0.role == .junk })
            ?? manager.mailboxes.first(where: {
                let name = $0.name.lowercased()
                return name.contains("spam") || name.contains("junk")
            })
        else {
            throw AccountError.session(.noMailboxExists)
        }
        try await manager.move(emails, from: mailbox, to: junk)
    }

    private func deleteMessages(_ emails: [Email], from mailbox: Mailbox, manager: MailboxManager) async throws {
        guard !emails.isEmpty else { return }
        if let trash = manager.mailboxes.first(where: { $0.role == .trash })
            ?? manager.mailboxes.first(where: {
                let name = $0.name.lowercased()
                return name.contains("trash") || name.contains("deleted")
            }), trash.name != mailbox.name
        {
            try await manager.move(emails, from: mailbox, to: trash)
        } else {
            try await manager.delete(emails, from: mailbox)
        }
    }


}

public enum SessionError: Error, CustomStringConvertible {
    case noMailboxExists

    // MARK: CustomStringConvertible
    public var description: String {
        switch self {
        case .noMailboxExists: "No mailbox exists"
        }
    }
}
