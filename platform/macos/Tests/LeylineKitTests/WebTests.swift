import Foundation
import Testing
import WebKit
@testable import LeylineKit

// Synthetic self-signed certificates made for these tests only (openssl,
// 2026-12-02), with the SPKI hashes that openssl gives for them. No private
// key is kept anywhere.
private let ecCertificate = "MIIBbTCCARKgAwIBAgIUVyP1nEMqJYR9cSW5jXCzjfBqRBMwCgYIKoZIzj0EAwIwHDEaMBgGA1UEAwwRcGFuZWwuZXhhbXBsZS5jb20wHhcNMjYxMjAyMjIwMDQxWhcNMzYxMTI5MjIwMDQxWjAcMRowGAYDVQQDDBFwYW5lbC5leGFtcGxlLmNvbTBZMBMGByqGSM49AgEGCCqGSM49AwEHA0IABJFHgrvMuU7Y2R5CM+Ldgjl0SK6tCnbflHgu2oJ9qPf/IXc9oNdOdH9aY9OOn0HYbiYfU/jC8b8HNERCC8kVctyjMjAwMB0GA1UdDgQWBBTv/jC3AkRqPc+eO8uI80PyQh52TDAPBgNVHRMBAf8EBTADAQH/MAoGCCqGSM49BAMCA0kAMEYCIQCUmBMRHdYJGNkfAE4D/OZZWJFX4krxhhqckAlMeHqOQwIhALG2SzmpH85N4Gkmny2eFTsN44Oi2lD5XO3Uxhg36CNh"
private let ecKey = "sha256/jdSjEo2JGC3ydgxDL+MOIh77asOViowBsRJE7TqaMeg="
private let rsaCertificate = "MIIC8DCCAdigAwIBAgIUNhK5J8V3m8uhYTTl1GYz0oLtquUwDQYJKoZIhvcNAQELBQAwGDEWMBQGA1UEAwwNYi5leGFtcGxlLmNvbTAeFw0yNjEyMDIyMjAwNDFaFw0zNjExMjkyMjAwNDFaMBgxFjAUBgNVBAMMDWIuZXhhbXBsZS5jb20wggEiMA0GCSqGSIb3DQEBAQUAA4IBDwAwggEKAoIBAQC0nZnJErVWNqhK5g0aM69P7OnbnutT6Txcow26UtG6YNKePIUB597L+KmoFMY0osclxSexK9AM8UDWtUzjghrNHkEaaPTI9dKTv5AVTyBgIy9EOhk0kT94vkRxokPkqJVfsLputQYuyLZ+jw3draTOVRtZtqUI64HmbtjPYQS2obmvwy4xkuF3wxKiQs8YEWhZvLdtYycCSvo8BtIzZ02jyWH4DM9diyq9IjzJth5zpUCRfIv4g/3mmO0+Copap5zl3n40QJqGrwS1dWSb1rBYzpGWL7x0KECskGDOCE6aWGGdMP8d2Dwkjf1/vrISn9ZajttLIHrDuVdw+I7Kk7dlAgMBAAGjMjAwMB0GA1UdDgQWBBRSOgzzf9yF4gvTQtZ1Xx8n/uMXpzAPBgNVHRMBAf8EBTADAQH/MA0GCSqGSIb3DQEBCwUAA4IBAQCIDKcwqziyRYiafwVsQSMWsbb9XIkyJkLs4d80WCfFZO89CXbksTpYlwR4n5rmqajnycCbv1BsWh58bgikAL4ggOjVv9FYoxfzsBEjOOZgciH2UG49ElU2SAcDYud/pgD++EYtrDC3lPVP7siS2Sk5kb8royGL/hEeE5iJz3dH+douAjq9mpioAyryWp6DVMcC1pcBlBWMR1LCssV1ZidMgs+LX/oXUaGXj0cnnwUi/IzGInPMri046wguTG4BP4iRxc74Xw1VQ+NNDblG9YE1cyIOQ6TQaQZYDgP1jl/qaEz20bhcvzvCBY+eP62rgE5095QpsMWs/C6M+mMoYwJo"
private let rsaKey = "sha256/H/apfSv13CGXWJizMGahWRjLooIx8BZPS4URXBucHZk="
// Two more (openssl 4.1.1, 2026-12-10): Ed25519, which the Security
// framework reads, and RSA-PSS, whose key it does not read.
private let ed25519Certificate = "MIIBRjCB+aADAgECAhQiPsMRdF+h30gu2AKvlOQ5x7lDbjAFBgMrZXAwGzEZMBcGA1UEAwwQaG9zdC5leGFtcGxlLmNvbTAeFw0yNjEyMTAyMDEyNTlaFw0zNjEyMDcyMDEyNTlaMBsxGTAXBgNVBAMMEGhvc3QuZXhhbXBsZS5jb20wKjAFBgMrZXADIQATBXZGk8HHsVOGKhhh8zBImzJAZQ4pO7SWbkVUW3wI9aNPME0wHQYDVR0OBBYEFPqh/a+UmLElz1MrS0acCJWOTQBtMA8GA1UdEwEB/wQFMAMBAf8wGwYDVR0RBBQwEoIQaG9zdC5leGFtcGxlLmNvbTAFBgMrZXADQQDBDOT7awCyCM/AJlcSv2SkmyEMRAmMitVdRdykeMH5HwPkiN8Qq81Cl3f9JfxZyDyUMuUCe7l11bR/g3/pRZ0J"
private let ed25519Key = "sha256/uwqaMhCVkM4INZoxWTdhBfBJFlU99r0/KEREoBV2aBI="
private let rsaPSSCertificate = "MIIDeTCCAi2gAwIBAgIUJqr/HwjBNm6oWJjhFlrRntKrN7YwQQYJKoZIhvcNAQEKMDSgDzANBglghkgBZQMEAgEFAKEcMBoGCSqGSIb3DQEBCDANBglghkgBZQMEAgEFAKIDAgEgMBsxGTAXBgNVBAMMEGhvc3QuZXhhbXBsZS5jb20wHhcNMjYxMjEwMjAxMjU5WhcNMzYxMjA3MjAxMjU5WjAbMRkwFwYDVQQDDBBob3N0LmV4YW1wbGUuY29tMIIBIDALBgkqhkiG9w0BAQoDggEPADCCAQoCggEBAL3EI+0R6GprYYH1KCRBOm+Zc3VxF/4/OhYlSYK+ktJiq3wPLTibOnIjJISGZHJ61Q3blV3tmmfDgFi/q2YVkMVs0SBFir2oelnIJcEdMAR6kFMZa5kxkFrTk0bO0nrcJs7MhhVkV1rO2PrR35zvqNTOmcctn5l4WPxqa1XlFMAEZa9AWBR7dicpO0ff+GdTJGl9f/bj+wlzCeRiq9JFYRL2Br4Sn3D8F6Sh0/ep4dRLpjlxttdK6PY2vWLU/8d5/AV+OKKN4Txwzm2XJEW2m5TvLc07XAJY7h3JOP29GTmLi1hQa0IgMUw3zWIVLxTRvN01hgr2lLxQVVjSHp2vNzsCAwEAAaNPME0wHQYDVR0OBBYEFHivET8OUhDwJzXNGVulyw2OgThzMA8GA1UdEwEB/wQFMAMBAf8wGwYDVR0RBBQwEoIQaG9zdC5leGFtcGxlLmNvbTBBBgkqhkiG9w0BAQowNKAPMA0GCWCGSAFlAwQCAQUAoRwwGgYJKoZIhvcNAQEIMA0GCWCGSAFlAwQCAQUAogMCASADggEBADSdC07yyAkyZMcc8JOTxdCEWC/bIRsavkBAGjtjIJimGesMv1q+C9I1EjdEQjofJNFsyMFRxZOCJnFCrE0zei+EgikkE5pn7UwHO1MQbMGnRlSU1GYVF+EYn+4NOx1s2IBE+9rDXD7z051nTzpbs5o3llf4MCpUksL3NuPBlyKYIVQoiIW5lPZcFEHR1jaxzooZMW90x7Cr+kxrPpVsNo0WC6Z70Pz37RWggau77bavpB1+4iHk18/nVKNLEniIvLvcgsuVHNRh/W8YHg+082SGJOVjHyHCLPEqhtl51xR05I1Ums8584XQHDiGiLi/m1zLweaDsKSMsY8/oqlU7gI="

