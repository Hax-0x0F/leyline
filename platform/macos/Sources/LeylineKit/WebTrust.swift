import CryptoKit
import Foundation
import Security

// The web tab's rules that need no WebKit, so they can be tested: the key of
// a TLS certificate, the trust decision, the store of keys that a person
// confirmed, which origins a tab may show, and the content rule against
// loopback. **Provisional** until ADR 0008 is accepted, as the SSH tab's
// host keys are.

/// The key of a TLS certificate: the SHA-256 of its SubjectPublicKeyInfo,
/// as `sha256/` and base64, the form of `identity.tls_spki` in shared data.
///
/// No system API gives the SPKI's DER: `SecCertificateCopyKey` gives the
/// key alone (PKCS #1 for RSA, X9.63 for EC, the raw key for Ed25519), and
/// rebuilding the SPKI around it would be another encoder whose bytes must
/// match the certificate's. So the SPKI is cut out of the certificate here,
/// and its key must be the one that the Security framework reads from the
/// same certificate: a certificate that this reader and the system read
/// differently has no key, rather than a pin on a key that TLS never used.
public enum CertificateKey {
    /// The SPKI hash of a certificate, or `nil` if it cannot be read, or
    /// its SPKI does not hold the key that the system reads from it (also
    /// when the system cannot read the key, as for RSA-PSS).
    public static func spkiHash(certificate: SecCertificate) -> String? {
        guard let spki = subjectPublicKeyInfo(SecCertificateCopyData(certificate) as Data),
              let key = SecCertificateCopyKey(certificate),
              let systemKey = SecKeyCopyExternalRepresentation(key, nil) as Data?
        else { return nil }
        return hash(spki: spki, systemKey: systemKey)
    }

    /// The SPKI hash of a certificate in DER, as `spkiHash(certificate:)`.
    public static func spkiHash(certificateDER der: Data) -> String? {
        guard let certificate = SecCertificateCreateWithData(nil, der as CFData) else { return nil }
        return spkiHash(certificate: certificate)
    }

    /// The hash of `spki` if its subjectPublicKey is `systemKey`.
    static func hash(spki: Data, systemKey: Data) -> String? {
        guard let bits = publicKeyBits(spki), bits == systemKey else { return nil }
        return "sha256/" + Data(SHA256.hash(data: spki)).base64EncodedString()
    }

    /// The DER of the SubjectPublicKeyInfo inside a certificate:
    /// Certificate → tbsCertificate → [0] version (optional), serial,
    /// signature, issuer, validity, subject, subjectPublicKeyInfo.
    static func subjectPublicKeyInfo(_ der: Data) -> Data? {
        let bytes = [UInt8](der)
        guard let certificate = DER.element(bytes, at: 0), certificate.tag == 0x30,
              certificate.end == bytes.count,
              let tbs = DER.element(bytes, at: certificate.contentStart), tbs.tag == 0x30,
              tbs.end <= certificate.end else { return nil }
        var offset = tbs.contentStart
        var index = 0
        while offset < tbs.end {
            guard let element = DER.element(bytes, at: offset), element.end <= tbs.end else { return nil }
            // The version is an explicit [0]; without it, fields move up.
            if index == 0 && element.tag == 0xA0 {
                offset = element.end
                continue
            }
            if index == 5 {
                guard element.tag == 0x30 else { return nil }
                return Data(bytes[element.start..<element.end])
            }
            index += 1
            offset = element.end
        }
        return nil
    }

    /// The key inside an SPKI: SEQUENCE { AlgorithmIdentifier, BIT STRING },
    /// the BIT STRING's bytes after its count of unused bits, which must be
    /// zero.
    static func publicKeyBits(_ spki: Data) -> Data? {
        let bytes = [UInt8](spki)
        guard let outer = DER.element(bytes, at: 0), outer.tag == 0x30, outer.end == bytes.count,
              let algorithm = DER.element(bytes, at: outer.contentStart), algorithm.tag == 0x30,
              let bits = DER.element(bytes, at: algorithm.end), bits.tag == 0x03, bits.end == outer.end,
              bits.contentStart < bits.end, bytes[bits.contentStart] == 0 else { return nil }
        return Data(bytes[(bits.contentStart + 1)..<bits.end])
    }
}

