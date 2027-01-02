# Lightningfish v1 Readiness Plan

## Progress

- [x] 1. Server-side drafts (code and automated tests complete; live-provider verification still required)
  - [x] 1.1 RFC 6154 special-use role detection and LIST request
  - [x] 1.2 Editable server drafts with draft-preserving initializer
  - [x] 1.3 UIDVALIDITY-safe replacement/deletion and stored server Message-ID
  - [x] 1.4 Draft sync included in launch/foreground/reconnect sync path
  - [x] 1.5 Duplicate reconciliation and retryable draft deletion
  - [x] 1.6 Explicit local/server draft locators and local-only Drafts folder
  - [x] 1.7 Single MIME-Version, Content-ID serialization, and APPEND handler tests
- [x] 2. First-version blockers outside drafts (code complete)
  - [x] Persistence moved to Application Support; storage failure shown explicitly instead of silent in-memory fallback
  - [x] OAuth state generation/validation, cancellation handling, visible errors, account edit, sign-out vs remove confirmation, IMAP STARTTLS restricted in setup UI
  - [ ] OAuth provider app registration / client IDs — blocked on provider portal access
  - [x] Reply/reply-all/forward builders, Reply-To/In-Reply-To/References headers, address-bar commit/validation, SMTP client shutdown, dead controls removed, nested NavigationView removed
  - [x] Feature flags debug screen hidden in release, placeholders removed, remote flag fetch disabled, dependencies pinned, privacy manifest added
- [ ] 3. Verification before calling v1 done (physical-device and live-provider checks pending access)
  - [x] Core automated test suite passes reliably (`swift test --disable-sandbox`)
  - [ ] Release/archive physical-device persistence check — requires device access
  - [ ] Live provider setup/send/draft checks — requires provider accounts and app registrations
- [ ] 4. Secondary polish (partially addressed; remaining items tracked below)

## Verdict

**Not ready for a first release yet.** The core IMAP read/list/send flows are present and the app target builds, but there are several concrete blockers, and server-side drafts are still incomplete in ways that affect normal use.

JMAP is out of scope. Keep the JMAP setup hidden and don't spend v1 work on it.

Recommended v1 scope: reliably add/manage IMAP + SMTP accounts, browse folders and messages, search cached/current mail, compose/reply/forward/send, mark read/flag/archive/delete, manage folders, and keep local and server Drafts in sync. Treat full offline sync, advanced labels, and other extras as secondary unless they are made predictable.

---

## 1. Server-side drafts (P0 — explicitly required)

### What already exists

- Local drafts are persisted in `LocalStore` with attachments, autosave from `ComposeView`, and local draft rows in the Drafts folder.
- `SessionManager.syncDraftToServer` uploads a draft to an IMAP Drafts mailbox with `APPEND`, deleting the previous server copy when it has a UID.
- Draft syncs are coalesced per draft, use a stable `Message-ID`, and fall back to searching by `Message-ID` when the server doesn't return `APPENDUID`.
- Local drafts have delete actions in the message list.

### What still needs fixing

1. **Drafts mailbox detection is fragile**
   - `Mailbox.Path.suggestedRole` in `Core/Sources/Account/Models/Mailbox.swift` detects roles only from English folder-name substrings (`draft`, `sent`, `trash`, etc.).
   - `ListCommand` never asks for special-use attributes, and `Mailbox` ignores `\Drafts`, `\Sent`, `\Trash`, `\Junk`, `\Archive` attributes even if the server returns them.
   - On servers with localized folder names (for example `Entwürfe`), draft sync silently does nothing because no Drafts mailbox is found. Folder management can also mistake the folder for a normal folder and allow rename/delete.

   **Fix:** map RFC 6154 special-use attributes to roles first, request special-use attributes (`RETURN (SPECIAL-USE)`) when the server supports it, and keep name heuristics only as a fallback. Use the same mapping for Sent/Archive/Junk/Trash so folder actions and draft cleanup are safe.