@Test func certificateKeysMatchOpenSSL() {
    #expect(CertificateKey.spkiHash(certificateDER: Data(base64Encoded: ecCertificate)!) == ecKey)
    #expect(CertificateKey.spkiHash(certificateDER: Data(base64Encoded: rsaCertificate)!) == rsaKey)
    #expect(CertificateKey.spkiHash(certificateDER: Data([0x30, 0x03, 0x02, 0x01])) == nil)
    #expect(CertificateKey.spkiHash(certificateDER: Data()) == nil)
    // A cut certificate is not read.
    #expect(CertificateKey.spkiHash(certificateDER: Data(base64Encoded: ecCertificate)!.prefix(100)) == nil)
    #expect(CertificateKey.spkiHash(certificateDER: Data(base64Encoded: ed25519Certificate)!) == ed25519Key)
    // A key that the system cannot read gives no key here either.
    #expect(CertificateKey.spkiHash(certificateDER: Data(base64Encoded: rsaPSSCertificate)!) == nil)
}

/// The SPKI cut out here must hold the key that the Security framework
/// reads: an SPKI with another key, as a reader that parsed the
/// certificate differently would give, has no hash.
@Test func theCertificateKeyIsTheOneTheSystemReads() throws {
    for (base64, hash) in [(ecCertificate, ecKey), (rsaCertificate, rsaKey), (ed25519Certificate, ed25519Key)] {
        let der = try #require(Data(base64Encoded: base64))
        let certificate = try #require(SecCertificateCreateWithData(nil, der as CFData))
        let system = try #require(SecCertificateCopyKey(certificate).flatMap { SecKeyCopyExternalRepresentation($0, nil) as Data? })
        let spki = try #require(CertificateKey.subjectPublicKeyInfo(der))
        #expect(CertificateKey.publicKeyBits(spki) == system)
        #expect(CertificateKey.hash(spki: spki, systemKey: system) == hash)
        #expect(CertificateKey.spkiHash(certificate: certificate) == hash)
    }
    let ec = try #require(CertificateKey.subjectPublicKeyInfo(Data(base64Encoded: ecCertificate)!))
    let rsa = try #require(CertificateKey.subjectPublicKeyInfo(Data(base64Encoded: rsaCertificate)!))
    let rsaBits = try #require(CertificateKey.publicKeyBits(rsa))
    #expect(CertificateKey.hash(spki: ec, systemKey: rsaBits) == nil)
    var flipped = try #require(CertificateKey.publicKeyBits(ec))
    flipped[flipped.count - 1] ^= 1
    #expect(CertificateKey.hash(spki: ec, systemKey: flipped) == nil)
}

