// swift-tools-version: 6.2
// Test app for prototype 4 (web panels) on macOS. Not the macOS shell.
import PackageDescription

let package = Package(
    name: "WebProbe",
    platforms: [.macOS(.v26)],
    targets: [
        .executableTarget(
            name: "WebProbe",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
