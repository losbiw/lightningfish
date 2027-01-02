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

    public func loadEmails(cursor: UID? = nil) async throws -> [Email] {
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

        return try await mailboxManager.emails(in: mailbox, cursor: cursor)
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
    public func markAsRead(_ email: Email) async throws {
        guard !email.flags.contains(.seen) else { return }
        guard let account = selectedAccount,
            let mailboxManager = unifiedMailboxManager.mailboxManager(for: account),
            let mailbox = selectedMailbox
        else {
            throw AccountError.session(.noMailboxExists)
        }
        try await mailboxManager.setFlags([.seen], add: true, on: [email], in: mailbox)
    }

    private func setSeen(_ seen: Bool, for ids: some Sequence<String>) async throws {
        guard let account = selectedAccount,
            let mailboxManager = unifiedMailboxManager.mailboxManager(for: account),
            let mailbox = selectedMailbox
        else {
            throw AccountError.session(.noMailboxExists)
        }
        let idSet: Set<String> = Set(ids)
        let emails: [Email] = (mailboxManager.emails[mailbox.name] ?? []).filter { idSet.contains($0.id) }
        guard !emails.isEmpty else { return }
        try await mailboxManager.setFlags([.seen], add: seen, on: emails, in: mailbox)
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
