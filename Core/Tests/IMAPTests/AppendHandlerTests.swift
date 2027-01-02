// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

@testable import IMAP
import Foundation
import NIOCore
import NIOEmbedded
import NIOIMAP
import Testing

struct AppendHandlerTests {
    @Test func append_streamsMessageAndParsesAppendUID() throws {
        let channel = EmbeddedChannel()
        let promise = channel.eventLoop.makePromise(of: AppendResult.self)
        let handler = AppendHandler(tag: "A01", promise: promise, messageData: Data("Subject: Hi\r\n\r\nBody".utf8))
        try channel.pipeline.syncOperations.addHandler(IMAPClientHandler())
        try channel.pipeline.syncOperations.addHandler(handler)

        try channel.writeOutbound(IMAPClientHandler.Message.part(.append(.start(tag: "A01", appendingTo: "Drafts"))))
        let message = AppendMessage(
            options: AppendOptions(flagList: [.draft]),
            data: AppendData(byteCount: 21)
        )
        try channel.writeOutbound(IMAPClientHandler.Message.part(.append(.beginMessage(message: message))))
        _ = try channel.readOutbound(as: ByteBuffer.self)

        try channel.writeInbound(ByteBuffer(string: "+ Ready for literal data\r\n"))
        var sent = ""
        while let buffer = try channel.readOutbound(as: ByteBuffer.self) {
            sent += String(buffer: buffer)
        }
        #expect(sent.contains("Subject: Hi"))

        try channel.writeInbound(ByteBuffer(string: "A01 OK [APPENDUID 7 99] APPEND completed\r\n"))
        let result = try promise.futureResult.wait()
        #expect(result.uidValidity == UIDValidity(exactly: 7))
        #expect(result.uid == UID(rawValue: 99))
    }

    @Test func append_returnsNoUID_whenServerLacksUIDPLUS() throws {
        let channel = EmbeddedChannel()
        let promise = channel.eventLoop.makePromise(of: AppendResult.self)
        let handler = AppendHandler(tag: "A02", promise: promise, messageData: Data("hello".utf8))
        try channel.pipeline.syncOperations.addHandler(IMAPClientHandler())
        try channel.pipeline.syncOperations.addHandler(handler)

        try channel.writeOutbound(IMAPClientHandler.Message.part(.append(.start(tag: "A02", appendingTo: "Drafts"))))
        try channel.writeOutbound(
            IMAPClientHandler.Message.part(
                .append(.beginMessage(message: AppendMessage(options: .none, data: AppendData(byteCount: 5))))
            ))
        _ = try channel.readOutbound(as: ByteBuffer.self)
        try channel.writeInbound(ByteBuffer(string: "+ Ready\r\n"))
        while try channel.readOutbound(as: ByteBuffer.self) != nil {}
        try channel.writeInbound(ByteBuffer(string: "A02 OK APPEND completed\r\n"))
        let result = try promise.futureResult.wait()
        #expect(result.uidValidity == nil)
        #expect(result.uid == nil)
    }
}
