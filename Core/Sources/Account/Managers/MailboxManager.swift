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

    /// Loads one message's full body, using the local cache when available.
    public func emailWithBody(for uid: UID, in mailbox: Mailbox) async throws -> Email? {
        if let cached = try store.loadEmailBody(for: uid, in: mailbox.name, accountId: account.id), cached.body != nil {
            return cached
        }

        switch account.emailProtocol {
        case .imap:
            let client: IMAPClient = try await account.imapClient
            let status: IMAP.Mailbox.Status = try await client.select(mailbox: IMAP.Mailbox.Name(mailbox.name))
            let message: Message = try await client.fetch(uid: uid)  // fetches the entire body by default
            let email = Email(message, mailboxName: mailbox.name, uidValidity: status.uidValidity)
            try store.cacheEmails(in: mailbox.name, accountId: account.id, emails: [email])
            return email
        case .jmap:
            return nil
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
        let result: Account.EmailPage = try await account.emailPage(in: mailbox, page: page)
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
        return merged
    }

    /// Loads emails for the mailbox, merging the local cache with the newest server messages.
    public func emails(in mailbox: Mailbox, cursor: UID? = nil) async throws -> [Email] {
        try await loadEmails(in: mailbox, page: 0)
    }

    /// Adds or removes flags on messages, updating both the server and the cached copy.
    public func setFlags(_ flags: Set<UnifiedFlag>, add: Bool, on emails: [Email], in mailbox: Mailbox) async throws {
        try await account.setFlags(flags, add: add, for: emails, in: mailbox)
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

    /// Moves messages to another mailbox, updating the server, local cache, and cached list.
    public func move(_ emails: [Email], from mailbox: Mailbox, to destination: Mailbox) async throws {
        try await account.move(emails, from: mailbox, to: destination)
        let ids: Set<String> = Set(emails.map(\.id))
        try store.deleteEmails(withIDs: ids, in: mailbox.name, accountId: account.id)
        self.emails[mailbox.name]?.removeAll { ids.contains($0.id) }
    }

    /// Permanently deletes messages from a mailbox, updating the server, local cache, and cached list.
    public func delete(_ emails: [Email], from mailbox: Mailbox) async throws {
        try await account.delete(emails, in: mailbox)
        let ids: Set<String> = Set(emails.map(\.id))
        try store.deleteEmails(withIDs: ids, in: mailbox.name, accountId: account.id)
        self.emails[mailbox.name]?.removeAll { ids.contains($0.id) }
    }

    /// Create a new mailbox with the given name.
    public func createMailbox(_ name: String) async throws {
        try await account.createMailbox(name)
        try await refreshMailboxes()
    }

    /// Rename the specified mailbox.
    public func rename(_ mailbox: Mailbox, to name: String) async throws {
        try await account.rename(mailbox, to: name)
        try await refreshMailboxes()
    }

    /// Delete the specified mailbox.
    public func delete(_ mailbox: Mailbox) async throws {
        try await account.delete(mailbox)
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

    /// Refresh the list of mailboxes from the server, then rebuild the folder tree.
    public func refreshMailboxes() async throws {
        mailboxes = try await account.mailboxes(previous: mailboxes)
        await folderManager.refreshFolders(mailboxes: mailboxes)
    }
}
