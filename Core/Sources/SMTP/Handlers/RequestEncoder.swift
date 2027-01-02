// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import EmailAddress
import Foundation
import MIME
import NIOCore

/// The commands the client sends, in the order a send uses them.
enum Request {
    /// `EHLO`, the greeting, with a host name.
    case hello(String)
    /// `STARTTLS`, which asks to upgrade the connection to TLS.
    case startTLS
    /// `AUTH LOGIN`, which starts signing in with a user name and password.
    case authLogin
    /// `AUTH PLAIN` with a user name and password.
    case authPlain(user: String, password: String)
    /// `AUTH XOAUTH2` with a user name and OAuth 2.0 access token.
    case authXOAuth2(user: String, token: String)
    /// The user name for `AUTH LOGIN`, written as base64.
    case authUser(String)
    /// The password for `AUTH LOGIN`, written as base64.
    case authPassword(String)
    /// An empty line, used to cancel an authentication challenge.
    case emptyLine
    /// `MAIL FROM` with the sender's address.
    case mailFrom(EmailAddress)
    /// `RCPT TO` with one recipient's address.
    case recipient(EmailAddress)
    /// `DATA`, which asks to start sending the email.
    case data
    /// The email itself: its headers, its body, and the line with a single `.` that ends it.
    case transferData(Email)
    /// `QUIT`, which ends the session.
    case quit
}

/// Writes each ``Request`` as the line of text SMTP sends, ending with CRLF.
struct RequestEncoder: MessageToByteEncoder {

    // MARK: MessageToByteEncoder
    typealias OutboundIn = Request

    /// Write one command.
    ///
    /// For ``Request/transferData(_:)`` the email is written with `From`, `To`, `Cc`, `Date`, `Message-ID`, `Subject`
    /// and `MIME-Version` headers, then the body's own headers and content, then the line with a single `.`. `Bcc`
    /// recipients receive the message but aren't named in a header. Header values are sanitized of line breaks and
    /// non-ASCII text is encoded as an RFC 2047 encoded word. Body lines that start with `.` are dot-stuffed
    /// ([RFC 5321 section 4.5.2](https://www.rfc-editor.org/rfc/rfc5321#section-4.5.2)).
    func encode(data: OutboundIn, out: inout ByteBuffer) throws {
        switch data {
        case .hello(let hostname):
            out.writeString("EHLO \(sanitized(hostname))")
        case .startTLS:
            out.writeString("STARTTLS")
        case .authLogin:
            out.writeString("AUTH LOGIN")
        case .authPlain(let user, let password):
            let payload: String = "\0\(user)\0\(password)"
            out.writeString("AUTH PLAIN \(base64(payload))")
        case .authXOAuth2(let user, let token):
            let payload: String = "user=\(user)\u{01}auth=Bearer \(token)\u{01}\u{01}"
            out.writeString("AUTH XOAUTH2 \(base64(payload))")
        case .authUser(let value), .authPassword(let value):
            out.writeString(base64(value))
        case .emptyLine:
            break
        case .mailFrom(let emailAddress):
            out.writeString("MAIL FROM:<\(sanitized(emailAddress.value))>")
        case .recipient(let emailAddress):
            out.writeString("RCPT TO:<\(sanitized(emailAddress.value))>")
        case .data:
            out.writeString("DATA")
        case .transferData(let email):
            out.writeString("From: \(headerAddress(email.sender))\(crlf)")
            out.writeString("To: \(email.recipients.map(headerAddress).joined(separator: ", "))\(crlf)")
            if !email.copied.isEmpty {
                out.writeString("Cc: \(email.copied.map(headerAddress).joined(separator: ", "))\(crlf)")
            }
            if !email.replyTo.isEmpty {
                out.writeString("Reply-To: \(email.replyTo.map(headerAddress).joined(separator: ", "))\(crlf)")
            }
            if let first = email.inReplyTo.first {
                out.writeString("In-Reply-To: \(sanitized(first))\(crlf)")
            }
            if !email.references.isEmpty {
                out.writeString("References: \(email.references.map(sanitized).joined(separator: " "))\(crlf)")
            }
            out.writeString("Date: \(email.date.rfc822Format())\(crlf)")
            out.writeString("Message-ID: \(email.messageID)\(crlf)")
            out.writeString("Subject: \(headerText(email.subject))\(crlf)")
            if !email.body.headers.contains(where: { $0.name == .mimeVersion }) {
                out.writeString("MIME-Version: 1.0\(crlf)")
            }
            out.writeBytes(email.body.rawValue.dotStuffed())
            out.writeString("\(crlf).")
        case .quit:
            out.writeString("QUIT")
        }
        out.writeString(crlf)
    }

    /// Base64-encodes a UTF-8 string.
    private func base64(_ string: String) -> String {
        Data(string.utf8).base64EncodedString()
    }

    /// Removes characters that would break out of a header value into another header.
    private func sanitized(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
    }

    /// Encodes a header's text, using RFC 2047 when it isn't ASCII.
    private func headerText(_ value: String) -> String {
        let clean: String = sanitized(value)
        return (try? clean.headerEncoded()) ?? clean
    }

    /// Formats an address for a header, encoding a non-ASCII display name.
    private func headerAddress(_ address: EmailAddress) -> String {
        let value: String = sanitized(address.value)
        guard let label = address.label, !label.isEmpty else {
            return value
        }
        return "\(headerText(label)) <\(value)>"
    }
}

/// Extends `Data` with functions for resolving specific sequences that terminate emails.
private extension Data {
    /// The data with an extra `.` added to every line that starts with `.`, as
    /// [RFC 5321 section 4.5.2](https://www.rfc-editor.org/rfc/rfc5321#section-4.5.2) requires, so no line of the
    /// email can be read as the `.` that ends it. The server removes the extra `.` again.
    func dotStuffed() -> Self {
        var stuffed: Self = Self()
        stuffed.reserveCapacity(count)
        var isLineStart: Bool = true
        for byte in self {
            if isLineStart, byte == UInt8(ascii: ".") {
                stuffed.append(byte)
            }
            stuffed.append(byte)
            isLineStart = byte == UInt8(ascii: "\n")
        }
        return stuffed
    }
}
