// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import EmailAddress
import Network
import NIOCore
import NIOExtras
import NIOSSL
import NIOTransportServices
import OSLog

/// Configure `SMTPClient` with a single ``Server`` and send ``Email``.
///
/// Every email is sent in one authenticated session: connect, greet with `EHLO`, upgrade with `STARTTLS` when the
/// server uses it, sign in with `AUTH XOAUTH2` for OAuth accounts or `AUTH PLAIN`/`AUTH LOGIN` for passwords, then
/// `MAIL FROM`, one `RCPT TO` for every To/Cc/Bcc recipient, `DATA` and `QUIT`. `SendHandler` runs those steps. The
/// connections use a one-thread Network.framework event loop group that the client creates.
///
/// ## Example
///
/// Send a plain text email through a STARTTLS server:
///
/// ```swift
/// let client = SMTPClient(
///     Server(.startTLS, hostname: "smtp.example.com", username: "me@example.com", password: "app-password")
/// )
/// let email = Email(
///     sender: "me@example.com",
///     recipients: ["you@example.com"],
///     subject: "Hello",
///     body: try Body(part: Part(data: "Hello".data(using: .ascii)!, contentType: .text(.plain, .ascii)))
/// )
/// try await client.send(email)
/// ```
// TODO: The event loop group is never shut down, so each client keeps its thread. Shut it down when the client is done.
public final class SMTPClient {
    /// The server mail is sent through.
    public let server: Server

    /// Make a client for a server.
    ///
    /// - Parameters:
    ///   - server: The server to send through, with its credentials.
    ///   - logger: Where connection progress and failures are logged. Defaults to the `net.thunderbird` subsystem and
    ///     `SMTP` category; `nil` turns logging off.
    public init(
        _ server: Server,
        logger: Logger? = Logger(subsystem: "net.lightningfish", category: "SMTP")
    ) {
        group = NIOTSEventLoopGroup(loopCount: 1, defaultQoS: .utility)
        self.server = server
        self.logger = logger
    }

    /// Send several emails, one after another.
    ///
    /// - Parameter email: The emails to send.
    /// - Throws: The first error. The emails after it aren't sent, and the ones before it have already been delivered.
    public func send(_ email: [Email]) async throws {
        for email in email {
            try await send(email)
        }
    }

    /// Send an email to everyone it's addressed to in one SMTP session.
    ///
    /// All To, Cc and Bcc recipients are added with `RCPT TO` in that order on the same authenticated connection.
    ///
    /// - Parameter email: The email to send.
    /// - Throws: An ``SMTPError`` if there are no recipients or the session fails.
    public func send(_ email: Email) async throws {
        guard !email.allRecipients.isEmpty else {
            throw SMTPError.emailRecipientNotFound
        }
        try await sendSession(email, recipients: email.allRecipients)
    }

    /// Connects to the server and authenticates, then quits, to check the outgoing server works.
    ///
    /// - Throws: An ``SMTPError`` if connecting, securing, signing in, or quitting fails.
    public func test() async throws {
        do {
            let done: EventLoopPromise<Void> = group.next().makePromise()
            let bootstrap: NIOClientTCPBootstrap = try .bootstrap(
                server: server,
                logger: logger,
                group: group,
                done: done
            )
            let connection: EventLoopFuture<any Channel> = bootstrap.connect(host: server.hostname, port: server.port)
            connection.cascadeFailure(to: done)
            try await withCheckedThrowingContinuation { continuation in
                done.futureResult.map {
                    connection.whenSuccess { $0.close(promise: nil) }
                    continuation.resume()
                }.whenFailure { error in
                    connection.whenSuccess { $0.close(promise: nil) }
                    continuation.resume(throwing: error)
                }
            }
        } catch {
            throw SMTPError(error)
        }
    }

