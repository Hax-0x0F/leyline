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
        // The app's side of an RDP session: the helper process, its
        // descriptors and surfaces, reconnection and the clipboard
        // (docs/rdp.md). No view. Its Mach and socket calls keep the Swift 5
        // language mode, as the terminal's do.
        .target(
            name: "LeylineRDP",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // A stand-in for the RDP helper that speaks its protocol without
        // FreeRDP, for LeylineRDPTests. Never put into the app.
        .executableTarget(
            name: "LeylineRDPTestHelper",
            path: "Tests/LeylineRDPTestHelper",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "Leyline",
            dependencies: ["LeylineKit", "LeylineFFI", "LeylineTerminal", "LeylineRDP"],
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
        // The RDP session against the stand-in helper, and against the real
        // helper and a synthetic server when a lab is given (docs/rdp.md).
        .testTarget(
            name: "LeylineRDPTests",
            dependencies: ["LeylineRDP", "LeylineRDPTestHelper"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // The app's own logic that is not in LeylineKit: what a resource's
        // details show, the Debug bridge's checks, and the RDP tab against
        // the stand-in helper.
        .testTarget(
            name: "LeylineTests",
            dependencies: ["Leyline", "LeylineKit", "LeylineFFI", "LeylineRDP", "LeylineRDPTestHelper"],
            swiftSettings: vtHeaders
        ),
    ]
)
