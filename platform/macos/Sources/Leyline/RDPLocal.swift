import AppKit
import Darwin
import Foundation
import LeylineKit

/// A string from the RDP tab's catalogue, Resources/RDP.xcstrings (EN and
/// PL), so its strings stay apart from the other catalogues.
func LR(_ key: String) -> String {
    L10n.bundle.localizedString(forKey: key, value: nil, table: "RDP")
}

/// A formatted string from the RDP tab's catalogue.
func LRf(_ key: String, _ args: CVarArg...) -> String {
    String(format: LR(key), locale: L10n.locale, arguments: args)
}

/// Local state of the RDP tab on this computer, and its helper. Nothing here
/// goes into a workspace (ADR 0013).
enum RDPLocal {
    /// The folder of the RDP tab's own state: the server keys that a person
    /// confirmed. In Application Support, by bundle id, next to the SSH
    /// tab's `ssh` and the web tab's `web` folders, so a Debug build never
    /// shares it. A Debug launch can point it elsewhere with
    /// `--rdp-state-dir`, for tests.
    static let stateFolder: URL = {
        #if DEBUG
        if let path = SSHLocal.launchValue("--rdp-state-dir") { return URL(fileURLWithPath: path, isDirectory: true) }
        #endif
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent(Bundle.main.bundleIdentifier ?? "com.example.leyline", isDirectory: true)
            .appendingPathComponent("rdp", isDirectory: true)
    }()

    /// Confirmed server keys, one `alias sha256/…` line each, with the web
    /// tab's rules: public values only, and a key once kept for an alias is
    /// never replaced (a changed key is a hard stop). **Provisional** until
    /// ADR 0008 is accepted, as the SSH tab's known_hosts.
    static let identities = CertificateKeyStore(file: stateFolder.appendingPathComponent("certificates"))

    /// The helper that run.sh packages. A Debug launch can name another with
    /// `--rdp-helper`, so the GUI loop uses the stand-in helper, which needs
    /// no server (scripts/ui-rdp.sh).
    static var helperPath: String {
        #if DEBUG
        if let path = SSHLocal.launchValue("--rdp-helper") { return path }
        #endif
        return Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/leyline-rdp-helper").path
    }

    /// The clipboard that a shared clipboard uses: the Mac's. A GUI loop's
    /// launch (`--ui-test`, Debug only) uses a named pasteboard of its own,
    /// so the loop never reads or changes the person's clipboard.
    @MainActor static var pasteboard: NSPasteboard {
        #if DEBUG
        if UITestLaunch.isActive { return NSPasteboard(name: NSPasteboard.Name("leyline.ui-test.rdp")) }
        #endif
        return .general
    }

    /// Reads the one password that the core hands over a private socket
    /// (`Logins.handPassword`, the askpass handoff), as UTF-8 bytes without
    /// the line break that ends it. The socket takes one connection and is
    /// removed before the value is written. The bytes go straight into the
    /// helper's pipe; the caller zeroes them.
    nonisolated static func readHandedPassword(socket path: String) -> [UInt8]? {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            for (i, b) in bytes.enumerated() { raw[i] = b }
        }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, size) == 0 }
        }
        guard connected else { return nil }
        var timeout = timeval(tv_sec: 10, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var out: [UInt8] = []
        var buffer = [UInt8](repeating: 0, count: 512)
        while out.count <= 1026 {
            let n = read(fd, &buffer, buffer.count)
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { break }
            out += buffer[0..<n]
        }
        buffer.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
        if out.last == UInt8(ascii: "\n") { out.removeLast() }
        guard !out.isEmpty, out.count <= 1024 else {
            out.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
            return nil
        }
        return out
    }
}
