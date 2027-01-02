// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import EmailAddress
import Foundation
import MIME

/// The editable contents of an outgoing message, shared between the compose UI and the account's sender.
public struct EmailDraft: Equatable, Sendable {
    /// The account that sends the message. `nil` means the currently selected account.
    public var accountID: UUID?
    /// The sender address. When empty, the account's primary identity is used.
    public var from: EmailAddress
    public var to: [EmailAddress]
    public var cc: [EmailAddress]
    public var bcc: [EmailAddress]
    public var replyTo: [EmailAddress]
    public var subject: String
    /// The HTML body produced by the rich-text editor.
    public var htmlBody: String
    /// The plain-text body, derived from the HTML body when not set.
    public var plainTextBody: String?
    public var attachments: [EmailAttachment]
    public var inReplyTo: [String]
    public var references: [String]

    public init(
        accountID: UUID? = nil,
        from: EmailAddress = EmailAddress(""),
        to: [EmailAddress] = [],
        cc: [EmailAddress] = [],
        bcc: [EmailAddress] = [],
        replyTo: [EmailAddress] = [],
        subject: String = "",
        htmlBody: String = "",
        plainTextBody: String? = nil,
        attachments: [EmailAttachment] = [],
        inReplyTo: [String] = [],
        references: [String] = []
    ) {
        self.accountID = accountID
        self.from = from
        self.to = to
        self.cc = cc
        self.bcc = bcc
        self.replyTo = replyTo
        self.subject = subject
        self.htmlBody = htmlBody
        self.plainTextBody = plainTextBody
        self.attachments = attachments
        self.inReplyTo = inReplyTo
        self.references = references
    }

    /// Creates a draft pre-populated from an existing message, for replying or forwarding.
    public init(_ email: Email) {
        self.init(
            from: EmailAddress(""),
            to: email.to.flatMap(\.addresses),
            cc: email.cc.flatMap(\.addresses),
            bcc: email.bcc.flatMap(\.addresses),
            replyTo: email.replyTo.flatMap(\.addresses),
            subject: email.subject ?? "",
            htmlBody: email.body?.html(.none) ?? EmailDraft.htmlEscaped(email.body?.text ?? ""),
            attachments: email.body?.attachments ?? [],
            inReplyTo: email.messageID,
            references: email.messageID
        )
    }

    /// The plain-text version of the draft body.
    public var plainText: String {
        if let plainTextBody, !plainTextBody.isEmpty {
            return plainTextBody
        }
        return htmlBody.htmlTagsStripped().htmlEntitiesDecoded()
    }

    /// The addresses that should receive the message.
    public var recipients: [EmailAddress] {
        (to + cc + bcc).filter(\.isEmailAddress)
    }

    /// Builds a MIME body with a plain-text/HTML alternative and any attachments.
    public func mimeBody() throws -> Body {
        let plain: String = plainText
        let html: String = htmlBody

        let textPart: Part = Part(
            data: EmailDraft.base64Data(plain),
            contentTransferEncoding: .base64,
            contentType: .text(.plain, .utf8)
        )

        let bodyPart: Part
        if html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            bodyPart = textPart
        } else {
            let htmlPart: Part = Part(
                data: EmailDraft.base64Data(html),
                contentTransferEncoding: .base64,
                contentType: .text(.html, .utf8)
            )
            bodyPart = try Part(parts: [textPart, htmlPart], contentType: .multipart(.alternative))
        }

        guard !attachments.isEmpty else {
            return try Body(part: bodyPart)
        }

        let attachmentParts: [Part] = attachments.map { attachment in
            Part(
                data: EmailDraft.base64Data(Data(), raw: attachment.data),
                contentDisposition: attachment.contentDisposition,
                contentTransferEncoding: .base64,
                contentID: attachment.contentID,
                contentType: attachment.contentType
            )
        }
        let mixed: Part = try Part(parts: [bodyPart] + attachmentParts, contentType: .multipart(.mixed))
        return try Body(part: mixed)
    }

    /// Encodes UTF-8 text as line-wrapped base64 ASCII data for a MIME part.
    private static func base64Data(_ text: String) -> Data {
        base64Data(Data(), raw: Data(text.utf8))
    }

    private static func base64Data(_: Data, raw: Data) -> Data {
        let encoded: String = raw.base64EncodedString(options: [.lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed])
        return Data(encoded.utf8)
    }

    /// Escapes text for embedding in HTML.
    private static func htmlEscaped(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "\n", with: "<br>")
    }
}

extension Account {
    /// Sends a draft through the account's outgoing server.
    public func send(_ draft: EmailDraft) async throws {
        guard let outgoing: Server = outgoingServer else {
            throw SMTPError.serverProtocolMismatch
        }
        guard let accountAddress: EmailAddress = emailAddress else {
            throw AccountError.emailAddressNotFound
        }

        let sender: EmailAddress = draft.from.isEmailAddress ? draft.from : accountAddress
        let recipients: [EmailAddress] = draft.to.filter(\.isEmailAddress)
        let copied: [EmailAddress] = draft.cc.filter(\.isEmailAddress)
        let blindCopied: [EmailAddress] = draft.bcc.filter(\.isEmailAddress)
        guard !(recipients + copied + blindCopied).isEmpty else {
            throw SMTPError.emailRecipientNotFound
        }

        let authorization: Authorization = try await AuthorizationProvider.shared.authorization(for: self)
        let server: SMTP.Server = try SMTP.Server(outgoing, authorization: authorization)
        let body: Body = try draft.mimeBody()
        let email: SMTP.Email = SMTP.Email(
            sender: sender,
            recipients: recipients,
            copied: copied,
            blindCopied: blindCopied,
            subject: draft.subject,
            body: body
        )
        try await SMTPClient(server).send(email)
    }
}
