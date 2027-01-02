// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

@testable import Account
import Foundation
import Testing

struct OfflineTests {
    @Test func cachesMailboxesAndQueuedOperations() throws {
        let store: LocalStore = try LocalStore(dbPath: ":memory:")
        let accountID: UUID = UUID()
        let mailboxes: [Mailbox] = [
            Mailbox("INBOX", role: .inbox, id: "inbox"),
            Mailbox("Work", unreadEmails: 3, parentID: nil, id: "work")
        ]
        try store.saveMailboxes(mailboxes, accountId: accountID)
        let loaded: [Mailbox] = try store.loadMailboxes(accountId: accountID)
        #expect(loaded.map(\.name) == ["INBOX", "Work"])
        #expect(loaded[1].unreadEmails == 3)

        let operation: PendingOperationRecord = PendingOperationRecord(
            accountID: accountID,
            mailbox: "INBOX",
            kind: PendingOperationKind.flags.rawValue,
            payload: "{}"
        )
        try store.savePendingOperation(operation)
        #expect(try store.loadPendingOperations(accountId: accountID).count == 1)
        try store.deletePendingOperation(id: operation.id)
        #expect(try store.loadPendingOperations(accountId: accountID).isEmpty)
    }

    @Test func connectivityFailureClassifiesWrappedErrors() {
        #expect(isConnectivityFailure(IMAPError.underlying(URLError(.notConnectedToInternet))))
        #expect(isConnectivityFailure(SMTPError.timedOut))
        #expect(isConnectivityFailure(AccountError.smtp(.remoteConnectionClosed)))
        #expect(!isConnectivityFailure(SMTPError.response("550 mailbox unavailable")))
        #expect(!isConnectivityFailure(AccountError.validation("invalid folder")))
    }

    @Test func clearingCachedEmailsRemovesSearchAndResetsSyncState() throws {
        let store: LocalStore = try LocalStore(dbPath: ":memory:")
        let accountID: UUID = UUID()
        try store.cacheEmails(
            in: "INBOX",
            accountId: accountID,
            emails: [Email(subject: "Report", body: EmailBody(text: "Budget"), uid: UID(rawValue: 1), id: "e1")]
        )
        var state: MailboxSyncStateRecord = MailboxSyncStateRecord(accountID: accountID, mailbox: "INBOX")
        state.uidValidity = 42
        state.lastSyncAt = Date()
        state.downloadsComplete = true
        try store.saveMailboxSyncState(state)

        try store.deleteCachedEmails(for: accountID)

        #expect(try store.searchEmails(query: "budget", accountId: accountID, mailbox: "INBOX").isEmpty)
        let cleared = try store.loadMailboxSyncState(accountId: accountID, mailbox: "INBOX")
        #expect(cleared?.uidValidity == 42)
        #expect(cleared?.lastSyncAt == nil)
        #expect(cleared?.downloadsComplete == false)
    }

    @Test func offlineSettingsRoundTrip() throws {
        let store: LocalStore = try LocalStore(dbPath: ":memory:")
        let accountID: UUID = UUID()
        var setting: OfflineSettingRecord = OfflineSettingRecord(accountID: accountID)
        setting.keepMessagesOffline = true
        try store.saveOfflineSetting(setting)
        #expect(try store.loadOfflineSetting(accountId: accountID)?.keepMessagesOffline == true)
    }
}
