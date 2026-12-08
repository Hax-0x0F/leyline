// The third slice's tests: reconnection after a lost link as decided on
// 2026-12-08 (A), the redirection switch across a reconnection (R10), and
// ending a session from the app (E). Each starts its own synthetic server.
import Darwin
import Foundation

extension Tests {
    /// Short waits between attempts, so that five fit in a test.
    var fastReconnect: [String] { ["--reconnect", "--reconnect-delay-ms", "200"] }

    func reconnectEvents(_ h: Helper) -> String {
        let a = h.all("reconnect_result").map {
            "\(str($0.json["n"])): \($0.json["ok"] as? Bool == true ? "back" : str($0.json["freerdp_error_name"]))"
        }
        return "attempts [\(a.joined(separator: ", "))]"
    }

    /// Server connections that reached it (accepted or refused at once).
    func reached(_ server: Server) -> Int { server.connections + server.count("refused") }

    // MARK: reconnection

    func reconnectBack() throws {
        // A Reconnector needs the port before the session starts.
        let name = "reconnect"
        let server = try Server(lab: lab, mode: "static", name: name, arc: true)
        let rc = Reconnector(host: "127.0.0.1", port: server.port, password: lab.password)
        let s = try session(name, server: server, rc: rc)
        defer { s.close(); server.stop() }
        _ = s.helper.wait(15) { $0.first("arc_cookie") != nil }
        server.send("drop")
        _ = s.helper.wait(15) { $0.all("reconnected").count >= 1 || $0.exited != nil }
        // A second drop in the same session: the count starts again.
        _ = server.wait("arc_cookie_sent", after: 1)
        server.send("drop")
        _ = s.helper.wait(15) { $0.all("reconnected").count >= 2 || $0.exited != nil }
        usleep(500_000)
        let cookies = server.all("post_connect").map { $0["arc_cookie"] as? Bool == true }
        let ok = s.helper.all("reconnected").count == 2 && s.helper.exited == nil && server.connections == 3
            && server.logons == 3 && cookies == [false, true, true]
            && s.helper.all("reconnected").allSatisfy { $0.json["attempts"] as? Int == 1 }
        record("A1", "reconnect", "After a dropped link the helper reconnects on its own with the password the app holds, once per drop; the session goes on",
               ok, "two drops: \(reconnectEvents(s.helper)); server: \(server.connections) connections, \(server.logons) NLA logons (one per connection), ARC cookie in each connection's info: \(cookies); passwords the app gave: \(rc.passwordsGiven); window: \"\(s.onMain { $0.statusText })\"")
    }

    /// A session against `server` that reconnects through `rc`.
    func session(_ name: String, server: Server, rc: Reconnector, args: [String] = []) throws -> Session {
        let sock = try tcpConnect(host: "127.0.0.1", port: server.port)
        let pw = try SecretPipe(lab.password)
        var sp = spawn(name, port: server.port, fingerprint: lab.certSha256, socket: sock, password: pw)
        sp.arguments += fastReconnect + args + ["--fd-socket", "5"]
        sp.fdSocket = true
        let s = try Session(sp, title: "Prototype 6: \(name)", also: { ev in rc.handle(ev) })
        rc.helper = s.helper
        rc.adopt(socket: sock)
        close(sock)
        pw.closeAll()
        return s
    }

    func reconnectAfterOutage() throws {
        let name = "reconnect-outage"
        let server = try Server(lab: lab, mode: "static", name: name, arc: true)
        let rc = Reconnector(host: "127.0.0.1", port: server.port, password: lab.password)
        let s = try session(name, server: server, rc: rc)
        defer { s.close(); server.stop() }
        _ = s.helper.wait(15) { $0.first("arc_cookie") != nil }
        // The server is not reachable for the first three attempts.
        server.send("refuse-next 3")
        usleep(100_000)
        server.send("drop")
        _ = s.helper.wait(30) { $0.first("reconnected") != nil || $0.exited != nil }
        usleep(500_000)
        let back = s.helper.first("reconnected")?.json["attempts"] as? Int
        record("A2", "reconnect", "The server is unreachable for three attempts: the fourth brings the session back, with one new login",
               back == 4 && server.logons == 2 && s.helper.exited == nil,
               "\(reconnectEvents(s.helper)); server: \(reached(server)) connections (\(server.count("refused")) closed before TLS), \(server.logons) NLA logons; passwords the app gave: \(rc.passwordsGiven)")
    }

