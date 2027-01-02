// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Account
import Core
import SwiftUI
import UniformTypeIdentifiers

/// A header view for composing an email.
///
/// `ComposeHeaderView` edits a shared ``EmailDraft``: sender selection, recipient
/// address fields (To, Cc, Bcc, Reply-To), the subject line, and attachments. It
/// supports expanding and collapsing additional recipient fields.
struct ComposeHeaderView: View {
    /// Provides access to available accounts for sending emails.
    @Environment(AccountManager.self) private var accountManager: AccountManager
    /// The draft being composed.
    @Binding private var draft: EmailDraft
    /// Controls whether the Cc and Bcc fields are visible.
    @State private var showCCBCC: Bool = false
    /// Controls whether the Reply-To field is visible.
    @State private var showReplyTo: Bool = false
    @State private var showFileImporter: Bool = false
    @State private var failure: Failure?

    init(_ draft: Binding<EmailDraft>) {
        _draft = draft
    }

    /// A user-visible label reflecting the current Cc and Bcc counts.
    var ccBccString: String {
        let ccString = (draft.cc.count > 0) ? "Cc: \(draft.cc.count)" : "Cc"
        let bccString = (draft.bcc.count > 0) ? "Bcc \(draft.bcc.count)" : "Bcc"
        return "\(ccString)/\(bccString)"
    }

    private var toBinding: Binding<[String]> {
        Binding(
            get: { draft.to.map(\.description) },
            set: { draft.to = $0.map { EmailAddress($0) } }
        )
    }

    private var ccBinding: Binding<[String]> {
        Binding(
            get: { draft.cc.map(\.description) },
            set: { draft.cc = $0.map { EmailAddress($0) } }
        )
    }

    private var bccBinding: Binding<[String]> {
        Binding(
            get: { draft.bcc.map(\.description) },
            set: { draft.bcc = $0.map { EmailAddress($0) } }
        )
    }

    private var replyToBinding: Binding<[String]> {
        Binding(
            get: { draft.replyTo.map(\.description) },
            set: { draft.replyTo = $0.map { EmailAddress($0) } }
        )
    }

    /// The account selection field for the message sender.
    var fromField: some View {
        HStack {
            Text("from_header")
                .fontWeight(.semibold)
                .foregroundStyle(.gray)

            Menu(accountManager.account(for: draft.accountID ?? UUID())?.emailAddress?.description ?? "select an account") {
                ForEach(accountManager.allAccounts) { account in
                    Button {
                        draft.accountID = account.id
                        if let address = account.emailAddress {
                            draft.from = address
                        }
                    } label: {
                        HStack {
                            Image(systemName: "checkmark")
                                .tint(draft.accountID == account.id ? .blue : .clear)

                            Text(account.emailAddress?.description ?? account.name)
                        }
                    }
                }
            }

            Spacer()
        }
    }

    /// The composed header layout including sender, recipients, and subject.
    var body: some View {
        VStack(spacing: 12) {
            Group {
                HStack {
                    fromField

                    Spacer()

                    Button("", systemImage: (showReplyTo ? "chevron.up" : "chevron.down")) {
                        withAnimation {
                            showReplyTo.toggle()
                        }
                    }
                    .foregroundStyle(.black)
                }

                if showReplyTo {
                    Divider()
                    MultiAddressBar("reply_to_header", replyToBinding)
                }

                Divider()

                HStack {
                    MultiAddressBar("to_header", toBinding)

                    Button {
                        withAnimation {
                            showCCBCC.toggle()
                        }
                    } label: {
                        Text(ccBccString)
                            .padding(4)
                            .padding(.horizontal, 12)
                    }
                    .overlay(
                        Capsule()
                            .stroke(lineWidth: 1)
                            .foregroundStyle(.blue)
                    )
                }
            }

            if showCCBCC {
                Divider()
                MultiAddressBar("cc_header", ccBinding)
                Divider()
                MultiAddressBar("bcc_header", bccBinding)
            }

            Divider()

            HStack {
                Text("subject_header")
                    .fontWeight(.semibold)
                    .foregroundStyle(.gray)
                TextField("", text: $draft.subject, axis: .vertical)
                    .font(.subheadline)
                    .lineLimit(1...3)
            }

            if !draft.attachments.isEmpty {
                Divider()
                ForEach(Array(draft.attachments.enumerated()), id: \.offset) { index, attachment in
                    HStack {
                        Image(systemName: "paperclip")
                        Text(attachment.contentDisposition.file?.filename ?? "attachment")
                            .lineLimit(1)
                        Spacer()
                        Button("", systemImage: "xmark") {
                            draft.attachments.remove(at: index)
                        }
                        .buttonStyle(.plain)
                    }
                    .font(.footnote)
                }
            }

            Divider()

            Button {
                showFileImporter = true
            } label: {
                Label("Add attachment", systemImage: "paperclip")
                    .font(.footnote)
            }
            .buttonStyle(.plain)
        }
        .padding()
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.data],
            allowsMultipleSelection: true
        ) { result in
            do {
                for url in try result.get() {
                    let accessing = url.startAccessingSecurityScopedResource()
                    defer {
                        if accessing { url.stopAccessingSecurityScopedResource() }
                    }
                    let data = try Data(contentsOf: url)
                    let filename = url.lastPathComponent
                    let mimeType = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
                    let contentType = ContentType(rawValue: mimeType) ?? .application("octet-stream")
                    let attachment = EmailAttachment(
                        data: data,
                        contentType: contentType,
                        contentDisposition: .attachment(.init(filename: filename, size: data.count))
                    )
                    draft.attachments.append(attachment)
                }
            } catch {
                failure = Failure(error, title: "Couldn't add the attachment")
            }
        }
        .errorAlert($failure)
    }
}

#Preview {
    let store = try! LocalStore()
    let accountManager: AccountManager = AccountManager(store: store)

    ComposeHeaderView(.constant(EmailDraft()))
        .environment(accountManager)
}
