// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Account
import SwiftUI

struct GeneralSettingsView: View {
    @Environment(AccountManager.self) private var accountManager: AccountManager
    @Environment(SessionManager.self) private var session: SessionManager
    @Environment(\.openURL) private var openURL: OpenURLAction
    @State private var failure: Failure?
    @State private var showAddAccount: Bool = false
    @State private var offlineAccounts: [UUID: Bool] = [:]
    @State private var editingAccount: Account?
    @State private var pendingRemoval: Account?

    var body: some View {
        NavigationStack {
            List {
                Section("General Settings") {

                }
                Section("accounts_heading") {
                    ForEach(accountManager.allAccounts) { account in
                        HStack {
                            Text(account.name)
                            Spacer()
                            Menu {
                                Button("Edit account") {
                                    editingAccount = account
                                }
                                Button("Sign out") {
                                    var updated = account
                                    updated.authorization = .none
                                    do {
                                        try accountManager.set(updated)
                                    } catch {
                                        failure = Failure(error, title: "Couldn't sign out")
                                    }
                                }
                                Divider()
                                Toggle("Keep messages offline", isOn: Binding(
                                    get: { offlineAccounts[account.id] ?? session.keepMessagesOffline(accountID: account.id) },
                                    set: { value in
                                        offlineAccounts[account.id] = value
                                        do {
                                            try session.setKeepMessagesOffline(value, accountID: account.id)
                                        } catch {
                                            failure = Failure(error, title: "Couldn't update offline settings")
                                        }
                                    }
                                ))
                                Button("Clear cached messages") {
                                    do {
                                        try session.clearCachedMessages(accountID: account.id)
                                    } catch {
                                        failure = Failure(error, title: "Couldn't clear cached messages")
                                    }
                                }
                                Divider()
                                Button("Remove account", role: .destructive) {
                                    pendingRemoval = account
                                }
                            } label: {
                                Label("options_button", systemImage: "ellipsis")
                                    .labelStyle(.iconOnly)
                                    .foregroundStyle(.black)
                            }.compositingGroup()

                        }
                    }
                    Button {
                        showAddAccount = true
                    } label: {
                        Label("Add Account", systemImage: "plus")
                    }
                }
                Section("Miscellaneous") {
                    #if DEBUG
                    NavigationLink("Feature Flags", destination: FeatureFlagDebugView())
                    #endif
                    Button(
                        "donation_support",
                        action: {
                            guard let url = URL(string: "https://www.thunderbird.net/en-US/donate/") else { return }
                            openURL(url)
                        })
                }
            }
        }
        .navigationTitle("settings_header")
        .sheet(isPresented: $showAddAccount) {
            AccountView(isPresented: $showAddAccount)
        }
        .sheet(item: $editingAccount) { account in
            AccountView(
                account,
                isPresented: Binding(
                    get: { editingAccount != nil },
                    set: { if !$0 { editingAccount = nil } }
                )
            )
        }
        .confirmationDialog(
            "Remove account?",
            isPresented: Binding(
                get: { pendingRemoval != nil },
                set: { if !$0 { pendingRemoval = nil } }
            ),
            presenting: pendingRemoval
        ) { account in
            Button("Remove account", role: .destructive) {
                do {
                    try accountManager.delete(account)
                } catch {
                    failure = Failure(error, title: "Couldn't remove the account")
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { account in
            Text("Remove \(account.name) and all of its cached messages and drafts from this device?")
        }
        .errorAlert($failure)
    }
}
