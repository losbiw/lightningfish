// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Foundation

/// Manages mailboxes and mailbox operations for a given Account.
///
/// The manager holds state for views and runs on the main actor; the network calls themselves are `Account` methods.
@MainActor
@Observable
public final class MailboxManager {
    /// The Account whose mailboxes are managed.
    public let account: Account
    private let store: LocalStore
    /// List of mailboxes for the account.
    public private(set) var mailboxes: [Mailbox] = []
    /// Cached emails by mailbox name.
    public private(set) var emails: [String: [Email]] = [:]
    /// Whether older messages remain on the server for each mailbox.
    public private(set) var hasMore: [String: Bool] = [:]
    /// The current freshness/connectivity state for this account.
    public private(set) var syncStatus: SyncStatus = .idle
    /// Manages folders corresponding to mailboxes.
    public let folderManager: FolderManager

    /// Initialize with an Account and its local store.
    ///
    /// - Parameters:
    ///   - account: The `Account` to initialize the manager with.
    ///   - store: The local store used to cache emails and bodies.
    public init(account: Account, store: LocalStore) {
        self.account = account
        self.store = store
        self.folderManager = FolderManager(account: account)
    }

    /// Find a mailbox by name.
    ///
    /// - Parameter name: The name of the mailbox to be found.
    /// - Returns: A `Mailbox` with a matching name, if one exists.
    public func mailbox(_ name: String) -> Mailbox? {
        mailboxes.first(where: { $0.name == name })
    }

    /// Find a mailbox by identifier.
    ///
    /// - Parameter id: The id of the mailbox to be found.
    /// - Returns: A `Mailbox` with a matching id, if one exists.
    public func mailbox(for id: String) -> Mailbox? {
        mailboxes.first(where: { $0.id == id })
    }

    /// Drops in-memory message lists after the local cache is cleared.
    public func clearLoadedEmails() {
        emails.removeAll()
        hasMore.removeAll()
    }

    /// Loads one message's full body, using the local cache when available.
    public func emailWithBody(for uid: UID, in mailbox: Mailbox) async throws -> Email? {
        let cached = try store.loadEmailBody(for: uid, in: mailbox.name, accountId: account.id)
        if let cached, cached.body != nil {
            return cached
        }

        do {
            switch account.emailProtocol {
            case .imap:
                let client: IMAPClient = try await account.imapClient
                let status: IMAP.Mailbox.Status = try await client.select(mailbox: IMAP.Mailbox.Name(mailbox.name))
                let message: Message = try await client.fetch(uid: uid)  // fetches the entire body by default
                let email = Email(message, mailboxName: mailbox.name, uidValidity: status.uidValidity)
                try store.cacheEmails(in: mailbox.name, accountId: account.id, emails: [email])
                syncStatus = .upToDate
                return email
            case .jmap:
                return nil
            }
        } catch {
            if let cached, isConnectivityFailure(error) {
                syncStatus = .offline
                return cached
            }
            throw error
        }
    }

    /// Merges cached and freshly fetched messages, one entry per message `id`.
    private func mergeEmails(_ cached: [Email], _ new: [Email]) -> [Email] {
        var sorted: [String: Email] = [:]

        for email in cached {
            sorted[email.id] = email
        }
        for var email in new {
            // The server copy is the freshest one, but don't drop a cached body for an envelope-only fetch.
            if let cachedBody = sorted[email.id]?.body, email.body == nil {
                email.body = cachedBody
            }
            sorted[email.id] = email
        }

        // Newest first, with the ID as a tie breaker so the order is stable.
        // distant past used as a temporal boundary if received date is missing
        return sorted.values.sorted {
            ($0.received ?? .distantPast, $0.id) > ($1.received ?? .distantPast, $1.id)
        }
    }

