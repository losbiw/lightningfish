// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import BoltUI
import Core
import SwiftUI

/// Edit an account's name, email address, protocol, servers and sign-in, then test or save it.
///
/// Editing a server replaces the account's servers: IMAP and SMTP together, or the JMAP server alone, depending on which one changed.
struct AccountEditView: View {
    /// - Parameters:
    ///   - account: Account to edit; updated as the fields change.
    ///   - path: Navigation path. Accepted for consistency with the other setup screens; not used.
    ///   - isPresented: Binding to the presenting sheet; set to `false` when the account is saved.
    init(
        _ account: Binding<Account>,
        // TODO: Remove the unused `path` parameter and update the callers.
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
    @State private var isTesting: Bool = false
    @State private var failure: Failure?

    /// Last sign-in error.
    @State private var error: Error?

    private var emailValueBinding: Binding<String> {
        Binding(
            get: { account.emailAddress?.value ?? "" },
            set: { value in
                account.identities = [EmailAddress(value, label: account.emailAddress?.label)]
            }
        )
    }

    private var emailLabelBinding: Binding<String> {
        Binding(
            get: { account.emailAddress?.label ?? "" },
            set: { label in
                account.identities = [EmailAddress(account.emailAddress?.value ?? "", label: label)]
            }
        )
    }

    private func serverBinding(_ protocolType: ServerProtocol, fallback: Server) -> Binding<Server> {
        Binding(
            get: { account.server(protocolType) ?? fallback },
            set: { server in
                if let index = account.servers.firstIndex(where: { $0.serverProtocol == protocolType }) {
                    account.servers[index] = server
                } else {
                    account.servers.append(server)
                }
            }
        )
    }

    private var imapServerBinding: Binding<Server> {
        serverBinding(.imap, fallback: Server(.imap, connectionSecurity: .tls))
    }

    private var smtpServerBinding: Binding<Server> {
        serverBinding(.smtp, fallback: Server(.smtp, connectionSecurity: .startTLS))
    }

    /// Save the account and dismiss the sheet.
    private func save() {
        do {
            try accountManager.set(account)
            isPresented = false
        } catch {
            failure = Failure(error, title: "Couldn't save the account")
        }
    }

    /// Show ``AccountTestView`` for the account.
    private func test() {
        isTesting = true
    }

    // MARK: View
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: .spacing()) {
                TextField("", text: $account.name)
                    .formInput("account_server_settings_name_label")
                    .autoFormattingDisabled()
                TextField("your.email@example.com", text: emailValueBinding)
                    .formInput("account_server_settings_email_value_label")
                    .autoFormattingDisabled()
                TextField("Pat Example", text: emailLabelBinding)
                    .formInput("account_server_settings_email_label_label")
                    .autoFormattingDisabled()
                VStack(spacing: .spacing()) {
                    // JMAP setup is hidden until JMAP support is complete; the app sets up IMAP and SMTP accounts.
                    ServerEditView(imapServerBinding)
                    ServerEditView(smtpServerBinding)
                }
                .padding(.top, density: .compact)
                .padding(.horizontal, density: .compact)
                .padding(.bottom, density: .default)
                .background {
                    RoundedRectangle(cornerRadius: 24.0)
                        .stroke(.gray.opacity(0.5))
                }
                .padding(.top, density: .compact)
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
        .navigationTitle("edit_account_header")
        .toolbar {
            AccountTestButton { test() }
            AccountSaveButton { save() }
                .buttonStyle(.borderedProminent)
        }
        .sheet(isPresented: $isTesting) {
            AccountTestView(account)
                .presentationDragIndicator(.visible)
        }
        .errorAlert($failure)
        .onAppear {
            if account.server(.imap) == nil {
                account.servers.append(Server(.imap, connectionSecurity: .tls))
            }
            if account.server(.smtp) == nil {
                account.servers.append(Server(.smtp, connectionSecurity: .startTLS))
            }
            if account.name.isEmpty, let address = account.emailAddress?.value {
                account.name = address
            }
        }
    }
}

#Preview("Account Edit View") {
    @Previewable @State var account: Account = Account("Pat Example <example@gmail.com>")
    @Previewable @State var path: NavigationPath = NavigationPath()
    let store = try! LocalStore()
    let accountManager: AccountManager = AccountManager(store: store)

    NavigationStack(path: $path) {
        AccountEditView($account, path: $path)
            .environment(accountManager)
    }
}

