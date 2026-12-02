// swift-tools-version: 6.2
// Prototype 16: libghostty-vt and SwiftTerm as the terminal of the macOS
// shell. A throwaway test app, not the shell. Build with run.sh, which sets
// PKG_CONFIG_PATH and P16_VT_OUT for the libghostty-vt build from build-vt.sh.
import Foundation
import PackageDescription

// Where build-vt.sh installed libghostty-vt. The app finds the dylib there.
let vtLib = (ProcessInfo.processInfo.environment["P16_VT_OUT"] ?? "/nonexistent") + "/lib"

let package = Package(
    name: "P16Terminal",
    platforms: [.macOS(.v14)],
    dependencies: [
        // SwiftTerm 1.21.0, the latest release of the 1.x API (branch v1.x),
        // commit 222bb3b8dfeeb64ebc37873f5564e5fd241fcbb5. MIT.
        .package(url: "https://github.com/migueldeicaza/SwiftTerm", exact: "1.21.0"),
    ],
    targets: [
        .systemLibrary(name: "CGhosttyVT", pkgConfig: "libghostty-vt"),
        .target(
            name: "P16Kit",
            dependencies: ["CGhosttyVT", .product(name: "SwiftTerm", package: "SwiftTerm")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "p16",
            dependencies: ["P16Kit", .product(name: "SwiftTerm", package: "SwiftTerm")],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", vtLib])]
        ),
    ]
)
