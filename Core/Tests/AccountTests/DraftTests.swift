// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

@testable import Account
import Foundation
import MIME
import Testing

@MainActor
struct DraftTests {
    @Test func savesLoadsListsAndDeletesDraft() throws {
        let store: LocalStore = try LocalStore(dbPath: ":memory:")
        let manager: DraftManager = DraftManager(store: store)
        let accountID: UUID = UUID()
        let draft: EmailDraft = EmailDraft(
            accountID: accountID,
            from: "sender@example.com",
            to: ["recipient@example.com"],
            subject: "Local draft",
            htmlBody: "<p>Hello</p>",
            attachments: [
                EmailAttachment(
                    data: Data("file".utf8),
                    contentType: .text(.plain, .utf8),
                    contentDisposition: .attachment(.init(filename: "note.txt", size: 4))
                )
            ]
        )

        let id: UUID = try manager.save(draft, accountID: accountID)
        let stored = try manager.load(id: id, accountID: accountID)
        #expect(stored?.draft.subject == "Local draft")
        #expect(stored?.draft.attachments.count == 1)
        #expect(stored?.record.revision == 1)
        #expect(try manager.listDrafts(accountID: accountID).count == 1)

        let updated: EmailDraft = stored!.draft
        var edited = updated
        edited.subject = "Edited"
        try manager.save(edited, id: id, accountID: accountID)
        #expect(try manager.load(id: id, accountID: accountID)?.record.revision == 2)
        #expect(try manager.load(id: id, accountID: accountID)?.draft.subject == "Edited")

        try manager.updateSyncState(
            id: id,
            accountID: accountID,
            syncState: .synced,
            serverMailbox: "Drafts",
            serverUID: 42,
            uidValidity: 7,
            serverMessageID: "<draft@example.com>",
            lastError: nil
        )
        let synced = try manager.load(id: id, accountID: accountID)
        #expect(synced?.record.serverUID == 42)
        #expect(synced?.record.serverMessageID == "<draft@example.com>")
        #expect(synced?.record.uidValidity == 7)

        try manager.updateSyncState(
            id: id,
            accountID: accountID,
            syncState: .deleted,
            serverMailbox: "Drafts",
            serverUID: 42,
            uidValidity: 7,
            serverMessageID: "<draft@example.com>"
        )
        #expect(try manager.listDrafts(accountID: accountID).isEmpty)

        try manager.delete(id: id, accountID: accountID)
        #expect(try manager.load(id: id, accountID: accountID) == nil)
        #expect(try manager.listDrafts(accountID: accountID).isEmpty)
    }
}
