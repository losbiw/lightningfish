// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import EmailAddress
import NIOCore
import NIOSSL

/// Runs one SMTP session for one email and all of its recipients.
///
/// The steps are: wait for the greeting, `EHLO`, then `STARTTLS` and adding a TLS handler if the server uses STARTTLS,
/// authenticate with `AUTH XOAUTH2` for OAuth accounts or `AUTH PLAIN`/`AUTH LOGIN` for passwords, `MAIL FROM`,
/// `RCPT TO` for each To/Cc/Bcc recipient, `DATA`, the email, and `QUIT`. `done` succeeds after the reply to `QUIT`,
/// or fails with the first error.
final class SendHandler: ChannelInboundHandler, @unchecked Sendable {
    let email: Email?
    /// Every recipient this session sends to, in To, Cc, Bcc order.
    let recipients: [EmailAddress]
    /// The server, its security setting and the credentials.
    let server: Server
    /// When true, stop after authentication and `QUIT` without sending a message.
    let verifyOnly: Bool

    /// Make a handler for one send.
    ///
    /// - Parameters:
    ///   - email: The email to send.
    ///   - recipients: The addresses for `RCPT TO`.
    ///   - server: The server and credentials.
    ///   - done: Succeeds when the server accepts `QUIT`, or fails with the first error.
    init(_ email: Email, recipients: [EmailAddress], server: Server, done: EventLoopPromise<Void>) {
        self.email = email
        self.recipients = recipients
        self.server = server
        self.done = done
        self.verifyOnly = false
        self.tlsActive = server.connectionSecurity == .tls
        if recipients.isEmpty {
            self.finished = true
            done.fail(SMTPError.emailRecipientNotFound)
        }
    }

    /// Make a handler that verifies the connection and credentials without sending a message.
    init(server: Server, done: EventLoopPromise<Void>) {
        self.email = nil
        self.recipients = []
        self.server = server
        self.done = done
        self.verifyOnly = true
        self.tlsActive = server.connectionSecurity == .tls
    }

    private enum Step {
        case greeting
        case hello
        case startTLS
        case addingTLS
        case authLoginUser
        case authLoginPassword
        case authResult
        case authCancel
        case mailFrom
        case recipient(Int)
        case data
        case transferData
        case quit
        case done
    }

    private let done: EventLoopPromise<Void>
    private var context: ChannelHandlerContext?
    private var step: Step = .greeting
    private var tlsActive: Bool
    private var capabilities: Set<String> = []
    private var finished: Bool = false
    private var timeoutTask: Scheduled<Void>?

    /// Schedules the send timeout once the handler is in a pipeline.
    func handlerAdded(context: ChannelHandlerContext) {
        timeoutTask = context.eventLoop.scheduleTask(in: .seconds(60)) { [weak self] in
            self?.fail(SMTPError.timedOut)
        }
    }

    /// Cancels the timeout when the handler leaves the pipeline.
    func handlerRemoved(context: ChannelHandlerContext) {
        timeoutTask?.cancel()
        timeoutTask = nil
    }

    /// Write a command, failing the send if the write fails.
    private func send(context: ChannelHandlerContext, command: Request) {
        context.writeAndFlush(wrapOutboundOut(command)).cascadeFailure(to: done)
    }

    private func succeed(context: ChannelHandlerContext) {
        guard !finished else { return }
        finished = true
        timeoutTask?.cancel()
        step = .done
        done.succeed()
        context.close(promise: nil)
    }

    private func fail(_ error: Error) {
        guard !finished else { return }
        finished = true
        timeoutTask?.cancel()
        done.fail(SMTPError(error))
        context?.close(promise: nil)
    }

    /// Parse the tokens from the multiline `EHLO` reply, uppercased.
    private func parseCapabilities(_ text: String) -> Set<String> {
        var tokens: Set<String> = []
        for line in text.components(separatedBy: "\n") {
            for token in line.uppercased().split(whereSeparator: { $0 == " " || $0 == "\t" }) {
                tokens.insert(String(token))
            }
        }
        return tokens
    }

    /// Start authentication for the configured credential.
    private func startAuthentication(context: ChannelHandlerContext) {
        if let token: String = server.oauthToken {
            send(context: context, command: .authXOAuth2(user: server.username, token: token))
            step = .authResult
            return
        }
        if capabilities.contains("PLAIN") {
            send(context: context, command: .authPlain(user: server.username, password: server.password))
            step = .authResult
        } else {
            send(context: context, command: .authLogin)
            step = .authLoginUser
        }
    }