    /// Loads one page of emails for the mailbox, merging cached metadata with the server's page.
    ///
    /// Page 0 replaces the mailbox's list with the newest page; later pages add the next older page without
    /// duplicating messages already loaded. Returns the complete list loaded so far.
    public func loadEmails(in mailbox: Mailbox, page: Int = 0) async throws -> [Email] {
        if mailbox.id.hasPrefix("local-drafts-") {
            syncStatus = .upToDate
            self.emails[mailbox.name] = []
            self.hasMore[mailbox.name] = false
            return []
        }
        let result: Account.EmailPage
        do {
            syncStatus = .syncing
            result = try await account.emailPage(in: mailbox, page: page)
            syncStatus = .upToDate
        } catch {
            let cached: [Email] = try store.loadEmails(for: mailbox.name, accountId: account.id)
            if !cached.isEmpty {
                syncStatus = .offline
                let limit: Int = Account.visibleLimit
                let count: Int = min(cached.count, (page + 1) * limit)
                let loaded: [Email] = Array(cached.prefix(count))
                self.emails[mailbox.name] = loaded
                self.hasMore[mailbox.name] = count < cached.count
                return loaded
            }
            syncStatus = .error("\(error)")
            throw error
        }
        let serverEmails: [Email] = result.emails

        // A different UIDVALIDITY means the mailbox's UIDs were reassigned; cached messages no longer refer to the
        // same messages, so drop them before loading.
        if let uidValidity: UIDValidity = serverEmails.compactMap(\.uidValidity).first {
            let cached: [Email] = try store.loadEmails(for: mailbox.name, accountId: account.id)
            if cached.contains(where: { $0.uidValidity != nil && $0.uidValidity != uidValidity }) {
                try store.deleteEmails(in: mailbox.name, accountId: account.id)
            }
        }

        let pageIDs: Set<String> = Set(serverEmails.map(\.id))
        let cached: [Email] = try store.loadEmails(for: mailbox.name, accountId: account.id)
        let cachedForPage: [Email] = cached.filter { pageIDs.contains($0.id) }
        let mergedPage: [Email] = mergeEmails(cachedForPage, serverEmails)
        try store.cacheEmails(in: mailbox.name, accountId: account.id, emails: mergedPage)

        let merged: [Email]
        if page == 0 {
            merged = mergedPage
        } else {
            merged = mergeEmails(self.emails[mailbox.name] ?? [], mergedPage)
        }
        self.emails[mailbox.name] = merged
        self.hasMore[mailbox.name] = result.hasMore
        if let uidValidity = serverEmails.compactMap(\.uidValidity).first {
            var state: MailboxSyncStateRecord =
                (try? store.loadMailboxSyncState(accountId: account.id, mailbox: mailbox.name))
                ?? MailboxSyncStateRecord(accountID: account.id, mailbox: mailbox.name)
            state.uidValidity = UInt32(uidValidity)
            state.lastSyncAt = Date()
            state.lastAttemptAt = Date()
            state.lastError = nil
            try? store.saveMailboxSyncState(state)
        }
        return merged
    }

    /// Loads emails for the mailbox, merging the local cache with the newest server messages.
    public func emails(in mailbox: Mailbox, cursor: UID? = nil) async throws -> [Email] {
        try await loadEmails(in: mailbox, page: 0)
    }

    /// Adds or removes flags on messages, updating both the server and the cached copy.
    public func setFlags(_ flags: Set<UnifiedFlag>, add: Bool, on emails: [Email], in mailbox: Mailbox) async throws {
        let uids: [UInt32] = emails.compactMap { $0.uid?.rawValue }
        do {
            try await account.setFlags(flags, add: add, for: emails, in: mailbox)
            syncStatus = .upToDate
        } catch {
            guard isConnectivityFailure(error), !uids.isEmpty else { throw error }
            syncStatus = .offline
            enqueue(
                .flags,
                mailbox: mailbox.name,
                payload: FlagOperationPayload(
                    mailbox: mailbox.name,
                    uids: uids,
                    flags: Array(flags),
                    add: add
                )
            )
        }
        let changedIDs: Set<String> = Set(emails.map(\.id))
        var updated: [Email] = []
        for var email in emails {
            if add {
                email.flags.formUnion(flags)
            } else {
                email.flags.subtract(flags)
            }
            updated.append(email)
        }
        try store.cacheEmails(in: mailbox.name, accountId: account.id, emails: updated)
        if var cached = self.emails[mailbox.name] {
            for index in cached.indices where changedIDs.contains(cached[index].id) {
                if add {
                    cached[index].flags.formUnion(flags)
                } else {
                    cached[index].flags.subtract(flags)
                }
            }
            self.emails[mailbox.name] = cached
        }
    }