2. **Server drafts cannot be edited**
   - In the Drafts folder, only `localDrafts` rows open `ComposeView`. Messages fetched from the server's Drafts mailbox are shown through `ThreadView`/`ReadEmailView` as normal mail.
   - A draft created on another device, on the web, or from a previous local record must be editable. `EmailDraft(Email)` is not suitable for this: it copies the message as a reply/forward (sets `In-Reply-To` and `References`, keeps original `To`), not as an existing draft.

   **Fix:** add a dedicated "edit existing draft" initializer/flow that preserves the draft's recipients, subject, body, attachments, and sender without adding reply headers. Opening a server draft in the Drafts folder should open `ComposeView` bound to that draft's server locator. On save it should replace the existing server draft, and on send it should delete that original draft.

3. **Replace/delete is not safe against UIDVALIDITY changes**
   - `DraftRecord` stores `serverMailbox`, `serverUID`, and `uidValidity`, but the current sync does not verify `uidValidity` before deleting the old UID.
   - `Account.delete(_:in:)` blindly sends `UID STORE \Deleted` + `EXPUNGE` for the UID. If the Drafts mailbox's `UIDVALIDITY` changed, that can delete the wrong message.
   - Draft records do not store the server `Message-ID` that is used to find the appended copy.

   **Fix:** store the server `Message-ID` with the draft record; before deleting an old server draft, open the mailbox and verify `UIDVALIDITY`; if an update or deletion fails, retain the pending work and retry rather than swallowing the error with `try?`.

4. **Draft sync only runs from ComposeView**
   - `SessionManager.syncPendingAndOffline()` flushes queued message operations and offline downloads, but it does not retry local drafts whose `syncState` is `.localOnly` or `.dirty`.
   - If autosave fails because the network is temporarily unavailable, the draft stays local until the user reopens/edits it (or sends it).

   **Fix:** include draft synchronization in the launch/foreground/reconnect sync path, and retry dirty drafts when the Drafts mailbox becomes available again. Show a clear "Not synced" state and an actionable error if the server rejects the draft or has no Drafts mailbox.

5. **Duplicate/orphan server drafts are still possible**
   - The current flow appends a new revision, then deletes the old UID. If the append succeeds but the old delete or the local sync-state update fails, the next sync can append another copy.
   - With no UIDPLUS and an unsuccessful `Message-ID` search, old copies cannot be cleaned up. Sent/discarded drafts also delete their server copy with `try?`, so failed deletes leave drafts behind.

   **Fix:** after append, reconcile all server copies matching the draft's stable `Message-ID` and keep only the newest revision; delete older copies best-effort with retry. Make server cleanup after send/discard part of the same retryable draft operation instead of a fire-and-forget `try?`. Handle deleting a draft that exists only on the server.

6. **Local and server draft presentation is only heuristically unified**
   - `EmailListView` hides a server email when its `Message-ID` contains the local draft UUID. That only works for copies created by this app and breaks if a server rewrites/strips headers or another client creates the draft.
   - Drafts folder messages from other clients are not editable, and if there is no server Drafts mailbox there is no folder entry for viewing local drafts.

   **Fix:** unify local and server drafts in the Drafts folder through explicit draft records/server locators, not `Message-ID` substring matching. Show a local Drafts view when the server has no Drafts mailbox. Ensure delete/send removes both local and server copies and that the list refreshes after sync.

7. **Validate the uploaded MIME message and APPEND path**
   - `EmailDraft.mimeMessageData` writes a `MIME-Version` header and then `Body.rawValue`, which adds another `MIME-Version` for multipart messages.
   - MIME `Part.headers` omits `Content-ID`, so inline attachments lose their `cid:` identifier when saved or sent.
   - `AppendHandler` / `IMAPClient.append` has no integration test. It should be exercised against a real/local IMAP server, including servers with and without UIDPLUS, and with attachments/HTML/UTF-8 subjects.
   - Draft append, fallback search, and old-copy delete should not interleave with unrelated mailbox selection on the shared IMAP connection. Serialize multi-command draft operations per account.

   **Fix:** remove the duplicate header, preserve `Content-ID` on MIME parts, and add round-trip tests that fetch the appended draft back and compare recipients, subject, body, attachments, and headers. Verify against Gmail, Fastmail/other common IMAP servers, Outlook, and at least one non-English/SPECIAL-USE server.