/// DER gives each length in its shortest form; the reader refuses another.
@Test func aLengthNotInItsShortestFormIsRefused() {
    #expect(DER.element([0x04, 0x01, 0xAA], at: 0)?.end == 3)
    #expect(DER.element([0x04, 0x81, 0x01, 0xAA], at: 0) == nil)
    #expect(DER.element([0x04, 0x82, 0x00, 0x01, 0xAA], at: 0) == nil)
    let long = [UInt8]([0x04, 0x81, 0x80]) + [UInt8](repeating: 0, count: 0x80)
    #expect(DER.element(long, at: 0)?.end == long.count)
}

@Test func certificateDecisions() {
    let a = "sha256/AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
    let b = "sha256/BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB="
    // The system's trust comes first; a confirmed key does not override it.
    #expect(CertificateDecision.decide(systemTrusted: true, offered: a, confirmed: nil, expected: [], systemTrustedBefore: false) == .system)
    #expect(CertificateDecision.decide(systemTrusted: true, offered: a, confirmed: b, expected: [], systemTrustedBefore: false) == .system)
    // Expected keys are checked every time, also for a trusted certificate.
    #expect(CertificateDecision.decide(systemTrusted: true, offered: a, confirmed: nil, expected: [b], systemTrustedBefore: false)
        == .notExpected(key: a, expected: [b], confirmedBefore: false))
    #expect(CertificateDecision.decide(systemTrusted: false, offered: a, confirmed: a, expected: [b], systemTrustedBefore: false)
        == .notExpected(key: a, expected: [b], confirmedBefore: true))
    // Not trusted by the system: first use, confirmed, or changed.
    #expect(CertificateDecision.decide(systemTrusted: false, offered: a, confirmed: nil, expected: [], systemTrustedBefore: false)
        == .firstUse(key: a, matchesExpected: nil))
    #expect(CertificateDecision.decide(systemTrusted: false, offered: a, confirmed: nil, expected: [a], systemTrustedBefore: false)
        == .firstUse(key: a, matchesExpected: true))
    #expect(CertificateDecision.decide(systemTrusted: false, offered: a, confirmed: a, expected: [], systemTrustedBefore: false) == .confirmed)
    #expect(CertificateDecision.decide(systemTrusted: false, offered: b, confirmed: a, expected: [], systemTrustedBefore: false)
        == .changed(confirmed: a, offered: b))
    #expect(CertificateDecision.decide(systemTrusted: false, offered: nil, confirmed: a, expected: [], systemTrustedBefore: false) == .unreadable)
    #expect(!CertificateDecision.firstUse(key: a, matchesExpected: nil).allows)
}

