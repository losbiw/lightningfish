// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

import Foundation

/// Extends `FileManager` with utility helpers.
extension FileManager {
    /// Checks whether a file exists at a file URL.
    ///
    /// - Parameter url: The URL to check. Must be a file URL.
    /// - Returns: `true` if a file exists at the path; otherwise, `false`.
    /// - Throws: `URLError.unsupportedURL` if the URL is not a file URL.
    func fileExists(at url: URL) throws -> Bool {
        guard url.isFileURL else {
            throw URLError(.unsupportedURL)
        }
        return fileExists(atPath: url.path())
    }
}

/// Convenience initializers for `JSONEncoder`.
extension JSONEncoder {
    /// Creates a JSON encoder preconfigured with the specified output formatting.
    ///
    /// - Parameter outputFormatting: The output formatting options to apply.
    convenience init(_ outputFormatting: OutputFormatting) {
        self.init()
        self.outputFormatting = outputFormatting
    }
}

/// Convenience URLs for account persistence locations.
extension URL {
    /// The default location for the accounts JSON file.
    static var accounts: Self { documents("Accounts.json") }

    /// Constructs a URL in the documents (or temporary during tests) directory.
    ///
    /// - Parameter path: An optional path component to append.
    /// - Returns: A URL in the appropriate container.
    static func documents(_ path: String = "") -> Self {
        (isTestEnvironment ? Self.temporaryDirectory : .documentsDirectory).appending(path: path)
    }
}

/// Test environment detection.
extension ProcessInfo {
    /// Indicates whether the current process is running under XCTest.
    var isTestEnvironment: Bool {
        environment["XCTestSessionIdentifier"] != nil
            || environment["XCTestConfigurationFilePath"] != nil
            || environment.keys.contains { $0.hasPrefix("SWIFT_TESTING") }
            || processName.localizedCaseInsensitiveContains("test")
    }
}

/// A convenience global that mirrors `ProcessInfo.processInfo.isTestEnvironment`.
var isTestEnvironment: Bool { ProcessInfo.processInfo.isTestEnvironment }

