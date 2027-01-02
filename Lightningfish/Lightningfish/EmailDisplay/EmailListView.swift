// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Account
import SwiftUI

struct EmailListView: View {
    @Environment(SessionManager.self) private var session: SessionManager
    @Environment(AccountManager.self) private var accountManager: AccountManager

    @State private var selection: Set<String> = []
    @State private var path = NavigationPath()
    @State private var emails: [Email] = []
    @State private var page: Int = 0
    @State private var hasMore: Bool = false
    @State private var hasLoaded: Bool = false
    @State private var isLoading: Bool = false
    @State private var sortStrategy: SortStrategy = .date
    @State private var localDrafts: [StoredDraft] = []
    @State private var groupThreads: Bool = true
    @State private var availableLabels: [MessageLabel] = []
    @State private var labelFilter: MessageLabel?
    @State private var searchText: String = ""
    @State private var searchScope: SearchScope = .currentMailbox
    @State private var searchResults: [SearchResult] = []
    @State private var isSearchingServer: Bool = false
    @State private var serverSearchUnavailable: Bool = false

    private var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var isDraftsMailbox: Bool {
        let mailbox = session.selectedMailbox
        return mailbox?.role == .drafts || mailbox?.name.localizedCaseInsensitiveContains("draft") == true
    }

    private var isEditing: Bool {
        #if os(iOS)
        editMode.isEditing
        #else
        false
        #endif
    }

    // MARK: UI State
    @State private var showDrawer = false
    @State private var showAddAccount = false
    @State private var showRemoveConfirmation = false
    #if os(iOS)
    @State var editMode: EditMode = .inactive
    #endif
    @State var failure: Failure?

    /// Server copies already represented by an explicit local draft server locator are hidden.
    private var deduplicatedEmails: [Email] {
        guard isDraftsMailbox, !localDrafts.isEmpty else { return emails }
        return emails.filter { email in
            !localDrafts.contains { stored in
                let record = stored.record
                guard record.serverMailbox == (email.mailboxName ?? session.selectedMailbox?.name),
                    let serverUID = record.serverUID,
                    let uid = email.uid?.rawValue
                else { return false }
                if let validity = record.uidValidity, let emailValidity = email.uidValidity.map({ UInt32($0) }) {
                    return validity == emailValidity && serverUID == uid
                }
                return serverUID == uid
            }
        }
    }

    private var filteredEmails: [Email] {
        let source: [Email] = deduplicatedEmails
        guard let labelFilter else { return source }
        return source.filter { email in
            email.labels.contains { MessageLabel(gmailLabel: $0).id == labelFilter.id }
        }
    }

    private var sortedEmails: [Email] {
        let source: [Email] = filteredEmails
        switch sortStrategy {
        case .date:
            return source.sorted {
                ($0.received ?? $0.sent ?? .distantPast, $0.id) > ($1.received ?? $1.sent ?? .distantPast, $1.id)
            }
        case .status:
            return source.sorted {
                if $0.unread != $1.unread { return $0.unread }
                return ($0.received ?? $0.sent ?? .distantPast) > ($1.received ?? $1.sent ?? .distantPast)
            }
        case .hasAttachments:
            return source.sorted {
                let left = !($0.body?.attachments.isEmpty ?? true)
                let right = !($1.body?.attachments.isEmpty ?? true)
                if left != right { return left }
                return ($0.received ?? $0.sent ?? .distantPast) > ($1.received ?? $1.sent ?? .distantPast)
            }
        }
    }

    private var threads: [MessageThread] {
        ThreadResolver.threads(for: sortedEmails, accountID: session.selectedAccount?.id ?? UUID())
    }

    func sortEmails(by strategy: SortStrategy) {
        sortStrategy = strategy
    }

    func selectAll() {
        for email in emails {
            selection.insert(email.id)
        }
    }

    func markSelectionAsRead() {
        Task {
            do {
                try await session.markAsRead(selection)
                await performLoad(reset: true)
            } catch {
                failure = Failure(error, title: "Couldn't mark messages as read")
            }
        }
    }

    func deleteSelection() {
        guard !selection.isEmpty else { return }
        Task {
            do {
                try await session.delete(selection)
                selection.removeAll()
                await performLoad(reset: true)
            } catch {
                failure = Failure(error, title: "Couldn't delete messages")
            }
        }
    }

