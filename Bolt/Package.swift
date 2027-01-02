// swift-tools-version: 6.2

import PackageDescription

let approachableConcurrency: [SwiftSetting] = [
    .defaultIsolation(MainActor.self),
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances")
]

let package: Package = Package(
    name: "Bolt",
    platforms: [
        .macOS(.v26),
        .iOS(.v26),
        .watchOS(.v26)
    ],
    products: [
        .library(
            name: "BoltUI",
            targets: [
                "BoltUI"
            ])
    ],
    dependencies: [
        .package(url: "https://github.com/thunderbird/bolt-design-system", revision: "41a7eba9deb9971010442ed0bc1e73f9b9484ddb")
    ],
    targets: [
        .target(
            name: "BoltUI",
            dependencies: [
                .product(name: "BoltDesignSystem", package: "bolt-design-system")
            ],
            swiftSettings: approachableConcurrency),
        .testTarget(
            name: "BoltUITests",
            dependencies: [
                "BoltUI"
            ],
            swiftSettings: approachableConcurrency)
    ])