    /// Adds or removes labels on messages, updating the server, local cache, and cached list.
    public func setLabels(_ labels: [MessageLabel], add: Bool, on emails: [Email], in mailbox: Mailbox) async throws {
        let uids: [UInt32] = emails.compactMap { $0.uid?.rawValue }
        do {
            try await account.setLabels(labels, add: add, for: emails, in: mailbox)
            syncStatus = .upToDate
        } catch {
            guard isConnectivityFailure(error), !uids.isEmpty else { throw error }
            syncStatus = .offline
            enqueue(
                .labels,
                mailbox: mailbox.name,
                payload: LabelOperationPayload(
                    mailbox: mailbox.name,
                    uids: uids,
                    labels: labels,
                    add: add
                )
            )
        }
        let tokens: Set<String> = Set(labels.map(\.rawToken))
        let changedIDs: Set<String> = Set(emails.map(\.id))
        var updated: [Email] = []
        for var email in emails {
            if add {
                email.labels.formUnion(labels.map(\.gmailLabel))
            } else {
                email.labels = Set(email.labels.filter { !tokens.contains($0.description) })
            }
            updated.append(email)
        }
        try store.cacheEmails(in: mailbox.name, accountId: account.id, emails: updated)
        if var cached = self.emails[mailbox.name] {
            for index in cached.indices where changedIDs.contains(cached[index].id) {
                if add {
                    cached[index].labels.formUnion(labels.map(\.gmailLabel))
                } else {
                    cached[index].labels = Set(cached[index].labels.filter { !tokens.contains($0.description) })
                }
            }
            self.emails[mailbox.name] = cached
        }
    }

    /// Moves messages to another mailbox, updating the server, local cache, and cached list.
    public func move(_ emails: [Email], from mailbox: Mailbox, to destination: Mailbox) async throws {
        let uids: [UInt32] = emails.compactMap { $0.uid?.rawValue }
        do {
            try await account.move(emails, from: mailbox, to: destination)
            syncStatus = .upToDate
        } catch {
            guard isConnectivityFailure(error), !uids.isEmpty else { throw error }
            syncStatus = .offline
            enqueue(
                .move,
                mailbox: mailbox.name,
                payload: MoveOperationPayload(
                    fromMailbox: mailbox.name,
                    toMailbox: destination.name,
                    uids: uids
                )
            )
        }
        let ids: Set<String> = Set(emails.map(\.id))
        try store.deleteEmails(withIDs: ids, in: mailbox.name, accountId: account.id)
        self.emails[mailbox.name]?.removeAll { ids.contains($0.id) }
    }

    /// Permanently deletes messages from a mailbox, updating the server, local cache, and cached list.
    public func delete(_ emails: [Email], from mailbox: Mailbox) async throws {
        let uids: [UInt32] = emails.compactMap { $0.uid?.rawValue }
        do {
            try await account.delete(emails, in: mailbox)
            syncStatus = .upToDate
        } catch {
            guard isConnectivityFailure(error), !uids.isEmpty else { throw error }
            syncStatus = .offline
            enqueue(
                .delete,
                mailbox: mailbox.name,
                payload: DeleteOperationPayload(mailbox: mailbox.name, uids: uids)
            )
        }
        let ids: Set<String> = Set(emails.map(\.id))
        try store.deleteEmails(withIDs: ids, in: mailbox.name, accountId: account.id)
        self.emails[mailbox.name]?.removeAll { ids.contains($0.id) }
    }

    private func enqueue<T: Encodable>(_ kind: PendingOperationKind, mailbox: String?, payload: T) {
        guard let data = try? JSONEncoder().encode(payload),
            let string = String(data: data, encoding: .utf8)
        else { return }
        try? store.savePendingOperation(
            PendingOperationRecord(
                accountID: account.id,
                mailbox: mailbox,
                kind: kind.rawValue,
                payload: string
            ))
    }

    /// Create a new mailbox with the given name.
    public func createMailbox(_ name: String) async throws {
        try await createMailbox(named: name, in: nil)
    }

