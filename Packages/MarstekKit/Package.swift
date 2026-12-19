// swift-tools-version:5.9
import PackageDescription

let strict: [SwiftSetting] = [.enableExperimentalFeature("StrictConcurrency")]

let package = Package(
    name: "MarstekKit",
    defaultLocalization: "en",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        // Core: protocol, transport, domain models, persistence (no UI).
        .library(name: "MarstekKit", targets: ["MarstekKit"]),
        // Application layer: repositories, battery monitor, presenters, widget timeline (no SwiftUI/WidgetKit).
        .library(name: "MarstekFeatures", targets: ["MarstekFeatures"]),
    ],
    targets: [
        .target(
            name: "MarstekKit",
            resources: [.process("Resources")],
            swiftSettings: strict
        ),
        .target(
            name: "MarstekFeatures",
            dependencies: ["MarstekKit"],
            swiftSettings: strict
        ),
        .testTarget(
            name: "MarstekKitTests",
            dependencies: ["MarstekKit"],
            resources: [.copy("Fixtures")],
            swiftSettings: strict
        ),
        .testTarget(
            name: "MarstekFeaturesTests",
            dependencies: ["MarstekFeatures", "MarstekKit"],
            swiftSettings: strict
        ),
    ]
)
