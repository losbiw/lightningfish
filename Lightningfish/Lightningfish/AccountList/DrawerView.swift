// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Account
import SwiftUI

/// The slide-in navigation drawer, listing every account with its folders and linking to General settings.
///
/// While `showDrawer` is `true`, the drawer slides in from the leading edge over a dimmed backdrop, and the navigation
/// bar is hidden. Tapping the backdrop sets `showDrawer` back to `false`. `EmailListView` presents it.
///
/// - Parameters:
///   - showDrawer: Whether the drawer is visible. The view sets it to `false` when the backdrop or a folder is tapped.
struct DrawerView: View {
    @Binding var showDrawer: Bool

    // MARK: View
    var body: some View {

        ZStack {
            if showDrawer {
                Button {
                    showDrawer.toggle()
                } label: {
                    Rectangle()
                        .fill(Color.primary.opacity(0.3))
                        .ignoresSafeArea()
                }
                .accessibilityLabel("dismiss")

                HStack {
                    VStack(alignment: .leading) {
                        ScrollView {
                            DrawerContent(showDrawer: $showDrawer)
                        }.toolbar {
                            ToolbarItem(id: "settings", placement: .bottom) {
                                NavigationLink(destination: GeneralSettingsView()) {
                                    Text("settings_header")
                                        .foregroundStyle(.black)
                                }
                            }
                            ToolbarItem(placement: .bottom) {
                                Spacer()
                            }
                        }
                    }
                    .padding()
                    .background(.surface)
                    Spacer()
                }
                .transition(.move(edge: .leading))
            }
        }
        .animation(.easeInOut, value: showDrawer)
        .toolbar(showDrawer ? .hidden : .visible, for: .navigation)
    }
}

#Preview("Account Drawer") {
    @Previewable @State var showDrawer: Bool = true
    let store = try! LocalStore()
    let accountManager = AccountManager(store: store)
    let session = SessionManager(store: store, accountManager: accountManager)

    DrawerView(showDrawer: $showDrawer)
        .environment(session)
        .environment(accountManager)
}

/// The scrollable contents of the drawer: one `AccountFolderDisclosureView` for each account in the `AccountManager`.
///
/// Each account's folders come from its `MailboxManager`, which keeps them while the drawer is closed. Every time the
/// drawer opens, the managers are brought in line with the accounts and each account's mailboxes are fetched again.
///
/// - Parameters:
///   - showDrawer: Whether the drawer is visible. The view sets it to `false` when a folder is tapped.
/// - Important: Folders are fetched when the drawer opens, not at launch. The folder `LIST` shares the account's IMAP
///   connection with the email list's loads, and the connection runs one command at a time, so it waits its turn.
struct DrawerContent: View {
    @Environment(SessionManager.self) private var session: SessionManager
    @Binding var showDrawer: Bool
    @State private var failure: Failure?

    var body: some View {
        VStack(alignment: .leading) {
            ForEach(session.mailboxManagers, id: \.account.id) { manager in
                AccountFolderDisclosureView { mailbox in
                    do {
                        if session.selectedAccount?.id != manager.account.id {
                            try session.selectAccount(manager.account.id)
                        }
                        try session.selectMailbox(mailbox)
                    } catch {
                        failure = Failure(error, title: "Couldn't select the folder")
                    }
                    showDrawer = false
                }
                .environment(manager.folderManager)
            }
            NavigationLink(destination: FolderManagementView()) {
                Label("Manage folders", systemImage: "folder.badge.gearshape")
                    .font(.subheadline)
            }
            .padding(.top)
        }
        .task {
            session.updateMailboxManagers()
            for manager in session.mailboxManagers {
                do {
                    try await manager.refreshMailboxes()
                } catch {
                    failure = Failure(error, title: "Couldn't load folders")
                }
            }
        }
        .errorAlert($failure)
    }
}

/// Extends `ToolbarPlacement` with platform-appropriate placements for the drawer's toolbars.
private extension ToolbarPlacement {
    /// The navigation bar on iOS; `.automatic` on other platforms.
    static var navigation: Self {
        #if os(iOS)
        .navigationBar
        #else
        .automatic
        #endif
    }
}

/// Extends `ToolbarItemPlacement` with platform-appropriate placements for the drawer's toolbar items.
private extension ToolbarItemPlacement {
    /// The bottom bar on iOS; `.automatic` on other platforms.
    static var bottom: Self {
        #if os(iOS)
        .bottomBar
        #else
        .automatic
        #endif
    }
}
