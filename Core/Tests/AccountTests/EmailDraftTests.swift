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
