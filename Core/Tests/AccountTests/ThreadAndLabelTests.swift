// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

@testable import Account
import Foundation
import IMAP
import Testing

struct ThreadAndLabelTests {
    @Test func cachePersistsLabelsPerEmail() throws {
        let store: LocalStore = try LocalStore(dbPath: ":memory:")
        let accountID: UUID = UUID()
        let label = GmailLabel(Array("\\Starred".utf8))
        let email = Email(
            subject: "Labeled",
            body: EmailBody(text: "hello"),
            labels: [label],
            uid: UID(rawValue: 5),
            id: "labeled-1"
        )
        try store.cacheEmails(in: "INBOX", accountId: accountID, emails: [email])

        let loaded = try store.loadEmailBody(for: UID(rawValue: 5), in: "INBOX", accountId: accountID)
        #expect(loaded?.labels.map(\.description) == [label.description])
        #expect(try store.loadLabels(accountId: accountID).contains { $0.rawToken == label.description })
    }

    @Test func resolverGroupsByProviderThreadAndReplyHeaders() {
        let accountID: UUID = UUID()
        let first = Email(
            from: [EmailAddress("a@example.com")],
            sent: Date(timeIntervalSince1970: 100),
            messageID: ["<m1@example.com>"],
            subject: "Topic",
            id: "m1"
        )
        let reply = Email(
            from: [EmailAddress("b@example.com")],
            sent: Date(timeIntervalSince1970: 200),
            messageID: ["<m2@example.com>"],
            inReplyTo: ["<m1@example.com>"],
            subject: "Re: Topic",
            id: "m2"
        )
        let other = Email(
            from: [EmailAddress("c@example.com")],
            sent: Date(timeIntervalSince1970: 300),
            subject: "Re: Another",
            id: "m3"
        )

        let threads = ThreadResolver.threads(for: [first, reply, other], accountID: accountID)
        #expect(threads.count == 2)
        let topic = threads.first { $0.messages.contains { $0.id == "m1" } }
        #expect(topic?.messages.count == 2)
        #expect(topic?.messages.last?.id == "m2")
    }
}