    /// Send an email to all recipients over one connection.
    private func sendSession(_ email: Email, recipients: [EmailAddress]) async throws {
        do {
            let server = self.server
            let done: EventLoopPromise<Void> = group.next().makePromise()
            let bootstrap: NIOClientTCPBootstrap = try .bootstrap(
                email: email,
                recipients: recipients,
                server: server,
                logger: logger,
                group: group,
                done: done
            )
            let logger: Logger? = logger
            logger?.info("Connecting to \(server)…")
            let connection: EventLoopFuture<any Channel> = bootstrap.connect(host: server.hostname, port: server.port)
            connection.cascadeFailure(to: done)
            logger?.info("Sending…")
            try await withCheckedThrowingContinuation { continuation in
                done.futureResult.map {
                    logger?.info("Sent")
                    connection.whenSuccess { $0.close(promise: nil) }
                    continuation.resume()
                }.whenFailure { error in
                    logger?.error("Send failed: \(error.localizedDescription)")
                    connection.whenSuccess { $0.close(promise: nil) }
                    continuation.resume(throwing: error)
                }
            }
        } catch {
            throw SMTPError(error)
        }
    }

    private let group: NIOTSEventLoopGroup
    private let logger: Logger?

    deinit {
        group.shutdownGracefully { _ in }
    }
}

/// Extends `NIOClientTCPBootstrap` with the connection set-up for one SMTP send.
private extension NIOClientTCPBootstrap {
    /// Make a bootstrap whose channel runs one send: logging, line framing, reply parsing, command encoding and the
    /// ``SendHandler`` steps.
    ///
    /// STARTTLS servers start in plain text, with TLS added later by ``SendHandler``. SSL/TLS servers get TLS from the
    /// start. Servers without security stay in plain text.
    static func bootstrap(
        email: Email,
        recipients: [EmailAddress],
        server: Server,
        logger: Logger? = nil,
        group: EventLoopGroup,
        done: EventLoopPromise<Void>
    ) throws -> Self {
        let bootstrap: Self
        switch server.connectionSecurity {
        case .startTLS:
            bootstrap = try Self(
                NIOTSConnectionBootstrap(group: group),
                tls: NIOSSLClientTLSProvider(context: .ssl, serverHostname: server.hostname)
            )
        case .tls:
            bootstrap = try Self(
                NIOTSConnectionBootstrap(group: group),
                tls: NIOSSLClientTLSProvider(context: .ssl, serverHostname: server.hostname)
            )
            bootstrap.enableTLS()
        case .none:
            bootstrap = Self(
                NIOTSConnectionBootstrap(group: group),
                tls: NIOTSClientTLSProvider()
            )
        }
        return bootstrap.channelInitializer { channel in
            channel.pipeline.addHandlers(
                [
                    LoggingHandler(logger),
                    MessageHandler(LineBasedFrameDecoder()),
                    ResponseHandler(),
                    ByteHandler(RequestEncoder()),
                    SendHandler(email, recipients: recipients, server: server, done: done)
                ]
            )
        }
    }

    /// Make a bootstrap that only connects and authenticates.
    static func bootstrap(
        server: Server,
        logger: Logger? = nil,
        group: EventLoopGroup,
        done: EventLoopPromise<Void>
    ) throws -> Self {
        let bootstrap: Self = try makeBootstrap(server: server, group: group)
        return bootstrap.channelInitializer { channel in
            channel.pipeline.addHandlers(
                [
                    LoggingHandler(logger),
                    MessageHandler(LineBasedFrameDecoder()),
                    ResponseHandler(),
                    ByteHandler(RequestEncoder()),
                    SendHandler(server: server, done: done)
                ]
            )
        }
    }

    /// Make the transport bootstrap with the server's security settings.
    private static func makeBootstrap(server: Server, group: EventLoopGroup) throws -> Self {
        switch server.connectionSecurity {
        case .startTLS:
            return try Self(
                NIOTSConnectionBootstrap(group: group),
                tls: NIOSSLClientTLSProvider(context: .ssl, serverHostname: server.hostname)
            )
        case .tls:
            let bootstrap: Self = try Self(
                NIOTSConnectionBootstrap(group: group),
                tls: NIOSSLClientTLSProvider(context: .ssl, serverHostname: server.hostname)
            )
            bootstrap.enableTLS()
            return bootstrap
        case .none:
            return Self(
                NIOTSConnectionBootstrap(group: group),
                tls: NIOTSClientTLSProvider()
            )
        }
    }
}

/// Extends `NIOSSLContext` with the client context used for STARTTLS.
private extension NIOSSLContext {
    /// A client TLS context with the default configuration, which verifies the server's certificate.
    static var ssl: Self { try! Self(configuration: .makeClientConfiguration()) }
}
