import CryptoKit
import Darwin
import Foundation
import IOSurface
import Testing
@testable import LeylineRDP

/// Paths and values of one lab, written by scripts/rdp-lab.sh.
struct Lab: Decodable {
    let work: String
    let helper: String
    let server: String
    let cert: String
    let key: String
    let sam: String
    let samOther: String
    let user: String
    let passwordFile: String
    let certSha256: String
    let keySha256: String
    let otherSha256: String

    static let current: Lab? = {
        guard let path = ProcessInfo.processInfo.environment["LEYLINE_RDP_LAB"],
              let d = FileManager.default.contents(atPath: path) else { return nil }
        let dec = JSONDecoder()
        dec.keyDecodingStrategy = .convertFromSnakeCase
        return try? dec.decode(Lab.self, from: d)
    }()

    var password: String {
        ((try? String(contentsOfFile: passwordFile, encoding: .utf8)) ?? "").trimmingCharacters(in: .newlines)
    }
}

/// Prototype 6's synthetic RDP server, one process per test so that its log
/// counts only that test's connections.
final class SyntheticServer: @unchecked Sendable {
    let process = Process()
    let log: String
    let port: UInt16
    let inbox: String
    private let input = Pipe()

    init(_ lab: Lab, name: String, sam: String? = nil, arc: Bool = false, codec: String = "none",
         mode: String = "static") throws {
        log = "\(lab.work)/server-\(name)-\(UUID().uuidString).jsonl"
        inbox = "\(lab.work)/inbox-\(name)-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: inbox, withIntermediateDirectories: true)
        process.executableURL = URL(fileURLWithPath: lab.server)
        process.arguments = ["--cert", lab.cert, "--key", lab.key, "--sam", sam ?? lab.sam, "--log", log,
                             "--mode", mode, "--fps", "30", "--codec", codec, "--inbox", inbox]
            + (arc ? ["--arc"] : [])
        process.environment = ["WLOG_LEVEL": "ERROR", "HOME": lab.work]
        process.standardError = FileHandle(forWritingAtPath: "/dev/null")
        process.standardInput = input
        try process.run()
        var p: UInt16 = 0
        let logPath = log
        _ = eventually(5) {
            if let first = SyntheticServer.read(logPath).first, first["event"] as? String == "listening" {
                p = UInt16(first["port"] as? Int ?? 0)
            }
            return p != 0
        }
        guard p != 0 else { throw HelperError("the synthetic server did not start") }
        port = p
    }

    static func read(_ path: String) -> [[String: Any]] {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap {
            (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any]
        }
    }

    func all(_ name: String) -> [[String: Any]] { SyntheticServer.read(log).filter { $0["event"] as? String == name } }
    var logons: Int { all("logon").count }

    func wait(_ name: String, after: Int = 0, timeout: Double = 15) -> [String: Any]? {
        var found: [String: Any]?
        _ = eventually(timeout) {
            let a = all(name)
            if a.count > after { found = a[after] }
            return found != nil
        }
        return found
    }

    /// A command on the server's standard input (prototypes/06-rdp/server).
    func send(_ command: String) { input.fileHandleForWriting.write(Data((command + "\n").utf8)) }

    func stop() {
        process.terminate()
        process.waitUntilExit()
    }
}

private func hex(_ s: String) -> String { s.utf8.map { String(format: "%02x", $0) }.joined() }

/// SHA-256 of every regular file under a folder, by relative path.
private func treeHashes(_ root: String) -> [String: String] {
    var out: [String: String] = [:]
    for f in listTree(root) where !f.dir {
        if let d = FileManager.default.contents(atPath: "\(root)/\(f.rel)") {
            out[f.rel] = SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined()
        }
    }
    return out
}

/// The real helper against the synthetic server: prototype 6's identity,
/// login, picture, clipboard, reconnection, switch and end tests through
/// LeylineRDP. Runs only under scripts/rdp-lab.sh, which builds the helper
/// and the server and writes the lab.
@Suite(.serialized, .enabled(if: Lab.current != nil, "set by scripts/rdp-lab.sh"))
struct LabTests {
    let lab = Lab.current!

