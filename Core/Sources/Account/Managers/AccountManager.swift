// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Foundation
import AuthenticationServices

/// Manages all user accounts and their persistent storage.
///
/// `AccountManager` provides a globally observable interface for adding, updating, deleting, and renewing user accounts, as well as handling their persistent storage and authorization state.
@MainActor
@Observable
public final class AccountManager {
    /// All user accounts currently managed.
    public private(set) var allAccounts: [Account] = []
    private var store: LocalStore

    /// Feature flag enables autoconfiguring new accounts using [JMAP](https://jmap.io), when supported by email provider.
    public var isJMAPAvailable: Bool = false

    /// Creates an account manager backed by the given local store.
    public init(store: LocalStore) {
        self.store = store
    }

    /// Loads accounts from the store; call once when the app starts.
    public func loadAccounts() throws {
        allAccounts = try store.loadAccounts()
    }

    /// Returns the account with the given unique identifier.
    ///
    /// - Parameter id: The unique identifier for the account.
    /// - Returns: The matching `Account`, or `nil` if not found.
    public func account(for id: UUID) -> Account? {
        allAccounts.first(where: { $0.id == id })
    }

    /// Adds or updates an account at the specified index, or appends it if no index is provided.
    ///
    /// This method replaces the existing account with the same ID if found, or appends the new account.
    /// The updated accounts list is persisted to the local store.
    ///
    /// - Parameters:
    ///   - account: The account to add or update.
    ///   - index: The optional index at which to insert the account. If `nil`, replaces the current index or appends.
    /// - Throws: An error if saving to the store fails.
    public func set(_ account: Account, at index: Int? = nil) throws {
        var accounts: [Account] = allAccounts
        let currentIndex: Int? = accounts.firstIndex { account.id == $0.id }
        if let currentIndex {
            accounts.remove(at: currentIndex)
        }
        let index: Int? = index ?? currentIndex  // New index OR current index OR nil (append to end)
        if let index, index < accounts.count {
            accounts.insert(account, at: index)  // Insert at new or current target index
        } else {
            accounts.append(account)  // Append to end of array
        }

        try store.saveAccounts(accounts)
        // Keep the order we just computed: the store returns rows in its own (insertion) order.
        allAccounts = accounts
    }

    /// Returns whether there is at least one account that is currently logged in and not expired.
    ///
    /// - Returns: `true` if any account is valid and logged in; otherwise, `false`.
    public func hasLoggedInAccount() -> Bool {
        for account in allAccounts {
            if account.authorization.isExpired == false {
                return true
            }
        }
        return false
    }

    /// Deletes the specified account, removing associated authorizations and updating persistent storage.
    ///
    /// - Parameter account: The account to delete.
    /// - Throws: An error if deleting from the store fails.
    public func delete(_ account: Account) throws {
        account.deleteAuthorization()
        try store.deleteAccount(account.id)
        allAccounts.removeAll { $0.id == account.id }
    }

    /// Deletes all accounts and removes all stored authorizations.
    ///
    /// - Throws: An error if deleting from the store fails.
    public func deleteAccounts() throws {
        URLCredentialStorage.shared.deleteAuthorizations()
        try store.deleteAllAccounts()
        allAccounts = []
    }

    /// Renews expired OAuth tokens, applying every success and reporting all failures together.
    ///
    /// Signing in refreshes a token when needed anyway (see ``AuthorizationProvider``); this does it ahead of time.
    ///
    /// - Throws: An ``AccountError`` if one account fails, or ``AccountError/multiple(_:)`` if several do.
    public func checkAndRenewExpirations() async throws {
        var failures: [AccountError] = []
        for account in allAccounts where account.authenticationType == .oauth2 {
            do {
                _ = try await AuthorizationProvider.shared.authorization(for: account)
            } catch {
                failures.append(AccountError(error))
            }
        }

        guard let failure = failures.first else { return }
        throw failures.count == 1 ? failure : .multiple(failures)
    }
}