/// A minimal DER reader: one element's tag and bounds. Lengths must be in
/// their shortest form, as DER requires.
enum DER {
    struct Element {
        let tag: UInt8
        let start: Int
        let contentStart: Int
        let end: Int
    }

    static func element(_ bytes: [UInt8], at start: Int) -> Element? {
        guard start >= 0, start + 2 <= bytes.count else { return nil }
        let tag = bytes[start]
        var offset = start + 1
        let first = bytes[offset]
        offset += 1
        var length = 0
        if first < 0x80 {
            length = Int(first)
        } else {
            let count = Int(first & 0x7F)
            guard count >= 1, count <= 4, offset + count <= bytes.count, bytes[offset] != 0 else { return nil }
            for _ in 0..<count {
                length = length << 8 | Int(bytes[offset])
                offset += 1
            }
            guard length >= 0x80 else { return nil }
        }
        guard length >= 0, offset + length <= bytes.count else { return nil }
        return Element(tag: tag, start: start, contentStart: offset, end: offset + length)
    }
}

/// The name under which a confirmed certificate key is kept: one per
/// workspace, resource, access entry, host and port, so the same address in
/// two places never shares trust (ADR 0008). A digest, so the file holds no
/// names or addresses.
public enum CertificateAlias {
    public static func make(workspace: String, resource: String, access: String, host: String, port: Int) -> String {
        let parts = ["tls", workspace, resource, access, host.lowercased(), String(port)]
        let digest = SHA256.hash(data: Data(parts.joined(separator: "\u{0}").utf8))
        return "tls-" + digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}

/// What to do with the certificate that a server of the resource's own
/// host presents. **Provisional** until ADR 0008 is accepted.
///
/// The system's trust comes first: a certificate that the system trusts for
/// the host name is accepted, as in a browser, so a renewal with a new key
/// needs nothing. Only a certificate that the system does not trust (a
/// private CA or a self-signed one) needs the person to confirm its key,
/// which is then kept for this access entry, host and port. Where the
/// system trusted a certificate before, one that it does not trust is not
/// a first use: the question says that it changed.
public enum CertificateDecision: Equatable, Sendable {
    /// The system trusts it, and shared data expects it or lists nothing.
    case system
    /// The system does not trust it, and a person confirmed this key.
    case confirmed
    /// First use: show the key and ask. `matchesExpected` is `nil` when
    /// shared data lists no key; a match never grants trust by itself.
    case firstUse(key: String, matchesExpected: Bool?)
    /// The system trusted a certificate of this access entry, host and port
    /// before, no key was confirmed, and it does not trust this one: it may
    /// have expired or been replaced, or another device may be answering.
    /// Show the key and ask, saying so; never as a first use.
    case systemTrustLost(key: String, matchesExpected: Bool?)
    /// Shared data lists expected keys and this is not one of them: stop.
    /// Checked on every connection, also for a certificate that the system
    /// trusts or a key that a person confirmed.
    case notExpected(key: String, expected: [String], confirmedBefore: Bool)
    /// A key was confirmed and the server presents another one, which the
    /// system does not trust: a hard stop with no override.
    case changed(confirmed: String, offered: String)
    /// The certificate cannot be read.
    case unreadable

    /// `systemTrustedBefore`: the system trusted a certificate of this
    /// access entry, host and port before (`CertificateKeyStore.systemTrusted`).
    public static func decide(systemTrusted: Bool, offered: String?, confirmed: String?, expected: [String],
                              systemTrustedBefore: Bool) -> CertificateDecision {
        guard let offered else { return .unreadable }
        if !expected.isEmpty && !expected.contains(offered) {
            return .notExpected(key: offered, expected: expected, confirmedBefore: confirmed == offered)
        }
        if systemTrusted { return .system }
        if let confirmed {
            return confirmed == offered ? .confirmed : .changed(confirmed: confirmed, offered: offered)
        }
        let matches: Bool? = expected.isEmpty ? nil : true
        return systemTrustedBefore ? .systemTrustLost(key: offered, matchesExpected: matches)
                                   : .firstUse(key: offered, matchesExpected: matches)
    }

