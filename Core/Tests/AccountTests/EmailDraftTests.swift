// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

@testable import Account
import Foundation
import MIME
import Testing

struct EmailDraftTests {
    @Test func mimeBody_buildsAlternativePartsAndAttachments() throws {
        let attachment = EmailAttachment(
            data: Data("attachment".utf8),
            contentType: .text(.plain, .utf8),
            contentDisposition: .attachment(.init(filename: "note.txt", size: 10))
        )
        let draft: EmailDraft = EmailDraft(
            from: "sender@example.com",
            to: ["recipient@example.com"],
            cc: ["copied@example.com"],
            bcc: ["blind@example.com"],
            subject: "Hello",
            htmlBody: "<p>Hello</p>",
            attachments: [attachment]
        )

        let body: Body = try draft.mimeBody()
        #expect(body.contentType == .multipart(.mixed, body.contentType.boundary!))
        let parts: [Part] = try body.part.parts
        #expect(parts.count == 2)
        #expect(parts[0].contentType.subtype == "alternative")
        #expect(parts[1].contentType == .text(.plain, .utf8))
        #expect(parts[1].contentDisposition?.file?.filename == "note.txt")
        #expect(draft.recipients.map(\.value) == ["recipient@example.com", "copied@example.com", "blind@example.com"])
    }

    @Test func mimeBody_usesTextAlternativeAsRoot_whenThereIsNoHTML() throws {
        let draft: EmailDraft = EmailDraft(htmlBody: "", plainTextBody: "Just text")
        let body: Body = try draft.mimeBody()
        #expect(body.contentType == .text(.plain, .utf8))
    }

    @Test func mimeMessageData_usesStableMessageIDAndReplyHeaders() throws {
        let draftID: UUID = UUID()
        let sender: EmailAddress = EmailAddress("sender@example.com")
        let draft: EmailDraft = EmailDraft(
            to: ["recipient@example.com"],
            subject: "Re: Hello",
            htmlBody: "<p>Reply</p>",
            inReplyTo: ["<parent@example.com>"],
            references: ["<root@example.com>", "<parent@example.com>"],
            draftID: draftID
        )

        let raw: String = String(decoding: try draft.mimeMessageData(sender: sender), as: UTF8.self)
        let expectedID: String = draft.messageID(sender: sender)
        #expect(expectedID.contains(draftID.uuidString))
        #expect(raw.contains("Message-ID: \(expectedID)"))
        #expect(raw.contains("In-Reply-To: <parent@example.com>"))
        #expect(raw.contains("References: <root@example.com> <parent@example.com>"))
    }

    @Test func existingDraftInitializer_preservesDraftContentWithoutReplyHeaders() {
        let email = Email(
            from: [EmailAddress("me@example.com")],
            replyTo: [EmailAddress("reply@example.com")],
            to: [EmailAddress("you@example.com")],
            cc: [EmailAddress("cc@example.com")],
            messageID: ["<original@example.com>"],
            subject: "Draft subject",
            body: EmailBody(html: "<p>Body</p>", text: "Body")
        )
        let draft = EmailDraft(existingDraft: email, accountID: UUID())
        #expect(draft.to.map(\.value) == ["you@example.com"])
        #expect(draft.cc.map(\.value) == ["cc@example.com"])
        #expect(draft.replyTo.map(\.value) == ["reply@example.com"])
        #expect(draft.subject == "Draft subject")
        #expect(draft.htmlBody == "<p>Body</p>")
        #expect(draft.inReplyTo.isEmpty)
        #expect(draft.references.isEmpty)
    }

    @Test func mimeMessageData_writesSingleMIMEVersionAndPreservesContentID() throws {
        let attachment = EmailAttachment(
            data: Data("image".utf8),
            contentType: .image("png"),
            contentDisposition: .inline(.init(filename: "image.png", size: 5)),
            contentID: "cid-1"
        )
        let draft = EmailDraft(
            to: ["recipient@example.com"],
            subject: "HTML",
            htmlBody: "<p>Hello</p>",
            attachments: [attachment],
            draftID: UUID()
        )
        let raw = String(decoding: try draft.mimeMessageData(sender: "me@example.com"), as: UTF8.self)
        #expect(raw.components(separatedBy: "MIME-Version: 1.0").count - 1 == 1)
        #expect(raw.contains("Content-ID: cid-1"))
        #expect(try draft.mimeBody().part.parts.last?.contentID == "cid-1")
    }

    @Test func replyAndForwardBuilders_setRecipientsSubjectAndQuotedBody() {
        let original = Email(
            from: [EmailAddress("sender@example.com")],
            replyTo: [EmailAddress("reply@example.com")],
            to: [EmailAddress("me@example.com"), EmailAddress("other@example.com")],
            cc: [EmailAddress("cc@example.com")],
            messageID: ["<parent@example.com>"],
            subject: "Topic",
            body: EmailBody(html: "<p>Original</p>")
        )
        let own = EmailAddress("me@example.com")
        let replyAll = EmailDraft(replyingTo: original, all: true, accountAddress: own)
        #expect(replyAll.to.map(\.value) == ["reply@example.com"])
        #expect(replyAll.cc.map(\.value) == ["cc@example.com", "other@example.com"])
        #expect(replyAll.subject == "Re: Topic")
        #expect(replyAll.inReplyTo == ["<parent@example.com>"])
        #expect(replyAll.htmlBody.contains("<p>Original</p>"))

        let forward = EmailDraft(forwarding: original, accountAddress: own)
        #expect(forward.to.isEmpty)
        #expect(forward.cc.isEmpty)
        #expect(forward.subject == "Fwd: Topic")
        #expect(forward.htmlBody.contains("Forwarded message"))
        #expect(forward.inReplyTo.isEmpty)
    }

    @Test func smtpServerInit_supportsOAuthAndImplicitTLS() throws {
        let server: Server = Server(
            .smtp,
            connectionSecurity: .tls,
            authenticationType: .oauth2,
            username: "user@example.com",
            hostname: "smtp.example.com"
        )
        let authorization: Authorization = .oauth(
            user: "user@example.com",
            token: .bearer("ACCESS", .distantFuture),
            refresh: .refresh("REFRESH")
        )
        let smtp: SMTP.Server = try SMTP.Server(server, authorization: authorization)
        #expect(smtp.connectionSecurity == .tls)
        #expect(smtp.oauthToken == "ACCESS")
    }
}
