import CryptoKit
import Foundation

/// One SSH public key: a host key, or a key in the agent. Never a private key.
public struct SSHPublicKey: Equatable, Hashable, Sendable {
    /// The key type as OpenSSH writes it, such as `ssh-ed25519`.
    public let type: String
    /// The key blob, in base64, as in a known_hosts or `.pub` line.
    public let base64: String
    /// The comment after the key, if any (agent keys).
    public let comment: String

    public init?(type: String, base64: String, comment: String = "") {
        guard Self.types.contains(type), let blob = Data(base64Encoded: base64), !blob.isEmpty,
              Self.blobType(blob) == type
        else { return nil }
        self.type = type
        self.base64 = base64
        self.comment = comment
    }

    /// Key types that Leyline confirms, best first.
    public static let types = [
        "ssh-ed25519", "ecdsa-sha2-nistp256", "ecdsa-sha2-nistp384", "ecdsa-sha2-nistp521", "ssh-rsa",
    ]

    /// The type named inside the blob, which must match the line's.
    static func blobType(_ blob: Data) -> String? {
        guard blob.count >= 4 else { return nil }
        let len = blob.prefix(4).reduce(0) { $0 << 8 | Int($1) }
        guard len > 0, len <= 64, blob.count >= 4 + len else { return nil }
        return String(data: blob.subdata(in: 4..<(4 + len)), encoding: .ascii)
    }

    /// `SHA256:` and the unpadded base64 of the blob's SHA-256, as OpenSSH
    /// shows it.
    public var fingerprint: String {
        let digest = SHA256.hash(data: Data(base64Encoded: base64) ?? Data())
        return "SHA256:" + Data(digest).base64EncodedString().replacingOccurrences(of: "=", with: "")
    }

    /// The host key algorithms that accept exactly this key type.
    public var hostKeyAlgorithms: [String] {
        type == "ssh-rsa" ? ["rsa-sha2-512", "rsa-sha2-256"] : [type]
    }

    /// The line for a `.pub` file.
    public var publicKeyLine: String { "\(type) \(base64)" }

    /// Parses `type base64 [comment]`, as `ssh-add -L` prints it.
    public static func parse(publicKeyLine line: String) -> SSHPublicKey? {
        let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        guard parts.count >= 2 else { return nil }
        return SSHPublicKey(type: String(parts[0]), base64: String(parts[1]), comment: parts.count > 2 ? String(parts[2]) : "")
    }

    /// The keys that `ssh-add -L` listed, in order, without repeats.
    public static func parseAgentList(_ output: String) -> [SSHPublicKey] {
        var seen = Set<String>()
        return output.split(whereSeparator: \.isNewline).compactMap { parse(publicKeyLine: String($0)) }
            .filter { seen.insert($0.base64).inserted }
    }

    /// The keys in `ssh-keyscan` output (`host type base64` lines), best type
    /// first. Comment lines and keys of other types are left out.
    public static func parseKeyscan(_ output: String) -> [SSHPublicKey] {
        let keys = output.split(whereSeparator: \.isNewline).compactMap { line -> SSHPublicKey? in
            guard !line.hasPrefix("#") else { return nil }
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count >= 3 else { return nil }
            return SSHPublicKey(type: String(parts[1]), base64: String(parts[2]))
        }
        return keys.sorted { (types.firstIndex(of: $0.type) ?? 99) < (types.firstIndex(of: $1.type) ?? 99) }
    }
}