### Server-drafts acceptance criteria

- Drafts save locally and upload automatically to the Drafts mailbox on supported servers; reopening a draft after relaunch or from another client shows the latest content and attachments.
- Editing a synced draft replaces the server copy without duplicates; sending or discarding deletes both local and server copies.
- Draft sync works with and without UIDPLUS and survives temporary network failures.
- Special-use Drafts folders are found regardless of folder language; missing Drafts folders degrade visibly to local-only.
- No incorrect message is deleted when UIDVALIDITY changes.

---

## 2. First-version blockers outside drafts (P0)

### Persistence must actually survive relaunch

- `LocalStore.init()` stores the SQLite file under `.applicationDirectory` (`Core/Sources/Account/Managers/LocalStore.swift`). On iOS that is not the right writable location for app data; the app should use Application Support/Documents.
- `App.init` catches database creation failure and falls back to an in-memory database with one transient alert. That means accounts and drafts can silently disappear on every relaunch.
- **Action:** move the DB to Application Support (create the directory, exclude caches from backup if appropriate), remove the silent in-memory fallback or make it explicit, and verify persistence on simulator and device across cold launches.

### OAuth sign-in and account setup

- The app's bundle URL schemes are now `net.lightningfish.ios` / `msauth.net.lightningfish.ios` (`Info.plist`), while `Lightningfish/Lightningfish/Account/Authorization/OAuth2.swift` still contains upstream Thunderbird OAuth client IDs and redirect patterns. Verify that each provider accepts the Lightningfish redirect URI/bundle, and register Lightningfish OAuth applications where needed; otherwise OAuth sign-in will fail at the provider.
- `OAuth2.Configuration.authURL` does not include/validate a `state` parameter (only PKCE). Add state generation/validation for production sign-in, and distinguish user cancellation from failure.
- OAuth sign-in errors are bound to `$error` in `AuthorizationView`/`AccountAutoView`/`AccountEditView` but are never displayed. Show them to the user.
- There is no way to edit an existing account from Settings or the drawer. `AccountView` supports editing an existing account, but only add flows call it. Add an "Edit account" entry for server/address/authentication changes.
- Account removal/sign-out in the message list and Settings menu happens immediately and is destructive (removes the account and cached data). Add a confirmation dialog and distinguish "sign out" from "remove account" clearly.
- IMAP `ClientBootstrap` adds TLS immediately for `.startTLS` instead of performing an IMAP `STARTTLS` handshake (`IMAPClient.swift` comment acknowledges this). The manual setup UI still offers STARTTLS for IMAP. Either implement IMAP STARTTLS or restrict/validate the IMAP security picker to TLS for v1.

### Compose, reply, forward, and send correctness

- `SMTP.Email`/`RequestEncoder` send `From`, `To`, `Cc`, `Date`, `Message-ID`, `Subject`, and `MIME-Version`, but omit `Reply-To`, `In-Reply-To`, and `References` even though `EmailDraft` has these fields. As a result, replies don't thread in other clients and the Reply-To field in Compose is ignored on send.
- Reply/reply-all/forward construction is incomplete:
  - `Email.asReply(all:)` replaces `To` with the sender and drops the original `To` recipients on reply-all.
  - The forward button opens `ComposeView(email:)` with the original recipients, subject, and `In-Reply-To` still populated; it behaves like "edit as new", not forward.
  - No `Re:`/`Fwd:` subject handling or quoted original body is added.
  - Implement explicit reply, reply-all, and forward draft builders, honor Reply-To, exclude the account's own address where appropriate, and send the threading headers.
