// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Foundation
import NIOCore
import NIOIMAP
import NIOIMAPCore

/// The result of an `APPEND` command.
public struct AppendResult: Sendable, Equatable {
    public let uidValidity: UIDValidity?
    public let uid: UID?
}

/// Handles the multi-step `APPEND` command, streaming the message after the server's continuation request.
final class AppendHandler: IMAPCommandHandler, @unchecked Sendable {
    typealias InboundIn = Response
    typealias InboundOut = Response
    typealias Result = AppendResult

    var clientBug: String? = nil
    let promise: EventLoopPromise<Result>
    let tag: String

    private let messageData: Data
    private var sentMessage = false

    init(tag: String, promise: EventLoopPromise<Result>, messageData: Data) {
        self.tag = tag
        self.promise = promise
        self.messageData = messageData
    }

    required convenience init(tag: String, promise: EventLoopPromise<Result>) {
        self.init(tag: tag, promise: promise, messageData: Data())
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if event is ContinuationRequest, !sentMessage {
            sentMessage = true
            let buffer = IMAPBuffer([UInt8](messageData))
            let messages: [IMAPClientHandler.Message] = [
                .part(.append(.messageBytes(buffer))),
                .part(.append(.endMessage)),
                .part(.append(.finish))
            ]
            for message in messages {
                context.writeAndFlush(NIOAny(message)).cascadeFailure(to: promise)
            }
        }
        context.fireUserInboundEventTriggered(event)
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let response: Response = unwrapInboundIn(data)
        clientBug = response.clientBug
        switch response {
        case .tagged(let taggedResponse):
            switch taggedResponse.state {
            case .ok(let text):
                if case .uidAppend(let appended)? = text.code {
                    promise.succeed(
                        AppendResult(
                            uidValidity: appended.uidValidity,
                            uid: appended.uids.min()
                        ))
                } else {
                    promise.succeed(AppendResult(uidValidity: nil, uid: nil))
                }
            case .no(let text), .bad(let text):
                promise.fail(IMAPError.commandFailed(text.text))
            }
        default:
            break
        }
        context.fireChannelRead(data)
    }
}
