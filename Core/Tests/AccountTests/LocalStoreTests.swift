// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

@testable import Account
import MIME
import Testing
import Foundation

struct LocalStoreTests {
    @Test func emailBodyRoundTrip() throws {
        let store: LocalStore = try LocalStore(dbPath: ":memory:")
        let accountId: UUID = UUID()
        let uid: UID = UID(rawValue: 42)
        let body: EmailBody = EmailBody(
            html: "<p>Hello</p>",
            text: "Hello",
            attachments: [
                EmailAttachment(
                    data: Data([0x01, 0x02, 0x03]),
                    contentType: .application("pdf"),
                    contentDisposition: .attachment(.init(filename: "file.pdf")),
                    contentID: "attachment-1"
                )
            ],
            preview: "Hello"
        )
        let email: Email = Email(
            from: [EmailAddress("sender@example.com", label: "Sender")],
            to: [
                EmailAddress.Group(
                    [
                        EmailAddress("a@example.com"),
                        EmailAddress("b@example.com")
                    ], label: "Team")
            ],
            received: Date(timeIntervalSince1970: 1_700_000_000),
            subject: "Hello",
            body: body,
            flags: [.seen, .keyword("NonJunk")],
            uid: uid,
            preview: "Hello",
            id: "message-1"
        )

        try store.cacheEmails(in: "INBOX", accountId: accountId, emails: [email])

        let cached: Email? = try store.loadEmailBody(for: uid, in: "INBOX", accountId: accountId)
        #expect(cached?.subject == "Hello")
        #expect(cached?.id == "message-1")
        #expect(cached?.from.first as? EmailAddress == EmailAddress("sender@example.com", label: "Sender"))
        let cachedGroup = cached?.to.first as? EmailAddress.Group
        #expect(cachedGroup?.label == "Team")
        #expect(cachedGroup?.addresses == [EmailAddress("a@example.com"), EmailAddress("b@example.com")])
        #expect(cached?.flags == Set<UnifiedFlag>([.seen, .keyword("NonJunk")]))
        #expect(cached?.body?.text == "Hello")
        #expect(cached?.body?.html(.none) == "<p>Hello</p>")
        #expect(cached?.body?.preview == "Hello")
        #expect(cached?.body?.attachments.count == 1)
        #expect(cached?.body?.attachments.first?.data == Data([0x01, 0x02, 0x03]))
        #expect(cached?.body?.attachments.first?.contentType == .application("pdf"))
        #expect(cached?.body?.attachments.first?.contentDisposition == .attachment(.init(filename: "file.pdf")))
        #expect(cached?.body?.attachments.first?.contentID == "attachment-1")
    }

    @Test func savingTwiceUpdatesRatherThanDuplicates() throws {
        let store: LocalStore = try LocalStore(dbPath: ":memory:")
        let accountId: UUID = UUID()
        let uid: UID = UID(rawValue: 7)
        let email: Email = Email(subject: "First", flags: [], uid: uid, id: "message-2")

        try store.cacheEmails(in: "INBOX", accountId: accountId, emails: [email])
        try store.cacheEmails(
            in: "INBOX",
            accountId: accountId,
            emails: [email, Email(subject: "Second", flags: [], uid: UID(rawValue: 8), id: "message-3")]
        )

        let emails: [Email] = try store.loadEmails(for: "INBOX", accountId: accountId, cursor: nil)
        #expect(emails.count == 2)
        #expect(Set(emails.compactMap(\.subject)) == ["First", "Second"])
    }

    @Test func cacheIsIsolatedByAccount() throws {
        let store: LocalStore = try LocalStore(dbPath: ":memory:")
        let alice: UUID = UUID()
        let bob: UUID = UUID()
        let uid: UID = UID(rawValue: 1)

        try store.cacheEmails(
            in: "INBOX",
            accountId: alice,
            emails: [Email(subject: "Alice's message", flags: [], uid: uid, id: "alice-1")]
        )
        try store.cacheEmails(
            in: "INBOX",
            accountId: bob,
            emails: [Email(subject: "Bob's message", flags: [], uid: uid, id: "bob-1")]
        )

        let aliceEmails: [Email] = try store.loadEmails(for: "INBOX", accountId: alice, cursor: nil)
        let bobEmails: [Email] = try store.loadEmails(for: "INBOX", accountId: bob, cursor: nil)
        #expect(aliceEmails.map(\.subject) == ["Alice's message"])
        #expect(bobEmails.map(\.subject) == ["Bob's message"])
    }

    @Test func databaseFileReopensWithSavedAccounts() throws {
        let url: URL = FileManager.default.temporaryDirectory.appendingPathComponent("lightningfish-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let account: Account = Account(name: "Persistent", identities: [EmailAddress("user@example.com")])
        do {
            let store: LocalStore = try LocalStore(dbPath: url.path)
            try store.saveAccounts([account])
        }
        let reopened: LocalStore = try LocalStore(dbPath: url.path)
        #expect(try reopened.loadAccounts().map(\.id) == [account.id])
    }

    @Test func deletingAccountDeletesCachedEmails() throws {
        let store: LocalStore = try LocalStore(dbPath: ":memory:")
        let account: Account = Account(name: "Alice", identities: [EmailAddress("alice@example.com")])
        try store.saveAccounts([account])
        let uid: UID = UID(rawValue: 1)
        try store.cacheEmails(
            in: "INBOX",
            accountId: account.id,
            emails: [Email(subject: "Cached", flags: [], uid: uid, id: "alice-1")]
        )

        try store.deleteAccount(account.id)

        #expect(try store.loadEmails(for: "INBOX", accountId: account.id, cursor: nil).isEmpty)
        #expect(try store.loadEmailBody(for: uid, in: "INBOX", accountId: account.id) == nil)
    }
}
