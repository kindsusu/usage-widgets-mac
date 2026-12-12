// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "UsageWidgetsMac",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "ClaudeUsageBar", targets: ["ClaudeUsageBar"]),
        .executable(name: "CodexUsageBar", targets: ["CodexUsageBar"]),
        .executable(name: "AgyUsageBar", targets: ["AgyUsageBar"]),
    ],
    targets: [
        .target(name: "UsageCore", swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "ClaudeUsageBar", dependencies: ["UsageCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "CodexUsageBar", dependencies: ["UsageCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "AgyUsageBar", dependencies: ["UsageCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "UsageCoreTests", dependencies: ["UsageCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
