// A session: a helper and the window that shows it. Used by the tests from
// a background thread, and by the live run.
import AppKit
import Foundation
import IOSurface

final class Session: @unchecked Sendable {
    let helper: Helper
    let window: SessionWindow
    let spawnedAt: Double

    init(_ spawn: Helper.Spawn, title: String, also: ((HelperEvent) -> Void)? = nil) throws {
        let w = DispatchQueue.main.sync { MainActor.assumeIsolated { SessionWindow(title: title) } }
        window = w
        spawnedAt = now()
        helper = try Helper(
            spawn,
            onEvent: { ev in
                also?(ev)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        switch ev.name {
                        case "frame":
                            w.show(surface: ev.json["surface"] as? Int ?? 0, at: now())
                        case "certificate":
                            w.setStatus("Server identity: \(ev.json["result"] as? String ?? "?")")
                        case "connected":
                            w.setStatus("Connected")
                        case "connection_lost":
                            w.setStatus("Connection lost. Reconnecting.")
                        case "reconnect_attempt":
                            w.setStatus("Reconnecting, attempt \(ev.json["n"] as? Int ?? 0) of \(ev.json["of"] as? Int ?? 0).")
                        case "reconnected":
                            w.setStatus("Connected again")
                        case "ended":
                            let msg = ev.json["message"] as? String ?? ev.json["outcome"] as? String ?? ""
                            // After the attempts stopped, the person decides.
                            let ask = ev.json["needs_person"] as? Bool == true ? " Connect again?" : ""
                            w.setStatus("Session ended: \(msg)\(ask)")
                        default: break
                        }
                    }
                }
            },
            onSurfaces: { list in
                DispatchQueue.main.async { MainActor.assumeIsolated { w.setSurfaces(list) } }
            },
            onExit: { e in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        // A crash replaces any message; an ordinary end keeps the
                        // helper's own reason, which says more than an exit code.
                        if e.signal != nil || !w.statusText.hasPrefix("Session ended") {
                            w.setStatus("Session ended: the helper stopped (\(e.text)).")
                        }
                    }
                }
            })
    }

    func onMain<T>(_ f: @MainActor (SessionWindow) -> T) -> T {
        DispatchQueue.main.sync { MainActor.assumeIsolated { f(window) } }
    }

    /// Ends the session from the app: the helper disconnects from the
    /// server and exits; if it does not within `timeout`, it is stopped.
    /// Returns how it ended, and whether it had to be killed.
    @discardableResult
    func end(timeout: Double = 5) -> (exit: HelperExit?, killed: Bool) {
        var killed = false
        if helper.exited == nil {
            helper.send("quit")
            if helper.waitExit(timeout) == nil {
                killed = true
                kill(helper.pid, SIGKILL)
            }
        }
        return (helper.waitExit(5), killed)
    }

    func close() {
        if helper.exited == nil {
            helper.send("quit")
            if helper.waitExit(5) == nil { kill(helper.pid, SIGKILL) }
        }
        _ = helper.waitExit(5)
        onMain { $0.close() }
    }
}

/// The synthetic server, one process per test so that its log counts only
/// that test's connections.
final class Server: @unchecked Sendable {
    let process = Process()
    let log: String
    let port: UInt16
    /// Where the server writes what it received (clipboard files, drive copies).
    let inbox: String
    private let input = Pipe()

    init(lab: Lab, mode: String, fps: Int = 30, name: String, codec: String = "none",
         arc: Bool = false) throws {
        log = "\(lab.work)/server-\(name).jsonl"
        inbox = "\(lab.work)/inbox-\(name)"
        try FileManager.default.createDirectory(atPath: inbox, withIntermediateDirectories: true)
        process.executableURL = URL(fileURLWithPath: lab.server)
        process.arguments = ["--cert", lab.cert, "--key", lab.key, "--sam", lab.sam,
                             "--log", log, "--mode", mode, "--fps", String(fps),
                             "--codec", codec, "--inbox", inbox] + (arc ? ["--arc"] : [])
        process.environment = ["WLOG_LEVEL": "ERROR", "HOME": lab.work]
        process.standardError = FileHandle(forWritingAtPath: "/dev/null")
        process.standardInput = input
        try process.run()
        var p: UInt16 = 0
        let end = now() + 5
        while now() < end && p == 0 {
            if let first = Server.read(log).first, first["event"] as? String == "listening" {
                p = UInt16(first["port"] as? Int ?? 0)
            } else {
                usleep(20_000)
            }
        }
        guard p != 0 else { throw ProbeError("the synthetic server did not start") }
        port = p
    }

    static func read(_ path: String) -> [[String: Any]] {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap {
            (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any]
        }
    }

    var events: [[String: Any]] { Server.read(log) }
    func count(_ name: String) -> Int { events.filter { $0["event"] as? String == name }.count }
    var connections: Int { count("accept") }
    var logons: Int { count("logon") }

    /// A command on the server's standard input (see server/channels.c).
    func send(_ command: String) {
        input.fileHandleForWriting.write(Data((command + "\n").utf8))
    }

    func all(_ name: String) -> [[String: Any]] { events.filter { $0["event"] as? String == name } }
    func last(_ name: String) -> [String: Any]? { all(name).last }

    /// Waits until an event named `name` appears after `after` of them.
    @discardableResult
    func wait(_ name: String, after: Int = 0, timeout: Double = 10) -> [String: Any]? {
        let end = now() + timeout
        while now() < end {
            let a = all(name)
            if a.count > after { return a[after] }
            usleep(20_000)
        }
        return nil
    }

    func stop() {
        process.terminate()
        process.waitUntilExit()
    }
}

/// Paths and values of one run, written by run.sh into lab.json.
struct Lab: Decodable {
    let work: String
    let helper: String
    let profile: String
    let server: String
    let cert: String
    let key: String
    let sam: String
    let user: String
    let passwordFile: String
    let certSha256: String
    let keySha256: String
    /// For the reconnection tests: another SAM (the account's password
    /// changed) and another certificate (the server's identity changed).
    let samOther: String
    let certOther: String
    let keyOther: String
    /// The synthetic RD Gateway (slice 6d): its script, identity, another
    /// identity, and a SAM with the session's account and one of its own.
    let gatewayStub: String
    let gatewayCert: String
    let gatewayKey: String
    let gatewayCertSha256: String
    let gatewayCertOther: String
    let gatewayKeyOther: String
    let gatewaySam: String
    let gatewayUser: String
    let gatewayPasswordFile: String

    static func load(_ path: String) throws -> Lab {
        let d = try Data(contentsOf: URL(fileURLWithPath: path))
        let dec = JSONDecoder()
        dec.keyDecodingStrategy = .convertFromSnakeCase
        return try dec.decode(Lab.self, from: d)
    }

    var password: [UInt8] {
        let s = (try? String(contentsOfFile: passwordFile, encoding: .utf8)) ?? ""
        return Array(s.trimmingCharacters(in: .newlines).utf8)
    }

    var gatewayPassword: [UInt8] {
        let s = (try? String(contentsOfFile: gatewayPasswordFile, encoding: .utf8)) ?? ""
        return Array(s.trimmingCharacters(in: .newlines).utf8)
    }

    /// A fresh folder for one helper: its HOME, TMPDIR and FreeRDP folder.
    func helperDir(_ name: String) -> String {
        let d = "\(work)/helper-\(name)"
        try? FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        return d
    }
}
