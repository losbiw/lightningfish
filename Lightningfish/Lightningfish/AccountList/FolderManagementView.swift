// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Account
import SwiftUI

/// Actions a folder row can invoke from its context menu.
struct FolderRowActions {
    var createChild: (Mailbox) -> Void = { _ in }
    var rename: (Mailbox) -> Void = { _ in }
    var delete: (Mailbox) -> Void = { _ in }
    var toggleSubscription: (Mailbox) -> Void = { _ in }
    var refresh: () -> Void = {}
}

/// A create or rename prompt shown by the folder management UI.
enum FolderPrompt: Identifiable {
    case create(parent: Mailbox?, accountID: UUID)
    case rename(Mailbox, accountID: UUID)

    var id: String {
        switch self {
        case .create(let parent, let accountID): "create-\(accountID)-\(parent?.id ?? "root")"
        case .rename(let mailbox, _): "rename-\(mailbox.id)"
        }
    }

    var accountID: UUID {
        switch self {
        case .create(_, let accountID), .rename(_, let accountID): accountID
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .create(let parent, _):
            parent == nil ? "New folder" : "New subfolder"
        case .rename:
            "Rename folder"
        }
    }

    var initialName: String {
        switch self {
        case .create: ""
        case .rename(let mailbox, _):
            mailbox.name.components(separatedBy: "\(mailbox.pathSeparator ?? "/")").last ?? mailbox.name
        }
    }
}

/// A small name editor sheet used for folder creation and renaming.
struct FolderNameEditor: View {
    let prompt: FolderPrompt
    let onSave: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name: String

    init(prompt: FolderPrompt, onSave: @escaping (String) -> Void) {
        self.prompt = prompt
        self.onSave = onSave
        _name = State(initialValue: prompt.initialName)
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("Folder name", text: $name)
                    .autoFormattingDisabled()
            }
            .navigationTitle(prompt.title)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onSave(name)
                        dismiss()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .presentationDetents([.medium])
    }
}

/// The dedicated folder management screen reachable from the drawer.
struct FolderManagementView: View {
    @Environment(SessionManager.self) private var session: SessionManager
    @State private var prompt: FolderPrompt?
    @State private var deleteTarget: Mailbox?
    @State private var deleteAccountID: UUID?
    @State private var failure: Failure?

    private func actions(accountID: UUID, manager: MailboxManager) -> FolderRowActions {
        FolderRowActions(
            createChild: { prompt = .create(parent: $0, accountID: accountID) },
            rename: { prompt = .rename($0, accountID: accountID) },
            delete: { mailbox in
                deleteTarget = mailbox
                deleteAccountID = accountID
            },
            toggleSubscription: { mailbox in
                Task {
                    do {
                        try await session.setSubscribed(mailbox, !mailbox.isSubscribed, accountID: accountID)
                    } catch {
                        failure = Failure(error, title: "Couldn't update the folder")
                    }
                }
            },
            refresh: {
                Task {
                    do {
                        try await session.refreshMailboxes(accountID: accountID)
                    } catch {
                        failure = Failure(error, title: "Couldn't load folders")
                    }
                }
            }
        )
    }

    var body: some View {
        List {
            ForEach(session.mailboxManagers, id: \.account.id) { manager in
                Section(manager.account.name) {
                    ForEach(manager.folderManager.folders) { folder in
                        FolderManagementRow(folder: folder, actions: actions(accountID: manager.account.id, manager: manager))
                    }
                    Button {
                        prompt = .create(parent: nil, accountID: manager.account.id)
                    } label: {
                        Label("New folder", systemImage: "plus")
                    }
                }
            }
        }
        .navigationTitle("Folders")
        .refreshable {
            for manager in session.mailboxManagers {
                try? await manager.refreshMailboxes()
            }
        }
        .sheet(item: $prompt) { prompt in
            FolderNameEditor(prompt: prompt) { name in
                Task {
                    do {
                        switch prompt {
                        case .create(let parent, let accountID):
                            try await session.createMailbox(named: name, in: parent, accountID: accountID)
                        case .rename(let mailbox, let accountID):
                            try await session.renameMailbox(mailbox, to: name, accountID: accountID)
                        }
                    } catch {
                        failure = Failure(error, title: "Couldn't update the folder")
                    }
                }
            }
        }
        .confirmationDialog(
            "Delete folder?",
            isPresented: Binding(
                get: { deleteTarget != nil },
                set: {
                    if !$0 {
                        deleteTarget = nil
                        deleteAccountID = nil
                    }
                }
            ),
            presenting: deleteTarget
        ) { mailbox in
            Button("Delete", role: .destructive) {
                let accountID: UUID? = deleteAccountID
                Task {
                    do {
                        try await session.deleteMailbox(mailbox, accountID: accountID)
                    } catch {
                        failure = Failure(error, title: "Couldn't delete the folder")
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { mailbox in
            Text("Delete “\(mailbox.name)”? Messages in it may also be deleted on the server.")
        }
        .errorAlert($failure)
    }
}

private struct FolderManagementRow: View {
    let folder: Folder
    let actions: FolderRowActions
    @State private var isExpanded: Bool = true

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                Image(systemName: folder.name?.lowercased().contains("inbox") == true ? "tray" : "folder")
                Text(folder.name ?? "")
                Spacer()
                if folder.isPlaceholder {
                    Text("Not on server").font(.caption).foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
            .contextMenu {
                if let mailbox = folder.mailbox {
                    folderMenu(mailbox)
                }
            }
            if isExpanded {
                ForEach(folder.subfolders) { subfolder in
                    HStack {
                        Spacer().frame(width: 20)
                        FolderManagementRow(folder: subfolder, actions: actions)
                    }
                }
            }
        }
        .onTapGesture { isExpanded.toggle() }
    }

    @ViewBuilder
    private func folderMenu(_ mailbox: Mailbox) -> some View {
        if mailbox.canCreateSubfolder {
            Button("New subfolder") { actions.createChild(mailbox) }
        }
        if mailbox.canRename {
            Button("Rename") { actions.rename(mailbox) }
        }
        if mailbox.canChangeSubscription {
            Button(mailbox.isSubscribed ? "Unsubscribe" : "Subscribe") {
                actions.toggleSubscription(mailbox)
            }
        }
        Button("Refresh") { actions.refresh() }
        if mailbox.canDelete {
            Divider()
            Button("Delete", role: .destructive) { actions.delete(mailbox) }
        }
    }
}
