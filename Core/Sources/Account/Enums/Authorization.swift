// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Foundation

/// Represents an authorization credential for a user, either basic authentication or OAuth.
public enum Authorization: CustomStringConvertible, Equatable, Sendable {
    /// Basic authorization with username and password.
    case basic(user: String, password: String)
    /// OAuth authorization with access and refresh tokens.
    case oauth(user: String, token: Token, refresh: Token)
    /// No authorization.
    case none

    /// The associated username for this authorization.
    public var user: String {
        switch self {
        case .basic(let user, _), .oauth(let user, _, _): user
        case .none: ""
        }
    }

    /// Formatted value for use in a URLRequest Authorization header.
    public var value: String {
        switch self {
        case .basic: "Basic \(password)"
        case .oauth: "Bearer \(password)"
        case .none: ""
        }
    }

    /// Encoded credential string for secure storage.
    public var password: String {
        switch self {
        case .basic(let user, let password):
            if password.contains(":") {
                // Use an unambiguous form so a password containing the legacy separator round-trips.
                return "basic\u{0}\(user)\u{0}\(password)".data(using: .utf8)!.base64EncodedString()
            }
            return "\(user):\(password)".data(using: .utf8)!.base64EncodedString()
        case .oauth(_, let token, let refreshToken):
            return "\(token):\(token.tokenExpiration?.timeIntervalSince1970, default: "0"):\(refreshToken)"
                .data(using: .utf8)!
                .base64EncodedString()
        case .none:
            return ""
        }
    }

    /// Whether this authorization is considered expired.
    public var isExpired: Bool {
        switch self {
        case .basic(_, _): false
        case .oauth(_, let token, _): token.isExpired
        case .none: true
        }
    }

    /// The refresh token value, if present.
    public var refreshToken: String? {
        switch self {
        case .oauth(_, _, let refreshToken): refreshToken.value
        case .basic, .none: nil
        }
    }

    /// Initializes an OAuth authorization from a refresh-token exchange.
    ///
    /// Uses the response's refresh token when it has one, and `refreshToken` otherwise. A server that issues a new
    /// refresh token can revoke the old one, so "the client MUST discard the old refresh token and replace it with the
    /// new refresh token" ([RFC 6749, section 6](https://www.rfc-editor.org/rfc/rfc6749#section-6)).
    ///
    /// - Parameters:
    ///   - user: The username used for authorization.
    ///   - response: The token endpoint's response to the refresh request.
    ///   - refreshToken: The refresh token sent in the request.
    ///   - date: The time the response arrived, from which the access token's lifetime is counted.
    init(user: String, response: TokenResponse, refreshToken: String, date: Date = Date()) {
        self = .oauth(
            user: user,
            token: .bearer(response.accessToken, response.expiration(from: date)),
            refresh: .refresh(response.refreshToken ?? refreshToken)
        )
    }

    /// Initializes an Authorization from a username and password string, decoding as needed.
    ///
    /// - Parameters:
    ///   - user: The username used for authorization.
    ///   - password: The password used for authorization.
    init(user: String, password: String?) {
        let password: String = password ?? ""
        guard !user.isEmpty,
            let data: Data = Data(base64Encoded: password),
            let decoded: String = String(data: data, encoding: .utf8)
        else {
            self = .none
            return
        }

        if decoded.hasPrefix("basic\u{0}") {
            let components: [String] = decoded.components(separatedBy: "\u{0}")
            if components.count == 3 {
                self = .basic(user: user, password: components[2])
                return
            }
        }

        guard let colon: String.Index = decoded.firstIndex(of: ":") else {
            self = .none
            return
        }
        let storedToken: String = String(decoded[..<colon])
        let remainder: String = String(decoded[decoded.index(after: colon)...])

        if let separator: String.Index = remainder.firstIndex(of: ":") {
            let expirationText: String = String(remainder[..<separator])
            let refreshToken: String = String(remainder[remainder.index(after: separator)...])
            if Double(expirationText) != nil {
                let expDate: Date = Date(timeIntervalSince1970: TimeInterval(expirationText) ?? 0)
                self = .oauth(user: user, token: .bearer(storedToken, expDate), refresh: .refresh(refreshToken))
                return
            }
        }

        self = .basic(user: user, password: remainder)
    }

    /// Required for `CustomStringConvertible` conformance.
    ///
    /// Deliberately omits passwords and OAuth tokens so credentials aren't leaked in logs or error messages.
    public var description: String {
        switch self {
        case .basic(let user, _): "Basic authorization for \(user)"
        case .oauth(let user, _, _): "OAuth authorization for \(user)"
        case .none: "No authorization"
        }
    }
}