/// Where the system trusted a certificate before, a certificate that it
/// does not trust is asked about as a change, never as a first use. A
/// confirmed key and the expected keys still come first.
@Test func anUntrustedCertificateAfterATrustedOneIsNotAFirstUse() {
    let a = "sha256/AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
    let b = "sha256/BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB="
    #expect(CertificateDecision.decide(systemTrusted: false, offered: a, confirmed: nil, expected: [], systemTrustedBefore: true)
        == .systemTrustLost(key: a, matchesExpected: nil))
    #expect(CertificateDecision.decide(systemTrusted: false, offered: a, confirmed: nil, expected: [a], systemTrustedBefore: true)
        == .systemTrustLost(key: a, matchesExpected: true))
    #expect(!CertificateDecision.systemTrustLost(key: a, matchesExpected: nil).allows)
    #expect(CertificateDecision.decide(systemTrusted: true, offered: a, confirmed: nil, expected: [], systemTrustedBefore: true) == .system)
    #expect(CertificateDecision.decide(systemTrusted: false, offered: a, confirmed: a, expected: [], systemTrustedBefore: true) == .confirmed)
    #expect(CertificateDecision.decide(systemTrusted: false, offered: b, confirmed: a, expected: [], systemTrustedBefore: true)
        == .changed(confirmed: a, offered: b))
    #expect(CertificateDecision.decide(systemTrusted: false, offered: a, confirmed: nil, expected: [b], systemTrustedBefore: true)
        == .notExpected(key: a, expected: [b], confirmedBefore: false))
}

@Test func certificateStoreRemembersWhereTheSystemTrusted() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("leyline-tls-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = CertificateKeyStore(file: dir.appendingPathComponent("certificates"))
    let alias = CertificateAlias.make(workspace: "w", resource: "r", access: "web", host: "panel.example.com", port: 443)
    let other = CertificateAlias.make(workspace: "w", resource: "r", access: "web", host: "panel.example.com", port: 8443)
    #expect(!store.systemTrusted(for: alias))
    try store.markSystemTrusted(alias)
    try store.markSystemTrusted(alias)
    #expect(store.systemTrusted(for: alias))
    #expect(!store.systemTrusted(for: other))
    // The mark is no key, and a key confirmed later is kept beside it.
    #expect(store.key(for: alias) == nil)
    try store.confirm(ecKey, for: alias)
    #expect(store.key(for: alias) == ecKey && store.systemTrusted(for: alias))
    let lines = try String(contentsOf: store.file, encoding: .utf8).split(separator: "\n")
    #expect(lines == ["\(alias) system", "\(alias) \(ecKey)"])
}

@Test func certificateStoreKeepsTheFirstKey() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("leyline-tls-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = CertificateKeyStore(file: dir.appendingPathComponent("certificates"))
    let alias = CertificateAlias.make(workspace: "w", resource: "r", access: "web", host: "Panel.example.com", port: 443)
    #expect(alias == CertificateAlias.make(workspace: "w", resource: "r", access: "web", host: "panel.example.com", port: 443))
    #expect(alias != CertificateAlias.make(workspace: "w", resource: "r2", access: "web", host: "panel.example.com", port: 443))
    #expect(alias != CertificateAlias.make(workspace: "w", resource: "r", access: "web", host: "panel.example.com", port: 8443))
    #expect(store.key(for: alias) == nil)
    try store.confirm(ecKey, for: alias)
    try store.confirm(rsaKey, for: alias)
    #expect(store.key(for: alias) == ecKey)
    let text = try String(contentsOf: store.file, encoding: .utf8)
    #expect(!text.contains("panel"))
    let mode = try FileManager.default.attributesOfItem(atPath: store.file.path)[.posixPermissions] as? Int
    #expect(mode == 0o600)
}

