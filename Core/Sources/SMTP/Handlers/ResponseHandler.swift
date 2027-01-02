// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import NIOCore

/// A reply from the server, reduced to success or failure.
enum Response {
    /// A positive reply (2xx or 3xx): the code, and all lines' text.
    case ok(Int, String)
    /// A negative or unexpected reply: the whole reply.
    case error(String)
}

/// Turns server lines into a complete ``Response``, joining multiline replies.
///
/// Each line starts with a three-digit code followed by a space (the last line of a reply), a hyphen (more lines
/// follow), or nothing (a code-only last line). A last line with a 2xx or 3xx code becomes ``Response/ok(_:_:)`` with
/// all the lines' text joined by newlines, and any other reply becomes ``Response/error(_:)``.
final class ResponseHandler: ChannelInboundHandler, @unchecked Sendable {

    // MARK: ChannelInboundHandler
    typealias InboundIn = ByteBuffer
    typealias InboundOut = Response

    private var lines: [String] = []

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        var buffer: ByteBuffer = unwrapInboundIn(data)
        guard let codeText: String = buffer.readString(length: 3), let code: Int = Int(codeText) else {
            context.fireErrorCaught(SMTPError.responseNotDecoded)
            return
        }
        let separator: Character? = (buffer.readString(length: 1) ?? "").first
        let lineText: String = buffer.readString(length: buffer.readableBytes) ?? ""
        lines.append(lineText)

        switch separator {
        case "-":
            return  // More lines follow
        case " ", nil:
            break
        default:
            context.fireErrorCaught(SMTPError.responseNotDecoded)
            return
        }

        let fullText: String = lines.joined(separator: "\n")
        lines.removeAll(keepingCapacity: true)
        switch code / 100 {
        case 2, 3:
            context.fireChannelRead(wrapInboundOut(.ok(code, fullText)))
        default:
            context.fireChannelRead(wrapInboundOut(.error("\(code) \(fullText)")))
        }
    }
}
