// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Foundation

/// Which cached mailboxes a search covers.
public enum SearchScope: String, CaseIterable, Hashable, Identifiable, Sendable {
    case currentMailbox
    case account
    case allAccounts

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .currentMailbox: "Current mailbox"
        case .account: "This account"
        case .allAccounts: "All accounts"
        }
    }
}

public enum SearchSource: String, Sendable {
    case local
    case server
}

/// One search hit, resolved against the local cache.
public struct SearchResult: Identifiable, Sendable {
    public let accountID: UUID
    public let mailboxName: String
    public let emailID: String
    public let email: Email
    public let snippet: String
    public let rank: Double
    public let source: SearchSource

    public var id: String { "\(accountID.uuidString):\(mailboxName):\(emailID)" }
}
