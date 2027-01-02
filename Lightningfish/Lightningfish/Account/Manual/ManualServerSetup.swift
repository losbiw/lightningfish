// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Account
import Autoconfiguration
import Foundation
import SwiftUI

/// Manual setup step for entering server host names, ports, authentication and security, then saving the account.
///
/// IMAP takes incoming and outgoing servers. Empty ports fall back to the protocol's default port, and the security
/// picker offers STARTTLS, SSL/TLS and no encryption. The form is validated before saving.
struct ManualServerSetup: View {
    /// - Parameter loginDetails: Shared setup state. Starts from its in-progress account if there is one, otherwise from a new account for the entered email address.
    init(_ loginDetails: LoginDetails) {
        let tempAccount = loginDetails.inProgressAccount ?? Account(loginDetails.enteredEmail)
        self.account = tempAccount
        self.manualConfig = loginDetails.inProgressAccount != nil
        self.incomingServer = tempAccount.incomingServer?.clone() ?? Server(.imap, connectionSecurity: .tls)
        self.outgoingServer = tempAccount.outgoingServer?.clone() ?? Server(.smtp, connectionSecurity: .startTLS)
        self.incomingHostname = tempAccount.incomingServer?.hostname ?? ""
        self.incomingPort = tempAccount.incomingServer?.port ?? Server(.imap).port
        self.outGoingHostname = tempAccount.outgoingServer?.hostname ?? ""
        self.outGoingPort = tempAccount.outgoingServer?.port ?? Server(.smtp).port
        let incoming = tempAccount.incomingServer?.connectionSecurity ?? .tls
        self.incomingSecurity = incoming == .startTLS ? .tls : incoming
        self.outgoingSecurity = tempAccount.outgoingServer?.connectionSecurity ?? .startTLS
    }

    @Environment(AccountManager.self) private var accountManager: AccountManager
    @Environment(LoginDetails.self) private var loginDetails: LoginDetails
    @State private var incomingServer: Server
    @State private var outgoingServer: Server
    @State private var incomingHostname: String
    @State private var incomingPort: Int?
    @State private var outGoingHostname: String
    @State private var outGoingPort: Int?
    @State private var incomingSecurity: Server.ConnectionSecurity
    @State private var outgoingSecurity: Server.ConnectionSecurity
    /// Whether an autoconfigured account is being edited.
    @State private var manualConfig: Bool
    @State private var account: Account
    @State private var error: Error?
    @State private var failure: Failure?

    /// Validates the entered settings and saves the account.
    private func save() {
        do {
            guard let address = account.emailAddress, address.isEmailAddress else {
                throw AccountError.validation("Enter a valid email address.")
            }
            let incomingHost = incomingHostname.trimmingCharacters(in: .whitespacesAndNewlines)
            let outgoingHost = outGoingHostname.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !incomingHost.isEmpty else {
                throw AccountError.validation("Enter an incoming server host name.")
            }
            guard !outgoingHost.isEmpty else {
                throw AccountError.validation("Enter an outgoing server host name.")
            }
            let incomingPortValue = incomingPort ?? Server(.imap).port
            let outgoingPortValue = outGoingPort ?? Server(.smtp).port
            guard (1...65535).contains(incomingPortValue) else {
                throw AccountError.validation("Enter a valid incoming server port.")
            }
            guard (1...65535).contains(outgoingPortValue) else {
                throw AccountError.validation("Enter a valid outgoing server port.")
            }
            guard incomingSecurity != .startTLS else {
                throw AccountError.validation("IMAP currently supports SSL/TLS or no encryption, not STARTTLS.")
            }

            incomingServer.hostname = incomingHost
            incomingServer.port = incomingPortValue
            incomingServer.connectionSecurity = incomingSecurity
            if incomingServer.username.isEmpty {
                incomingServer.username = address.value
            }
            outgoingServer.hostname = outgoingHost
            outgoingServer.port = outgoingPortValue
            outgoingServer.connectionSecurity = outgoingSecurity
            if outgoingServer.username.isEmpty {
                outgoingServer.username = address.value
            }
            account.servers = [incomingServer, outgoingServer]
            if account.name.isEmpty {
                account.name = address.value
            }
            try accountManager.set(account)
        } catch {
            failure = Failure(error, title: "Couldn't save the account")
        }
    }

    // MARK: View
    var body: some View {
        Form {
            Section(header: Text("account_incoming_server_label")) {
                TextEntryWrapper("account_server_settings_server_label", "imap.example.com", $incomingHostname)
                NumEntryWrapper("account_server_settings_port_label", "\(Server(.imap).port)", $incomingPort)
                Picker("account_server_settings_authentication_label", selection: $incomingServer.authenticationType) {
                    ForEach(AuthenticationType.allCases) { authentication in
                        Text(authentication.text)
                            .tag(authentication)
                    }
                }
                AuthorizationView($account, error: $error, isEditable: true)
                ConnectionSecurityView($incomingSecurity, options: [.tls, .none])
            }
            Section(header: Text("account_outgoing_server_label")) {
                TextEntryWrapper("account_server_settings_server_label", "smtp.example.com", $outGoingHostname)
                NumEntryWrapper("account_server_settings_port_label", "\(Server(.smtp).port)", $outGoingPort)
                Picker("account_server_settings_authentication_label", selection: $outgoingServer.authenticationType) {
                    ForEach(AuthenticationType.allCases) { authentication in
                        Text(authentication.text)
                            .tag(authentication)
                    }
                }
                AuthorizationView($account, error: $error, isEditable: true)
                ConnectionSecurityView($outgoingSecurity)
            }
            VStack(alignment: HorizontalAlignment.leading) {
                Text("account_setup_tips").bold()
                Text("server_setup_contact")
                Text("server_setup_incoming_tip")
                Text("server_setup_outgoing_tip")
            }
            .font(.caption)
            .padding()
            .background {
                RoundedRectangle(cornerRadius: 12)
                    .fill(.buttonFillOn)
                    .stroke(.gray, lineWidth: 1)
            }
        }
        .safeAreaInset(edge: .bottom) {
            Button(
                action: save
            ) {
                Text("account_oauth_sign_in_button")
                    .padding(5.5)
                    .frame(maxWidth: .infinity)
            }
            .listRowBackground(Color.clear)
            .buttonStyle(.borderedProminent)
            .tint(.blue)
            .padding()
        }
        .scrollContentBackground(.hidden)
        #if os(iOS)
        .navigationBarTitleDisplayMode(NavigationBarItem.TitleDisplayMode.inline)
        #endif
        .navigationTitle("account_server_manual_configuration")
        .errorAlert($failure)
    }
}

#Preview("Manual Server Account Setup") {
    @Previewable @State var loginDetails: LoginDetails = LoginDetails()
    let store = try! LocalStore()
    let accountManager = AccountManager(store: store)

    ManualServerSetup(loginDetails)
        .environment(accountManager)
        .environment(loginDetails)
}

/// Extends `Server` with copying for editing.
public extension Server {
    /// A copy of the server with the same settings and a new `id`.
    func clone() -> Self {
        let server: Self = Server(
            serverProtocol,
            connectionSecurity: connectionSecurity,
            authenticationType: authenticationType,
            username: username,
            hostname: hostname,
            port: port
        )
        return server
    }
}

/// Extends `AuthenticationType` with display names for pickers.
private extension AuthenticationType {
    /// The type's description, capitalized except for OAuth2.
    var text: String {
        switch self {
        case .oauth2: description
        default: description.capitalized
        }
    }
}
