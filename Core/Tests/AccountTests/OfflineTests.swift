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

    @Test func offlineSettingsRoundTrip() throws {
        let store: LocalStore = try LocalStore(dbPath: ":memory:")
        let accountID: UUID = UUID()
        var setting: OfflineSettingRecord = OfflineSettingRecord(accountID: accountID)
        setting.keepMessagesOffline = true
        try store.saveOfflineSetting(setting)
        #expect(try store.loadOfflineSetting(accountId: accountID)?.keepMessagesOffline == true)
    }
}