    /// Create a folder, optionally beneath a parent.
    public func createMailbox(named name: String, in parent: Mailbox?) async throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw AccountError.validation("Enter a folder name.")
        }
        let separator: Character = folderManager.pathSeparator
        guard !trimmed.contains(separator) else {
            throw AccountError.validation("Folder names can't contain \"\(separator)\".")
        }
        if let parent {
            guard parent.canCreateSubfolder else {
                throw AccountError.validation("This folder doesn't allow subfolders.")
            }
        }

        if account.emailProtocol == .imap {
            let fullName: String = parent.map { "\($0.name)\(separator)\(trimmed)" } ?? trimmed
            guard !mailboxes.contains(where: { $0.name.caseInsensitiveCompare(fullName) == .orderedSame }) else {
                throw AccountError.validation("A folder with that name already exists.")
            }
            try await account.createMailbox(fullName)
        } else {
            let siblings = mailboxes.filter { $0.parentID == parent?.id }
            guard !siblings.contains(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) else {
                throw AccountError.validation("A folder with that name already exists.")
            }
            try await account.createMailbox(trimmed, parentID: parent?.id)
        }
        try await refreshMailboxes()
    }

    /// Rename the specified mailbox to a new display name.
    ///
    /// - Returns: The mailbox's new full name.
    @discardableResult
    public func rename(_ mailbox: Mailbox, to name: String) async throws -> String {
        guard mailbox.canRename else {
            throw AccountError.validation("This folder can't be renamed.")
        }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw AccountError.validation("Enter a folder name.")
        }
        let separator: Character = folderManager.pathSeparator
        guard !trimmed.contains(separator) else {
            throw AccountError.validation("Folder names can't contain \"\(separator)\".")
        }

        let newFullName: String
        let siblings: [Mailbox]
        if account.emailProtocol == .imap {
            let parts = mailbox.name.components(separatedBy: "\(separator)")
            if parts.count > 1 {
                let parentPath = parts.dropLast().joined(separator: "\(separator)")
                newFullName = "\(parentPath)\(separator)\(trimmed)"
                siblings = mailboxes.filter {
                    $0.name.hasPrefix("\(parentPath)\(separator)") && $0.id != mailbox.id
                }
            } else {
                newFullName = trimmed
                siblings = mailboxes.filter { !$0.name.contains("\(separator)") && $0.id != mailbox.id }
            }
        } else {
            newFullName = trimmed
            siblings = mailboxes.filter { $0.parentID == mailbox.parentID && $0.id != mailbox.id }
        }

        let siblingName: String = account.emailProtocol == .imap
            ? String(newFullName.components(separatedBy: "\(separator)").last ?? newFullName)
            : trimmed
        guard !siblings.contains(where: { $0.name.caseInsensitiveCompare(siblingName) == .orderedSame && account.emailProtocol != .imap
            || $0.name.caseInsensitiveCompare(newFullName) == .orderedSame })
        else {
            throw AccountError.validation("A folder with that name already exists.")
        }

        try await account.rename(mailbox, to: newFullName)
        try store.deleteEmails(in: mailbox.name, accountId: account.id)
        self.emails.removeValue(forKey: mailbox.name)
        try await refreshMailboxes()
        return newFullName
    }

    /// Delete the specified mailbox.
    public func delete(_ mailbox: Mailbox) async throws {
        guard mailbox.canDelete else {
            throw AccountError.validation("This folder can't be deleted.")
        }
        try await account.delete(mailbox)
        try store.deleteEmails(in: mailbox.name, accountId: account.id)
        self.emails.removeValue(forKey: mailbox.name)
        self.hasMore.removeValue(forKey: mailbox.name)
        try await refreshMailboxes()
    }

    /// Subscribe to the specified mailbox.
    public func subscribe(_ mailbox: Mailbox) async throws {
        try await account.setSubscribed(mailbox, true)
        try await refreshMailboxes()
    }

    /// Unsubscribe from the specified mailbox.
    public func unsubscribe(_ mailbox: Mailbox) async throws {
        try await account.setSubscribed(mailbox, false)
        try await refreshMailboxes()
    }

    private func addingLocalDraftsMailboxIfNeeded(_ list: [Mailbox]) -> [Mailbox] {
        guard !list.contains(where: { $0.role == .drafts }) else { return list }
        return list + [
            Mailbox("Drafts", role: .drafts, isSubscribed: true, id: "local-drafts-\(account.id.uuidString)")
        ]
    }

    /// Refresh the list of mailboxes from the server, then rebuild the folder tree.
    public func refreshMailboxes() async throws {
        do {
            let fetched: [Mailbox] = try await account.mailboxes(previous: mailboxes)
            mailboxes = addingLocalDraftsMailboxIfNeeded(fetched)
            try? store.saveMailboxes(mailboxes, accountId: account.id)
            await folderManager.refreshFolders(mailboxes: mailboxes)
            syncStatus = .upToDate
        } catch {
            let cached: [Mailbox] = (try? store.loadMailboxes(accountId: account.id)) ?? []
            if !cached.isEmpty {
                mailboxes = addingLocalDraftsMailboxIfNeeded(cached)
                await folderManager.refreshFolders(mailboxes: mailboxes)
                syncStatus = .offline
                return
            }
            syncStatus = .error("\(error)")
            throw error
        }
    }
}