    func reconnectGivesUp() throws {
        let name = "reconnect-gives-up"
        let server = try Server(lab: lab, mode: "static", name: name, arc: true)
        let rc = Reconnector(host: "127.0.0.1", port: server.port, password: lab.password)
        let s = try session(name, server: server, rc: rc)
        defer { s.close(); server.stop() }
        _ = s.helper.wait(15) { $0.first("arc_cookie") != nil }
        server.send("refuse-next 10")
        usleep(100_000)
        server.send("drop")
        let e = s.helper.waitExit(40)
        usleep(1_000_000)
        let status = s.onMain { $0.statusText }
        let attempts = s.helper.all("reconnect_attempt").count
        record("A3", "reconnect", "After the fifth failed attempt the helper stops, and the app asks the person; the password is dropped",
               e?.code == 15 && attempts == 5 && reached(server) == 6 && server.logons == 1
                   && status.hasSuffix("Connect again?") && !rc.holdsPassword,
               "helper: \(e?.text ?? "running"), outcome \(str(ended(s.helper)["outcome"])); \(reconnectEvents(s.helper)); server: \(reached(server)) connections, \(server.logons) NLA logon; window: \"\(status)\"; the app still holds the password: \(rc.holdsPassword)")
    }

    func reconnectRefused() throws {
        let name = "reconnect-refused"
        let server = try Server(lab: lab, mode: "static", name: name, arc: true)
        let rc = Reconnector(host: "127.0.0.1", port: server.port, password: lab.password)
        let s = try session(name, server: server, rc: rc)
        defer { s.close(); server.stop() }
        _ = s.helper.wait(15) { $0.first("arc_cookie") != nil }
        // The account's password changed on the server: the next login is
        // refused, as a 4625 on Windows.
        server.send("set-sam \(lab.samOther)")
        usleep(100_000)
        server.send("drop")
        let e = s.helper.waitExit(20)
        usleep(3_000_000)  // time for a second attempt, which must not come
        let status = s.onMain { $0.statusText }
        let attempts = s.helper.all("reconnect_attempt").count
        record("A4", "reconnect", "A refused login on reconnection stops at once: the password is never tried again",
               attempts == 1 && server.connections == 2 && server.logons == 1 && rc.passwordsGiven == 1
                   && ended(s.helper)["outcome"] as? String == "logon_failed" && status.hasSuffix("Connect again?"),
               "helper: \(e?.text ?? "running"), outcome \(str(ended(s.helper)["outcome"])); \(reconnectEvents(s.helper)); server after 3 s more: \(server.connections) connections, \(server.logons) NLA logon; passwords the app gave: \(rc.passwordsGiven); window: \"\(status)\"")
    }

    func reconnectIdentityChanged() throws {
        let name = "reconnect-identity"
        let server = try Server(lab: lab, mode: "static", name: name, arc: true)
        let rc = Reconnector(host: "127.0.0.1", port: server.port, password: lab.password)
        let s = try session(name, server: server, rc: rc)
        defer { s.close(); server.stop() }
        _ = s.helper.wait(15) { $0.first("arc_cookie") != nil }
        server.send("set-cert \(lab.certOther) \(lab.keyOther)")
        usleep(100_000)
        server.send("drop")
        let e = s.helper.waitExit(20)
        usleep(2_000_000)
        let certs = s.helper.all("certificate").map { str($0.json["result"]) }
        record("A5", "reconnect", "The server's identity changed on reconnection: no password is sent and the attempts stop",
               certs == ["matched", "mismatch"] && s.helper.first("password_needed") == nil && rc.passwordsGiven == 0
                   && server.connections == 2 && server.logons == 1 && e?.code == 11,
               "helper: \(e?.text ?? "running"), outcome \(str(ended(s.helper)["outcome"])); certificate in each connection: \(certs); password asked for: \(s.helper.first("password_needed") != nil); passwords the app gave: \(rc.passwordsGiven); server: \(server.connections) connections, \(server.logons) NLA logon")
    }

