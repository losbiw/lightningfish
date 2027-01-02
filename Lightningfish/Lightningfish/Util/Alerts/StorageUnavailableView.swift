// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import SwiftUI

/// Blocking notice shown instead of the app when the on-disk database cannot be opened.
struct StorageUnavailableView: View {
    let failure: Failure

    var body: some View {
        ContentUnavailableView {
            Label(failure.title, systemImage: "externaldrive.badge.xmark")
        } description: {
            Text(failure.message)
            Text("Lightningfish needs local storage to keep your accounts and drafts. Check available device storage and try again.")
        }
    }
}