    /// Whether the connection may go on.
    public var allows: Bool { self == .system || self == .confirmed }
}

/// Certificate keys that a person confirmed, in local state on this
/// computer (ADR 0013): one `alias sha256/…` line each, and one `alias system`
/// line for each place where the system trusted a certificate. Nothing
/// secret.
///
/// **Provisional:** ADR 0004 puts local state in the system keychain, which
/// is not built yet.
public final class CertificateKeyStore: @unchecked Sendable {
    public let file: URL
    private let lock = NSLock()

    public init(file: URL) {
        self.file = file
    }

    /// The marker of `markSystemTrusted`. An older version skips the line,
    /// as it is no key.
    static let systemMark = "system"

    private func read() -> (keys: [String: String], system: Set<String>) {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return ([:], []) }
        var keys: [String: String] = [:]
        var system: Set<String> = []
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count >= 2 else { continue }
            if parts[1] == Self.systemMark { system.insert(String(parts[0])); continue }
            guard parts[1].hasPrefix("sha256/") else { continue }
            // The first line for an alias wins.
            if keys[String(parts[0])] == nil { keys[String(parts[0])] = String(parts[1]) }
        }
        return (keys, system)
    }

    /// The key confirmed for `alias`, if any.
    public func key(for alias: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return read().keys[alias]
    }

    /// Whether the system trusted a certificate at `alias` before.
    public func systemTrusted(for alias: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return read().system.contains(alias)
    }

    /// Records a key that a person confirmed. An alias that has a key is
    /// never changed: a changed key is a hard stop.
    public func confirm(_ key: String, for alias: String) throws {
        lock.lock()
        defer { lock.unlock() }
        guard read().keys[alias] == nil, key.hasPrefix("sha256/"), !key.contains(where: \.isWhitespace) else { return }
        try append("\(alias) \(key)\n")
    }

    /// Records that the system trusted a certificate at `alias`, once. It
    /// is never removed: a later certificate that the system does not
    /// trust is asked about as a change (`CertificateDecision.systemTrustLost`).
    public func markSystemTrusted(_ alias: String) throws {
        lock.lock()
        defer { lock.unlock() }
        guard !read().system.contains(alias), !alias.contains(where: \.isWhitespace) else { return }
        try append("\(alias) \(Self.systemMark)\n")
    }

    /// Adds `line` to the file, which is replaced whole.
    private func append(_ line: String) throws {
        let folder = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        if !text.isEmpty && !text.hasSuffix("\n") { text += "\n" }
        text += line
        let temp = folder.appendingPathComponent(".\(file.lastPathComponent).\(UUID().uuidString)")
        try Data(text.utf8).write(to: temp, options: .withoutOverwriting)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temp.path)
        if FileManager.default.fileExists(atPath: file.path) {
            _ = try FileManager.default.replaceItemAt(file, withItemAt: temp)
        } else {
            try FileManager.default.moveItem(at: temp, to: file)
        }
    }
}

/// A scheme, host and port.
public struct WebOrigin: Hashable, Sendable, CustomStringConvertible {
    public let scheme: String
    public let host: String
    public let port: Int

    public init(scheme: String, host: String, port: Int?) {
        self.scheme = scheme.lowercased()
        // An IPv6 address is compared without its brackets.
        self.host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        self.port = port ?? (self.scheme == "https" ? 443 : 80)
    }

    public init?(url: URL) {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http", let host = url.host(percentEncoded: false),
              !host.isEmpty else { return nil }
        self.init(scheme: scheme, host: host, port: url.port)
    }

    public var isDefaultPort: Bool { port == (scheme == "https" ? 443 : 80) }

    /// `https://host:port`, with brackets around an IPv6 address and without
    /// a default port.
    public var description: String {
        let host = self.host.contains(":") ? "[\(self.host)]" : self.host
        return "\(scheme)://\(host)" + (isDefaultPort ? "" : ":\(port)")
    }
}