/// Segmented picker for choosing between IMAP and JMAP.
struct EmailProtocolPicker: View {
    /// - Parameter emailProtocol: The selected protocol.
    init(_ emailProtocol: Binding<Account.EmailProtocol>) {
        _emailProtocol = emailProtocol
    }

    @Binding private var emailProtocol: Account.EmailProtocol

    // MARK: View
    var body: some View {
        Picker("account_server_settings_protocol_type_label", selection: $emailProtocol) {
            // JMAP setup is hidden until JMAP support is complete; the app sets up IMAP and SMTP accounts.
            ForEach(Account.EmailProtocol.allCases.filter { $0 == .imap }, id: \.self) {
                Text($0.description)
            }
        }
        .pickerStyle(.segmented)
    }
}

#Preview("Email Protocol Picker") {
    @Previewable @State var emailProtocol: Account.EmailProtocol = .imap

    EmailProtocolPicker($emailProtocol)
        .padding()
}

/// Fields for a server's host name, port and connection security.
struct ServerEditView: View {
    /// - Parameter server: Server to edit.
    init(_ server: Binding<Server>) {
        _server = server
    }

    @Binding private var server: Server

    /// Section heading: incoming for IMAP, outgoing for SMTP, or a generic server label otherwise.
    private var label: LocalizedStringKey {
        switch server.serverProtocol {
        case .imap: "account_incoming_server_label"
        case .smtp: "account_outgoing_server_label"
        default: "account_server_settings_server_label"
        }
    }

    // MARK: View
    var body: some View {
        VStack(alignment: .leading, spacing: .spacing(.compact)) {
            Text(label)
                .font(.headline)
            HStack {
                TextField(server.titleKey, text: $server.hostname)
                    .formInput("account_server_settings_host_label")
                    .autoFormattingDisabled()
                Spacer()
                TextField("\(server.serverProtocol.defaultPort)", value: $server.port, format: .number)
                    .multilineTextAlignment(.center)
                    .formInput("account_server_settings_port_label")
                    .autoFormattingDisabled()
                    .frame(maxWidth: 72.0)
            }
            ConnectionSecurityView(
                $server.connectionSecurity,
                options: server.serverProtocol == .imap ? [.tls, .none] : Server.ConnectionSecurity.allCases
            )
        }
    }
}

#Preview("Server Edit View") {
    @Previewable @State var server: Server = Server(.imap, connectionSecurity: .tls, hostname: "imap.example.com")

    ServerEditView($server)
        .onChange(of: server, initial: true) {
            print(server)
        }
        .padding()
}

/// Extends `Server` with placeholder text for its edit fields.
private extension Server {
    /// Example host name for the server's protocol, like `imap.example.com`, used as the host field's placeholder.
    var titleKey: String {
        "\(serverProtocol.description.lowercased()).example.com"
    }
}

/// Picker for a server's connection security.
struct ConnectionSecurityView: View {
    /// - Parameters:
    ///   - connectionSecurity: The selected connection security.
    ///   - options: The security modes offered. IMAP currently only supports implicit TLS or no encryption.
    init(
        _ connectionSecurity: Binding<Server.ConnectionSecurity>,
        options: [Server.ConnectionSecurity] = Server.ConnectionSecurity.allCases
    ) {
        _connectionSecurity = connectionSecurity
        self.options = options
    }

    @Binding private var connectionSecurity: Server.ConnectionSecurity
    private let options: [Server.ConnectionSecurity]

    // MARK: View
    var body: some View {
        Picker("account_server_settings_security_label", selection: $connectionSecurity) {
            ForEach(options, id: \.self) {
                Text($0.description.capitalized(.sentence))
            }
        }
        .formInput("account_server_settings_security_label", layout: .horizontal)
    }
}

#Preview("Connection Security View") {
    @Previewable @State var connectionSecurity: Server.ConnectionSecurity = .tls

    ConnectionSecurityView($connectionSecurity)
        .onChange(of: connectionSecurity, initial: true) {
            print(connectionSecurity)
        }
        .padding()
}
