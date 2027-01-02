// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

@_exported import Autoconfiguration
@_exported import EmailAddress
@_exported import IMAP
@_exported import JMAP
@_exported import MIME
@_exported import SMTP
import Foundation
import GRDB
import Synchronization

/// Represents a user email account, including configuration, identities, servers, and authorization information.
///
/// The `Account` struct encapsulates the configuration and state for an email account, supporting various authentication and email protocols.
public struct Account: Codable, Equatable, Hashable, Identifiable, Sendable, FetchableRecord, PersistableRecord {
    public let id: UUID
    public var name: String
    public var deletePolicy: DeletePolicy
    public var identities: [EmailAddress]
    public var servers: [Server]
    public var avatarColor: String
    public var autoconfigured: Source?

    /// The incoming server used by the account, preferring JMAP and falling back to IMAP.
    public var incomingServer: Server? { server(.jmap) ?? server(.imap) ?? nil }
    /// The outgoing server used by the account, preferring JMAP and falling back to SMTP.
    public var outgoingServer: Server? { server(.jmap) ?? server(.smtp) ?? nil }
    /// The primary email address identity of the account.
    public var emailAddress: EmailAddress? { identities.first }
    /// The date when the authentication credentials were last changed.
    public private(set) var authChanged: Date?

    /// The OAuth2 configuration associated with the account's email address.
    ///
    /// - Throws: `AccountError.emailAddressNotFound` if the email address is not set.
    /// - Returns: An `OAuth2.Configuration` object for the account's email address.
    public var authConfig: OAuth2.Configuration? {
        get async throws {
            guard let emailAddress else {
                throw AccountError.emailAddressNotFound
            }
            return try await OAuth2.configuration(emailAddress.value)
        }
    }

    /// The authentication type used for all servers associated with the account.
    ///
    /// Setting this value updates the authentication type on all servers and updates the `authChanged` date.
    public var authenticationType: AuthenticationType {
        set {
            servers = servers.map { server in
                var server: Server = server
                server.authenticationType = newValue
                return server
            }
            authChanged = .now
        }
        get { servers.first?.authenticationType ?? .none }
    }

    /// Store account credentials locally in the [Apple keychain.](https://developer.apple.com/documentation/security/storing-keys-in-the-keychain)
    ///
    /// - Note: Setting this property stores or deletes the credentials in the system keychain.
    public var authorization: Authorization {
        set {
            guard let user: String = emailAddress?.value, !user.isEmpty else { return }
            URLCredentialStorage.shared.deleteAuthorization(for: user)
            authChanged = .now
            guard !newValue.password.isEmpty else { return }
            URLCredentialStorage.shared.set(authorization: Authorization(user: user, password: newValue.password), persistence: .permanent)
            authChanged = .now
        }
        get {
            guard let user: String = emailAddress?.value, !user.isEmpty,
                let authorization: Authorization = URLCredentialStorage.shared.authorization(for: user)
            else {
                return .none
            }
            return Authorization(user: user, password: authorization.password)
        }
    }

    /// Deletes the stored authorization credentials for the account's email address from the keychain.
    public func deleteAuthorization() {
        guard let user: String = emailAddress?.value, !user.isEmpty else { return }
        URLCredentialStorage.shared.deleteAuthorization(for: user)
    }

    /// The email protocol used by the account, preferring JMAP if any server supports it, otherwise IMAP.
    public var emailProtocol: EmailProtocol {
        servers.map { $0.serverProtocol }.contains(.jmap) ? .jmap : .imap
    }

    /// Returns the first server matching the specified protocol.
    ///
    /// - Parameter serverProtocol: The protocol of the server to find.
    /// - Returns: A `Server` instance matching the protocol or `nil` if none found.
    public func server(_ serverProtocol: ServerProtocol) -> Server? {
        servers.filter { $0.serverProtocol == serverProtocol }.first
    }

    /// Initialize an `Account` using an email address string.
    ///
    /// - Parameter emailAddress: The email address string.
    public init(_ emailAddress: String) {
        self.init(EmailAddress(emailAddress))
    }

    /// Initialize an `Account` using an `EmailAddress`.
    ///
    /// - Parameter emailAddress: The email address.
    public init(_ emailAddress: EmailAddress) {
        self.init(
            name: emailAddress.value,
            identities: [
                emailAddress
            ]
        )
    }

