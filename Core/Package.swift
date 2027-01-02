// swift-tools-version: 6.2

import PackageDescription

/// A function keeps the semantics of the module that declares it, so this has to be applied to
/// every target, tests included. Enabling it for some targets only would leave the package with
/// two rule sets and diagnostics that depend on which side of a module boundary a call sits.
///
/// Core stays nonisolated by default so networking, parsing and NIO handlers can run off the main
/// actor; UI-facing types opt in explicitly with `@MainActor`. The app and Bolt targets use
/// default MainActor isolation instead.
let approachableConcurrency: [SwiftSetting] = [
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances")
]

let package: Package = Package(
    name: "Core",
    platforms: [
        .macOS(.v26),
        .iOS(.v26),
        .watchOS(.v26)
    ],
    products: [
        .library(
            name: "Account",
            targets: [
                "Account"
            ]),
        .executable(
            name: "autoconfig",
            targets: [
                "AutoconfigurationCLI"
            ]),
        .library(
            name: "Autoconfiguration",
            targets: [
                "Autoconfiguration"
            ]),
        .library(
            name: "Core",
            targets: [
                "Core"
            ]),
        .library(
            name: "EmailAddress",
            targets: [
                "EmailAddress"
            ]),
        .library(
            name: "IMAP",
            targets: [
                "IMAP"
            ]),
        .library(
            name: "JMAP",
            targets: [
                "JMAP"
            ]),
        .library(
            name: "MIME",
            targets: [
                "MIME"
            ]),
        .library(
            name: "SMTP",
            targets: [
                "SMTP"
            ])
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser", revision: "56a2bc5f22e05cce8d3dfddda6112bd7aca01141"),
        .package(url: "https://github.com/apple/swift-async-dns-resolver", revision: "1e4d818a5196ed35a09cf1e68ebda1ff40f5feb7"),
        .package(url: "https://github.com/apple/swift-nio", revision: "f033a1d0689152221d207c59d6be15ba88f18d9d"),
        .package(url: "https://github.com/apple/swift-nio-extras", revision: "5908cce9b3ed657fe151637577aa70c9704cd132"),
        .package(url: "https://github.com/apple/swift-nio-imap", revision: "dddc147f6189058e6ec28fa91d58479acd0e9f8e"),
        .package(url: "https://github.com/apple/swift-nio-ssl", revision: "da6af8776f203d02736407b4cb7c0a9a34e00c66"),
        .package(url: "https://github.com/apple/swift-nio-transport-services", revision: "5f09f6ee9cd9f9222111c36cc09deccc0a7d2cb7"),
        .package(url: "https://github.com/groue/GRDB.swift.git", revision: "ba709ef3c4976c5bde0eea7e997d6a7e31ac1c8d")
    ],
    targets: [
        .target(
            name: "Account",
            dependencies: [
                "Autoconfiguration",
                "EmailAddress",
                "IMAP",
                "JMAP",
                "MIME",
                "SMTP",
                .product(name: "GRDB", package: "GRDB.swift")
            ],
            swiftSettings: approachableConcurrency),
        .testTarget(
            name: "AccountTests",
            dependencies: [
                "Account"
            ],
            resources: [
                .process("Resources")
            ],
            swiftSettings: approachableConcurrency),
        .target(
            name: "Autoconfiguration",
            dependencies: [
                .product(name: "AsyncDNSResolver", package: "swift-async-dns-resolver")
            ],
            swiftSettings: approachableConcurrency),
        .executableTarget(
            name: "AutoconfigurationCLI",
            dependencies: [
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
                "Autoconfiguration"
            ],
            swiftSettings: approachableConcurrency),
        .testTarget(
            name: "AutoconfigurationTests",
            dependencies: [
                "Autoconfiguration"
            ],
            swiftSettings: approachableConcurrency),
        .target(
            name: "Core",
            dependencies: [
                "Account"
            ],
            swiftSettings: approachableConcurrency),
        .target(
            name: "EmailAddress",
            swiftSettings: approachableConcurrency),
        .testTarget(
            name: "EmailAddressTests",
            dependencies: [
                "EmailAddress"
            ],
            swiftSettings: approachableConcurrency),
        .target(
            name: "IMAP",
            dependencies: [
                .product(name: "NIOIMAP", package: "swift-nio-imap"),
                .product(name: "NIOSSL", package: "swift-nio-ssl"),
                "EmailAddress",
                "MIME"
            ],
            swiftSettings: approachableConcurrency),
        .testTarget(
            name: "IMAPTests",
            dependencies: [
                .product(name: "NIOEmbedded", package: "swift-nio"),
                .product(name: "NIOIMAP", package: "swift-nio-imap"),
                "IMAP"
            ],
            swiftSettings: approachableConcurrency),
        .target(
            name: "JMAP",
            dependencies: [
                "EmailAddress",
                "MIME"
            ],
            swiftSettings: approachableConcurrency),
        .testTarget(
            name: "JMAPTests",
            dependencies: [
                "JMAP"
            ],
            swiftSettings: approachableConcurrency),
        .target(
            name: "MIME",
            swiftSettings: approachableConcurrency),
        .testTarget(
            name: "MIMETests",
            dependencies: [
                "MIME"
            ],
            resources: [
                .process("Resources")
            ],
            swiftSettings: approachableConcurrency),
        .target(
            name: "SMTP",
            dependencies: [
                .product(name: "NIO", package: "swift-nio"),
                .product(name: "NIOExtras", package: "swift-nio-extras"),
                .product(name: "NIOSSL", package: "swift-nio-ssl"),
                .product(name: "NIOTransportServices", package: "swift-nio-transport-services"),
                "EmailAddress",
                "MIME"
            ],
            swiftSettings: approachableConcurrency),
        .testTarget(
            name: "SMTPTests",
            dependencies: [
                "SMTP"
            ],
            swiftSettings: approachableConcurrency)
    ])