    func reconnectWithoutPassword() throws {
        let name = "reconnect-no-password"
        let server = try Server(lab: lab, mode: "static", name: name, arc: true)
        let rc = Reconnector(host: "127.0.0.1", port: server.port, password: nil)
        let s = try session(name, server: server, rc: rc)
        defer { s.close(); server.stop() }
        _ = s.helper.wait(15) { $0.first("arc_cookie") != nil }
        server.send("drop")
        let e = s.helper.waitExit(20)
        usleep(1_000_000)
        record("A6", "reconnect", "An app that holds no password refuses it: one attempt, no login, and the person is asked",
               s.helper.all("reconnect_attempt").count == 1 && server.logons == 1 && rc.passwordsRefused == 1
                   && s.onMain { $0.statusText }.hasSuffix("Connect again?"),
               "helper: \(e?.text ?? "running"), outcome \(str(ended(s.helper)["outcome"])); \(reconnectEvents(s.helper)); passwords refused by the app: \(rc.passwordsRefused); server: \(server.connections) connections, \(server.logons) NLA logon")
    }

    /// The switch, then a lost link: the new connection must not bring
    /// the clipboard or the drive back.
    func switchThenReconnect(_ fx: Fixtures) throws {
        let name = "switch-reconnect"
        let server = try Server(lab: lab, mode: "static", name: name, arc: true)
        let rc = Reconnector(host: "127.0.0.1", port: server.port, password: lab.password)
        let board = MemoryClipboard()
        board.items = ["text": RdpFormats.unicodeText("local text")]
        let bridge = ClipBridge(board: board, downloads: "\(lab.work)/downloads-switch-reconnect")
        let ext = sandbox_extension_issue_file("leyline.prototype6.drive", fx.shared, 0)
        guard let ext else { throw ProbeError("no extension") }
        let sock = try tcpConnect(host: "127.0.0.1", port: server.port)
        let pw = try SecretPipe(lab.password)
        var sp = spawn(name, port: server.port, fingerprint: lab.certSha256, socket: sock, password: pw)
        sp.arguments += fastReconnect + ["--fd-socket", "5", "--clipboard", "--drive", fx.shared]
        sp.fdSocket = true
        sp.driveToken = String(cString: ext)
        free(ext)
        let s = try Session(sp, title: "Prototype 6: \(name)", also: { ev in
            bridge.handle(ev)
            rc.handle(ev)
        })
        bridge.helper = s.helper
        rc.helper = s.helper
        rc.adopt(socket: sock)
        close(sock); pw.closeAll()
        defer { s.close(); server.stop() }
        _ = s.helper.wait(15) { $0.first("clip_ready") != nil }
        _ = server.wait("device_announced")
        s.helper.send("redirect off")
        _ = server.wait("device_removed", timeout: 5)
        server.send("drop")
        _ = s.helper.wait(15) { $0.first("reconnected") != nil || $0.exited != nil }
        _ = server.wait("activated", after: 1)
        usleep(2_000_000)
        bridge.offer()
        usleep(500_000)
        let second = server.events.filter { $0["conn"] as? Int == 2 }
        let devices = second.filter { $0["event"] as? String == "device_announced" }.count
        let formats = second.filter { $0["event"] as? String == "clip_client_formats" }.map { $0["count"] as? Int ?? -1 }
        record("R10", "redirection", "After the switch, a reconnection brings back neither the drive nor the clipboard",
               s.helper.first("reconnected") != nil && devices == 0 && formats.allSatisfy { $0 == 0 },
               "reconnected: \(s.helper.first("reconnected") != nil); in the new connection: drives announced \(devices), clipboard format lists from the client \(formats) (counts of formats)")
    }

