// The lab that run.sh starts (lab.py), and the results of each test.
import CryptoKit
import Foundation
import Security

struct LabInfo: Decodable {
    let ports: [String: Int]
    let user: String
    let password: String
    let basic_password: String
    let certs: String
}

/// One server event, as lab.py logs it.
typealias Event = [String: Any]

@MainActor
final class Lab {
    let info: LabInfo
    let ca: SecCertificate
    let pinB: Data
    let pinB2: Data
    let clientIdentity: SecIdentity?
    let clientIdentityError: String
    private let session: URLSession

    init(path: String) throws {
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        info = try JSONDecoder().decode(LabInfo.self, from: data)
        let certs = URL(fileURLWithPath: info.certs)
        ca = try loadPEM(certs.appendingPathComponent("ca.crt"))
        pinB = keyHash(try loadPEM(certs.appendingPathComponent("b.crt")))
        pinB2 = keyHash(try loadPEM(certs.appendingPathComponent("b2.crt")))
        // The control endpoint is on 127.0.0.1: never through a proxy.
        let cfg = URLSessionConfiguration.ephemeral
        cfg.connectionProxyDictionary = [:]
        session = URLSession(configuration: cfg)
        // The client identity is imported into memory only, never into a keychain.
        let p12 = try Data(contentsOf: certs.appendingPathComponent("client.p12"))
        let pass = try String(contentsOf: certs.appendingPathComponent("client.pass"), encoding: .utf8)
        var items: CFArray?
        let opts: [String: Any] = [
            kSecImportExportPassphrase as String: pass,
            kSecImportToMemoryOnly as String: true,
        ]
        let status = SecPKCS12Import(p12 as CFData, opts as CFDictionary, &items)
        if status == errSecSuccess, let first = (items as? [[String: Any]])?.first,
           let id = first[kSecImportItemIdentity as String]
        {
            clientIdentity = (id as! SecIdentity)
            clientIdentityError = ""
        } else {
            clientIdentity = nil
            clientIdentityError = "SecPKCS12Import: \(status)"
        }
    }

    func port(_ name: String) -> Int { info.ports[name]! }

    private func url(_ path: String) -> URL {
        URL(string: "http://127.0.0.1:\(port("control"))\(path)")!
    }

    func events(since: Int = 0) async -> [Event] {
        guard let (data, _) = try? await session.data(from: url("/events?since=\(since)")),
              let list = try? JSONSerialization.jsonObject(with: data) as? [Event]
        else { return [] }
        return list
    }

    /// The number of events so far, to read only later ones.
    func mark() async -> Int { await events().count }

    func set(_ body: [String: Any]) async {
        var req = URLRequest(url: url("/state"))
        req.httpMethod = "POST"
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        _ = try? await session.data(for: req)
    }

    /// Changes where a proxy sends a name. With `drop`, open connections
    /// through every proxy close too, so the next request needs a new one.
    func route(_ proxy: String, _ hostport: String, _ dest: String?, drop: Bool = false) async {
        await set(["routes": [proxy: [hostport: dest ?? ""]], "drop": drop])
    }

    func drop() async { await set(["drop": true]) }

    func resetRoutes() async {
        await set([
            "b_cert": "b",
            "drop": true,
            "routes": [
                "proxy-a": ["panel.example.com:443": "dev-a", "panel.example.com:80": "plain-a"],
                "proxy-b": ["panel.example.com:443": "dev-b", "panel.example.com:80": "plain-b"],
            ],
        ])
    }
}

func loadPEM(_ url: URL) throws -> SecCertificate {
    let text = try String(contentsOf: url, encoding: .utf8)
    let b64 = text.split(separator: "\n").filter { !$0.hasPrefix("-----") }.joined()
    guard let der = Data(base64Encoded: b64),
          let cert = SecCertificateCreateWithData(nil, der as CFData)
    else { throw NSError(domain: "p4", code: 1, userInfo: [NSLocalizedDescriptionKey: "bad PEM \(url.path)"]) }
    return cert
}

/// SHA-256 of the certificate's public key, as Security.framework exports it.
func keyHash(_ cert: SecCertificate) -> Data {
    guard let key = SecCertificateCopyKey(cert),
          let raw = SecKeyCopyExternalRepresentation(key, nil) as Data?
    else { return Data() }
    return Data(SHA256.hash(data: raw))
}

// MARK: - Results

enum Outcome: String { case pass = "PASS", fail = "FAIL", notTested = "NOT TESTED", info = "INFO" }

@MainActor
final class Results {
    private let out: FileHandle?
    private(set) var count: [Outcome: Int] = [:]
    let phase: String

    init(path: String?, phase: String) {
        self.phase = phase
        if let path {
            if !FileManager.default.fileExists(atPath: path) {
                FileManager.default.createFile(atPath: path, contents: nil)
            }
            out = FileHandle(forWritingAtPath: path)
            out?.seekToEndOfFile()
        } else {
            out = nil
        }
    }

    func record(_ id: String, _ area: String, _ title: String, _ outcome: Outcome, _ detail: String) {
        count[outcome, default: 0] += 1
        let row: [String: String] = [
            "id": id, "area": area, "title": title, "outcome": outcome.rawValue,
            "detail": detail, "phase": phase,
        ]
        let line = (try? JSONSerialization.data(withJSONObject: row, options: [.sortedKeys])) ?? Data()
        out?.write(line + Data("\n".utf8))
        print("[\(outcome.rawValue)] \(id) \(title): \(detail)")
    }

    /// Records PASS when `ok`, FAIL otherwise.
    func check(_ id: String, _ area: String, _ title: String, _ ok: Bool, _ detail: String) {
        record(id, area, title, ok ? .pass : .fail, detail)
    }
}
