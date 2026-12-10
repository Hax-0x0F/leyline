import AppKit
import Foundation
import LeylineFFI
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

/// A synthetic `ssh-ed25519` key: the type string and 32 bytes.
func syntheticEd25519Key() -> SSHPublicKey {
    var blob = Data()
    func put(_ d: Data) {
        var len = UInt32(d.count).bigEndian
        blob.append(Data(bytes: &len, count: 4))
        blob.append(d)
    }
    put(Data("ssh-ed25519".utf8))
    put(Data(repeating: 0x2a, count: 32))
    return SSHPublicKey(type: "ssh-ed25519", base64: blob.base64EncodedString())!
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
                    "RSA keys shorter than 2048 bits are weak by current standards. The device’s owner can replace the key with a longer one.",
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

    // MARK: Exact text (issue #4, F5)

    /// The labels of an alert's accessory view, in order.
    private func facts(_ alert: NSAlert) -> [NSTextField] {
        (alert.accessoryView as? NSStackView)?.arrangedSubviews.compactMap { $0 as? NSTextField } ?? []
    }

    /// The facts start where the informative text starts (or the title, when
    /// there is no informative text), on the laid-out alert.
    @Test func theFactsAlignWithTheTextAbove() throws {
        let key = syntheticRSAKey(bits: 2048)
        let alert = SSHHostKeyAlerts.firstUseAlert(key: key, matchesExpected: nil, addressChanged: false,
                                                   resourceName: "lab router", target: "192.0.2.10, port 22")
        alert.layout()
        let content = try #require(alert.window.contentView)
        func find(_ text: String, in view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.stringValue == text { return field }
            for sub in view.subviews { if let found = find(text, in: sub) { return found } }
            return nil
        }
        let info = try #require(find(alert.informativeText, in: content))
        let first = try #require(facts(alert).first)
        let infoX = info.convert(info.bounds, to: nil).minX
        let factX = first.convert(first.bounds, to: nil).minX
        #expect(abs(infoX - factX) < 0.5, Comment(rawValue: "informative \(infoX), facts \(factX)"))
        let binding = SSHLoginFlow.bindingAlert(
            BindingSummary(access: "a", protocol: .ssh, origin: nil, address: "192.0.2.21", port: 22, account: ShownText(text: "root", cut: false, suspicious: false),
                           method: "password", credentialKind: "vault", credential: "kdbx:lab / x", unverifiedTarget: false, emergency: false),
            resourceName: "lab router", accessName: "SSH as admin")
        binding.layout()
        let bindingContent = try #require(binding.window.contentView)
        let title = try #require(find(binding.messageText, in: bindingContent))
        let firstFact = try #require(facts(binding).first)
        #expect(abs(title.convert(title.bounds, to: nil).minX - firstFact.convert(firstFact.bounds, to: nil).minX) < 0.5)
    }

    /// The fingerprint is never in the hyphenated informative text: it has
    /// its own monospaced line in the accessory view, with its label for
    /// VoiceOver, and the line is exactly the fingerprint.
    @Test func theFirstUseFingerprintHasItsOwnUnhyphenatedLine() {
        let key = syntheticRSAKey(bits: 2048)
        for addressChanged in [false, true] {
            let alert = SSHHostKeyAlerts.firstUseAlert(key: key, matchesExpected: nil, addressChanged: addressChanged,
                                                       resourceName: "lab router", target: "192.0.2.10, port 22")
            #expect(!alert.informativeText.contains("SHA256"))
            let lines = facts(alert)
            let fingerprint = lines.first { $0.stringValue == key.fingerprint }
            #expect(fingerprint?.accessibilityLabel() == LS("Fingerprint"))
            #expect(lines.first?.stringValue == SSHHostKeyAlerts.keyLines(key)[0])
            #expect(alert.accessoryView?.frame.width == AlertFacts.width + AlertFacts.leadingInset)
            #expect(lines.allSatisfy { $0.isSelectable })
        }
    }

    /// GUI round 5b, F-HK2: on the changed-key stop each key line sits
    /// directly above its fingerprint, and the weak-key note comes after the
    /// fingerprint, without saying that the person can still connect.
    @Test func aChangedKeyWithAWeakRSAKeyKeepsEachLineAboveItsFingerprint() {
        let old = syntheticEd25519Key(), new = syntheticRSAKey(bits: 1024)
        let lines = SSHHostKeyAlerts.changedFacts(confirmed: old, offered: new)
        let stopNote = LS("RSA keys shorter than 2048 bits are weak by current standards. The device’s owner can replace the key with a longer one.")
        #expect(lines == [
            .text(LSf("Confirmed key: %@", LSf("%@-bit %@", "256", "Ed25519"))),
            .exact(old.fingerprint, label: LS("Fingerprint of the confirmed key")),
            .text(LSf("Offered key: %@", LSf("%@-bit %@", "1024", "RSA"))),
            .exact(new.fingerprint, label: LS("Fingerprint of the offered key")),
            .text(stopNote),
        ])
        #expect(!lines.contains(.text(SSHHostKeyAlerts.noteTexts(new.strength!)[0])))
        for language in ["en", "pl"] {
            let note = sshString("RSA keys shorter than 2048 bits are weak by current standards. The device’s owner can replace the key with a longer one.", language: language)
            #expect(!note.contains("connect") && !note.contains("połącz"), "\(language): \(note)")
        }
    }

    /// The not-expected stop: the same order, then the expected fingerprints.
    @Test func aNotExpectedWeakRSAKeyKeepsItsLineAboveItsFingerprint() {
        let key = syntheticRSAKey(bits: 1024)
        let stopNote = LS("RSA keys shorter than 2048 bits are weak by current standards. The device’s owner can replace the key with a longer one.")
        for confirmedBefore in [false, true] {
            let lines = SSHHostKeyAlerts.notExpectedFacts(key: key, expected: ["SHA256:one", "SHA256:two"], confirmedBefore: confirmedBefore)
            #expect(lines == [
                .text(LSf(confirmedBefore ? "Confirmed key: %@" : "Offered key: %@", LSf("%@-bit %@", "1024", "RSA"))),
                .exact(key.fingerprint, label: confirmedBefore ? LS("Fingerprint of the confirmed key") : LS("Fingerprint of the offered key")),
                .text(stopNote),
                .text(LS("Fingerprints that the workspace expects:")),
                .exact("SHA256:one", label: LS("Expected fingerprint")),
                .exact("SHA256:two", label: LS("Expected fingerprint")),
            ])
        }
    }

    /// First use is unchanged: key line, the note that says the person can
    /// still connect, then the fingerprint.
    @Test func theFirstUseWeakRSAKeyKeepsItsOrderAndNote() {
        let key = syntheticRSAKey(bits: 1024)
        let alert = SSHHostKeyAlerts.firstUseAlert(key: key, matchesExpected: nil, addressChanged: false,
                                                   resourceName: "lab router", target: "192.0.2.10, port 22")
        let shown = facts(alert).map(\.stringValue)
        #expect(Array(shown.prefix(3)) == [
            LSf("Key: %@", LSf("%@-bit %@", "1024", "RSA")),
            LS("RSA keys shorter than 2048 bits are weak by current standards. You can still connect, and the device’s owner can replace the key with a longer one."),
            key.fingerprint,
        ])
    }

    /// Hyphenation is off on every line, an exact value wraps only between
    /// characters in a monospaced font, and no character is added.
    @Test func factsAreNeverHyphenated() {
        let value = "SHA256:Oyv7SD9xUNZOtuBLUoyFWOtuUZ85IErfzm95v3EXdag"
        for line in [AlertFacts.Line.text("Uses: lab / aaaaaaaa-0000-4000-8000-000000000001"), .exact(value, label: "x")] {
            let text = AlertFacts.attributed(line)
            let style = text.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
            #expect(style?.hyphenationFactor == 0 && style?.usesDefaultHyphenation == false)
            if case .exact = line {
                #expect(text.string == value)
                #expect(style?.lineBreakMode == .byCharWrapping)
                #expect((text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.isFixedPitch == true)
            }
        }
    }

    /// A fingerprint is shown at the body size, not the alert's small text,
    /// and still fits one line of the facts (issue #75).
    @Test func aFingerprintIsAtTheBodySizeOnOneLine() {
        let fingerprint = "SHA256:" + String(repeating: "W", count: 43)
        let text = AlertFacts.attributed(.exact(fingerprint, label: "Fingerprint"))
        #expect((text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.pointSize == NSFont.systemFontSize)
        // A label's text sits 2 points inside its frame on each side.
        let rect = text.boundingRect(with: NSSize(width: AlertFacts.width - 4, height: 1000), options: [.usesLineFragmentOrigin])
        #expect(rect.height < NSFont.systemFontSize * 2)
    }

    /// The binding and emergency screens: every line in the accessory view,
    /// exactly as `bindingLines` gives it, and no informative text to
    /// hyphenate. The UUID stays whole in EN and in the longer PL lines.
    @Test func theBindingScreenKeepsIdsWhole() {
        let root = ShownText(text: "root", cut: false, suspicious: false)
        let binding = BindingSummary(access: "a", protocol: .ssh, origin: nil, address: "192.0.2.21", port: 22, account: root, method: "password",
                                     credentialKind: "vault", credential: "kdbx:lab / aaaaaaaa-0000-4000-8000-000000000001",
                                     unverifiedTarget: false, emergency: false)
        let alert = SSHLoginFlow.bindingAlert(binding, resourceName: "lab router", accessName: "SSH as admin")
        #expect(alert.informativeText.isEmpty)
        #expect(facts(alert).map(\.stringValue) == SSHLoginFlow.bindingLines(binding, accessName: "SSH as admin"))
        #expect(facts(alert).contains { $0.stringValue.contains("aaaaaaaa-0000-4000-8000-000000000001") })
        let emergency = SSHLoginFlow.emergencyAlert(target: "192.0.2.21", port: 22, account: root, accessName: "SSH as admin",
                                                    binding: binding, resourceName: "lab router")
        #expect(emergency.informativeText.isEmpty)
        #expect(facts(emergency).map(\.stringValue)
            == SSHLoginFlow.emergencyLines(target: "192.0.2.21", port: binding.port, account: root, accessName: "SSH as admin", binding: binding))
    }
}
