// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Account
import SwiftUI
import Core

/// A container view for composing or editing an email message.
struct ComposeView: View {
    @Environment(SessionManager.self) private var session: SessionManager
    @Environment(AccountManager.self) private var accountManager: AccountManager
    @Environment(\.dismiss) private var dismiss: DismissAction
    @Environment(\.scenePhase) private var scenePhase
    @Environment(NetworkMonitor.self) private var networkMonitor: NetworkMonitor

    /// The optional email to edit. When nil, a new draft is composed.
    @State private var email: Email?
    @State private var draft: EmailDraft
    @State private var draftID: UUID?
    @State private var isSending: Bool = false
    @State private var didSend: Bool = false
    @State private var isReady: Bool = false
    @State private var failure: Failure?

    init(email: Email? = nil, draftID: UUID? = nil, initialDraft: EmailDraft? = nil) {
        self.email = email
        self.draftID = draftID
        if let initialDraft {
            _draft = State(initialValue: initialDraft)
        } else {
            _draft = State(initialValue: email.map { EmailDraft($0) } ?? EmailDraft())
        }
    }

    /// Picks the selected account and its address when the view opens.
    private func prepareDraft() {
        if let draftID,
            let accountID = session.selectedAccount?.id ?? accountManager.allAccounts.first?.id,
            let stored = try? session.loadDraft(id: draftID, accountID: accountID)
        {
            draft = stored.draft
            self.draftID = stored.draftID ?? draftID
            isReady = true
            return
        }
        guard draft.accountID == nil || accountManager.account(for: draft.accountID ?? UUID()) == nil else {
            isReady = true
            return
        }
        let account = session.selectedAccount ?? accountManager.allAccounts.first
        draft.accountID = account?.id
        if draft.from.value.isEmpty, let address = account?.emailAddress {
            draft.from = address
        }
        isReady = true
    }

    /// Saves the draft locally and, when requested, tries to update the server copy.
    private func saveLocalDraft(sync: Bool) {
        guard isReady, draft.accountID != nil else { return }
        guard draftID != nil || draft.hasContent || email != nil else { return }
        do {
            let id = try session.saveDraft(draft, id: draftID)
            draftID = id
            draft.draftID = id
            if sync, let accountID = draft.accountID {
                Task {
                    try? await session.syncDraftToServer(id: id, accountID: accountID)
                }
            }
        } catch {
            failure = Failure(error, title: "Couldn't save the draft")
        }
    }

    private func send() {
        guard !isSending else { return }
        guard let accountID = draft.accountID, let account = accountManager.account(for: accountID) else {
            failure = Failure(AccountError.session(.noMailboxExists), title: "Couldn't send the message")
            return
        }
        if draft.from.value.isEmpty, let address = account.emailAddress {
            draft.from = address
        }
        saveLocalDraft(sync: false)
        let sendingDraft: EmailDraft = draft
        let sendingDraftID: UUID? = draftID
        isSending = true
        Task {
            defer { isSending = false }
            do {
                let queued: Bool = try await session.sendOrQueue(
                    sendingDraft,
                    accountID: accountID,
                    forceQueue: !networkMonitor.isConnected
                )
                if !queued, let sendingDraftID {
                    try? await session.deleteDraft(id: sendingDraftID, accountID: accountID)
                }
                didSend = true
                dismiss()
            } catch {
                saveLocalDraft(sync: false)
                failure = Failure(error, title: "Couldn't send the message")
            }
        }
    }

    var body: some View {
        EmailBodyView(draft: $draft)
            .toolbar {
                ToolbarItem(placement: .trailing) {
                    Button(action: send) {
                        if isSending {
                            ProgressView()
                        } else {
                            Image(systemName: "paperplane")
                                .foregroundStyle(.foreground)
                        }
                    }
                    .disabled(isSending || draft.recipients.isEmpty)
                }
            }
            .onAppear {
                prepareDraft()
                if email != nil || draft.hasContent {
                    saveLocalDraft(sync: true)
                }
            }
            .task(id: draft) {
                guard isReady else { return }
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                saveLocalDraft(sync: true)
            }
            .onChange(of: scenePhase) {
                if scenePhase == .background || scenePhase == .inactive {
                    saveLocalDraft(sync: true)
                }
            }
            .onDisappear {
                if !didSend {
                    saveLocalDraft(sync: true)
                }
            }
            .errorAlert($failure)
    }
}

/// Loads a server Drafts message and opens it in the editor as a synced local draft.
struct ServerDraftComposeLoader: View {
    @Environment(SessionManager.self) private var session: SessionManager
    let email: Email
    let accountID: UUID
    @State private var draftID: UUID?
    @State private var failure: Failure?

    private func prepare() async {
        let mailboxName: String = email.mailboxName
            ?? session.mailboxManagers.first(where: { $0.account.id == accountID })?.mailbox("Drafts")?.name
            ?? "Drafts"
        if let existing = (try? session.draftManager.listDrafts(accountID: accountID))?.first(where: { stored in
            let record = stored.record
            if let serverUID = record.serverUID, let uid = email.uid?.rawValue,
                record.serverMailbox == mailboxName, serverUID == uid
            {
                if let validity = record.uidValidity, let emailValidity = email.uidValidity.map({ UInt32($0) }) {
                    return validity == emailValidity
                }
                return true
            }
            if let messageID = record.serverMessageID, email.messageID.contains(messageID) {
                return true
            }
            return false
        }) {
            draftID = existing.draftID
            return
        }

        var full: Email = email
        if email.body == nil, let uid = email.uid {
            full = (try? await session.emailWithBody(for: uid, accountID: accountID, mailboxName: mailboxName)) ?? email
        }
        do {
            let draft = EmailDraft(existingDraft: full, accountID: accountID)
            let id = try session.saveDraft(draft, accountID: accountID)
            try session.draftManager.updateSyncState(
                id: id,
                accountID: accountID,
                syncState: .synced,
                serverMailbox: mailboxName,
                serverUID: email.uid?.rawValue,
                uidValidity: email.uidValidity.map { UInt32($0) },
                serverMessageID: email.messageID.first,
                lastError: nil
            )
            draftID = id
        } catch {
            failure = Failure(error, title: "Couldn't open the draft")
        }
    }

    var body: some View {
        Group {
            if let draftID {
                ComposeView(draftID: draftID)
            } else if let failure {
                ContentUnavailableView(failure.title, systemImage: "exclamationmark.triangle", description: Text(failure.message))
            } else {
                ProgressView()
            }
        }
        .task { await prepare() }
    }
}

/// Extends `ToolbarItemPlacement` to modify the default positioning for toolar items.
private extension ToolbarItemPlacement {
    static var trailing: Self {
        #if os(iOS)
        .topBarTrailing
        #else
        .automatic
        #endif
    }
}