- `MultiAddressBar` only commits a typed address on Return. Tapping elsewhere or pressing Send loses uncommitted recipient text. Commit on focus loss/send and validate/drop invalid addresses with feedback.
- `SMTPClient` creates a `NIOTSEventLoopGroup` per client and never shuts it down; every send can leak a thread. Fix the client lifecycle/shutdown.
- Remove or wire dead controls: `SenderView`'s menu has no-op reply/reply-all/forward/forward-as/flag/delete/archive buttons (duplicating the working bottom toolbar), and `ComposeToolbar` has hidden `print("attachments")`/`print("send later")`/`print("more")` buttons. `ReadEmailView` also nests `NavigationView` inside the app's `NavigationStack`; simplify navigation.

### Release hygiene

- Feature Flags debug screen is reachable in normal Settings; placeholder flags (`featureX`, `featureY`) and remote settings still point at Thunderbird's GitHub Pages URLs. Hide the debug screen/remove placeholders for v1, and fix `Distribution` so release builds don't resolve to debug flags.
- `Package.resolved` files are ignored while `Core/Package.swift` and `Bolt/Package.swift` depend on moving `main`/`master` branches. Pin dependencies/commit lockfiles for reproducible builds.
- Add a privacy manifest (`PrivacyInfo.xcprivacy`) and review required-reason API declarations before App Store/TestFlight submission.
- New UI strings are largely hard-coded English literals while the app ships many localizations; at minimum ensure missing keys fall back cleanly and avoid showing raw localization keys.

---

## 3. Verification before calling v1 done

1. Build a Release/archive configuration and install on a physical device; verify database persistence across cold launches.
2. Test account setup with:
   - Gmail OAuth and app password,
   - Microsoft 365/Outlook OAuth,
   - one other OAuth provider (Fastmail/Yahoo/Thundermail),
   - a manual IMAP+SMTP account using implicit TLS,
   - one non-English/Special-Use Drafts folder if possible.
3. Verify on each account: folder list, pagination, opening HTML/plain/attachment mail, mark read/unread, flag, archive, move, delete, search, offline reload, folder create/rename/delete.
4. Verify compose/send: new mail, reply, reply-all, forward, Cc/Bcc/Reply-To, HTML/plain, attachments, sent copy behavior, server draft save/edit/reopen/send/delete, and failure/retry behavior.
5. Test offline: open cached mail, queue read/flag/delete/send, reconnect, verify server and local state reconcile without duplicates.
6. Make automated feature tests and app/Tests pass reliably in CI; the current `swift test` environment-dependent failures (keychain, network, temp-directory assumptions) should be handled or isolated so CI gives a trustworthy signal.

---

## 4. Secondary polish (P1/P2)

- **Reading view:** verify `EmailBodyView`'s read-only `RichHTMLEditor` renders real-world HTML mail, inline images, links, and plain-text-only messages correctly; if not, use the existing `WebView`/`WKWebView` with appropriate link/image handling. Clean up temporary attachment files.
- **Offline mode:** cache-first reading is useful, but full offline mode still has no progress/cancel UI, background refresh, attachment policy UI (`downloadAttachments` is unused), or UI for failed/retried queued operations. Keep basic cache-first reading for v1 and label/hide the full-offline toggle or finish those states.
- **Labels:** label definitions are saved only in the local store and the picker only lists labels already cached/locally created; there is no server label list/create implementation. Decide whether v1 ships only applying cached labels or hide custom label creation until server support is complete.
- **Threading/search:** thread fallback and local FTS search are usable, but confirm subject-based thread merging doesn't group unrelated mail, and confirm search coverage is clear (only cached/fetched pages locally; server search is bounded).
- **Folder management:** handle cache/preferences for renamed IMAP parent folders and their children; verify rights/role handling with special-use folders.
- **Cleanup:** remove or clearly isolate `Account/Unused` and the legacy manual setup flow if it isn't reachable; remove stale comments/known-issue markers once fixed.

**Do not add JMAP work for v1.**
