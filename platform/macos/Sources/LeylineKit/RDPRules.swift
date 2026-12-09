import CryptoKit
import Foundation

// The RDP tab's rules that need no window: where it connects, how the
// server's identity is kept and compared, when a lost link is asked about,
// the desktop's size and the keyboard's scan codes (platform/macos/docs/rdp.md).

/// The host and port of an `rdp` access entry. The core gives terminal and
/// VNC entries their own target call; RDP has none yet, so the tab applies
/// the same rules to the resolved entry here: no route, a plain host, and a
/// port that is not 0.
public enum RDPAddressRule {
    public static let defaultPort: UInt16 = 3389
    /// The longest host name, as in DNS.
    public static let maxHost = 253

    /// Whether `host` is a plain host name or address: letters, digits and
    /// `.:%_-`, starting with a letter or digit, so the helper can never read
    /// it as an option (the core's rule for SSH hosts).
    public static func hostIsValid(_ host: String) -> Bool {
        guard let first = host.unicodeScalars.first, host.utf8.count <= maxHost else { return false }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.:%_-")
        let alnum = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        return alnum.contains(first) && host.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    /// Whether a user name can go to the helper as one argument: not empty,
    /// no control characters, and not starting with a hyphen. `DOMAIN\user`
    /// and `user@domain` are allowed.
    public static func userIsValid(_ user: String) -> Bool {
        !user.isEmpty && !user.hasPrefix("-") && user.utf8.count <= 256
            && !user.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }
}

/// The name under which a confirmed server identity is kept: a digest of the
/// workspace, resource, access entry, host and port, so the file holds no
/// names or addresses and the same address in two places never shares trust
/// (as `HostKeyAlias` and `CertificateAlias`).
public enum RDPIdentityAlias {
    public static func make(workspace: String, resource: String, access: String, host: String, port: UInt16) -> String {
        let parts = ["rdp", workspace, resource, access, host.lowercased(), String(port)]
        let digest = SHA256.hash(data: Data(parts.joined(separator: "\u{0}").utf8))
        return "rdp-" + digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}

/// The forms of an RDP server's fingerprints. The helper reports SHA-256 in
/// hex; the public key's is the SPKI hash, the same value that a workspace's
/// `tls_spki` and the web tab's confirmed keys hold as `sha256/` and base64.
public enum RDPFingerprintText {
    /// 64 lowercase hex digits as `sha256/` and base64, or nil.
    public static func spki(hex: String) -> String? {
        guard let data = bytes(hex), data.count == 32 else { return nil }
        return "sha256/" + data.base64EncodedString()
    }

    /// `sha256/` and base64 as 64 lowercase hex digits, for the helper.
    public static func hex(spki: String) -> String? {
        guard spki.hasPrefix("sha256/"), let data = Data(base64Encoded: String(spki.dropFirst(7))), data.count == 32 else {
            return nil
        }
        return data.map { String(format: "%02x", $0) }.joined()
    }

    /// `AB:CD:…`, as a certificate viewer shows a SHA-256 fingerprint.
    public static func colons(hex: String) -> String {
        var pairs: [String] = []
        var chars = Array(hex.uppercased())
        while chars.count >= 2 {
            pairs.append(String(chars.prefix(2)))
            chars.removeFirst(2)
        }
        return pairs.joined(separator: ":")
    }

    static func bytes(_ hex: String) -> Data? {
        let chars = Array(hex.lowercased())
        guard chars.count % 2 == 0, chars.allSatisfy(\.isHexDigit) else { return nil }
        var out = Data()
        var i = 0
        while i < chars.count {
            guard let b = UInt8(String(chars[i...i + 1]), radix: 16) else { return nil }
            out.append(b)
            i += 2
        }
        return out
    }
}

/// When the tab asks before reconnecting. A link lost in the first seconds
/// of a connection that a person just started is tried again without a
/// question: the person is still waiting for it (a fresh Windows session was
/// seen to end after 5 s, docs/findings/rdp.md). Later, or after a
/// reconnection, a person decides (ADR 0004: nothing is tried again by
/// itself).
public enum RDPReconnectRule {
    /// The first seconds of a new connection.
    public static let grace: TimeInterval = 10

    /// `connectedFor`: seconds since the connection that a person started
    /// was first connected; nil if it never was. `reconnectedBefore`: this
    /// connection already came back once.
    public static func asks(connectedFor: TimeInterval?, reconnectedBefore: Bool) -> Bool {
        guard let connectedFor, !reconnectedBefore else { return true }
        return connectedFor >= grace
    }
}

/// The remote desktop's size for a view, in pixels, and the scale that
/// keeps text the size it has on this Mac.
public struct RDPDesktopSize: Equatable, Sendable {
    public let width: Int
    public let height: Int
    /// Percent: 100 on a standard display, 200 on Retina.
    public let scale: Int

