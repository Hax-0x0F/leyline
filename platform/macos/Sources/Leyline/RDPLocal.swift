import AppKit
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
}