    private func refreshLocalState() {
        if isDraftsMailbox, let accountID = session.selectedAccount?.id {
            localDrafts = (try? session.draftManager.listDrafts(accountID: accountID)) ?? []
        } else {
            localDrafts = []
        }
        if let accountID = session.selectedAccount?.id {
            availableLabels = (try? session.labels(for: accountID)) ?? []
        }
    }

    private func deleteLocalDraft(_ stored: StoredDraft) {
        guard let draftID = stored.draftID, let accountID = session.selectedAccount?.id else { return }
        Task {
            do {
                try await session.deleteDraft(id: draftID, accountID: accountID)
                await performLoad(reset: true)
            } catch {
                failure = Failure(error, title: "Couldn't delete the draft")
            }
        }
    }

    @MainActor
    private func performLoad(reset: Bool) async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        refreshLocalState()
        let targetPage = reset ? 0 : page + 1
        do {
            let loaded = try await session.loadEmails(page: targetPage)
            emails = loaded
            page = targetPage
            hasMore = session.hasMoreEmails
            refreshLocalState()
            hasLoaded = true
        } catch {
            failure = Failure(error, title: reset ? "Couldn't load messages" : "Couldn't load more messages")
            hasLoaded = true
        }
    }

    func loadEmails() {
        Task { await performLoad(reset: true) }
    }

    func loadMoreEmails() {
        guard hasMore, !isLoading, !emails.isEmpty else { return }
        Task { await performLoad(reset: false) }
    }

    var body: some View {
        NavigationStack(path: $path) {
            ZStack(alignment: .bottomTrailing) {
                if isSearching {
                    VStack(spacing: 0) {
                        Picker("Search scope", selection: $searchScope) {
                            ForEach(SearchScope.allCases) { scope in
                                Text(scope.title).tag(scope)
                            }
                        }
                        .pickerStyle(.segmented)
                        .padding(.horizontal)
                        .padding(.bottom, 8)
                        if searchResults.isEmpty {
                            if isSearchingServer {
                                ProgressView("Searching server…")
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                            } else {
                                VStack(spacing: 6) {
                                    Text("No results")
                                    if serverSearchUnavailable {
                                        Text("Server search is unavailable; showing cached results only.")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                            }
                        } else {
                            List(searchResults) { result in
                                NavigationLink {
                                    ReadEmailView(result.email, accountID: result.accountID)
                                } label: {
                                    SearchResultRow(result: result, showMailbox: searchScope != .currentMailbox)
                                }
                            }
                            .listStyle(.plain)
                            if isSearchingServer {
                                ProgressView()
                            }
                        }
                    }
                    .accessibilityHidden(showDrawer)
                } else if !hasLoaded && emails.isEmpty {
                    ProgressView()
                        .progressViewStyle(.circular)
                        .accessibilityHidden(showDrawer)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if emails.isEmpty && localDrafts.isEmpty {
                    VStack {
                        Text("empty_inbox")
                            .padding(.bottom, 5)
                        Text("new_messages_will_appear")
                            .padding(.bottom, 10)
                        Button {
                            showAddAccount = true
                        } label: {
                            Text("add_another_account")
                        }.buttonBorderShape(.capsule)
                            .buttonStyle(.bordered)
                            .foregroundStyle(.black)
                        Spacer()
                    }.accessibilityHidden(showDrawer)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    VStack {
                        if session.currentSyncStatus == .offline {
                            Text("Offline — showing cached messages")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal)
                        }
                        List(selection: $selection) {
                            if isDraftsMailbox {
                                ForEach(localDrafts) { stored in
                                    NavigationLink {
                                        ComposeView(draftID: stored.draftID)
                                    } label: {
                                        LocalDraftRow(
                                            draft: stored.draft,
                                            syncState: stored.record.syncState,
                                            lastError: stored.record.lastError
                                        )
                                    }
                                    .listRowSeparator(.hidden)
                                    .navigationLinkIndicatorVisibility(.hidden)
                                    .accessibilityHidden(showDrawer)
                                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                        Button(role: .destructive) {
                                            deleteLocalDraft(stored)
                                        } label: {
                                            Label("Delete", systemImage: "trash")
                                        }
                                    }
                                    .contextMenu {
                                        Button(role: .destructive) {
                                            deleteLocalDraft(stored)
                                        } label: {
                                            Label("Delete draft", systemImage: "trash")
                                        }
                                    }
                                }
                            }
                            if groupThreads && !isEditing && !isDraftsMailbox {
                                ForEach(threads) { thread in
                                    NavigationLink {
                                        ThreadView(thread)
                                    } label: {
                                        ThreadRowView(thread: thread)
                                    }
                                    .contentShape(Rectangle())
                                    .listRowSeparator(.hidden)
                                    .navigationLinkIndicatorVisibility(.hidden)
                                    .accessibilityHidden(showDrawer)
                                }
                            } else {
                                ForEach(sortedEmails, id: \.id) { email in
                                    NavigationLink {
                                        if isDraftsMailbox, let accountID = session.selectedAccount?.id {
                                            ServerDraftComposeLoader(email: email, accountID: accountID)
                                        } else {
                                            ReadEmailView(email)
                                        }
                                    } label: {
                                        EmailCellView(email: email)
                                    }
                                    .tag(email.id)
                                    .contentShape(Rectangle())
                                    #if os(iOS)
                                    .simultaneousGesture(
                                        LongPressGesture().onEnded { _ in
                                            withAnimation {
                                                editMode = .active
                                            }
                                        }
                                    )
                                    #endif
                                    .listRowSeparator(.hidden)
                                    .navigationLinkIndicatorVisibility(.hidden)
                                    .accessibilityHidden(showDrawer)
                                }
                            }
                        }
                        .refreshable {
                            await performLoad(reset: true)
                            await session.syncPendingAndOffline()
                        }

                        if hasMore {
                            ProgressView()
                                .progressViewStyle(.circular)
                                .onAppear { loadMoreEmails() }
                        }
                    }
                    #if os(iOS)
                    .environment(\.editMode, $editMode)
                    #endif
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                }

                Button {
                    path.append("compose")
                } label: {
                    Image("compose")
                        .font(.title.weight(.regular))
                        .padding(.all, 12)
                        .padding(.leading, 5)
                        .background(Color(white: 0.9))
                        .foregroundColor(.muted)
                        .clipShape(Circle())
                }.background(.clear)
                    .accessibilityHidden(showDrawer)
                    .padding()
                    .navigationDestination(for: String.self) { destination in
                        if destination == "compose" {
                            ComposeView()
                        }
                    }
            }

            DrawerView(showDrawer: $showDrawer)
                .accessibilityHidden(!showDrawer)
                .environment(session.accountManager)
        }
        .navigationTitle("inbox_header")
        #if os(iOS)
        .navigationBarBackButtonHidden(editMode.isEditing || showDrawer)
        #endif
        .toolbar {
            ToolbarItem(placement: .leading) {
                Button {
                    withAnimation {
                        showDrawer = true
                    }
                } label: {
                    Label("Account", systemImage: "line.3.horizontal").labelStyle(.iconOnly)
                }.accessibilityHidden(showDrawer)
            }
            #if os(iOS)
            ToolbarItem(placement: .cancellationAction) {
                if editMode.isEditing == true {
                    Button(
                        "close_button", systemImage: "xmark",
                        action: {
                            withAnimation {
                                editMode = .inactive
                            }
                        })
                }
            }
            #endif
            ToolbarItem(placement: .trailing) {
                Menu {
                    Button(
                        "date_sort_button",
                        action: {
                            sortEmails(by: .date)
                        })
                    Button(
                        "read_status_sort_button",
                        action: {
                            sortEmails(by: .status)
                        })
                    Button(
                        "has_attachments_sort_button",
                        action: {
                            sortEmails(by: .hasAttachments)
                        })
                    Divider()
                    Button(groupThreads ? "Show messages" : "Show conversations") {
                        groupThreads.toggle()
                    }
                    Menu("Filter by label") {
                        Button("All labels") { labelFilter = nil }
                        ForEach(availableLabels) { label in
                            Button(label.name) { labelFilter = label }
                        }
                    }
                } label: {
                    Label("sort_button", systemImage: "line.3.horizontal.decrease", )
                }.accessibilityHidden(showDrawer)
            }
            ToolbarItem(placement: .trailing) {
                Menu {
                    #if os(iOS)
                    Button(
                        editMode.isEditing ? "done_button" : "select_all_button",
                        action: {
                            withAnimation {
                                editMode = editMode.isEditing ? .inactive : .active
                            }
                            selectAll()
                        })
                    #endif
                    Button(
                        "mark_all_read_button",
                        action: {
                            markSelectionAsRead()
                        })
                    if !selection.isEmpty {
                        Button(
                            "delete_button",
                            role: .destructive,
                            action: {
                                deleteSelection()
                            })
                    }
                    Button("Sign out") {
                        do {
                            try session.signOutCurrentAccount()
                        } catch {
                            failure = Failure(error, title: "Couldn't sign out")
                        }
                    }
                    Button("Remove account", role: .destructive) {
                        showRemoveConfirmation = true
                    }
                } label: {
                    Label("options_button", systemImage: "ellipsis")
                }.accessibilityHidden(showDrawer)
            }
        }
        .searchable(text: $searchText, prompt: "Search mail")
        .task(id: "\(searchText)|\(searchScope.rawValue)") {
            let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            let scope = searchScope
            guard !query.isEmpty else {
                searchResults = []
                isSearchingServer = false
                serverSearchUnavailable = false
                return
            }
            searchResults = (try? session.searchLocal(query, scope: scope)) ?? []
            serverSearchUnavailable = false
            guard query.count >= 2 else {
                isSearchingServer = false
                return
            }
            isSearchingServer = true
            do {
                let remote = try await session.searchServer(query, scope: scope)
                guard !Task.isCancelled,
                    query == searchText.trimmingCharacters(in: .whitespacesAndNewlines),
                    scope == searchScope
                else { return }
                let existing = Set(searchResults.map(\.id))
                searchResults.append(contentsOf: remote.filter { !existing.contains($0.id) })
            } catch {
                guard !Task.isCancelled else { return }
                serverSearchUnavailable = true
            }
            if !Task.isCancelled {
                isSearchingServer = false
            }
        }
        .onChange(of: session.selectedMailbox, initial: true) {
            loadEmails()
        }
        .onChange(of: path.count) {
            if path.count == 0 {
                loadEmails()
            }
        }
        .sheet(isPresented: $showAddAccount) {
            AccountView(isPresented: $showAddAccount)
        }
        .confirmationDialog("Remove account?", isPresented: $showRemoveConfirmation) {
            Button("Remove account", role: .destructive) {
                do {
                    try session.deleteCurrentAccount()
                } catch {
                    failure = Failure(error, title: "Couldn't remove the account")
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Remove the selected account and all of its cached messages and drafts from this device?")
        }
        .errorAlert($failure)
    }
}

public enum SortStrategy {
    case date
    case status
    case hasAttachments
}

private struct SearchResultRow: View {
    let result: SearchResult
    let showMailbox: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(result.email.from.first?.addresses.first?.label ?? result.email.from.first?.addresses.first?.value ?? "")
                    .font(.headline)
                    .lineLimit(1)
                Spacer()
                if showMailbox {
                    Text(result.mailboxName)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            Text(result.email.subject ?? "(No subject)")
                .font(.subheadline)
                .lineLimit(1)
            if !result.snippet.isEmpty {
                Text(result.snippet)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
    }
}

private struct LocalDraftRow: View {
    let draft: EmailDraft
    let syncState: DraftSyncState
    let lastError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text("Draft")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if syncState == .localOnly || syncState == .dirty {
                    Text("Not synced")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            if let lastError, syncState != .synced {
                Text(lastError)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .lineLimit(1)
            }
            Text(draft.subject.isEmpty ? "(No subject)" : draft.subject)
                .lineLimit(1)
            Text(draft.to.map(\.description).joined(separator: ", "))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}

#Preview("Email List") {
    @Previewable @State var flags: FeatureFlags = FeatureFlags(distribution: .current)
    let store = try! LocalStore()
    let accountManager = AccountManager(store: store)
    let session = SessionManager(store: store, accountManager: accountManager)

    EmailListView()
        .environment(flags)
        .environment(accountManager)
        .environment(session)
}

private extension ToolbarItemPlacement {
    static var leading: Self {
        #if os(iOS)
        .topBarLeading
        #else
        .automatic
        #endif
    }

    static var trailing: Self {
        #if os(iOS)
        .topBarTrailing
        #else
        .automatic
        #endif
    }
}
