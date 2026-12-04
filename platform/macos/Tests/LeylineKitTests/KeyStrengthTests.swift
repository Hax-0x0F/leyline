import Foundation
import Testing
@testable import LeylineKit

/// A synthetic `ssh-rsa` blob whose modulus has exactly `bits` bits, written
/// as an mpint (with a leading zero byte when the top bit is set).
private func rsaKey(bits: Int) -> SSHPublicKey {
    var blob = Data()
    func put(_ d: Data) {
        var len = UInt32(d.count).bigEndian
        blob.append(Data(bytes: &len, count: 4))
        blob.append(d)
    }
    var n = [UInt8](repeating: 0x5a, count: (bits + 7) / 8)
    let top = bits % 8 == 0 ? 8 : bits % 8
    n[0] = UInt8(1 << (top - 1))
    if n[0] & 0x80 != 0 { n.insert(0, at: 0) }
    put(Data("ssh-rsa".utf8))
    put(Data([0x01, 0x00, 0x01]))
    put(Data(n))
    return SSHPublicKey(type: "ssh-rsa", base64: blob.base64EncodedString())!
}

@Suite struct KeyStrengthTests {
    /// Issue #48: the confirmation shows the type and size of the key.
    @Test func rsaSizeComesFromTheModulus() {
        for bits in [768, 1023, 1024, 2047, 2048, 3072, 4096] {
            #expect(rsaKey(bits: bits).strength == KeyStrength(algorithm: .rsa, bits: bits), "\(bits)")
        }
    }

    /// A real key made with `ssh-keygen -t rsa -b 1024` for this test only:
    /// `ssh-keygen -lf` printed `1024 SHA256:IKyH/fsM/L7wwu9c87ctuxOVNFPve9VEi9qOzjsBmPI`.
    @Test func rsaSizeMatchesSSHKeygen() {
        let line = "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAAAgQDJP2sPDukQahroL/8bpNSFI2gwbgx3URw4HGg2gO1cWT0ITqFwxJ0wRdcwFe55k2o5C3rqiESQKAA2L3J5hyawAD6c3lpLioChdeaTvVe7+G3rxd0dhBaaOwaNSSJmu6SC/VpI2yKl0MJzyhhQby3b/f56vYeiqjbXjwiz9byJjw=="
        let key = SSHPublicKey.parse(publicKeyLine: line)!
        #expect(key.fingerprint == "SHA256:IKyH/fsM/L7wwu9c87ctuxOVNFPve9VEi9qOzjsBmPI")
        #expect(key.strength == KeyStrength(algorithm: .rsa, bits: 1024))
        #expect(key.strength?.notes == [.rsaBelow2048])
    }

    @Test func otherTypesTakeTheirSizeFromTheType() {
        func key(_ type: String) -> SSHPublicKey {
            var blob = Data()
            var len = UInt32(type.utf8.count).bigEndian
            blob.append(Data(bytes: &len, count: 4))
            blob.append(Data(type.utf8))
            blob.append(Data(repeating: 7, count: 36))
            return SSHPublicKey(type: type, base64: blob.base64EncodedString())!
        }
        #expect(key("ssh-ed25519").strength == KeyStrength(algorithm: .ed25519, bits: 256))
        #expect(key("ecdsa-sha2-nistp256").strength == KeyStrength(algorithm: .ecdsa, bits: 256))
        #expect(key("ecdsa-sha2-nistp384").strength == KeyStrength(algorithm: .ecdsa, bits: 384))
        #expect(key("ecdsa-sha2-nistp521").strength == KeyStrength(algorithm: .ecdsa, bits: 521))
    }

    /// The notes inform and never block; RSA at 2048 bits and more has none.
    @Test func notesForShortRSADSAAndSHA1() {
        #expect(rsaKey(bits: 2047).strength?.notes == [.rsaBelow2048])
        #expect(rsaKey(bits: 2048).strength?.notes == [])
        #expect(KeyStrength(algorithm: .dsa, bits: 1024).notes == [.dsa])
        #expect(KeyStrength(algorithm: .rsa, bits: 1024, sha1Signature: true).notes == [.rsaBelow2048, .sha1Signature])
        #expect(KeyStrength(algorithm: .ecdsa, bits: 256, sha1Signature: true).notes == [.sha1Signature])
        #expect(KeyStrength(algorithm: .ed25519, bits: 256).notes == [])
    }

    /// A blob that is cut short, or has bytes after the modulus, has no size.
    @Test func aDamagedRSABlobHasNoSize() {
        let good = Data(base64Encoded: rsaKey(bits: 2048).base64)!
        #expect(SSHPublicKey.rsaModulusBits(good) == 2048)
        #expect(SSHPublicKey.rsaModulusBits(good.dropLast()) == nil)
        #expect(SSHPublicKey.rsaModulusBits(good + Data([0])) == nil)
        #expect(SSHPublicKey.rsaModulusBits(Data()) == nil)
    }
}