/// The name under which a host key is kept: one per workspace, resource,
/// access entry, host and port, so the same address in two places never
/// shares trust (ADR 0008: a resource is identified by its id, never by its
/// address), and a changed host or port asks again. It is a digest, so the
/// file holds no names or addresses.
public enum HostKeyAlias {
    public static func make(workspace: String, resource: String, access: String, host: String, port: UInt16?) -> String {
        let parts = [workspace, resource, access, host, String(port ?? 22)]
        let digest = SHA256.hash(data: Data(parts.joined(separator: "\u{0}").utf8))
        return "leyline-" + digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// The name of the access entry alone, without its address: it shows
    /// that a key was confirmed for this entry at another host or port. Also
    /// a digest.
    public static func entry(workspace: String, resource: String, access: String) -> String {
        let digest = SHA256.hash(data: Data(["entry", workspace, resource, access].joined(separator: "\u{0}").utf8))
        return "entry-" + digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}

/// What to do with the host key that the server offers, before connecting.
/// **Provisional** until ADR 0008 is accepted.
public enum HostKeyDecision: Equatable, Sendable {
    /// This key was confirmed before, and shared data expects it or lists
    /// nothing: connect, and OpenSSH checks it again.
    case known(SSHPublicKey)
    /// First use: show the fingerprint and ask. `matchesExpected` says
    /// whether it is one that shared data lists (`nil` if shared data lists
    /// none). A match never grants trust by itself. `addressChanged` says
    /// that a key was confirmed for this access entry at another host or
    /// port, so the question is about a changed address, not a new entry.
    case firstUse(SSHPublicKey, matchesExpected: Bool?, addressChanged: Bool)
    /// Shared data lists expected fingerprints and the key is not one of
    /// them: stop, before any login. `confirmedBefore` says that a person
    /// had confirmed this key: the workspace expects another one now. This
    /// is checked on every connection, not only the first.
    case notExpected(SSHPublicKey, expected: [String], confirmedBefore: Bool)
    /// A key was confirmed, and the server offers other keys but not that
    /// one: stop. No override (provisional).
    case changed(confirmed: SSHPublicKey, offered: SSHPublicKey)
    /// The server offered no key of a type that Leyline confirms, or did
    /// not answer at all (down, no VPN, a timeout). Not a change of key:
    /// the person can connect again when it is reachable.
    case unreachable

    /// Decides from the key confirmed for this alias, the keys that the
    /// server offers, the expected fingerprints in shared data, and whether
    /// a key was confirmed for this access entry at another address.
    public static func decide(confirmed: SSHPublicKey?, offered: [SSHPublicKey], expected: [String],
                              addressChanged: Bool = false) -> HostKeyDecision {
        // Nothing offered says nothing about the key: no answer is not a
        // change, and must not look like one.
        guard let best = offered.first else { return .unreachable }
        if let confirmed {
            guard offered.contains(where: { $0.type == confirmed.type && $0.base64 == confirmed.base64 }) else {
                return .changed(confirmed: confirmed, offered: offered.first(where: { $0.type == confirmed.type }) ?? best)
            }
            // Expected values are checked every time: a team may add the
            // real key after someone confirmed another one.
            if !expected.isEmpty && !expected.contains(confirmed.fingerprint) {
                return .notExpected(confirmed, expected: expected, confirmedBefore: true)
            }
            return .known(confirmed)
        }
        if expected.isEmpty { return .firstUse(best, matchesExpected: nil, addressChanged: addressChanged) }
        // Any offered key that shared data expects is the one to confirm.
        if let match = offered.first(where: { expected.contains($0.fingerprint) }) {
            return .firstUse(match, matchesExpected: true, addressChanged: addressChanged)
        }
        return .notExpected(best, expected: expected, confirmedBefore: false)
    }
}

/// Why `ssh-keyscan` gave no key, read from what it writes to its standard
/// error.
public enum HostKeyScanFailure: Equatable, Sendable {
    /// The host name has no address.
    case unresolvedName
    /// The device answered the connection and refused it: nothing listens on
    /// this port. `ssh-keyscan` writes the same line for this as for a server
    /// that closes at once (`write (127.0.0.1): Broken pipe`, OpenSSH 10.5p1
    /// on macOS 27.2, 2026-12-15), so the app finds it out by connecting to
    /// the port itself after the scan found no key (`SSHLocal.scanHostKeys`).
    case refused
    /// Anything else: down, a timeout, no VPN, or no key of a type that
    /// Leyline confirms.
    case noAnswer

    /// A name that does not resolve gives a line `getaddrinfo <host>:
    /// <reason>` (observed with OpenSSH 10.5p1 on macOS 27.2, 2026-12-10).
    /// A timeout writes nothing.
    public static func read(errors: String) -> HostKeyScanFailure {
        errors.split(whereSeparator: \.isNewline).contains { $0.hasPrefix("getaddrinfo ") } ? .unresolvedName : .noAnswer
    }
}

/// Leyline's own known_hosts, in local state on this computer
/// ([ADR 0013](../../../../docs/adr/0013-repository-boundaries.md)). It is
/// never the person's `~/.ssh/known_hosts`, which Leyline neither reads nor
/// writes. It holds public host keys under aliases, and nothing secret.
///
/// **Provisional:** ADR 0004 decides that local state goes in the system
/// keychain, which is not built yet, and ADR 0008, which describes trust on
/// first use, is proposed.
public final class KnownHostsStore: @unchecked Sendable {
    public let file: URL
    private let lock = NSLock()

    public init(file: URL) {
        self.file = file
    }

    private struct Line {
        let key: SSHPublicKey
        /// The access entry's name (`HostKeyAlias.entry`), in the comment.
        let entry: String?
    }

    private func read() -> [String: Line] {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return [:] }
        var keys: [String: Line] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count >= 3, let key = SSHPublicKey(type: String(parts[1]), base64: String(parts[2])) else { continue }
            let entry = parts.count > 3 && parts[3].hasPrefix("entry-") ? String(parts[3]) : nil
            // The first line for an alias wins; a later one is never used.
            if keys[String(parts[0])] == nil { keys[String(parts[0])] = Line(key: key, entry: entry) }
        }
        return keys
    }

    /// The key confirmed for `alias`, if any.
    public func key(for alias: String) -> SSHPublicKey? {
        lock.lock()
        defer { lock.unlock() }
        return read()[alias]?.key
    }

    /// Whether a key was confirmed for the access entry `entry` under
    /// another alias, that is at another host or port.
    public func hasKey(forEntry entry: String, otherThan alias: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return read().contains { $0.key != alias && $0.value.entry == entry }
    }

    /// Records a key that a person confirmed, with the access entry it
    /// belongs to. An alias that already has a key is never changed (a
    /// changed key is a hard stop).
    public func confirm(_ key: SSHPublicKey, for alias: String, entry: String? = nil) throws {
        lock.lock()
        defer { lock.unlock() }
        guard read()[alias] == nil else { return }
        let folder = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        if !text.isEmpty && !text.hasSuffix("\n") { text += "\n" }
        text += Self.line(alias: alias, key: key) + (entry.map { " " + $0 } ?? "") + "\n"
        let temp = folder.appendingPathComponent(".known_hosts.\(UUID().uuidString)")
        try Data(text.utf8).write(to: temp, options: .withoutOverwriting)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temp.path)
        if FileManager.default.fileExists(atPath: file.path) {
            _ = try FileManager.default.replaceItemAt(file, withItemAt: temp)
        } else {
            try FileManager.default.moveItem(at: temp, to: file)
        }
    }

    /// One known_hosts line.
    public static func line(alias: String, key: SSHPublicKey) -> String {
        "\(alias) \(key.type) \(key.base64)"
    }
}
