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

@Test func certificateKeysMatchOpenSSL() {
    #expect(CertificateKey.spkiHash(certificateDER: Data(base64Encoded: ecCertificate)!) == ecKey)
    #expect(CertificateKey.spkiHash(certificateDER: Data(base64Encoded: rsaCertificate)!) == rsaKey)
    #expect(CertificateKey.spkiHash(certificateDER: Data([0x30, 0x03, 0x02, 0x01])) == nil)
    #expect(CertificateKey.spkiHash(certificateDER: Data()) == nil)
    // A cut certificate is not read.
    #expect(CertificateKey.spkiHash(certificateDER: Data(base64Encoded: ecCertificate)!.prefix(100)) == nil)
}

@Test func certificateDecisions() {
    let a = "sha256/AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
    let b = "sha256/BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB="
    // The system's trust comes first; a confirmed key does not override it.
    #expect(CertificateDecision.decide(systemTrusted: true, offered: a, confirmed: nil, expected: []) == .system)
    #expect(CertificateDecision.decide(systemTrusted: true, offered: a, confirmed: b, expected: []) == .system)
    // Expected keys are checked every time, also for a trusted certificate.
    #expect(CertificateDecision.decide(systemTrusted: true, offered: a, confirmed: nil, expected: [b])
        == .notExpected(key: a, expected: [b], confirmedBefore: false))
    #expect(CertificateDecision.decide(systemTrusted: false, offered: a, confirmed: a, expected: [b])
        == .notExpected(key: a, expected: [b], confirmedBefore: true))
    // Not trusted by the system: first use, confirmed, or changed.
    #expect(CertificateDecision.decide(systemTrusted: false, offered: a, confirmed: nil, expected: [])
        == .firstUse(key: a, matchesExpected: nil))
    #expect(CertificateDecision.decide(systemTrusted: false, offered: a, confirmed: nil, expected: [a])
        == .firstUse(key: a, matchesExpected: true))
    #expect(CertificateDecision.decide(systemTrusted: false, offered: a, confirmed: a, expected: []) == .confirmed)
    #expect(CertificateDecision.decide(systemTrusted: false, offered: b, confirmed: a, expected: [])
        == .changed(confirmed: a, offered: b))
    #expect(CertificateDecision.decide(systemTrusted: false, offered: nil, confirmed: a, expected: []) == .unreadable)
    #expect(!CertificateDecision.firstUse(key: a, matchesExpected: nil).allows)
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