    public init(width: Int, height: Int, scale: Int) {
        self.width = width
        self.height = height
        self.scale = scale
    }

    /// RDP's display control takes 200 to 8192 pixels each way, and an even
    /// width; the scale is 100 to 500.
    public static func fit(points width: Double, _ height: Double, backingScale: Double) -> RDPDesktopSize {
        let factor = max(1, min(backingScale, 5))
        var w = Int((width * factor).rounded(.down))
        var h = Int((height * factor).rounded(.down))
        w = min(max(w, 200), 8192)
        h = min(max(h, 200), 8192)
        w -= w % 2
        return RDPDesktopSize(width: w, height: h, scale: Int((factor * 100).rounded()))
    }
}

/// Scan codes (set 1, with 0x100 for an extended key) for a Mac key code,
/// by position. Characters go as Unicode text instead; scan codes are for
/// keys that type no character and for Control combinations.
public enum RDPKeyMap {
    public static let leftControl: UInt16 = 0x1D
    public static let leftShift: UInt16 = 0x2A
    public static let leftAlt: UInt16 = 0x38

    /// Keys that type no character: Return, Tab, Delete, Escape, arrows,
    /// Home, End, Page Up and Down, Forward Delete, Help (Insert) and the
    /// function keys.
    public static let nonText: Set<UInt16> = [
        0x24, 0x30, 0x33, 0x35, 0x4C, 0x7B, 0x7C, 0x7D, 0x7E, 0x73, 0x77, 0x74, 0x79, 0x75, 0x72,
        0x7A, 0x78, 0x63, 0x76, 0x60, 0x61, 0x62, 0x64, 0x65, 0x6D, 0x67, 0x6F,
    ]

    public static func scanCode(keyCode: UInt16) -> UInt16? { table[keyCode] }

    static let table: [UInt16: UInt16] = [
        // Letters.
        0x00: 0x1E, 0x0B: 0x30, 0x08: 0x2E, 0x02: 0x20, 0x0E: 0x12, 0x03: 0x21, 0x05: 0x22, 0x04: 0x23,
        0x22: 0x17, 0x26: 0x24, 0x28: 0x25, 0x25: 0x26, 0x2E: 0x32, 0x2D: 0x31, 0x1F: 0x18, 0x23: 0x19,
        0x0C: 0x10, 0x0F: 0x13, 0x01: 0x1F, 0x11: 0x14, 0x20: 0x16, 0x09: 0x2F, 0x0D: 0x11, 0x07: 0x2D,
        0x10: 0x15, 0x06: 0x2C,
        // Digits and punctuation.
        0x12: 0x02, 0x13: 0x03, 0x14: 0x04, 0x15: 0x05, 0x17: 0x06, 0x16: 0x07, 0x1A: 0x08, 0x1C: 0x09,
        0x19: 0x0A, 0x1D: 0x0B, 0x1B: 0x0C, 0x18: 0x0D, 0x21: 0x1A, 0x1E: 0x1B, 0x29: 0x27, 0x27: 0x28,
        0x32: 0x29, 0x2A: 0x2B, 0x2B: 0x33, 0x2F: 0x34, 0x2C: 0x35, 0x0A: 0x56, 0x31: 0x39,
        // Keys that type no character.
        0x24: 0x1C, 0x30: 0x0F, 0x33: 0x0E, 0x35: 0x01, 0x4C: 0x11C,
        0x7B: 0x14B, 0x7C: 0x14D, 0x7D: 0x150, 0x7E: 0x148,
        0x73: 0x147, 0x77: 0x14F, 0x74: 0x149, 0x79: 0x151, 0x75: 0x153, 0x72: 0x152,
        0x7A: 0x3B, 0x78: 0x3C, 0x63: 0x3D, 0x76: 0x3E, 0x60: 0x3F, 0x61: 0x40, 0x62: 0x41, 0x64: 0x42,
        0x65: 0x43, 0x6D: 0x44, 0x67: 0x57, 0x6F: 0x58,
        // The keypad.
        0x52: 0x52, 0x53: 0x4F, 0x54: 0x50, 0x55: 0x51, 0x56: 0x4B, 0x57: 0x4C, 0x58: 0x4D, 0x59: 0x47,
        0x5B: 0x48, 0x5C: 0x49, 0x41: 0x53, 0x43: 0x37, 0x45: 0x4E, 0x4E: 0x4A, 0x4B: 0x135,
    ]
}
