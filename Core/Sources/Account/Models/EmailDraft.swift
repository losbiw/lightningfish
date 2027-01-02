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
    /// A stable identity for the draft, used for local persistence and idempotent server sync.
    public var draftID: UUID?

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
        references: [String] = [],
        draftID: UUID? = nil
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
        self.draftID = draftID
    }

    /// Creates an editable draft from a server Drafts message without adding reply/forward headers.
    public init(existingDraft email: Email, accountID: UUID? = nil) {
        self.init(
            accountID: accountID,
            from: email.from.first?.addresses.first ?? EmailAddress(""),
            to: email.to.flatMap(\.addresses),
            cc: email.cc.flatMap(\.addresses),
            bcc: email.bcc.flatMap(\.addresses),
            replyTo: email.replyTo.flatMap(\.addresses),
            subject: email.subject ?? "",
            htmlBody: email.body?.html(.none) ?? EmailDraft.htmlEscaped(email.body?.text ?? ""),
            plainTextBody: email.body?.text,
            attachments: email.body?.attachments ?? []
        )
    }

    /// Creates a reply or reply-all draft, preserving threading headers and quoted content.
    public init(replyingTo email: Email, all: Bool, accountAddress: EmailAddress? = nil) {
        let own: String? = accountAddress?.value.lowercased()
        func usable(_ addresses: [EmailAddress], excluding excluded: Set<String> = []) -> [EmailAddress] {
            var seen = excluded
            return addresses.filter { address in
                let key = address.value.lowercased()
                guard address.isEmailAddress, key != own, !seen.contains(key) else { return false }
                seen.insert(key)
                return true
            }
        }
        let targets: [EmailAddress] = (email.replyTo.isEmpty ? email.from : email.replyTo).flatMap(\.addresses)
        let to: [EmailAddress] = usable(targets)
        let originalTo: [EmailAddress] = email.to.flatMap(\.addresses)
        let originalCC: [EmailAddress] = email.cc.flatMap(\.addresses)
        let base = Set(to.map { $0.value.lowercased() })
        let cc: [EmailAddress] = all ? usable(originalCC + originalTo, excluding: base) : []
        let references: [String] = Array(Set(email.inReplyTo + email.messageID))
        self.init(
            from: accountAddress ?? EmailAddress(""),
            to: to,
            cc: cc,
            bcc: [],
            replyTo: [],
            subject: EmailDraft.prefixedSubject(email.subject ?? "", prefix: "Re: "),
            htmlBody: EmailDraft.quotedBody(from: email),
            attachments: [],
            inReplyTo: email.messageID,
            references: references
        )
    }

    /// Creates a forward draft with a forwarded-message header and quoted body.
    public init(forwarding email: Email, accountAddress: EmailAddress? = nil) {
        let fromText: String = email.from.flatMap(\.addresses).map(\.description).joined(separator: ", ")
        let dateText: String = (email.sent ?? email.received)?.formatted(date: .abbreviated, time: .shortened) ?? ""
        let subjectText: String = email.subject ?? ""
        let header = "<br><br>---------- Forwarded message ---------<br>From: \(EmailDraft.htmlEscaped(fromText))<br>Date: \(EmailDraft.htmlEscaped(dateText))<br>Subject: \(EmailDraft.htmlEscaped(subjectText))<br><br>"
        self.init(
            from: accountAddress ?? EmailAddress(""),
            to: [],
            cc: [],
            bcc: [],
            replyTo: [],
            subject: EmailDraft.prefixedSubject(subjectText, prefix: "Fwd: "),
            htmlBody: header + EmailDraft.quotedBodyContent(from: email),
            attachments: email.body?.attachments ?? []
        )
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

    /// Whether the draft contains anything worth saving.
    public var hasContent: Bool {
        !recipients.isEmpty || !subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !plainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty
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

    /// Builds a complete RFC 822 message for appending to a Drafts mailbox.
    public func mimeMessageData(sender: EmailAddress) throws -> Data {
        var data: Data = Data()
        func appendHeader(_ name: String, _ value: String) {
            let clean = value
                .replacingOccurrences(of: "\r", with: "")
                .replacingOccurrences(of: "\n", with: "")
            let encoded = (try? clean.headerEncoded()) ?? clean
            data.append(Data("\(name): \(encoded)\r\n".utf8))
        }
        func address(_ value: EmailAddress) -> String {
            guard let label = value.label, !label.isEmpty else { return value.value }
            let encoded = (try? label.headerEncoded()) ?? label
            return "\(encoded) <\(value.value)>"
        }
        appendHeader("From", address(sender))
        appendHeader("To", to.map(address).joined(separator: ", "))
        if !cc.isEmpty { appendHeader("Cc", cc.map(address).joined(separator: ", ")) }
        if !bcc.isEmpty { appendHeader("Bcc", bcc.map(address).joined(separator: ", ")) }
        if !replyTo.isEmpty { appendHeader("Reply-To", replyTo.map(address).joined(separator: ", ")) }
        appendHeader("Date", Date().rfc822Format())
        appendHeader("Message-ID", messageID(sender: sender))
        if let first = inReplyTo.first { appendHeader("In-Reply-To", first) }
        if !references.isEmpty { appendHeader("References", references.joined(separator: " ")) }
        appendHeader("Subject", subject)
        let body = try mimeBody()
        if !body.headers.contains(where: { $0.name == .mimeVersion }) {
            appendHeader("MIME-Version", "1.0")
        }
        data.append(body.rawValue)
        return data
    }

    /// The Message-ID used when saving this draft on the server.
    ///
    /// It is derived from the draft's stable identity so replacing a synced server draft can be matched without
    /// relying on `APPENDUID` or repeated appends creating unrelated messages.
    public func messageID(sender: EmailAddress) -> String {
        let host: String = sender.host ?? "lightningfish.local"
        let id: String = draftID?.uuidString ?? UUID().uuidString
        return "<\(id)@\(host)>"
    }

    private static func prefixedSubject(_ subject: String, prefix: String) -> String {
        let trimmed = subject.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        if prefix == "Re: " && (lower.hasPrefix("re:") || lower.hasPrefix("re[") || lower.hasPrefix("aw:") || lower.hasPrefix("sv:")) {
            return trimmed
        }
        if prefix == "Fwd: " && (lower.hasPrefix("fwd:") || lower.hasPrefix("fw:")) {
            return trimmed
        }
        return trimmed.isEmpty ? String(prefix.dropLast()) : prefix + trimmed
    }

    private static func quotedBodyContent(from email: Email) -> String {
        email.body?.html(.none) ?? htmlEscaped(email.body?.text ?? "")
    }

    private static func quotedBody(from email: Email) -> String {
        "<br><br><blockquote>\(quotedBodyContent(from: email))</blockquote>"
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
            replyTo: draft.replyTo,
            inReplyTo: draft.inReplyTo,
            references: draft.references,
            body: body,
            id: draft.draftID ?? UUID()
        )
        try await SMTPClient(server).send(email)
    }

    /// Appends a draft to a server Drafts mailbox, returning the server's locator when it reports one.
    public func appendDraft(_ draft: EmailDraft, to mailbox: Mailbox) async throws -> (uidValidity: UIDValidity?, uid: UID?) {
        try await withDraftOperationLock {
            try await appendDraftUnlocked(draft, to: mailbox)
        }
    }

    /// Appends a new revision, then removes the previous copy and any other copies with the same stable Message-ID.
    ///
    /// The old UID is only deleted when its stored UIDVALIDITY still matches the mailbox. All multi-command work runs
    /// inside the account's draft-operation lock so a concurrent mailbox selection cannot interleave.
    public func replaceServerDraft(
        _ draft: EmailDraft,
        in mailbox: Mailbox,
        oldUID: UID?,
        oldUIDValidity: UIDValidity?,
        messageID: String
    ) async throws -> (uidValidity: UIDValidity?, uid: UID?) {
        try await withDraftOperationLock {
            let result = try await appendDraftUnlocked(draft, to: mailbox)
            try await reconcileServerDraftCopies(
                messageID: messageID,
                in: mailbox,
                keeping: result.uid,
                oldUID: oldUID,
                oldUIDValidity: oldUIDValidity
            )
            return result
        }
    }

    /// Deletes the server copy of a draft, verifying UIDVALIDITY before using its UID.
    public func deleteServerDraft(
        messageID: String?,
        in mailbox: Mailbox,
        uid: UID?,
        uidValidity: UIDValidity?
    ) async throws {
        try await withDraftOperationLock {
            try await reconcileServerDraftCopies(
                messageID: messageID,
                in: mailbox,
                keeping: nil,
                oldUID: uid,
                oldUIDValidity: uidValidity
            )
        }
    }

    private func appendDraftUnlocked(_ draft: EmailDraft, to mailbox: Mailbox) async throws -> (uidValidity: UIDValidity?, uid: UID?) {
        switch emailProtocol {
        case .imap:
            guard let sender: EmailAddress = draft.from.isEmailAddress ? draft.from : emailAddress else {
                throw AccountError.emailAddressNotFound
            }
            let client: IMAPClient = try await imapClient
            let data: Data = try draft.mimeMessageData(sender: sender)
            let result: AppendResult = try await client.append(
                messageData: data,
                to: IMAP.Mailbox.Name(mailbox.name),
                flags: [.draft]
            )
            var uid: UID? = result.uid
            if uid == nil {
                // Servers without UIDPLUS don't report APPENDUID; find the appended copy by its stable Message-ID.
                _ = try await client.select(mailbox: IMAP.Mailbox.Name(mailbox.name))
                let matches: [UID] = try await client.search(header: "Message-ID", value: draft.messageID(sender: sender))
                uid = matches.max { $0.rawValue < $1.rawValue }
            }
            return (result.uidValidity, uid)
        case .jmap:
            throw AccountError.emailAddressNotSupported
        }
    }

    private func reconcileServerDraftCopies(
        messageID: String?,
        in mailbox: Mailbox,
        keeping keptUID: UID?,
        oldUID: UID?,
        oldUIDValidity: UIDValidity?
    ) async throws {
        guard emailProtocol == .imap else { throw AccountError.emailAddressNotSupported }
        let client: IMAPClient = try await imapClient
        let status: IMAP.Mailbox.Status = try await client.select(mailbox: IMAP.Mailbox.Name(mailbox.name))
        var toDelete: Set<UID> = []

        if let oldUID, oldUID != keptUID, oldUIDValidity == nil || oldUIDValidity == status.uidValidity {
            toDelete.insert(oldUID)
        }
        if let messageID, !messageID.isEmpty,
            let matches: [UID] = try? await client.search(header: "Message-ID", value: messageID)
        {
            for uid in matches where uid != keptUID {
                toDelete.insert(uid)
            }
        }
        guard !toDelete.isEmpty else { return }
        try await client.store(flags: [.deleted], operation: .add, for: Array(toDelete))
        try await client.expunge()
    }
}