    /// Configure an `Account` using memberwise initializer.
    ///
    /// - Parameters:
    ///   - id: The unique identifier for the account. Defaults to a new UUID.
    ///   - name: The display name of the account.
    ///   - deletePolicy: The deletion policy for the account. Defaults to `.never`.
    ///   - identities: The list of email identities associated with the account.
    ///   - servers: The list of email servers associated with the account.
    ///   - avatar: The avatar color or identifier for the account.
    public init(
        id: UUID = UUID(),
        name: String = "",
        deletePolicy: DeletePolicy = .never,
        identities: [EmailAddress] = [],
        servers: [Server] = [],
        avatar: String = "user-blue",
    ) {
        self.name = name
        self.deletePolicy = deletePolicy
        self.identities = identities
        self.servers = servers
        self.id = id
        self.avatarColor = avatar
    }
}

/// Adds the `EmailProtocol` enum, representing supported email protocols.
extension Account {
    /// Defines supported email protocols for an account.
    public enum EmailProtocol: String, CaseIterable, CustomStringConvertible, Identifiable, Sendable {
        case imap = "IMAP"
        case jmap = "JMAP"

        // MARK: CustomStringConvertible
        public var description: String { rawValue }

        // MARK: Identifiable
        public var id: String { rawValue }
    }
}

/// Adds autoconfiguration support to create accounts from email addresses.
extension Account {
    /// Autoconfigure a new account from an email address `String`.
    ///
    /// - Parameter emailAddress: The email address string to autoconfigure.
    /// - Throws: An error if autoconfiguration fails.
    /// - Returns: A configured `Account` instance.
    public static func autoconfigured(_ emailAddress: String) async throws -> Self {
        try await autoconfigured(EmailAddress(emailAddress))
    }

    /// Autoconfigure a new account from an `EmailAddress`.
    ///
    /// - Parameter emailAddress: The email address to autoconfigure.
    /// - Throws: An error if autoconfiguration fails.
    /// - Returns: A configured `Account` instance.
    public static func autoconfigured(_ emailAddress: EmailAddress) async throws -> Self {
        try await Self(emailAddress).autoconfigured()
    }

    /// Autoconfigure a new account using its ``EmailAddress``.
    ///
    /// - Throws: An error if autoconfiguration fails or email address is not found.
    /// - Returns: A configured `Account` instance.
    public func autoconfigured() async throws -> Self {
        do {
            guard let emailAddress else {
                throw AccountError.emailAddressNotFound
            }
            let autoconfig: (ClientConfig, Source) = try await URLSession.shared.autoconfig(emailAddress.value)
            var account: Self = Self(
                id: id,
                name: emailAddress.value,
                identities: [
                    emailAddress
                ],
                servers: (autoconfig.0.emailProvider?.servers ?? []).compactMap { Server($0) }
            )
            account.autoconfigured = autoconfig.1  // Source
            return account
        } catch {
            throw AccountError.autoconfig(error)
        }
    }
}

/// Adds support for configuring accounts specifically for JMAP and Fastmail.
extension Account {
    /// Configure a new account to use JMAP if email address uses Fastmail.
    ///
    /// - Parameter emailAddress: The email address string to configure.
    /// - Throws: An error if configuration fails or email address is not supported.
    /// - Returns: A configured `Account` instance for JMAP.
    public static func jmapConfigured(_ emailAddress: String) async throws -> Self {
        try await jmapConfigured(EmailAddress(emailAddress))
    }

    /// Configure a new account to use JMAP if `EmailAddress` uses Fastmail.
    ///
    /// - Parameter emailAddress: The email address to configure.
    /// - Throws: An error if configuration fails or email address is not supported.
    /// - Returns: A configured `Account` instance for JMAP.
    public static func jmapConfigured(_ emailAddress: EmailAddress) async throws -> Self {
        try await Self(emailAddress).jmapConfigured()
    }

    /// Recoonfigure an account to use JMAP if ``EmailAddress`` uses Fastmail.
    ///
    /// - Throws: An error if email address is not found or not supported.
    /// - Returns: A reconfigured `Account` instance using JMAP.
    public func jmapConfigured() async throws -> Self {
        guard let emailAddress else {
            throw AccountError.emailAddressNotFound
        }
        guard try await emailAddress.isFastmail else {
            throw AccountError.emailAddressNotSupported  // Early JMAP support is exclusive to Fastmail
        }
        return Account(
            id: id,
            name: name,
            identities: [
                emailAddress
            ],
            servers: [
                Server(
                    .jmap,
                    connectionSecurity: .tls,
                    authenticationType: .password,
                    username: emailAddress.value,
                    hostname: "api.fastmail.com"
                )
            ]
        )
    }
}

