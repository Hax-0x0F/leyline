import Foundation

/// The algorithm and size of a public key, and the notes a person should
/// read before trusting it (issue #48). An SSH host key fills it now; a web
/// or RDP certificate's key fills it later, from `SecKeyCopyAttributes` and
/// the certificate's signature algorithm. Facts:
/// [crypto findings](../../../../docs/findings/crypto.md#weak-keys-and-signatures).
///
/// It only informs: no note ever blocks a connection.
public struct KeyStrength: Equatable, Hashable, Sendable {
    public enum Algorithm: Equatable, Hashable, Sendable {
        case rsa, dsa, ecdsa, ed25519, ed448

        /// The name people know, the same in every language.
        public var name: String {
            switch self {
            case .rsa: "RSA"
            case .dsa: "DSA"
            case .ecdsa: "ECDSA"
            case .ed25519: "Ed25519"
            case .ed448: "Ed448"
            }
        }
    }

    /// A short note shown with the key. Never a block.
    public enum Note: Equatable, Hashable, Sendable {
        /// An RSA key below 2048 bits.
        case rsaBelow2048
        /// A DSA key.
        case dsa
        /// The key is signed with SHA-1 (a certificate's signature).
        case sha1Signature
    }

    public let algorithm: Algorithm
    /// The size in bits: the RSA modulus, the curve's size, or DSA's `p`.
    public let bits: Int
    /// Whether the key comes with a SHA-1 signature. An SSH host key never
    /// does: Leyline accepts RSA host keys only with SHA-2 signatures
    /// (`SSHPublicKey.hostKeyAlgorithms`).
    public let sha1Signature: Bool

    public init(algorithm: Algorithm, bits: Int, sha1Signature: Bool = false) {
        self.algorithm = algorithm
        self.bits = bits
        self.sha1Signature = sha1Signature
    }

    /// The notes, in the order a person reads them.
    public var notes: [Note] {
        var notes: [Note] = []
        if algorithm == .rsa && bits < 2048 { notes.append(.rsaBelow2048) }
        if algorithm == .dsa { notes.append(.dsa) }
        if sha1Signature { notes.append(.sha1Signature) }
        return notes
    }
}

extension SSHPublicKey {
    /// The key's algorithm and size, read from the key blob for RSA and from
    /// the type for the others. `nil` only for a blob that cannot be read.
    public var strength: KeyStrength? {
        switch type {
        case "ssh-ed25519": KeyStrength(algorithm: .ed25519, bits: 256)
        case "ecdsa-sha2-nistp256": KeyStrength(algorithm: .ecdsa, bits: 256)
        case "ecdsa-sha2-nistp384": KeyStrength(algorithm: .ecdsa, bits: 384)
        case "ecdsa-sha2-nistp521": KeyStrength(algorithm: .ecdsa, bits: 521)
        case "ssh-rsa": Data(base64Encoded: base64).flatMap(Self.rsaModulusBits).map { KeyStrength(algorithm: .rsa, bits: $0) }
        default: nil
        }
    }

    /// The bit length of the modulus in an `ssh-rsa` blob: the strings
    /// `ssh-rsa`, `e` and `n` (RFC 4253, section 6.6), each with a 4-byte
    /// length. `n` is an mpint, so a leading zero byte is not counted.
    static func rsaModulusBits(_ blob: Data) -> Int? {
        let bytes = [UInt8](blob)
        var offset = 0
        func next() -> ArraySlice<UInt8>? {
            guard offset + 4 <= bytes.count else { return nil }
            let len = bytes[offset..<offset + 4].reduce(0) { $0 << 8 | Int($1) }
            offset += 4
            guard len <= bytes.count - offset else { return nil }
            defer { offset += len }
            return bytes[offset..<offset + len]
        }
        guard let name = next(), String(decoding: name, as: UTF8.self) == "ssh-rsa",
              next() != nil, let n = next(), offset == bytes.count
        else { return nil }
        guard let first = n.firstIndex(where: { $0 != 0 }) else { return nil }
        let significant = n[first...]
        return (significant.count - 1) * 8 + (8 - significant.first!.leadingZeroBitCount)
    }
}
