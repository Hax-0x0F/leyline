// swift-tools-version: 6.2
// Leyline's macOS shell. Build it with run.sh, which first builds the Rust
// library and writes the Swift bindings that the targets below need.
import Foundation
import PackageDescription

/// Where scripts/build-core.sh puts the Rust library and the bindings.
let coreBuild = Context.packageDirectory + "/.build/leyline-ffi"
/// Where scripts/build-vt.sh puts libghostty-vt: the static library only,
/// and its headers.
let vtBuild = Context.packageDirectory + "/.build/ghostty-vt"
/// The headers of libghostty-vt, for every target that imports the terminal.
let vtHeaders: [SwiftSetting] = [.unsafeFlags(["-Xcc", "-I", "-Xcc", vtBuild + "/include"])]

let package = Package(
    name: "Leyline",
    defaultLocalization: "en",
    platforms: [.macOS(.v26)],
    targets: [
        // The C header and module map that UniFFI writes for the Rust library.
        .systemLibrary(name: "LeylineFFIC", path: "Sources/LeylineFFIC"),
        // The Swift bindings that UniFFI writes. Generated code, so it keeps
        // the Swift 5 language mode that UniFFI targets.
        .target(
            name: "LeylineFFI",
            dependencies: ["LeylineFFIC"],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [.unsafeFlags(["-L", coreBuild + "/lib"])]
        ),
        // Logic without AppKit, so it can be tested: Markdown blocks, text
        // that is safe to show, the sidebar filter and Open Quickly's order.
        .target(name: "LeylineKit", dependencies: ["LeylineFFI"]),
        // libghostty-vt, the terminal's parser (ADR 0008), linked statically.
        .systemLibrary(name: "CGhosttyVT", path: "Sources/CGhosttyVT"),
        // The terminal: Leyline's own view and PTY on libghostty-vt. Its C
        // callbacks and locks keep the Swift 5 language mode.
        .target(
            name: "LeylineTerminal",
            dependencies: ["CGhosttyVT"],
            swiftSettings: vtHeaders + [.swiftLanguageMode(.v5)],
            linkerSettings: [.unsafeFlags(["-L", vtBuild + "/lib"])]
        ),
        .executableTarget(
            name: "Leyline",
            dependencies: ["LeylineKit", "LeylineFFI", "LeylineTerminal"],
            resources: [.process("Resources")],
            swiftSettings: vtHeaders
        ),
        .testTarget(
            name: "LeylineKitTests",
            dependencies: ["LeylineKit", "LeylineFFI"]
        ),
        // The terminal fed with synthetic output, without a window.
        .testTarget(
            name: "LeylineTerminalTests",
            dependencies: ["LeylineTerminal"],
            swiftSettings: vtHeaders
        ),
        // The app's own logic that is not in LeylineKit: what a resource's
        // details show, and the Debug bridge's checks.
        .testTarget(
            name: "LeylineTests",
            dependencies: ["Leyline", "LeylineKit", "LeylineFFI"],
            swiftSettings: vtHeaders
        ),
    ]
)