/// Adds properties for accessing IMAP and JMAP clients associated with the account.
extension Account {
    /// The IMAP client associated with the account.
    ///
    /// Every sign-in, on a new client or when an existing one reconnects, takes its credential from
    /// ``AuthorizationProvider``, so it uses a token that is still valid. A token the server rejects is reported to
    /// the provider, so the next sign-in gets a new one, and may be refreshed and tried once more (see
    /// `IMAPClient.authenticate(with:invalidate:)`).
    ///
    /// A client that fails to connect or log in isn't kept, so the next access starts with a new one.
    ///
    /// - Throws: An error if the server protocol mismatches or connection/login fails.
    /// - Returns: An `IMAPClient` instance connected and logged in.
    var imapClient: IMAPClient {
        get async throws {
            if let client: IMAPClient = Self.cachedClient(IMAPClient.self, for: id) {
                // IMAP Client already exists for account ID; reconnect and return
                if !client.isConnected {
                    do {
                        try await client.connect()
                        try await client.authenticate(with: imapAuthentication, invalidate: invalidate)
                    } catch {
                        // The client closed its connection. Forget it too, so the next call starts with a new one.
                        Self.removeCachedClient(for: id)
                        throw error
                    }
                }
                return client
            } else {
                // No client exists for account ID; make a new one, connect and return
                guard let incomingServer else {
                    throw IMAPError.serverProtocolMismatch
                }
                let client: IMAPClient = IMAPClient(try IMAP.Server(incomingServer, authorization: authorization))
                try await client.connect()
                try await client.authenticate(with: imapAuthentication, invalidate: invalidate)
                Self.cacheClient(client, for: id)  // Donate to shared pool
                return client
            }
        }
    }

    /// The IMAP credential to sign in with, from ``AuthorizationProvider``.
    ///
    /// - Throws: ``IMAPError/authenticationCredentialNotFound`` if the account has no credential, or an error from
    ///   ``AuthorizationProvider/authorization(for:)``.
    func imapAuthentication() async throws -> IMAP.Authentication {
        let authorization: Authorization = try await AuthorizationProvider.shared.authorization(for: self)
        guard let authentication: IMAP.Authentication = IMAP.Authentication(authorization: authorization) else {
            throw IMAPError.authenticationCredentialNotFound
        }
        return authentication
    }

    /// Tell ``AuthorizationProvider`` that a server rejected this credential's OAuth token, so the next sign-in
    /// refreshes it. Does nothing for a password.
    func invalidate(_ rejected: IMAP.Authentication) async {
        guard let token: String = rejected.oauthToken else { return }
        await AuthorizationProvider.shared.invalidate(token, for: self)
    }

    /// The JMAP client associated with the account.
    ///
    /// - Throws: An error if the server protocol mismatches or session is not found.
    /// - Returns: A `JMAPClient` instance with an active session.
    var jmapClient: JMAPClient {
        get async throws {
            if let client: JMAPClient = Self.cachedClient(JMAPClient.self, for: id), client.session != nil {
                // JMAP Client already exists for account ID; return
                return client
            } else {
                // No client exists for account ID; start a new session and return
                guard let server: Server = servers.first else {
                    throw JMAPError.serverProtocolMismatch
                }
                let authorization: Authorization = try await AuthorizationProvider.shared.authorization(for: self)
                let client: JMAPClient = try await .session(try JMAP.Server(server, authorization: authorization))
                guard client.session != nil else {
                    throw JMAPError.sessionNotFound
                }
                return client
            }
        }
    }

    // Serialize multi-command draft operations per account so mailbox selection cannot interleave.
    private static let draftLocks = Mutex<[UUID: AccountDraftLock]>([:])

    func withDraftOperationLock<T: Sendable>(_ operation: @Sendable () async throws -> T) async rethrows -> T {
        let lock: AccountDraftLock = Self.draftLocks.withLock { locks in
            if let existing = locks[id] { return existing }
            let lock = AccountDraftLock()
            locks[id] = lock
            return lock
        }
        await lock.lock()
        do {
            let result = try await operation()
            await lock.unlock()
            return result
        } catch {
            await lock.unlock()
            throw error
        }
    }