    /// Send the next `RCPT TO` or `DATA` once all recipients have been accepted.
    private func sendNextRecipient(context: ChannelHandlerContext, after index: Int) {
        let next: Int = index + 1
        if next < recipients.count {
            send(context: context, command: .recipient(recipients[next]))
            step = .recipient(next)
        } else {
            send(context: context, command: .data)
            step = .data
        }
    }

    // MARK: ChannelInboundHandler
    typealias OutboundIn = Email
    typealias OutboundOut = Request
    typealias InboundIn = Response

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        self.context = context
        guard !finished else { return }
        switch unwrapInboundIn(data) {
        case .error(let error):
            fail(SMTPError.response(error))
        case .ok(let code, let text):
            handleOK(code: code, text: text, context: context)
        }
    }

    private func handleOK(code: Int, text: String, context: ChannelHandlerContext) {
        switch step {
        case .greeting:
            guard code == 220 else {
                fail(SMTPError.response("\(code) \(text)"))
                return
            }
            send(context: context, command: .hello(server.hostname))
            step = .hello
        case .hello:
            guard code == 250 else {
                fail(SMTPError.response("\(code) \(text)"))
                return
            }
            capabilities = parseCapabilities(text)
            if server.connectionSecurity == .startTLS && !tlsActive {
                send(context: context, command: .startTLS)
                step = .startTLS
            } else {
                startAuthentication(context: context)
            }
        case .startTLS:
            guard code == 220 else {
                fail(SMTPError.response("\(code) \(text)"))
                return
            }
            step = .addingTLS
            context.channel.eventLoop.makeCompletedFuture {
                try context.channel.pipeline.syncOperations.addHandler(
                    try NIOSSLClientHandler(context: .ssl, serverHostname: server.hostname),
                    position: .first
                )
            }.whenComplete { result in
                switch result {
                case .success:
                    guard !self.finished, let context = self.context else { return }
                    self.tlsActive = true
                    self.send(context: context, command: .hello(self.server.hostname))
                    self.step = .hello
                case .failure(let error):
                    self.fail(error)
                }
            }
        case .addingTLS:
            fail(SMTPError.response("Unexpected reply while starting TLS"))
        case .authLoginUser:
            guard code == 334 else {
                fail(SMTPError.response("\(code) \(text)"))
                return
            }
            send(context: context, command: .authUser(server.username))
            step = .authLoginPassword
        case .authLoginPassword:
            guard code == 334 else {
                fail(SMTPError.response("\(code) \(text)"))
                return
            }
            send(context: context, command: .authPassword(server.password))
            step = .authResult
        case .authResult:
            guard code == 235 else {
                if code == 334 {
                    // The server sent an error challenge; cancel it with an empty line so it can finish the exchange.
                    send(context: context, command: .emptyLine)
                    step = .authCancel
                } else {
                    fail(SMTPError.response("\(code) \(text)"))
                }
                return
            }
            if verifyOnly {
                send(context: context, command: .quit)
                step = .quit
            } else if let email {
                send(context: context, command: .mailFrom(email.sender))
                step = .mailFrom
            } else {
                fail(SMTPError.emailRecipientNotFound)
            }
        case .authCancel:
            fail(SMTPError.response("\(code) \(text)"))
        case .mailFrom:
            guard code == 250 else {
                fail(SMTPError.response("\(code) \(text)"))
                return
            }
            guard let first = recipients.first else {
                fail(SMTPError.emailRecipientNotFound)
                return
            }
            send(context: context, command: .recipient(first))
            step = .recipient(0)
        case .recipient(let index):
            guard code == 250 || code == 251 else {
                fail(SMTPError.response("\(code) \(text)"))
                return
            }
            sendNextRecipient(context: context, after: index)
        case .data:
            guard code == 354 else {
                fail(SMTPError.response("\(code) \(text)"))
                return
            }
            guard let email else {
                fail(SMTPError.emailRecipientNotFound)
                return
            }
            send(context: context, command: .transferData(email))
            step = .transferData
        case .transferData:
            guard code == 250 else {
                fail(SMTPError.response("\(code) \(text)"))
                return
            }
            send(context: context, command: .quit)
            step = .quit
        case .quit:
            succeed(context: context)
        case .done:
            break
        }
    }

    /// Fail the send with ``SMTPError/remoteConnectionClosed`` when the connection closes.
    func channelInactive(context: ChannelHandlerContext) {
        fail(SMTPError.remoteConnectionClosed)
    }

    /// Fail the send with any error from the pipeline, and close the connection.
    func errorCaught(context: ChannelHandlerContext, error: any Error) {
        fail(error)
    }
}

/// Extends `NIOSSLContext` with the client context used after `STARTTLS`.
private extension NIOSSLContext {
    /// A client TLS context with the default configuration, which verifies the server's certificate.
    static var ssl: Self { try! Self(configuration: .makeClientConfiguration()) }
}
