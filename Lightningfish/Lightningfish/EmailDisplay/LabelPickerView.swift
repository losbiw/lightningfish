// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Account
import SwiftUI

/// A sheet for adding and removing labels on a message.
struct LabelPickerView: View {
    @Environment(SessionManager.self) private var session: SessionManager
    @Environment(\.dismiss) private var dismiss: DismissAction
    @Binding var email: Email
    let accountID: UUID?
    @State private var labels: [MessageLabel] = []
    @State private var newLabelName: String = ""
    @State private var failure: Failure?

    private var currentIDs: Set<String> {
        Set(email.labels.map { MessageLabel(gmailLabel: $0).id })
    }

    private func load() {
        labels = (try? session.labels(for: accountID)) ?? []
    }

    private func toggle(_ label: MessageLabel, add: Bool) {
        Task {
            do {
                try await session.setLabels([label], add: add, on: email, accountID: accountID)
                if add {
                    email.labels.insert(label.gmailLabel)
                } else {
                    email.labels = Set(email.labels.filter { $0.description != label.rawToken })
                }
            } catch {
                failure = Failure(error, title: "Couldn't update labels")
            }
        }
    }

    private func createLabel() {
        let name = newLabelName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let label = MessageLabel(name: name, kind: .custom, rawToken: name)
        do {
            try session.saveLabel(label, accountID: accountID)
            labels.append(label)
            newLabelName = ""
        } catch {
            failure = Failure(error, title: "Couldn't create the label")
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Add a label") {
                    HStack {
                        TextField("Label name", text: $newLabelName)
                        Button("Add") { createLabel() }
                            .disabled(newLabelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                Section("Labels") {
                    ForEach(labels) { label in
                        Button {
                            let add = !currentIDs.contains(label.id)
                            toggle(label, add: add)
                        } label: {
                            HStack {
                                Text(label.name)
                                Spacer()
                                if currentIDs.contains(label.id) {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .navigationTitle("Labels")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear { load() }
            .errorAlert($failure)
        }
        .presentationDetents([.medium, .large])
    }
}
