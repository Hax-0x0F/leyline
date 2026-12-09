import Foundation
import LeylineKit
import Testing

/// The RDP tab's rules that need no window.
struct RDPRulesTests {
    @Test func hostsArePlainNamesOrAddressesThatCannotBeOptions() {
        for good in ["rdp.example.com", "192.0.2.10", "2001:db8::1", "host_1", "fe80::1%en0"] {
            #expect(RDPAddressRule.hostIsValid(good), "\(good)")
        }
        for bad in ["", "-oProxy", "a b", "host;rm", "ąę.example.com", String(repeating: "a", count: 254)] {
            #expect(!RDPAddressRule.hostIsValid(bad), "\(bad)")
        }
    }

    @Test func userNamesTakeDomainsButNoControlCharactersOrLeadingHyphen() {
        #expect(RDPAddressRule.userIsValid("EXAMPLE\\ops"))
        #expect(RDPAddressRule.userIsValid("ops@example.com"))
        #expect(RDPAddressRule.userIsValid("Jan Kowalski"))
        #expect(!RDPAddressRule.userIsValid(""))
        #expect(!RDPAddressRule.userIsValid("-x"))
        #expect(!RDPAddressRule.userIsValid("ops\nroot"))
    }

    @Test func theKeyFingerprintIsTheSPKIHashOfTheWebTabAndTheWorkspace() {
        let hex = String(repeating: "cd", count: 32)
        let spki = RDPFingerprintText.spki(hex: hex)
        #expect(spki == "sha256/" + Data(repeating: 0xCD, count: 32).base64EncodedString())
        #expect(RDPFingerprintText.hex(spki: spki!) == hex)
        #expect(RDPFingerprintText.spki(hex: "abc") == nil)
        #expect(RDPFingerprintText.hex(spki: "sha256/short") == nil)
        #expect(RDPFingerprintText.colons(hex: "0a1b2c") == "0A:1B:2C")
    }

    @Test func theAliasNamesNothingAndDiffersByEntryHostAndPort() {
        let a = RDPIdentityAlias.make(workspace: "w", resource: "r", access: "rdp", host: "Host.example.com", port: 3389)
        #expect(a.hasPrefix("rdp-") && a.count == 36 && !a.contains("example"))
        #expect(a == RDPIdentityAlias.make(workspace: "w", resource: "r", access: "rdp", host: "host.example.com", port: 3389))
        #expect(a != RDPIdentityAlias.make(workspace: "w", resource: "r", access: "rdp", host: "host.example.com", port: 3390))
        #expect(a != RDPIdentityAlias.make(workspace: "w", resource: "r2", access: "rdp", host: "host.example.com", port: 3389))
    }

    @Test func aLinkLostInTheFirstSecondsOfAFirstConnectionIsNotAsked() {
        #expect(!RDPReconnectRule.asks(connectedFor: 2, reconnectedBefore: false))
        #expect(RDPReconnectRule.asks(connectedFor: RDPReconnectRule.grace, reconnectedBefore: false))
        #expect(RDPReconnectRule.asks(connectedFor: 2, reconnectedBefore: true))
        #expect(RDPReconnectRule.asks(connectedFor: nil, reconnectedBefore: false))
    }

    @Test func theDesktopFollowsTheViewInPixelsWithinRDPLimits() {
        #expect(RDPDesktopSize.fit(points: 801, 600, backingScale: 2) == RDPDesktopSize(width: 1602, height: 1200, scale: 200))
        #expect(RDPDesktopSize.fit(points: 1001, 50, backingScale: 1) == RDPDesktopSize(width: 1000, height: 200, scale: 100))
        #expect(RDPDesktopSize.fit(points: 9000, 9000, backingScale: 2).width == 8192)
    }

    @Test func keysThatTypeNoCharacterHaveScanCodes() {
        for code in RDPKeyMap.nonText { #expect(RDPKeyMap.scanCode(keyCode: code) != nil, "\(code)") }
        #expect(RDPKeyMap.scanCode(keyCode: 0x00) == 0x1E)  // A
        #expect(RDPKeyMap.scanCode(keyCode: 0x7E) == 0x148)  // Up, extended
        #expect(RDPKeyMap.scanCode(keyCode: 0x24) == 0x1C)  // Return
    }
}
