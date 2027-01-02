// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Foundation
import IMAP

/// Protocol-neutral account capabilities that views and managers can check before exposing an action.
public enum AccountFeature: String, CaseIterable, CustomStringConvertible, Sendable {
    case move
    case search
    case keywords
    case gmailLabels
    case condStore
    case uidPlus
    case idle
    case append
    case draftsAppend

    public var description: String { rawValue }
}

extension Account {
    /// Whether the account's currently connected protocol supports a feature.
    ///
    /// JMAP features remain explicitly unsupported until the JMAP adapters are complete.
    public func supports(_ feature: AccountFeature) async -> Bool {
        switch emailProtocol {
        case .jmap:
            return false
        case .imap:
            guard let client: IMAPClient = try? await imapClient else { return false }
            switch feature {
            case .move: return client.capabilities.contains(Capability(rawValue: "MOVE")!)
            case .search, .append, .draftsAppend: return true
            case .keywords: return true
            case .gmailLabels: return client.capabilities.contains(.gmailExtensions)
            case .condStore: return client.capabilities.contains(.condStore)
            case .uidPlus: return client.capabilities.contains(.uidPlus)
            case .idle: return client.capabilities.contains(.idle)
            }
        }
    }
}

extension Mailbox.Rights {
    /// Whether the mailbox permits creating a child folder.
    public var supportsChildCreation: Bool { mayCreateChild }
    /// Whether the folder may be renamed/edited.
    public var supportsRename: Bool { mayRename }
    /// Whether the folder may be deleted.
    public var supportsDelete: Bool { mayDelete }
}

extension Mailbox {
    /// Whether this is INBOX or a standard role folder whose destructive actions should be hidden.
    public var isSystemFolder: Bool {
        role != nil || name.caseInsensitiveCompare("INBOX") == .orderedSame
    }
    public var canCreateSubfolder: Bool { !isSystemFolder && rights.mayCreateChild }
    public var canRename: Bool { !isSystemFolder && rights.mayRename }
    public var canDelete: Bool { !isSystemFolder && rights.mayDelete }
    public var canChangeSubscription: Bool { name.caseInsensitiveCompare("INBOX") != .orderedSame }
}
