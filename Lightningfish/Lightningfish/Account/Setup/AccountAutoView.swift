// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import BoltUI
import Core
import SwiftUI

/// Review the settings autoconfiguration found, sign in, then test or save the account.
///
/// The app currently sets up IMAP and SMTP accounts only. Pull to refresh repeats the lookup. JMAP support is kept in the
/// core library for later but isn't offered during setup.
struct AccountAutoView: View {
    /// - Parameters:
    ///   - account: Autoconfigured account. The lookup is repeated when the view appears, and the result replaces it.
    ///   - path: Navigation path, used to open ``AccountEditView`` for either configuration.
    ///   - isPresented: Binding to the presenting sheet; set to `false` when the account is saved.
    init(
        _ account: Binding<Account>,
        path: Binding<NavigationPath> = .constant(NavigationPath()),
        isPresented: Binding<Bool> = .constant(false)
    ) {
        _isPresented = isPresented
        _account = account
        _path = path
    }

    @Environment(AccountManager.self) private var accountManager: AccountManager
    @Binding private var isPresented: Bool
    @Binding private var account: Account
    @Binding private var path: NavigationPath
    @State private var isRefreshing: Bool = false
    @State private var hasLoaded: Bool = false
    @State private var isTesting: Bool = false
    @State private var failure: Failure?
    /// Last sign-in error.
    @State private var error: Error?

    /// Repeat the autoconfiguration. Errors are shown on the account manager.
    private func refresh() async {
        isRefreshing = true
        do {
            let authenticationType: AuthenticationType = account.authenticationType
            var refreshed: Account = try await account.autoconfigured()
            if authenticationType != .none {
                refreshed.authenticationType = authenticationType
            }
            account = refreshed
        } catch {
            failure = Failure(error, title: "Couldn't look up the mail server settings")
        }
        isRefreshing = false
    }

    /// Save the selected configuration and dismiss the sheet.
    private func save() {
        do {
            try accountManager.set(account)
            isPresented = false
        } catch {
            failure = Failure(error, title: "Couldn't save the account")
        }
    }

    /// Show ``AccountTestView`` for the selected configuration.
    private func test() {
        isTesting = true
    }

    // MARK: View
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: .spacing()) {
                Text(account.emailAddress?.description ?? "")
                    .bold()
                ConfigurationView(account) {
                    path.append(AccountDestination.edit)
                }
                AuthorizationView($account, error: $error)
                    .padding(.vertical, density: .compact)
                Divider()
                HStack {
                    Spacer()
                    AccountTestButton { test() }
                        .buttonStyle(.bordered)
                    AccountSaveButton { save() }
                        .buttonStyle(.borderedProminent)
                        .labelStyle(.titleOnly)
                }
            }
            .padding(density: .default)
        }
        .navigationTitle("auto_account_header")
        .toolbar {
            AccountTestButton { test() }
            AccountSaveButton { save() }
                .buttonStyle(.borderedProminent)
        }
        .sheet(isPresented: $isTesting) {
            AccountTestView(account)
                .presentationDragIndicator(.visible)
        }
        .refreshable(action: {
            await refresh()
        })
        .task {
            guard !hasLoaded else { return }
            await refresh()
            hasLoaded = true
        }
        .errorAlert($failure)
    }
}

#Preview("Account Auto View") {
    @Previewable @State var account: Account = Account("Pat Example <example@fastmail.com>")
    @Previewable @State var path: NavigationPath = NavigationPath()
    let store = try! LocalStore()
    let accountManager: AccountManager = AccountManager(store: store)

    NavigationStack(path: $path) {
        AccountAutoView($account, path: $path)
            .environment(accountManager)
    }
}

/// Summary of an account's protocol, servers and connection security, with a link to edit it.
struct ConfigurationView: View {
    /// Account whose configuration is shown.
    let account: Account

    /// - Parameters:
    ///   - account: Account to summarize.
    ///   - action: Called when the edit link is tapped.
    init(_ account: Account, action: @escaping @MainActor () -> Void = {}) {
        self.account = account
        self.action = action
    }

    private let action: () -> Void

    // MARK: View
    var body: some View {
        VStack(alignment: .leading) {
            Text(account.emailProtocol.titleKey)
                .font(.headline)
            ForEach(account.servers) { server in
                Text("\(server.hostname):\(server.port)")
                    .font(.subheadline)
                    .monospaced()
            }
            Text(account.servers.first?.connectionSecurity.description ?? "")
                .font(.subheadline)
            Button(action: action) {
                Text("account_server_edit_configuration")
                    .font(.caption)
            }
            .padding(.top, density: .compact)
        }
    }
}

#Preview("Configuration View") {
    @Previewable @State var account: Account = Account("example@thunderbird.net")

    ConfigurationView(account)
        .padding()
}

/// Extends `Account.EmailProtocol` with localized titles for display.
private extension Account.EmailProtocol {
    /// Localization key for the protocol's name.
    var titleKey: LocalizedStringKey {
        switch self {
        case .imap: "imap"
        case .jmap: "jmap"
        }
    }
}