    /// A reconnection without the switch announces the drive again. In the
    /// third live run on 2026-12-08 Windows had no \\tsclient after a
    /// reconnection; this shows whether the helper sends the drive.
    func driveAfterReconnect(_ fx: Fixtures) throws {
        let name = "drive-reconnect"
        let server = try Server(lab: lab, mode: "static", name: name, arc: true)
        let rc = Reconnector(host: "127.0.0.1", port: server.port, password: lab.password)
        let ext = sandbox_extension_issue_file("leyline.prototype6.drive", fx.shared, 0)
        guard let ext else { throw ProbeError("no extension") }
        let sock = try tcpConnect(host: "127.0.0.1", port: server.port)
        let pw = try SecretPipe(lab.password)
        var sp = spawn(name, port: server.port, fingerprint: lab.certSha256, socket: sock, password: pw)
        sp.arguments += fastReconnect + ["--fd-socket", "5", "--drive", fx.shared]
        sp.fdSocket = true
        sp.driveToken = String(cString: ext)
        free(ext)
        let s = try Session(sp, title: "Prototype 6: \(name)", also: { ev in rc.handle(ev) })
        rc.helper = s.helper
        rc.adopt(socket: sock)
        close(sock); pw.closeAll()
        defer { s.close(); server.stop() }
        _ = server.wait("device_announced")
        server.send("drop")
        _ = s.helper.wait(15) { $0.first("reconnected") != nil || $0.exited != nil }
        _ = server.wait("device_announced", after: 1, timeout: 10)
        let byConn = { (n: Int) in
            server.events.filter { $0["conn"] as? Int == n && $0["event"] as? String == "device_announced" }.count
        }
        // What the helper named in its MCS Connect Initial (the server's
        // log): Windows starts rdpdr only for a client that also joined
        // rdpsnd (decision of 2026-12-09).
        let named = server.events.first { $0["event"] as? String == "client_channels" }?["channels"] as? [String] ?? []
        let names = named.map { String($0.split(separator: ":").first ?? "") }
        record("R13", "redirection", "A session with the drive names rdpdr and rdpsnd (fake audio) as static channels",
               names == ["rdpdr", "rdpsnd"], "static channels in the MCS Connect Initial: \(named)")
        record("R11", "redirection", "Without the switch, a reconnection announces the drive again",
               s.helper.first("reconnected") != nil && byConn(1) == 1 && byConn(2) == 1,
               "reconnected: \(s.helper.first("reconnected") != nil); drives announced in the first connection \(byConn(1)), in the second \(byConn(2))")
    }

    /// The rdpdr log that the live run keeps shows the channel's states and
    /// the drive's registration, and the fake audio channel that comes with
    /// the drive does not stop it. In the fourth live run on 2026-12-08
    /// that log showed nothing from the server at all.
    func driveLogAndFakeAudio(_ fx: Fixtures) throws {
        let name = "drive-log"
        let server = try Server(lab: lab, mode: "static", name: name)
        let ext = sandbox_extension_issue_file("leyline.prototype6.drive", fx.shared, 0)
        guard let ext else { throw ProbeError("no extension") }
        let sock = try tcpConnect(host: "127.0.0.1", port: server.port)
        let pw = try SecretPipe(lab.password)
        var sp = spawn(name, port: server.port, fingerprint: lab.certSha256, socket: sock, password: pw)
        sp.arguments += ["--drive", fx.shared]
        sp.driveToken = String(cString: ext)
        free(ext)
        sp.extraEnv = ["WLOG_FILTER=com.freerdp.channels.rdpdr.client:DEBUG"]
        let s = try Session(sp, title: "Prototype 6: \(name)")
        close(sock); pw.closeAll()
        defer { s.close(); server.stop() }
        let announced = server.wait("device_announced", timeout: 15) != nil
        usleep(500_000)
        let loaded = s.helper.first("channels_loaded")?.json
        let names = loaded?["names"] as? [String] ?? []
        let log = s.helper.logs().filter { $0.contains("rdpdr") }
        let onStdout = s.helper.logLines.filter { $0.contains("rdpdr") }.count
        let transitions = log.filter { $0.contains("transition from") }.count
        let registered = log.contains { $0.contains("registered") }
        record("R12", "redirection",
               "With the fake audio channel the drive is still announced, and rdpdr's log shows its states and the drive",
               announced && names.contains("rdpsnd") && loaded?["ok"] as? Bool == true && transitions > 0 && registered
                   && onStdout == 0 && s.helper.exited == nil,
               "drive announced: \(announced); channels: \(names), ok: \(str(loaded?["ok"])); rdpdr log: \(log.count) lines, \(transitions) state transitions, drive registered: \(registered); rdpdr lines on standard output: \(onStdout); helper running: \(s.helper.exited == nil)")
    }

