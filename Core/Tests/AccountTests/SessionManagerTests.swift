// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

@testable import Account
import Testing
import Foundation

@MainActor
struct SessionManagerTests {
    private static func makeSession() throws -> SessionManager {
        let store: LocalStore = try LocalStore(dbPath: ":memory:")
        let accountManager: AccountManager = AccountManager(store: store)
        let session: SessionManager = SessionManager(store: store, accountManager: accountManager)
        try session.load()
        return session
    }

    @Test func selectsFirstAccount_whenFirstAccountIsAdded() throws {
        let session: SessionManager = try Self.makeSession()
        #expect(session.selectedAccount == nil)

        let account: Account = Account(name: "Alice", identities: [EmailAddress("alice@example.com")])
        try session.accountManager.set(account)
        session.updateMailboxManagers()

        #expect(session.selectedAccount?.id == account.id)
        #expect(session.selectedMailbox?.name == "INBOX" || session.selectedMailbox == nil)
    }

    @Test func selectsAnotherAccount_whenSelectedAccountIsDeleted() throws {
        let session: SessionManager = try Self.makeSession()
        let alice: Account = Account(name: "Alice", identities: [EmailAddress("alice@example.com")])
        let bob: Account = Account(name: "Bob", identities: [EmailAddress("bob@example.com")])
        try session.accountManager.set(alice)
        try session.accountManager.set(bob)
        try session.syncAccounts()
        try session.selectAccount(bob.id)
        #expect(session.selectedAccount?.id == bob.id)

        try session.accountManager.delete(bob)
        try session.syncAccounts()

        #expect(session.selectedAccount?.id == alice.id)
    }

    @Test func clearsSelection_whenLastAccountIsDeleted() throws {
        let session: SessionManager = try Self.makeSession()
        let alice: Account = Account(name: "Alice", identities: [EmailAddress("alice@example.com")])
        try session.accountManager.set(alice)
        try session.syncAccounts()
        #expect(session.selectedAccount?.id == alice.id)

        try session.deleteCurrentAccount()

        #expect(session.selectedAccount == nil)
        #expect(session.mailboxManagers.isEmpty)
    }
}
