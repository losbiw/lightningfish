// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import NIOCore
import NIOIMAP

/// `UID SEARCH` returning the matching UIDs.
struct SearchCommand: IMAPCommand {
    let key: SearchKey
    let charset: CharacterSetName?

    init(_ key: SearchKey, charset: CharacterSetName? = nil) {
        self.key = key
        self.charset = charset
    }

    typealias Result = [UID]
    typealias Handler = SearchHandler

    var name: String { "search" }

    func tagged(_ tag: String) -> NIOIMAPCore.TaggedCommand {
        TaggedCommand(tag: Command.Tag(stringLiteral: tag), command: .uidSearch(key: key, charset: charset))
    }
}

final class SearchHandler: IMAPCommandHandler, @unchecked Sendable {
    typealias InboundIn = Response
    typealias InboundOut = Response
    typealias Result = [UID]

    var clientBug: String? = nil
    let promise: EventLoopPromise<Result>
    let tag: String
    private var uids: [UID] = []

    required init(tag: String, promise: EventLoopPromise<Result>) {
        self.tag = tag
        self.promise = promise
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let response: Response = unwrapInboundIn(data)
        clientBug = response.clientBug
        switch response {
        case .tagged(let taggedResponse):
            switch taggedResponse.state {
            case .ok:
                promise.succeed(uids)
            case .no(let text), .bad(let text):
                promise.fail(IMAPError.commandFailed(text.text))
            }
        case .untagged(let payload):
            if case .mailboxData(.search(let ids, _)) = payload {
                uids = ids.map { UID($0) }
            }
        default:
            break
        }
        context.fireChannelRead(data)
    }
}
