import Foundation
import LeylineFFI

/// The small rules of the shell's side of logins from vaults (ADR 0004),
/// without AppKit, so they can be tested. What is safe is decided by the
/// core (`Logins`); these only map its answers and the app's settings.
public enum LoginRules {
    /// The automatic lock time, from the local preference: 1 to 240
    /// minutes, 15 when unset or out of range (decided on 2026-12-02; the
    /// settings window comes later).
    public static let defaultAutoLockMinutes: UInt32 = 15

    public static func autoLockMinutes(_ stored: Int?) -> UInt32 {
        guard let stored, (1...240).contains(stored) else { return defaultAutoLockMinutes }
        return UInt32(stored)
    }

    /// The server's answer for the core, as OpenSSH's outcome shows it.
    /// Only an accepted login is `accepted`; a rejection is `rejected`; any
    /// other end is `unknown`, which the core treats as a rejection.
    public static func result(_ outcome: SSHOutcome) -> LoginResult {
        switch outcome {
        case .authenticated: .accepted
        case .rejected: .rejected
        case .hostKeyRefused, .unreachable, .other: .unknown
        }
    }

    /// Where the helper programs and `bw`'s data are: the helpers sit in the
    /// app bundle's `Contents/Helpers`, `bw`'s data in Application Support.
    public static func helperPaths(bundle: URL, support: URL, bwProgram: String?) -> HelperPaths {
        let helpers = bundle.appendingPathComponent("Contents/Helpers", isDirectory: true)
        return HelperPaths(vaultHelper: helpers.appendingPathComponent("leyline-vault-helper").path,
                           bwProgram: bwProgram?.isEmpty == false ? bwProgram : nil,
                           bwData: support.appendingPathComponent("bw", isDirectory: true).path)
    }

    /// The askpass helper in the app bundle.
    public static func askpassHelper(bundle: URL) -> String {
        bundle.appendingPathComponent("Contents/Helpers/leyline-askpass").path
    }

    /// The port that OpenSSH will really use: the entry's, else 22. The
    /// binding names it (never a default that the core fills in).
    public static func port(_ port: UInt16?) -> UInt16 { port ?? 22 }

    /// A secure field's text as bytes for the core, which seals them at
    /// once. Swift's own copy cannot be cleared; the caller empties the
    /// field (best effort, ADR 0004).
    public static func bytes(_ text: String) -> Data { Data(text.utf8) }
}
