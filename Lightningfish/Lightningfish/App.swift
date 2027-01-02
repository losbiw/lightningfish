// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Account
import SwiftUI

@main
struct App: SwiftUI.App {
    @State private var accountManager: AccountManager
    @State private var session: SessionManager
    @State private var showAlert = false
    @State private var featureFlags: FeatureFlags = FeatureFlags(distribution: .current)
    @State private var networkMonitor: NetworkMonitor = NetworkMonitor()
    @State private var failure: Failure?
    @State private var storageFailure: Failure?

    init() {
        OAuth2.configurations = OAuth2.Configuration.allCases

        let store: LocalStore
        var failure: Failure?
        var storageFailure: Failure?

        do {
            store = try LocalStore()
        } catch {
            // Keep the view hierarchy constructible, but block normal use so data can't appear to persist silently.
            store = try! LocalStore(dbPath: ":memory:")
            storageFailure = Failure(error, title: "Local storage is unavailable")
        }

        let accountManager = AccountManager(store: store)

        do {
            try accountManager.loadAccounts()
        } catch {
            failure = failure ?? Failure(error, title: "Couldn't load your accounts")
        }

        // The session picks its default account from the loaded accounts, so it must come after them.
        let session = SessionManager(store: store, accountManager: accountManager)

        do {
            try session.load()
        } catch {
            failure = failure ?? Failure(error, title: "Couldn't restore your preferences")
        }

        self.accountManager = accountManager
        self.session = session
        self.failure = failure
        self.storageFailure = storageFailure
    }

    // MARK: App
    var body: some Scene {
        WindowGroup {
            if let storageFailure {
                StorageUnavailableView(failure: storageFailure)
            } else {
                ZStack {
                    ContentView()
                        .environment(accountManager)
                        .environment(session)
                        .environment(featureFlags)
                        .environment(networkMonitor)
                    if showAlert {
                        FeatureNotImplementedView()
                    }
                }
                .errorAlert($failure)
            }
        }.onChange(of: AlertManager.shared.showAlert) {
            showAlert = AlertManager.shared.showAlert
        }
        #if os(macOS)
        .defaultSize(width: 768.0, height: 512.0)
        .windowResizability(.contentMinSize)
        .windowStyle(.hiddenTitleBar)
        #endif
    }
}
