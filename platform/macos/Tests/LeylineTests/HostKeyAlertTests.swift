import AppKit
import Foundation
import LeylineKit
import Testing
@testable import Leyline

/// A synthetic `ssh-rsa` key whose modulus has exactly `bits` bits.
func syntheticRSAKey(bits: Int) -> SSHPublicKey {
    var blob = Data()
    func put(_ d: Data) {
        var len = UInt32(d.count).bigEndian
        blob.append(Data(bytes: &len, count: 4))
        blob.append(d)
    }
    var n = [UInt8](repeating: 0x5a, count: (bits + 7) / 8)
    n[0] = 0x80
    n.insert(0, at: 0)
    put(Data("ssh-rsa".utf8))
    put(Data([0x01, 0x00, 0x01]))
    put(Data(n))
    return SSHPublicKey(type: "ssh-rsa", base64: blob.base64EncodedString())!
}

/// A string of the SSH catalogue in one language, whatever the system's.
func sshString(_ key: String, language: String) -> String {
    let path = Bundle.module.path(forResource: language, ofType: "lproj")!
    return Bundle(path: path)!.localizedString(forKey: key, value: "MISSING", table: "SSH")
}

@MainActor
@Suite struct HostKeyAlertTests {
    /// Issue #48: the confirmation shows the type and size, and a note for
    /// an RSA key below 2048 bits. The note never blocks.
    @Test func theKeyLineShowsTypeSizeAndNote() {
        let short = SSHHostKeyAlerts.keyLines(syntheticRSAKey(bits: 1024))
        #expect(short.count == 2)
        #expect(short[0] == LSf("Key: %@", LSf("%@-bit %@", "1024", "RSA")))
        #expect(short[0].contains("1024") && !short[0].contains("1,024") && !short[0].contains("1\u{A0}024"))
        #expect(SSHHostKeyAlerts.keyLines(syntheticRSAKey(bits: 4096)).count == 1)
        let changed = SSHHostKeyAlerts.keyLines(syntheticRSAKey(bits: 2048), title: "Offered key: %@")
        #expect(changed == [LSf("Offered key: %@", LSf("%@-bit %@", "2048", "RSA"))])
        for strength in [KeyStrength(algorithm: .dsa, bits: 1024), KeyStrength(algorithm: .ecdsa, bits: 256, sha1Signature: true)] {
            #expect(SSHHostKeyAlerts.noteTexts(strength).count == 1)
        }
    }

    /// Every string of the key lines and notes is in EN and PL, and the
    /// Polish size agrees with its number.
    @Test func theKeyStringsAreInBothLanguages() {
        let keys = ["Key: %@", "Confirmed key: %@", "Offered key: %@", "%@-bit %@",
                    "RSA keys shorter than 2048 bits are weak by current standards. You can still connect, and the device’s owner can replace the key with a longer one.",
                    "DSA is an old algorithm that current standards no longer allow for new signatures.",
                    "This key is signed with SHA-1, which current standards no longer allow for signatures."]
        for key in keys {
            let en = sshString(key, language: "en"), pl = sshString(key, language: "pl")
            #expect(en != "MISSING" && pl != "MISSING" && pl != en, "\(key)")
        }
        let size = { (language: String, bits: Int) in
            String(format: sshString("%@-bit %@", language: language), locale: Locale(identifier: language), String(bits), "RSA")
        }
        #expect(size("en", 3072) == "3072-bit RSA")
        #expect(size("pl", 15360) == "RSA 15360-bitowy")
    }
}