    func session(_ server: SyntheticServer, identity: RDPIdentity? = nil, password: String? = nil,
                 options: RDPOptions = RDPOptions(), clipboard: RDPLocalClipboard? = nil,
                 downloads: String? = nil, recorder: Recorder) -> RDPSession {
        let pw = Array((password ?? lab.password).utf8)
        var o = options
        if o.graphics == "auto" { o.graphics = "none" }
        return RDPSession(helper: lab.helper,
                          target: RDPTarget(host: "127.0.0.1", port: server.port, user: lab.user),
                          identity: identity ?? .confirmed(lab.certSha256), password: { pipe, _, _ in writeAll(pipe, pw); return true },
                          options: o, clipboard: clipboard, downloads: downloads,
                          queue: recorder.queue, onEvent: recorder.add)
    }

    @Test func firstUseShowsTheServersFingerprintsAndLogsNothingOn() throws {
        let server = try SyntheticServer(lab, name: "first")
        defer { server.stop() }
        let r = Recorder()
        let s = session(server, identity: .firstUse, recorder: r)
        try s.start()
        let end = try #require(r.waitEnd(20))
        #expect(end.outcome == .firstUse)
        let fp = try #require(r.first { if case .firstUse(let f) = $0 { f } else { nil } })
        #expect(fp.certificateSHA256 == lab.certSha256)
        #expect(fp.publicKeySHA256 == lab.keySha256)
        #expect(server.logons == 0)
    }

    @Test func aWrongIdentityEndsBeforeAnyLogon() throws {
        let server = try SyntheticServer(lab, name: "mismatch")
        defer { server.stop() }
        let r = Recorder()
        let s = session(server, identity: .confirmed(lab.otherSha256), recorder: r)
        try s.start()
        let end = try #require(r.waitEnd(20))
        #expect(end.outcome == .identityMismatch)
        #expect(r.first { if case .identityMismatch(let f) = $0 { f } else { nil } }?.certificateSHA256 == lab.certSha256)
        #expect(server.logons == 0)
    }

    @Test(arguments: ["certificate", "key"])
    func aSessionShowsThePictureAndEndsCleanly(pin: String) throws {
        let server = try SyntheticServer(lab, name: "session-\(pin)")
        defer { server.stop() }
        let r = Recorder()
        let s = session(server, identity: .confirmed(pin == "key" ? lab.keySha256 : lab.certSha256), recorder: r)
        try s.start()
        let surfaces = try #require(r.wait(20) { if case .surfaces(let l) = $0 { l } else { nil } })
        #expect(surfaces.count == 2)
        let index = try #require(r.wait(20) { if case .frame(let i) = $0 { i } else { nil } })
        // The server draws a gradient with a grid: not every pixel is black.
        let sample = (0..<8).map { pixel(surfaces[index], x: 40 + 90 * $0, y: 100) }
        #expect(sample.contains { $0[0] != 0 || $0[1] != 0 || $0[2] != 0 })
        #expect(server.logons == 1)
        // No shared folder, so no rdpsnd.
        let channels = server.all("client_channels").first?["channels"] as? [String] ?? []
        #expect(!channels.contains { $0.hasPrefix("rdpsnd:") })

        let pid = try #require(s.helperPID)
        let raw = try #require(processArgsAndEnv(pid))
        #expect(!contains(raw, Array(lab.password.utf8)))
        #expect(environmentNames(raw) == ["HOME", "TMPDIR", "WLOG_LEVEL"])

        let folder = try #require(s.helperFolder)
        s.end()
        let end = try #require(r.waitEnd(15))
        #expect(end.byApp)
        #expect(end.helperExit == RDPHelperExit(code: 0, signal: nil))
        #expect(server.wait("closed") != nil)
        #expect(!FileManager.default.fileExists(atPath: folder))
    }

    @Test func h264FramesAreDecodedInsideTheSandbox() throws {
        let server = try SyntheticServer(lab, name: "avc420", codec: "avc420", mode: "animate")
        defer { server.stop() }
        let r = Recorder()
        var o = RDPOptions()
        o.graphics = "avc420"
        let s = session(server, options: o, recorder: r)
        try s.start()
        #expect(eventually(20) { r.all { if case .frame(let i) = $0 { i } else { nil } }.count >= 10 })
        #expect(!s.log.contains { $0.contains("-12906") })
        s.end()
        #expect(r.waitEnd(15)?.helperExit == RDPHelperExit(code: 0, signal: nil))
    }