@Test func originsThatATabShows() throws {
    let target = WebOrigin(scheme: "http", host: "192.0.2.10", port: nil)
    #expect(target.description == "http://192.0.2.10")
    #expect(WebOriginRule.allows(URL(string: "http://192.0.2.10/login")!, target: target))
    #expect(WebOriginRule.allows(URL(string: "http://192.0.2.10:80/")!, target: target))
    // A plain HTTP panel may move to HTTPS on the same host.
    #expect(WebOriginRule.allows(URL(string: "https://192.0.2.10/")!, target: target))
    #expect(!WebOriginRule.allows(URL(string: "https://192.0.2.10:8443/")!, target: target))
    #expect(!WebOriginRule.allows(URL(string: "http://192.0.2.11/")!, target: target))
    #expect(!WebOriginRule.allows(URL(string: "file:///etc/hosts")!, target: target))
    #expect(WebOriginRule.allows(URL(string: "about:blank")!, target: target))
    let https = WebOrigin(scheme: "https", host: "2001:db8::1", port: 8443)
    #expect(https.description == "https://[2001:db8::1]:8443")
    #expect(WebOriginRule.allows(URL(string: "https://[2001:db8::1]:8443/x")!, target: https))
    // An HTTPS panel never moves to plain HTTP.
    #expect(!WebOriginRule.allows(URL(string: "http://[2001:db8::1]:8443/x")!, target: https))
}

@Test func loopbackRuleCoversEveryForm() throws {
    for blocked in [
        "http://127.0.0.1/", "https://127.0.0.1:8443/x", "ws://127.0.0.1:9000/", "wss://127.1.2.3/",
        "http://127.0.0.1./", "http://user:pw@127.0.0.1/", "http://localhost/", "http://LOCALHOST:8080/",
        "http://panel.localhost/", "http://localhost./", "http://[::1]/", "http://[::1]:8080/a", "http://[::]/",
        "http://[::ffff:7f00:1]/", "http://[::ffff:0:0]/", "http://[::7f00:1]/", "http://0.0.0.0:80/",
        "http://127.0.0.1?x", "http://127.0.0.1#x",
    ] {
        #expect(WebLoopbackRule.blocks(blocked), "\(blocked)")
    }
    for allowed in [
        "http://192.0.2.1/", "https://panel.example.com/", "http://localhost.example.com/", "http://192.0.2.127/",
        "http://127.example.com/", "http://x127.0.0.1.example.com/", "http://[2001:db8::1]/",
        "https://panel.example.com/?next=http://127.0.0.1/", "http://192.0.2.1/localhost/",
    ] {
        #expect(!WebLoopbackRule.blocks(allowed), "\(allowed)")
    }
    let rules = try JSONSerialization.jsonObject(with: Data(WebLoopbackRule.json.utf8)) as? [[String: Any]]
    #expect(rules?.count == WebLoopbackRule.hostPatterns.count)
}

@Test func storeIdentifiersAreStableAndApart() {
    let a = WebStoreIdentity.identifier(workspace: "w", resource: "r1")
    #expect(a == WebStoreIdentity.identifier(workspace: "w", resource: "r1"))
    #expect(a != WebStoreIdentity.identifier(workspace: "w", resource: "r2"))
    #expect(a != WebStoreIdentity.identifier(workspace: "w2", resource: "r1"))
    #expect(a != WebStoreIdentity.identifier(workspace: "w", resource: "r1", salt: "test"))
    #expect(a.uuidString.dropFirst(14).first == "8")
}

/// WebKit itself accepts the rule list: a rule it cannot compile would leave
/// web tabs without their block (they then refuse to load anything).
@MainActor
@Test func webKitCompilesTheLoopbackRule() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("leyline-rules-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = try #require(WKContentRuleListStore(url: folder))
    let list = try await store.compileContentRuleList(forIdentifier: WebLoopbackRule.identifier,
                                                      encodedContentRuleList: WebLoopbackRule.json)
    #expect(list?.identifier == WebLoopbackRule.identifier)
}
