// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Foundation
import MIME
import NIOCore
@testable import SMTP
import Testing

struct RequestEncoderTests {
    // RFC 5322 separates the addresses in an address list with commas (#641). They used to be separated with spaces.
    @Test func encodeTransferData_separatesToAddressesWithCommas() throws {
        #expect(try toHeader(.example) == "To: Recipient Name <recipient@example.com>, no.name@exmaple.com")
        #expect(try toHeader(Email(sender: "sender@example.com", recipients: ["recipient@example.com"])) == "To: recipient@example.com")
    }

    private func toHeader(_ email: Email) throws -> String? {
        var buffer: ByteBuffer = ByteBuffer()
        try RequestEncoder().encode(data: .transferData(email), out: &buffer)
        return buffer.readString(length: buffer.readableBytes)?.components(separatedBy: "\r\n").first { $0.hasPrefix("To: ") }
    }

    @Test func encodeTransferData_writesCcButNotBcc() throws {
        var buffer: ByteBuffer = ByteBuffer()
        try RequestEncoder().encode(data: .transferData(.example), out: &buffer)
        let text: String = buffer.readString(length: buffer.readableBytes) ?? ""
        let headers: String = text.components(separatedBy: "\r\n\r\n").first ?? ""
        #expect(headers.contains("Cc: Copied Recipient <cc@example.com>"))
        #expect(!headers.contains("bcc@example.com"))
        #expect(headers.contains("MIME-Version: 1.0"))
    }

    @Test func encodeTransferData_writesReplyAndThreadingHeaders() throws {
        let email = Email(
            sender: "sender@example.com",
            recipients: ["recipient@example.com"],
            subject: "Re: Hello",
            replyTo: ["reply@example.com"],
            inReplyTo: ["<parent@example.com>"],
            references: ["<root@example.com>", "<parent@example.com>"]
        )
        var buffer: ByteBuffer = ByteBuffer()
        try RequestEncoder().encode(data: .transferData(email), out: &buffer)
        let text: String = buffer.readString(length: buffer.readableBytes) ?? ""
        #expect(text.contains("Reply-To: reply@example.com\r\n"))
        #expect(text.contains("In-Reply-To: <parent@example.com>\r\n"))
        #expect(text.contains("References: <root@example.com> <parent@example.com>\r\n"))
    }

    @Test func encodeAuthMechanisms() throws {
        var buffer: ByteBuffer = ByteBuffer()
        try RequestEncoder().encode(data: .authPlain(user: "user@example.com", password: "secret"), out: &buffer)
        #expect(buffer.readString(length: buffer.readableBytes) == "AUTH PLAIN \(Data("\0user@example.com\0secret".utf8).base64EncodedString())\r\n")
        try RequestEncoder().encode(data: .authXOAuth2(user: "user@example.com", token: "token"), out: &buffer)
        let payload: String = "user=user@example.com\u{01}auth=Bearer token\u{01}\u{01}"
        #expect(buffer.readString(length: buffer.readableBytes) == "AUTH XOAUTH2 \(Data(payload.utf8).base64EncodedString())\r\n")
    }

    @Test func encode() throws {
        var buffer: ByteBuffer = ByteBuffer()
        try RequestEncoder().encode(data: .hello("smtp.example.com"), out: &buffer)
        #expect(buffer.readString(length: buffer.readableBytes) == "EHLO smtp.example.com\r\n")
        try RequestEncoder().encode(data: .startTLS, out: &buffer)
        #expect(buffer.readString(length: buffer.readableBytes) == "STARTTLS\r\n")
        try RequestEncoder().encode(data: .authLogin, out: &buffer)
        #expect(buffer.readString(length: buffer.readableBytes) == "AUTH LOGIN\r\n")
        try RequestEncoder().encode(data: .authUser("user@example.com"), out: &buffer)
        #expect(buffer.readString(length: buffer.readableBytes) == "dXNlckBleGFtcGxlLmNvbQ==\r\n")
        try RequestEncoder().encode(data: .authPassword("P@s$W0rd"), out: &buffer)
        #expect(buffer.readString(length: buffer.readableBytes) == "UEBzJFcwcmQ=\r\n")
        try RequestEncoder().encode(data: .mailFrom("Sender Name <sender@example.com>"), out: &buffer)
        #expect(buffer.readString(length: buffer.readableBytes) == "MAIL FROM:<sender@example.com>\r\n")
        try RequestEncoder().encode(data: .recipient("Recipient Name <recipient@example.com>"), out: &buffer)
        #expect(buffer.readString(length: buffer.readableBytes) == "RCPT TO:<recipient@example.com>\r\n")
        try RequestEncoder().encode(data: .data, out: &buffer)
        #expect(buffer.readString(length: buffer.readableBytes) == "DATA\r\n")
        try RequestEncoder().encode(data: .transferData(.example), out: &buffer)
        #expect(buffer.readString(length: buffer.readableBytes) == example)
        try RequestEncoder().encode(data: .quit, out: &buffer)
        #expect(buffer.readString(length: buffer.readableBytes) == "QUIT\r\n")
    }

    // Body lines that start with "." must be sent with an extra "." (RFC 5321 section 4.5.2, #639). Otherwise a line that
    // is just "." ends the email early, and the server removes the leading "." from other lines.
    @Test func encodeTransferData_dotStuffsBody_whenLinesStartWithDot() throws {
        let data: Data = ".first\r\nmiddle\r\n.\r\n..two\r\nend.".data(using: .ascii)!
        let body: Body = try Body(part: Part(data: data, contentType: .text(.plain, .ascii)))
        let email: Email = Email(sender: "sender@example.com", recipients: ["recipient@example.com"], body: body)
        var buffer: ByteBuffer = ByteBuffer()
        try RequestEncoder().encode(data: .transferData(email), out: &buffer)
        let encoded: String = buffer.readString(length: buffer.readableBytes) ?? ""
        let content: String = encoded.components(separatedBy: "\r\n\r\n").dropFirst().joined(separator: "\r\n\r\n")
        #expect(content == "..first\r\nmiddle\r\n..\r\n...two\r\nend.\r\n\r\n.\r\n")
    }
}

// swift-format-ignore
private let example: String = """
From: Sender Name <sender@example.com>\r
To: Recipient Name <recipient@example.com>, no.name@exmaple.com\r
Cc: Copied Recipient <cc@example.com>\r
Date: Thu, 06 Nov 2025 21:05:50 +0000\r
Message-ID: <1762463150.A51D5B17@example.com>\r
Subject: Example email subject\r
MIME-Version: 1.0\r
Content-Type: text/plain; charset="US-ASCII"\r
\r
Plain text body content (using only US-ASCII characters)\r
\r
.\r

"""