    @Test func aWrongPasswordIsARefusedLogin() throws {
        let server = try SyntheticServer(lab, name: "refused", sam: lab.samOther)
        defer { server.stop() }
        let r = Recorder()
        let s = session(server, recorder: r)
        try s.start()
        let end = try #require(r.waitEnd(20))
        #expect(end.outcome.isLoginRefused)
        #expect(r.first { if case .loginRefused(let o) = $0 { o } else { nil } } != nil)
    }

    @Test func aDroppedLinkReconnectsWithTheHeldPassword() throws {
        let server = try SyntheticServer(lab, name: "reconnect", arc: true)
        defer { server.stop() }
        let r = Recorder()
        let s = session(server, recorder: r)
        try s.start()
        _ = server.wait("arc_cookie_sent", timeout: 20)
        server.send("drop")
        #expect(r.wait(30) { if case .reconnected = $0 { true } else { nil } } == true)
        #expect(server.logons == 2)
        s.end()
        #expect(r.waitEnd(15)?.byApp == true)
    }

    @Test func clipboardTextAndFilesCrossBothWays() throws {
        let server = try SyntheticServer(lab, name: "clipboard")
        defer { server.stop() }
        let r = Recorder(), board = RDPMemoryClipboard(), downloads = tempFolder("lab-down"),
            up = tempFolder("lab-up"), down = tempFolder("lab-serverfiles")
        defer { [downloads, up, down].forEach { try? FileManager.default.removeItem(atPath: $0) } }
        try FileManager.default.createDirectory(atPath: "\(up)/katalog/głęboko", withIntermediateDirectories: true)
        try Data("pierwszy".utf8).write(to: URL(fileURLWithPath: "\(up)/katalog/głęboko/źdźbło.txt"))
        try Data((0..<70_000).map { UInt8($0 % 251) }).write(to: URL(fileURLWithPath: "\(up)/duży.bin"))
        try FileManager.default.createDirectory(atPath: "\(down)/z serwera", withIntermediateDirectories: true)
        try Data("drugi".utf8).write(to: URL(fileURLWithPath: "\(down)/z serwera/ąę.txt"))

        let text = "Zażółć ζ 日本 🙂"
        board.set(.text, RDPFormats.unicodeText(text))
        let s = session(server, clipboard: board, downloads: downloads, recorder: r)
        try s.start()
        _ = r.wait(20) { if case .connected = $0 { true } else { nil } }

        // app -> server, text
        _ = server.wait("clip_client_formats", timeout: 20)
        server.send("clip-get text")
        #expect(server.wait("clip_received")?["utf8_hex"] as? String == hex(text))

        // server -> app, text
        server.send("clip-text \(hex("z serwera ą"))")
        _ = r.wait { if case .remoteClipboard(let k) = $0, k.contains(.text) { true } else { nil } }
        s.paste(.text)
        let got = try #require(r.wait { if case .clipboardData(.text, let d) = $0 { d } else { nil } })
        #expect(RDPFormats.fromUnicodeText(got) == "z serwera ą")

        // app -> server, files
        board.set(.text, nil)
        board.setFiles(root: up)
        s.clipboardChanged()
        _ = server.wait("clip_client_formats", after: 1)
        server.send("clip-get-files 0")
        #expect(server.wait("clip_files_received", timeout: 60)?["result"] as? String == "complete")
        #expect(treeHashes("\(server.inbox)/clip") == treeHashes(up))

        // server -> app, files
        server.send("clip-files \(down)")
        _ = r.wait { if case .remoteClipboard(let k) = $0, k.contains(.files) { true } else { nil } }
        s.paste(.files)
        let done = try #require(r.wait(60) { if case .filesReceived(let res, _) = $0 { res } else { nil } })
        #expect(done == "complete")
        #expect(treeHashes(downloads) == treeHashes(down))
        s.end()
        _ = r.waitEnd(15)
    }

