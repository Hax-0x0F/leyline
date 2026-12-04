// swift-tools-version: 6.2
// Test app for prototype 6 (RDP helper) on macOS. Not the macOS shell.
import PackageDescription

let package = Package(
    name: "RdpProbe",
    platforms: [.macOS(.v26)],
    targets: [
        .executableTarget(
            name: "RdpProbe",
            path: "app",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
