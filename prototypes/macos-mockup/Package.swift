// swift-tools-version: 6.0
// A throwaway, clickable mock-up of Leyline's main window. Not the macOS shell.
import PackageDescription

let package = Package(
    name: "LeylineMockup",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "LeylineMockup",
            resources: [.process("Resources")]
        ),
    ]
)
