// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Account
import SwiftUI

/// A conversation row in the message list.
struct ThreadRowView: View {
    let thread: MessageThread

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                if thread.isUnread {
                    Image(systemName: "circle.fill")
                        .foregroundStyle(.accent)
                        .font(.system(size: 8))
                }
                Text(thread.participants.joined(separator: ", "))
                    .font(.headline)
                    .fontWeight(thread.isUnread ? .semibold : .regular)
                    .lineLimit(1)
                Spacer()
                Text(SmartDateFormatter().dateFormatter(date: thread.latestDate, isSmartDate: true))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Text(thread.subject.isEmpty ? "(No subject)" : thread.subject)
                    .font(.subheadline)
                    .fontWeight(thread.isUnread ? .semibold : .regular)
                    .lineLimit(1)
                Spacer()
                if thread.messages.count > 1 {
                    Text("\(thread.messages.count)")
                        .font(.caption2)
                        .padding(.horizontal, 5)
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(lineWidth: 1).foregroundStyle(.secondary))
                }
                if thread.hasAttachment {
                    Image(systemName: "paperclip").foregroundStyle(.secondary)
                }
            }
            if let preview = thread.preview {
                Text(preview)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if !thread.labels.isEmpty {
                HStack(spacing: 4) {
                    ForEach(thread.labels.prefix(3)) { label in
                        Text(label.name)
                            .font(.caption2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(.gray.opacity(0.15)))
                    }
                }
            }
        }
    }
}

/// A conversation view listing each message in the thread chronologically.
struct ThreadView: View {
    @Environment(SessionManager.self) private var session: SessionManager
    @Environment(\.dismiss) private var dismiss: DismissAction
    let thread: MessageThread
    @State private var messages: [Email]
    @State private var expanded: Set<String> = []
    @State private var loading: Set<String> = []
    @State private var failure: Failure?

    init(_ thread: MessageThread) {
        self.thread = thread
        _messages = State(initialValue: thread.messages)
    }

    private func loadBody(_ email: Email) {
        guard email.body == nil, let uid = email.uid, !loading.contains(email.id) else { return }
        loading.insert(email.id)
        Task {
            defer { loading.remove(email.id) }
            do {
                if let loaded = try await session.emailWithBody(for: uid),
                    let index = messages.firstIndex(where: { $0.id == email.id })
                {
                    messages[index] = loaded
                }
            } catch {
                failure = Failure(error, title: "Couldn't load the message")
            }
        }
    }

    private func markRead(_ read: Bool) {
        Task {
            do {
                let ids = messages.map(\.id)
                if read {
                    try await session.markAsRead(ids)
                } else {
                    try await session.markAsUnread(ids)
                }
                for index in messages.indices {
                    if read {
                        messages[index].flags.insert(.seen)
                    } else {
                        messages[index].flags.remove(.seen)
                    }
                }
            } catch {
                failure = Failure(error, title: "Couldn't update the conversation")
            }
        }
    }

    private func archiveThread() {
        Task {
            do {
                try await session.archive(messages.map(\.id))
                dismiss()
            } catch {
                failure = Failure(error, title: "Couldn't archive the conversation")
            }
        }
    }

    private func deleteThread() {
        Task {
            do {
                try await session.delete(messages.map(\.id))
                dismiss()
            } catch {
                failure = Failure(error, title: "Couldn't delete the conversation")
            }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(thread.subject.isEmpty ? "(No subject)" : thread.subject)
                    .font(.title3)
                    .bold()
                ForEach(messages, id: \.id) { email in
                    VStack(alignment: .leading, spacing: 8) {
                        Button {
                            if expanded.contains(email.id) {
                                expanded.remove(email.id)
                            } else {
                                expanded.insert(email.id)
                                loadBody(email)
                            }
                        } label: {
                            HStack {
                                Image(systemName: expanded.contains(email.id) ? "chevron.down" : "chevron.right")
                                VStack(alignment: .leading) {
                                    Text(email.from.first?.addresses.first?.label ?? email.from.first?.addresses.first?.value ?? "")
                                        .font(.headline)
                                    Text((email.sent ?? email.received ?? Date()).formatted(date: .abbreviated, time: .shortened))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                        }
                        .buttonStyle(.plain)
                        if expanded.contains(email.id) {
                            if let html = email.body?.html() {
                                EmailBodyView(html: html, editable: false)
                            } else if let text = email.body?.text {
                                Text(text).textSelection(.enabled)
                            } else if loading.contains(email.id) {
                                ProgressView()
                            }
                            if let attachments = email.body?.attachments, !attachments.isEmpty {
                                AttachmentBlockView(attachments)
                            }
                        }
                        Divider()
                    }
                }
            }
            .padding()
        }
        .toolbar {
            ToolbarItem(placement: .trailing) {
                Menu {
                    Button("Mark as read") { markRead(true) }
                    Button("Mark as unread") { markRead(false) }
                    Button("Archive") { archiveThread() }
                    Button("Delete", role: .destructive) { deleteThread() }
                } label: {
                    Label("options_button", systemImage: "ellipsis")
                }
            }
        }
        .errorAlert($failure)
    }
}

private extension ToolbarItemPlacement {
    static var trailing: Self {
        #if os(iOS)
        .topBarTrailing
        #else
        .automatic
        #endif
    }
}