/// Which pages a web tab shows: its resource's origin only, and the same
/// host over HTTPS on its default port, where a plain HTTP panel often
/// moves. Any other top-level navigation is stopped and said in words.
public enum WebOriginRule {
    public static func allowed(for target: WebOrigin) -> Set<WebOrigin> {
        var origins: Set<WebOrigin> = [target]
        if target.scheme == "http" { origins.insert(WebOrigin(scheme: "https", host: target.host, port: nil)) }
        return origins
    }

    /// Whether a top-level page at `url` stays in the tab. `about:blank`
    /// does, as WebKit uses it for empty pages.
    public static func allows(_ url: URL, target: WebOrigin) -> Bool {
        if url.absoluteString == "about:blank" { return true }
        guard let origin = WebOrigin(url: url) else { return false }
        return allowed(for: target).contains(origin)
    }
}

/// The WebKit content rule that every web tab gets (ADR 0008, loopback,
/// layer 2): it blocks every load of `127.0.0.0/8`, `0.0.0.0/8`, `::1`, `::`,
/// their IPv4-mapped forms, and `localhost` with its subdomains, whatever
/// the scheme (`http`, `https`, `ws`, `wss`) and whatever loads it (the page,
/// a frame, a script, an image, a form or a WebSocket). WebKit matches the
/// URL after its parser has made it canonical, so `127.1` and
/// `2130706433` arrive as `127.0.0.1`. Content rules support no `|`, so
/// each form is its own rule.
public enum WebLoopbackRule {
    public static let identifier = "leyline-block-loopback-v1"

    /// The part before the host: a scheme and an optional user name.
    static let prefix = "^[a-z][-+.a-z0-9]*://([^/?#@]*@)?"
    /// After the host: an optional port, then the path.
    static let suffix = "(:[0-9]+)?[/?#]"

    public static let hostPatterns = [
        "127\\.[0-9]+\\.[0-9]+\\.[0-9]+\\.?",
        "0\\.[0-9]+\\.[0-9]+\\.[0-9]+\\.?",
        "([^/?#@:]*\\.)?localhost\\.?",
        "\\[::1\\]",
        "\\[::\\]",
        "\\[::ffff:7f[0-9a-f][0-9a-f]:[0-9a-f]+\\]",
        "\\[::ffff:[0-9a-f][0-9a-f]?:[0-9a-f]+\\]",
        "\\[::7f[0-9a-f][0-9a-f]:[0-9a-f]+\\]",
    ]

    public static var filters: [String] { hostPatterns.map { prefix + $0 + suffix } }

    /// The rule list in WebKit's JSON.
    public static var json: String {
        let rules = filters.map { filter -> [String: Any] in
            ["trigger": ["url-filter": filter], "action": ["type": "block"]]
        }
        let data = (try? JSONSerialization.data(withJSONObject: rules, options: [.sortedKeys])) ?? Data("[]".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    /// Whether a URL, as WebKit makes it canonical, matches one of the
    /// rules. For tests: WebKit itself applies the rules in the tab.
    public static func blocks(_ url: String) -> Bool {
        filters.contains { url.range(of: $0, options: [.regularExpression, .caseInsensitive]) != nil }
    }
}

/// The persistent website data store of one resource (ADR 0008: each
/// resource has its own by default). Its identifier is a digest of the
/// workspace and the resource, so it is the same at every launch and never
/// shared between resources or workspaces.
///
/// Seam for the space web store (ADR 0021, proposed): a resource that a
/// person confirmed locally for its space's store would get the space's
/// identifier here instead. Not built in version 1.
public enum WebStoreIdentity {
    public static func identifier(workspace: String, resource: String, salt: String = "") -> UUID {
        var bytes = Array(SHA256.hash(data: Data(["web-store", workspace, resource, salt].joined(separator: "\u{0}").utf8)).prefix(16))
        // A version 8 (custom) UUID, RFC 9562.
        bytes[6] = (bytes[6] & 0x0F) | 0x80
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }
}
