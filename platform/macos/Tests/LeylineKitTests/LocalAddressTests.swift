import Testing
@testable import LeylineKit

@Suite struct LocalAddressTests {
    /// Addresses outside the documentation ranges are built from numbers, as
    /// the core's own test does. Private, link-local, multicast and shared:
    @Test(arguments: [[10, 1, 2, 3], [172, 16, 0, 1], [172, 31, 255, 1], [192, 168, 1, 1], [169, 254, 1, 1],
                      [100, 64, 0, 1], [224, 0, 0, 1]] as [[UInt8]])
    func localNetworkRanges(_ bytes: [UInt8]) {
        #expect(LocalAddress.isLocalLiteral(Self.text(bytes)) == true)
    }

    @Test(arguments: ["fd00::1", "fe80::1%en0", "[fd00::2]", "nas.local", "NAS.LOCAL."])
    func localNetworkTexts(_ host: String) {
        #expect(LocalAddress.isLocalLiteral(host) == true)
    }

    /// Just past the private and shared ranges, loopback and documentation.
    @Test(arguments: [[192, 0, 2, 1], [172, 32, 0, 1], [127, 0, 0, 1], [100, 128, 0, 1]] as [[UInt8]])
    func elsewhereRanges(_ bytes: [UInt8]) {
        #expect(LocalAddress.isLocalLiteral(Self.text(bytes)) == false)
    }

    @Test(arguments: ["::1", "2001:db8::1"])
    func elsewhereTexts(_ host: String) {
        #expect(LocalAddress.isLocalLiteral(host) == false)
    }

    private static func text(_ bytes: [UInt8]) -> String { bytes.map(String.init).joined(separator: ".") }

    @Test func aNameNeedsALookup() {
        #expect(LocalAddress.isLocalLiteral("router.example.com") == nil)
    }
}