    // Share existing IMAP and JMAP clients associated with an account.
    private static let clients = Mutex<[UUID: ClientBox]>([:])

    private struct ClientBox: @unchecked Sendable {
        let client: Any
    }

    private static func cachedClient<T>(_ type: T.Type, for id: UUID) -> T? {
        clients.withLock { $0[id]?.client as? T }
    }

    private static func cacheClient(_ client: Any, for id: UUID) {
        clients.withLock { $0[id] = ClientBox(client: client) }
    }

    private static func removeCachedClient(for id: UUID) {
        clients.withLock { $0[id] = nil }
    }
}

/// A small async FIFO mutex used to serialize an account's multi-command draft operations.
actor AccountDraftLock {
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func lock() async {
        if !busy {
            busy = true
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func unlock() {
        if waiters.isEmpty {
            busy = false
        } else {
            waiters.removeFirst().resume()
        }
    }
}

/// Adds functions for accessing emails and email details from the account.
extension Account {
    /// How many of a mailbox's newest messages ``emails(in:)`` fetches.
    ///
    /// Fetching every message instead can take minutes on a large mailbox, longer than the client waits for a command,
    /// and holds up the account's other commands on the shared connection meanwhile. thunderbird-android syncs a
    /// folder's newest 25 messages by default (`AccountDefaultsProvider.DEFAULT_VISIBLE_LIMIT`):
    /// https://github.com/thunderbird/thunderbird-android/blob/9368fc26317eacf8701fb2fbd30328957cfaf90c/core/android/account/src/main/kotlin/net/thunderbird/core/android/account/AccountDefaultsProvider.kt#L46-L51
    public static let visibleLimit: Int = 25

    /// A page of messages from a mailbox, newest first.
    public struct EmailPage: Sendable {
        /// The messages on this page, newest first.
        public let emails: [Email]
        /// Whether older messages remain before the start of this page.
        public let hasMore: Bool
    }

    /// Fetches one page of a mailbox's messages, newest first.
    ///
    /// Pages are counted from the newest message: page 0 holds the newest ``visibleLimit`` messages, page 1 the next
    /// older ones, and so on. Only one bounded page is fetched from the server. Each returned email records the
    /// mailbox's name and UIDVALIDITY, so ``email(_:)`` can open the same mailbox later and tell whether its UIDs
    /// still mean the same messages.
    ///
    /// - Parameters:
    ///   - mailbox: The mailbox to fetch emails from.
    ///   - page: The zero-based page number counted from the newest message.
    /// - Throws: An error if fetching fails or protocol is not supported, or ``IMAPError/unexpectedResponse(_:)``
    ///   if the server didn't say how many messages the mailbox holds.
    /// - Returns: The page of emails, newest first, and whether older messages exist.
    public func emailPage(in mailbox: Mailbox, page: Int = 0) async throws -> EmailPage {
        switch emailProtocol {
        case .imap:
            let client: IMAPClient = try await imapClient
            let status: IMAP.Mailbox.Status = try await client.select(mailbox: IMAP.Mailbox.Name(mailbox.name))
            // A server MUST report it: "The server MUST return the following untagged responses: EXISTS …" (RFC 9051,
            // section 6.3.2). Without it the newest messages can't be found, and fetching all of them is what this
            // avoids.
            guard let count: Int = status.messageCount else {
                throw IMAPError.unexpectedResponse("SELECT \(mailbox.name) didn't report a message count")
            }
            let offset: Int = page * Self.visibleLimit
            let high: Int = count - offset
            guard high > 0 else {
                return EmailPage(emails: [], hasMore: false)
            }
            let low: Int = max(1, high - Self.visibleLimit + 1)
            guard let range: SequenceSet = SequenceSet.range(low, high) else {
                return EmailPage(emails: [], hasMore: false)
            }
            let messages: MessageSet = try await client.fetch(range)
            let emails: [Email] = Self.emails(messages, mailboxName: mailbox.name, uidValidity: status.uidValidity)
            return EmailPage(emails: emails, hasMore: low > 1)
        case .jmap:
            throw AccountError.emailAddressNotSupported
        }
    }

    /// Fetches the newest emails in the specified mailbox, up to ``visibleLimit``.
    ///
    /// - Parameter mailbox: The mailbox to fetch emails from. Defaults to the INBOX.
    /// - Throws: An error if fetching fails or protocol is not supported.
    /// - Returns: The emails, newest first.
    public func emails(in mailbox: Mailbox = Mailbox("INBOX", role: .inbox)) async throws -> [Email] {
        try await emailPage(in: mailbox, page: 0).emails
    }

    /// The emails for fetched `messages`, newest first, leaving out messages flagged `\Deleted`.
    ///
    /// `\Deleted` marks a message for removal at the next expunge, so it's on its way out of the mailbox.
    /// thunderbird-android leaves such messages out when it syncs (`UID SEARCH … NOT DELETED` in `RealImapFolder`).
    ///
    /// - Parameters:
    ///   - messages: Fetched messages, by sequence number.
    ///   - mailboxName: The mailbox they were fetched from.
    ///   - uidValidity: That mailbox's UIDVALIDITY.
    static func emails(_ messages: MessageSet, mailboxName: String, uidValidity: UIDValidity?) -> [Email] {
        messages.keys.sorted().reversed().compactMap { number in
            guard let message: Message = messages[number], !message.flags.contains(.deleted) else {
                return nil
            }
            return Email(message, mailboxName: mailboxName, uidValidity: uidValidity)
        }
    }

    /// Fetches a single email by its identifier.
    ///
    /// UIDs are only unique within a mailbox, so this opens the email's `mailboxName` before fetching. An email
    /// without one is fetched from whichever mailbox the account's IMAP client last selected.
    ///
    /// The mailbox is opened read-only (`EXAMINE`), since reading needs no write access. If its UIDVALIDITY no longer
    /// matches the email's, the email's UID may now name another message, so this throws instead of fetching (see
    /// `UIDValidity`). thunderbird-android also downloads a message read-only, and drops a folder's stored messages
    /// when its UIDVALIDITY changes.
    ///
    /// - Parameter email: The email identifier to fetch.
    /// - Throws: An error if fetching fails, UID is not available, the mailbox's UIDVALIDITY changed, or protocol is
    ///   unsupported.
    /// - Returns: The fetched `Email` object.
    public func email(_ email: Email) async throws -> Email {
        switch emailProtocol {
        case .imap:
            guard let uid: UID = email.uid else {
                throw IMAPError.capabilityNotSupported("UID")
            }
            let client: IMAPClient = try await imapClient
            if let mailboxName: String = email.mailboxName {
                let status: IMAP.Mailbox.Status = try await client.examine(mailbox: IMAP.Mailbox.Name(mailboxName))
                if let expected: UIDValidity = email.uidValidity, let actual: UIDValidity = status.uidValidity, actual != expected {
                    throw IMAPError.unexpectedResponse("UIDVALIDITY of \(mailboxName) changed")
                }
            }
            let message: Message = try await client.fetch(uid: uid)
            return Email(message, mailboxName: email.mailboxName, uidValidity: email.uidValidity)
        case .jmap:
            throw AccountError.emailAddressNotSupported
        }
    }
}

/// Extends `Account` with mailbox operations on the account's incoming server, for IMAP and JMAP alike.
///
/// These run off the main actor with the account's shared client, and take and return only `Sendable` values, so
/// main-actor code such as `MailboxManager` can call them without handing a client across actors.
extension Account {
    /// Fetch every mailbox on the account's incoming server.
    ///
    /// - Parameter previous: Mailboxes from an earlier fetch. An IMAP mailbox with the same name keeps its `id`,
    ///   because IMAP has no stable mailbox identifiers of its own.
    /// - Throws: An error if connecting, signing in or listing fails.
    /// - Returns: The mailboxes, in the order the server listed them.
    public func mailboxes(previous: [Mailbox] = []) async throws -> [Mailbox] {
        switch emailProtocol {
        case .imap:
            let client: IMAPClient = try await imapClient
            let listed: [(IMAP.Mailbox, IMAP.Mailbox.Status?)] = try await client.list()
            let ids: [String: String] = Dictionary(previous.map { ($0.name, $0.id) }, uniquingKeysWith: { first, _ in first })
            return listed.map { Mailbox($0, id: ids[$0.0.path.name.description]) }  // Transfer ids from previous list
        case .jmap:
            let client: JMAPClient = try await jmapClient
            return try await client.mailboxes().map { Mailbox($0) }
        }
    }

    /// Searches messages in a mailbox on the server, returning at most 100 cached/envelope results.
    public func search(_ query: String, in mailbox: Mailbox) async throws -> [Email] {
        guard query.trimmingCharacters(in: .whitespacesAndNewlines).count >= 2 else { return [] }
        switch emailProtocol {
        case .imap:
            let client: IMAPClient = try await imapClient
            let status: IMAP.Mailbox.Status = try await client.select(mailbox: IMAP.Mailbox.Name(mailbox.name))
            let uids: [UID] = try await client.search(text: query)
            guard !uids.isEmpty, let set = IMAP.UIDSet(Array(uids.prefix(100))) else { return [] }
            let messages: MessageSet = try await client.fetch(uid: set, attributes: .header)
            return Self.emails(messages, mailboxName: mailbox.name, uidValidity: status.uidValidity)
        case .jmap:
            throw AccountError.emailAddressNotSupported
        }
    }

    /// Adds or removes flags on messages in a mailbox.
    ///
    /// - Parameters:
    ///   - flags: The unified flags to change.
    ///   - add: Whether to add the flags (`true`) or remove them (`false`).
    ///   - emails: The messages to change; they must carry a UID.
    ///   - mailbox: The mailbox containing the messages.
    /// - Throws: An error if signing in, selecting the mailbox, or storing the flags fails.
    public func setFlags(_ flags: Set<UnifiedFlag>, add: Bool, for emails: [Email], in mailbox: Mailbox) async throws {
        let uids: [UID] = emails.compactMap(\.uid)
        guard !uids.isEmpty else { return }

        switch emailProtocol {
        case .imap:
            let client: IMAPClient = try await imapClient
            _ = try await client.select(mailbox: IMAP.Mailbox.Name(mailbox.name))
            try await client.store(flags: flags.imapFlags, operation: add ? .add : .remove, for: uids)
        case .jmap:
            throw AccountError.emailAddressNotSupported
        }
    }

    /// Moves messages from one mailbox to another.
    ///
    /// IMAP uses `MOVE` when the server supports it and otherwise copies the messages, flags the originals
    /// `\Deleted`, and expunges them.
    ///
    /// - Parameters:
    ///   - emails: The messages to move; they must carry a UID.
    ///   - mailbox: The source mailbox.
    ///   - destination: The destination mailbox.
    public func move(_ emails: [Email], from mailbox: Mailbox, to destination: Mailbox) async throws {
        guard mailbox.name != destination.name else { return }
        let uids: [UID] = emails.compactMap(\.uid)
        guard !uids.isEmpty else { return }

        switch emailProtocol {
        case .imap:
            let client: IMAPClient = try await imapClient
            _ = try await client.select(mailbox: IMAP.Mailbox.Name(mailbox.name))
            do {
                try await client.move(uids: uids, to: IMAP.Mailbox.Name(destination.name))
            } catch {
                try await client.copy(uids: uids, to: IMAP.Mailbox.Name(destination.name))
                try await client.store(flags: [.deleted], operation: .add, for: uids)
                try await client.expunge()
            }
        case .jmap:
            throw AccountError.emailAddressNotSupported
        }
    }

    /// Permanently removes messages from a mailbox.
    public func delete(_ emails: [Email], in mailbox: Mailbox) async throws {
        let uids: [UID] = emails.compactMap(\.uid)
        guard !uids.isEmpty else { return }

        switch emailProtocol {
        case .imap:
            let client: IMAPClient = try await imapClient
            _ = try await client.select(mailbox: IMAP.Mailbox.Name(mailbox.name))
            try await client.store(flags: [.deleted], operation: .add, for: uids)
            try await client.expunge()
        case .jmap:
            throw AccountError.emailAddressNotSupported
        }
    }

    /// Adds or removes labels/keywords on messages in a mailbox.
    public func setLabels(_ labels: [MessageLabel], add: Bool, for emails: [Email], in mailbox: Mailbox) async throws {
        guard !labels.isEmpty else { return }
        let uids: [UID] = emails.compactMap(\.uid)
        guard !uids.isEmpty else { return }
        switch emailProtocol {
        case .imap:
            let client: IMAPClient = try await imapClient
            _ = try await client.select(mailbox: IMAP.Mailbox.Name(mailbox.name))
            if client.capabilities.contains(.gmailExtensions) {
                try await client.store(
                    gmailLabels: labels.map(\.gmailLabel),
                    operation: add ? .add : .remove,
                    for: uids
                )
            } else {
                let flags: [Flag] = labels.compactMap { Flag($0.rawToken) }
                guard flags.count == labels.count else {
                    throw AccountError.validation("This server doesn't accept that label name. Use letters, numbers, and simple punctuation without spaces.")
                }
                try await client.store(
                    flags: flags,
                    operation: add ? .add : .remove,
                    for: uids
                )
            }
        case .jmap:
            throw AccountError.emailAddressNotSupported
        }
    }

    /// Fetch the newest emails in a mailbox, newest first; for IMAP, up to ``visibleLimit`` (see ``emails(in:)``).
    ///
    /// - Parameter mailbox: The mailbox to fetch from.
    /// - Throws: An error if connecting, selecting the mailbox or fetching fails.
    /// - Returns: The mailbox's newest emails.
    public func emails(inMailbox mailbox: Mailbox) async throws -> [Email] {
        switch emailProtocol {
        case .imap:
            return try await emails(in: mailbox)
        case .jmap:
            let client: JMAPClient = try await jmapClient
            return try await client.emails(in: JMAP.Mailbox(name: mailbox.name, id: mailbox.id)).map { Email($0) }
        }
    }

    /// Create a mailbox with the given name.
    ///
    /// - Parameter name: The full name of the new mailbox.
    /// - Throws: An error if the server refuses or the request fails.
    public func createMailbox(_ name: String, parentID: String? = nil) async throws {
        switch emailProtocol {
        case .imap:
            try await imapClient.create(mailbox: IMAP.Mailbox.Name(name))
        case .jmap:
            try await jmapClient.create(mailbox: JMAP.Mailbox(name: name, parentID: parentID))
        }
    }

    /// Rename a mailbox.
    ///
    /// - Parameters:
    ///   - mailbox: The mailbox to rename.
    ///   - name: Its new full name.
    /// - Throws: An error if the server refuses or the request fails.
    public func rename(_ mailbox: Mailbox, to name: String) async throws {
        switch emailProtocol {
        case .imap:
            try await imapClient.rename(mailbox: IMAP.Mailbox.Name(mailbox.name), to: IMAP.Mailbox.Name(name))
        case .jmap:
            try await jmapClient.update(
                mailbox: JMAP.Mailbox(name: name, parentID: mailbox.parentID, isSubscribed: mailbox.isSubscribed, id: mailbox.id))
        }
    }

    /// Delete a mailbox.
    ///
    /// - Parameter mailbox: The mailbox to delete.
    /// - Throws: An error if the server refuses or the request fails.
    public func delete(_ mailbox: Mailbox) async throws {
        switch emailProtocol {
        case .imap:
            try await imapClient.delete(mailbox: IMAP.Mailbox.Name(mailbox.name))
        case .jmap:
            try await jmapClient.destroy(mailbox: JMAP.Mailbox(name: mailbox.name, id: mailbox.id))
        }
    }

    /// Subscribe to a mailbox, or unsubscribe from it.
    ///
    /// - Parameters:
    ///   - mailbox: The mailbox to change.
    ///   - isSubscribed: Whether the account should be subscribed to it.
    /// - Throws: An error if the server refuses or the request fails.
    public func setSubscribed(_ mailbox: Mailbox, _ isSubscribed: Bool) async throws {
        switch emailProtocol {
        case .imap:
            let client: IMAPClient = try await imapClient
            if isSubscribed {
                try await client.subscribe(mailbox: IMAP.Mailbox.Name(mailbox.name))
            } else {
                try await client.unsubscribe(mailbox: IMAP.Mailbox.Name(mailbox.name))
            }
        case .jmap:
            try await jmapClient.update(
                mailbox: JMAP.Mailbox(name: mailbox.name, parentID: mailbox.parentID, isSubscribed: isSubscribed, id: mailbox.id))
        }
    }
}

/// Private extension providing DNS-based checks for fastmail domains.
private extension EmailAddress {
    /// Checks asynchronously whether the email address is a Fastmail address by querying MX records.
    ///
    /// - Throws: An error if DNS query fails.
    /// - Returns: `true` if the email address domain's MX records indicate Fastmail, otherwise `false`.
    var isFastmail: Bool {
        get async throws {
            let records: [MXRecord] = try await DNSResolver.queryMX(value)
            for record in records {
                guard record.host.hasSuffix("messagingengine.com") else { continue }
                return true
            }
            return false
        }
    }
}