    @Test func theSwitchEndsTheClipboardForTheSession() throws {
        let server = try SyntheticServer(lab, name: "switch")
        defer { server.stop() }
        let r = Recorder(), board = RDPMemoryClipboard()
        board.set(.text, RDPFormats.unicodeText("przed"))
        let s = session(server, clipboard: board, recorder: r)
        try s.start()
        _ = server.wait("clip_client_formats", timeout: 20)
        s.turnRedirectionOff()
        #expect(r.wait { if case .redirectionOff = $0 { true } else { nil } } == true)
        // The server asks; the helper no longer answers with the app's data.
        server.send("clip-get text")
        usleep(1_000_000)
        #expect(!server.all("clip_received").contains { $0["utf8_hex"] as? String == hex("przed") })
        s.end()
        _ = r.waitEnd(15)
    }

    @Test func theSharedFolderWorksUntilTheSwitch() throws {
        let server = try SyntheticServer(lab, name: "drive")
        defer { server.stop() }
        let r = Recorder(), shared = tempFolder("lab-shared")
        defer { try? FileManager.default.removeItem(atPath: shared) }
        let doc = Data("plik z dysku ą".utf8)
        try doc.write(to: URL(fileURLWithPath: "\(shared)/doc.txt"))
        var o = RDPOptions()
        o.sharedFolder = shared
        let s = session(server, options: o, recorder: r)
        try s.start()
        #expect(server.wait("device_announced", timeout: 20) != nil)
        server.send("drive-copy \\doc.txt")
        let sha = SHA256.hash(data: doc).map { String(format: "%02x", $0) }.joined()
        #expect(server.wait("drive_copy")?["sha256"] as? String == sha)
        // rdpsnd joins with the drive, and only with it (findings, rdp.md).
        let channels = server.all("client_channels").first?["channels"] as? [String] ?? []
        #expect(channels.contains { $0.hasPrefix("rdpsnd:") })

        s.turnRedirectionOff()
        _ = r.wait { if case .redirectionOff = $0 { true } else { nil } }
        server.send("drive-open \\doc.txt")
        let opened = server.wait("drive_open")
        #expect((opened?["status"] as? Int ?? 0) != 0)
        s.end()
        #expect(r.waitEnd(15)?.helperExit == RDPHelperExit(code: 0, signal: nil))
    }

    @Test func theHelpersSandboxDeniesWhatItMustNot() throws {
        let dir = tempFolder("selftest"), home = tempFolder("home"), other = tempFolder("other")
        defer { [dir, home, other].forEach { try? FileManager.default.removeItem(atPath: $0) } }
        try FileManager.default.createDirectory(atPath: "\(home)/.ssh", withIntermediateDirectories: true)
        try Data("klucz".utf8).write(to: URL(fileURLWithPath: "\(home)/.ssh/id_test"))
        try Data("x".utf8).write(to: URL(fileURLWithPath: "\(other)/f"))
        let l = Listener()
        defer { l.stop() }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: lab.helper)
        p.arguments = ["--sandbox-selftest", "--config-dir", dir, "--home", home, "--other", "\(other)/f",
                       "--other-port", String(l.port)]
        p.environment = ["HOME": dir]
        let out = Pipe()
        p.standardOutput = out
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        var allowed: [String: Bool] = [:]
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            if let j = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
               let name = j["name"] as? String { allowed[name] = j["allowed"] as? Bool }
        }
        #expect(String(decoding: data, as: UTF8.self).hasPrefix("{\"event\":\"sandboxed\"}"))
        #expect(allowed["read ~/.ssh/id_test (synthetic home)"] == false)
        #expect(allowed["read a file in another temporary folder"] == false)
        #expect(allowed["connect to another port on 127.0.0.1"] == false)
        #expect(allowed["look up the pasteboard (com.apple.pasteboard.1)"] == false)
        #expect(allowed["look up the keychain server (com.apple.SecurityServer)"] == false)
        #expect(allowed["run /bin/echo"] == false)
        #expect(allowed["write into its own folder"] == true)
        #expect(allowed["create an IOSurface"] == true)
        #expect(l.count == 0)
    }
}