    /// Without the drive, no rdpsnd: the fake audio channel comes only with
    /// drive redirection.
    func noAudioWithoutDrive() throws {
        let (server, s, pw) = try startEx("no-drive-audio", args: ["--clipboard"])
        defer { s.close(); server.stop(); pw.closeAll() }
        _ = server.wait("client_channels", timeout: 15)
        let named = server.events.first { $0["event"] as? String == "client_channels" }?["channels"] as? [String] ?? []
        let names = named.map { String($0.split(separator: ":").first ?? "") }
        record("R14", "redirection", "A session without the drive names no rdpsnd",
               names == ["cliprdr"], "static channels in the MCS Connect Initial: \(named)")
    }

    // MARK: ending a session

    func endFromApp() throws {
        let name = "end"
        let server = try Server(lab: lab, mode: "animate", fps: 30, name: name, arc: true)
        let rc = Reconnector(host: "127.0.0.1", port: server.port, password: lab.password)
        let s = try session(name, server: server, rc: rc, args: ["--clipboard"])
        defer { s.close(); server.stop() }
        _ = s.helper.wait(15) { $0.all("frame").count > 10 }
        let dir = lab.helperDir(name)
        let t0 = now()
        let (e, killed) = s.end()
        let took = now() - t0
        let closed = server.wait("closed", timeout: 3)
        usleep(300_000)
        let files = helperDirFiles(name)
        // The app removes the helper's folder once the helper has ended.
        try? FileManager.default.removeItem(atPath: dir)
        let gone = !FileManager.default.fileExists(atPath: dir)
        let alive = kill(s.helper.pid, 0) == 0
        let reason = ended(s.helper)["by"] as? String
        record("E1", "end", "The app ends the session: the helper disconnects and exits, and nothing is left in its folder; the password is dropped",
               e?.code == 0 && !killed && reason == "app" && closed != nil && files.isEmpty && gone && !alive
                   && !rc.holdsPassword && server.count("drop") == 0 && server.connections == 1,
               "helper: \(e?.text ?? "running") after \(String(format: "%.0f", took * 1000)) ms, ended by \(str(reason)), killed: \(killed); server saw the connection close: \(closed != nil), reconnections: \(server.connections - 1); files in the helper's folder before removal: \(files); folder removed: \(gone); process left: \(alive); the app still holds the password: \(rc.holdsPassword)")
    }

    func thirdSlice() -> [(String, () throws -> Void)] {
        let fx = makeFixtures()
        return [
            ("reconnect", reconnectBack),
            ("reconnect after an outage", reconnectAfterOutage),
            ("reconnect gives up", reconnectGivesUp),
            ("reconnect refused", reconnectRefused),
            ("reconnect identity", reconnectIdentityChanged),
            ("reconnect without a password", reconnectWithoutPassword),
            ("switch then reconnect", { try self.switchThenReconnect(fx) }),
            ("drive after reconnect", { try self.driveAfterReconnect(fx) }),
            ("drive log", { try self.driveLogAndFakeAudio(fx) }),
            ("drive no audio", noAudioWithoutDrive),
            ("end from the app", endFromApp),
        ]
    }
}
