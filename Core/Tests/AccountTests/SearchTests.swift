// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

@testable import Account
import Foundation
import Testing

struct SearchTests {
    @Test func localSearchFindsSubjectAndBodyWithinAccount() throws {
        let store: LocalStore = try LocalStore(dbPath: ":memory:")
        let alice: UUID = UUID()
        let bob: UUID = UUID()
        try store.cacheEmails(
            in: "INBOX",
            accountId: alice,
            emails: [
                Email(
                    subject: "Quarterly report",
                    body: EmailBody(text: "Budget numbers are attached"),
                    uid: UID(rawValue: 1),
                    id: "alice-1"
                )
            ]
        )
        try store.cacheEmails(
            in: "INBOX",
            accountId: bob,
            emails: [
                Email(
                    subject: "Quarterly report",
                    body: EmailBody(text: "Bob's copy"),
                    uid: UID(rawValue: 1),
                    id: "bob-1"
                )
            ]
        )

        let hits = try store.searchEmails(query: "budget", accountId: alice, mailbox: "INBOX")
        #expect(hits.count == 1)
        #expect(hits.first?.emailID == "alice-1")
        #expect(try store.searchEmails(query: "quarterly", accountId: bob, mailbox: nil).first?.emailID == "bob-1")

        try store.deleteEmails(withIDs: ["alice-1"], in: "INBOX", accountId: alice)
        #expect(try store.searchEmails(query: "budget", accountId: alice, mailbox: "INBOX").isEmpty)
    }
}
