import Testing
@testable import LeylineKit

@Suite struct LocalAddressTests {
    /// Private, link-local, multicast and shared ranges, as bytes, like the
    /// core's own test of them.
    @Test(arguments: [[10, 1, 2, 3], [172, 16, 0, 1], [172, 31, 255, 1], [192, 168, 1, 1], [169, 254, 1, 1],
                      [100, 64, 0, 1], [224, 0, 0, 1]] as [[UInt8]])
    func localNetworkRanges(_ bytes: [UInt8]) {
        #expect(LocalAddress.isLocalLiteral(bytes.map(String.init).joined(separator: ".")) == true)
    }

    @Test(arguments: ["fd00::1", "fe80::1%en0", "[fd00::2]", "169.254.1.1", "nas.local", "NAS.LOCAL."])
    func localNetworkTexts(_ host: String) {
        #expect(LocalAddress.isLocalLiteral(host) == true)
    }

    @Test(arguments: ["192.0.2.1", "172.32.0.1", "127.0.0.1", "::1", "100.128.0.1", "2001:db8::1"])
    func elsewhere(_ host: String) {
        #expect(LocalAddress.isLocalLiteral(host) == false)
    }

    @Test func aNameNeedsALookup() {
        #expect(LocalAddress.isLocalLiteral("router.example.com") == nil)
    }
}
