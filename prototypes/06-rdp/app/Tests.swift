// The automated tests. Each starts its own synthetic server on 127.0.0.1
// and its own helper, and records PASS, FAIL or INFO with what happened.
import Darwin
import Foundation
import IOSurface

struct Row: Encodable {
    let id: String
    let area: String
    let test: String
    let result: String
    let detail: String
}

final class Tests: @unchecked Sendable {
    let lab: Lab
    var rows: [Row] = []
    let wrongFingerprint = String(repeating: "00", count: 32)

    init(lab: Lab) { self.lab = lab }

    func record(_ id: String, _ area: String, _ test: String, _ ok: Bool?, _ detail: String) {
        let r = ok == nil ? "INFO" : (ok! ? "PASS" : "FAIL")
        rows.append(Row(id: id, area: area, test: test, result: r, detail: detail))
        print("\(r)\t\(id)\t\(test)\t\(detail)")
        fflush(stdout)
    }

    func spawn(_ name: String, port: UInt16, fingerprint: String?, socket: Int32?,
               password: SecretPipe?, sandbox: Bool = true) -> Helper.Spawn {
        let dir = lab.helperDir(name)
        var args = ["--host", "rdp.example.com", "--port", String(port), "--user", lab.user,
                    "--config-dir", dir]
        args += fingerprint.map { ["--fingerprint", $0] } ?? ["--first-use"]
        if sandbox { args += ["--sandbox", lab.profile] }
        return Helper.Spawn(executable: lab.helper, arguments: args, configDir: dir,
                            socketFd: socket, passwordFd: password?.readFd,
                            stderrPath: "\(lab.work)/helper-\(name).log")
    }

    /// Starts a server and a session; the caller checks and closes them.
    func start(_ name: String, mode: String = "static", fps: Int = 30,
               fingerprint: String?, password: [UInt8]? = nil, sandbox: Bool = true)
        throws -> (Server, Session, SecretPipe)
    {
        let server = try Server(lab: lab, mode: mode, fps: fps, name: name)
        let sock = try tcpConnect(host: "127.0.0.1", port: server.port)
        let pw = try SecretPipe(password ?? lab.password)
        let s = try Session(spawn(name, port: server.port, fingerprint: fingerprint,
                                  socket: sock, password: pw, sandbox: sandbox),
                            title: "Prototype 6: \(name)")
        // The helper has its own copies now.
        close(sock)
        close(pw.readFd)
        return (server, s, pw)
    }

    func ended(_ h: Helper) -> [String: Any] { h.first("ended")?.json ?? [:] }
    func str(_ v: Any?) -> String { v.map { "\($0)" } ?? "-" }

    // MARK: login and identity

    func firstUse() throws {
        let (server, s, pw) = try start("first-use", fingerprint: nil)
        let e = s.helper.waitExit(15)
        let cert = s.helper.first("certificate")?.json ?? [:]
        let fpCert = (cert["certificate_sha256"] as? String ?? "").replacingOccurrences(of: ":", with: "").lowercased()
        let fpKey = (cert["public_key_sha256"] as? String ?? "").replacingOccurrences(of: ":", with: "").lowercased()
        let unread = pw.unread()
        usleep(300_000)
        let ok = e?.code == 10 && fpCert == lab.certSha256 && fpKey == lab.keySha256
            && unread == lab.password.count && server.logons == 0
        record("L1", "identity", "First use prints both fingerprints and ends before any login", ok,
               "\(e?.text ?? "no exit"); certificate \(fpCert == lab.certSha256 ? "matches" : "differs from") openssl's SHA-256, public key \(fpKey == lab.keySha256 ? "matches" : "differs from") openssl's SPKI SHA-256; password bytes left unread in the pipe: \(unread) of \(lab.password.count); server: \(server.connections) connection, \(server.logons) logons")
        s.close(); server.stop(); pw.closeAll()
    }

    func wrongIdentity() throws {
        let (server, s, pw) = try start("wrong-identity", fingerprint: wrongFingerprint)
        let e = s.helper.waitExit(15)
        let unread = pw.unread()
        usleep(300_000)
        let end = ended(s.helper)
        let ok = e?.code == 11 && unread == lab.password.count && server.logons == 0
            && end["outcome"] as? String == "identity_mismatch"
        record("L2", "identity", "A certificate that does not match the expected fingerprint is refused before the password is read", ok,
               "\(e?.text ?? "no exit"); outcome \(str(end["outcome"])), FreeRDP \(str(end["freerdp_error_name"])); password bytes left unread: \(unread) of \(lab.password.count); server: \(server.connections) connection, \(server.logons) logons")
        let shown = s.onMain { $0.statusText }
        record("L2b", "identity", "The window says why", shown.contains("does not match") ? true : false, shown)
        s.close(); server.stop(); pw.closeAll()
    }

    func login(by: String, fingerprint: String) throws -> (Server, Session, SecretPipe) {
        let (server, s, pw) = try start("login-\(by)", fingerprint: fingerprint)
        s.helper.wait(15) { $0.first("frame") != nil || $0.exited != nil }
        let cert = s.helper.first("certificate")?.json ?? [:]
        let connected = s.helper.first("connected") != nil
        record(by == "certificate" ? "L3" : "L4", "login",
               "NLA with NTLM, the identity pinned by its \(by) hash", connected && server.logons == 1,
               "certificate \(str(cert["result"])) by \(str(cert["by"])); connected: \(connected); server: \(server.connections) connection, \(server.logons) logon")
        return (server, s, pw)
    }

    func wrongPassword() throws {
        let (server, s, pw) = try start("wrong-password", fingerprint: lab.certSha256,
                                        password: Array("not-the-password".utf8))
        let e = s.helper.waitExit(15)
        sleep(5)  // anything that would try again has time to do so
        let end = ended(s.helper)
        let prompts = s.helper.snapshot().filter { ["prompt_refused", "retry_refused", "second_connection_refused"].contains($0.name) }.map(\.name)
        let ok = e?.code == 12 && end["outcome"] as? String == "logon_failed"
            && server.connections == 1 && server.logons == 0
        record("L5", "login", "A wrong password ends with a clear error and exactly one attempt", ok,
               "\(e?.text ?? "no exit"); outcome \(str(end["outcome"])) (\(str(end["freerdp_error_name"]))): \"\(str(end["message"]))\"; server after 5 s: \(server.connections) connection, \(server.logons) logons; refused prompts and retries: \(prompts)")
        let shown = s.onMain { $0.statusText }
        record("L5b", "login", "The window shows the error", shown.contains("rejected") ? true : false, shown)
        s.close(); server.stop(); pw.closeAll()
    }

    func rejectAfterLogin() throws {
        // The server accepts NLA and then closes the connection. FreeRDP's
        // freerdp_connect reconnects after a transport error by itself; the
        // helper must refuse that second connection.
        let (server, s, pw) = try start("reject-after-nla", mode: "reject", fingerprint: lab.certSha256)
        let e = s.helper.waitExit(20)
        sleep(3)
        let end = ended(s.helper)
        let refused = s.helper.first("second_connection_refused") != nil
        record("L6", "login", "The server closes the connection after NLA: no second connection with the password", server.connections == 1,
               "\(e?.text ?? "no exit"); outcome \(str(end["outcome"])) (\(str(end["freerdp_error_name"]))); FreeRDP asked for a second connection: \(refused); server: \(server.connections) connection, \(server.logons) logon")
        s.close(); server.stop(); pw.closeAll()
    }

    func dropMidSession() throws {
        let (server, s, pw) = try start("drop", mode: "drop", fingerprint: lab.certSha256)
        let e = s.helper.waitExit(20)
        sleep(3)
        let end = ended(s.helper)
        let refused = s.helper.first("second_connection_refused") != nil
        let shown = s.onMain { $0.statusText }
        record("L7", "login", "The server drops a running session: no reconnection, the window says that the session ended",
               server.connections == 1 && shown.hasPrefix("Session ended"),
               "\(e?.text ?? "no exit"); outcome \(str(end["outcome"])) (\(str(end["freerdp_error_name"]))); a second connection asked for: \(refused); server after 3 s: \(server.connections) connection; window: \"\(shown)\"")
        s.close(); server.stop(); pw.closeAll()
    }

    func passwordNotInArgsOrEnv(_ s: Session) {
        guard let blob = processArgsAndEnv(s.helper.pid) else {
            record("L8", "login", "The password is not in the helper's arguments or environment", false, "KERN_PROCARGS2 failed")
            return
        }
        let found = contains(blob, lab.password)
        let text = String(decoding: blob.map { $0 == 0 ? 0x20 : $0 }, as: UTF8.self)
        let envNames = text.split(separator: " ").filter { $0.contains("=") }.map { String($0.split(separator: "=")[0]) }
        record("L8", "login", "The password is not in the helper's arguments or environment", !found,
               "KERN_PROCARGS2 of the running helper (\(blob.count) bytes) contains the password: \(found); environment variables: \(Array(Set(envNames)).sorted())")
    }

    // MARK: picture

    func picture(_ s: Session, server: Server) {
        let frame = s.helper.first("frame")
        let connected = s.helper.first("connected")
        s.helper.wait(3) { _ in s.onMain { $0.hasPicture } }
        let shownAt = s.onMain { $0.firstFrameAt }
        let surf = s.helper.first("surfaces")?.json ?? [:]
        let list = s.helper.surfaces
        var px = "no surface"
        var ok = false
        // The first copy can be taken before every tile has arrived: read
        // the surface of the last frame, once the desktop is idle.
        sleep(1)
        let last = s.helper.snapshot().last { $0.name == "frame" }?.json["surface"] as? Int ?? 0
        if last < list.count {
            let first = list[last]
            // (10, 20) is background: R = 10*255/1024, G = 20*255/768, B = 0x60.
            // (40, 40) is inside the white square of the first picture.
            let a = pixel(first, x: 10, y: 20), b = pixel(first, x: 40, y: 40), c = pixel(first, x: 128, y: 5)
            ok = (a.r, a.g, a.b) == (2, 6, 0x60) && (b.r, b.g, b.b) == (0xF0, 0xF0, 0xF0) && (c.r, c.g, c.b) == (0x40, 0x40, 0x40)
            px = "surface \(last) of the last frame: pixel (10,20) = RGB(\(a.r),\(a.g),\(a.b)), (40,40) = RGB(\(b.r),\(b.g),\(b.b)), (128,5) = RGB(\(c.r),\(c.g),\(c.b))"
        }
        record("P1", "picture", "The helper's IOSurfaces reach the app through a Mach port and hold the server's picture", ok && list.count == 2,
               "\(list.count) surfaces of \(str(surf["width"]))x\(str(surf["height"])), \(list.first.map { "\($0.bytesPerRow) bytes per row, pixel format \(String(format: "%08X", $0.pixelFormat))" } ?? ""); \(px)")
        let spawnToFrame = shownAt.map { String(format: "%.0f ms", ($0 - s.spawnedAt) * 1000) } ?? "-"
        record("P2", "picture", "Time to the first frame", nil,
               "from starting the helper to the first frame shown in the layer: \(spawnToFrame); in the helper: TCP handed over at \(str(s.helper.first("tcp_connect")?.json["t_ms"])) ms, connected at \(str(connected?.json["t_ms"])) ms, first frame copied at \(str(frame?.json["t_ms"])) ms (helper's clock from its start, sandbox included)")
    }

    func idleFps(_ s: Session) {
        sleep(1)
        let a = s.onMain { $0.shownFrames }
        sleep(5)
        let b = s.onMain { $0.shownFrames }
        record("P3", "picture", "Frames per second while the desktop is idle", nil,
               String(format: "%.1f frames per second over 5 s (static synthetic desktop); %d frames in all", Double(b - a) / 5, b))
    }

    func movingFps() throws {
        let (server, s, pw) = try start("animate", mode: "animate", fps: 60, fingerprint: lab.certSha256)
        s.helper.wait(15) { $0.first("frame") != nil || $0.exited != nil }
        sleep(1)
        let a = s.onMain { $0.shownFrames }
        let t0 = now()
        sleep(5)
        let b = s.onMain { $0.shownFrames }
        let dt = now() - t0
        let sent = server.events.last { $0["event"] as? String == "closed" }
        _ = sent
        record("P4", "picture", "Frames per second with a moving square (server at 60 updates per second, uncompressed surface bits)", nil,
               String(format: "%.1f frames per second shown over %.1f s", Double(b - a) / dt, dt))
        // Input, the bonus part: a click and Polish text reach the server.
        s.helper.send("click 100 120")
        s.helper.send("text zażółć")
        usleep(800_000)
        let mouse = server.events.filter { $0["event"] as? String == "mouse" }.count
        let codes = server.events.filter { $0["event"] as? String == "unicode" && ($0["flags"] as? Int ?? 0) == 0 }
            .compactMap { $0["code"] as? Int }.compactMap { Unicode.Scalar($0).map(String.init) }.joined()
        record("I1", "input", "A click and Unicode text from the app reach the server through the helper", mouse >= 2 && codes == "zażółć",
               "button events at the server: \(mouse); Polish text of 6 characters, 4 of them outside ASCII, sent as Unicode key events: received unchanged: \(codes == "zażółć")")
        crash(s, server: server, how: "abort")
        s.close(); server.stop(); pw.closeAll()
    }

    // MARK: crash

    func crash(_ s: Session, server: Server, how: String) {
        let before = s.onMain { $0.shownFrames }
        if how == "abort" { s.helper.send("crash") } else { kill(s.helper.pid, SIGKILL) }
        let e = s.helper.waitExit(10)
        usleep(500_000)
        let (status, picture) = s.onMain { ($0.statusText, $0.hasPicture) }
        let id = how == "abort" ? "C1" : "C2"
        let what = how == "abort" ? "The helper crashes (abort, SIGABRT) during a session with a moving picture" : "The helper is killed (SIGKILL) during a session"
        record(id, "crash", "\(what): the app survives and shows that the session ended",
               e != nil && status.hasPrefix("Session ended") && getpid() > 0,
               "helper: \(e?.text ?? "still running"); app still running (pid \(getpid())); window: \"\(status)\"; last picture kept: \(picture); frames shown before: \(before)")
    }

    // MARK: sandbox

    func sandboxProbes() throws {
        let home = "\(lab.work)/home"
        let other = "\(lab.work)/other/notes.txt"
        for d in ["\(home)/.ssh", "\(home)/Library/Preferences", "\(lab.work)/other"] {
            try FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
        }
        try "synthetic key, not a real one\n".write(toFile: "\(home)/.ssh/id_test", atomically: true, encoding: .utf8)
        try "<plist/>\n".write(toFile: "\(home)/Library/Preferences/test.plist", atomically: true, encoding: .utf8)
        try "another folder\n".write(toFile: other, atomically: true, encoding: .utf8)

        var results: [String: [String: Any]] = [:]
        for sandboxed in [false, true] {
            let listener = try Listener(echo: false)
            let echo = try Listener(echo: true)
            let sock = try tcpConnect(host: "127.0.0.1", port: echo.port)
            let name = sandboxed ? "selftest-sandboxed" : "selftest-control"
            let dir = lab.helperDir(name)
            var args = ["--sandbox-selftest", "--config-dir", dir, "--home", home, "--other", other,
                        "--other-port", String(listener.port), "--socket-fd", "4"]
            if sandboxed { args += ["--sandbox", lab.profile] }
            let h = try Helper(Helper.Spawn(executable: lab.helper, arguments: args, configDir: dir,
                                            socketFd: sock, passwordFd: nil,
                                            stderrPath: "\(lab.work)/helper-\(name).log", toApp: false))
            close(sock)
            _ = h.waitExit(20)
            usleep(200_000)
            for ev in h.snapshot() where ev.name == "probe" {
                var j = ev.json
                j["listener"] = listener.accepted
                results["\(sandboxed)|\(ev.json["name"] as? String ?? "")"] = j
            }
            listener.stop(); echo.stop()
        }
        // What a helper must be able to do, and what it must not.
        let expectAllowed: Set<String> = ["write into its own folder", "read back from its own folder",
                                          "create an IOSurface", "use the inherited, connected socket"]
        let names = results.keys.filter { $0.hasPrefix("true|") }.map { String($0.dropFirst(5)) }.sorted()
        var n = 0
        for name in names {
            n += 1
            let on = results["true|\(name)"] ?? [:]
            let off = results["false|\(name)"] ?? [:]
            let allowedOn = on["allowed"] as? Bool ?? false
            let allowedOff = off["allowed"] as? Bool ?? false
            let want = expectAllowed.contains(name)
            var detail = "sandboxed: \(allowedOn ? "allowed" : "denied") (\(str(on["detail"])))"
            detail += "; without the sandbox: \(allowedOff ? "allowed" : "denied") (\(str(off["detail"])))"
            if name.hasPrefix("connect") {
                detail += "; connections the listener saw: \(str(on["listener"])) sandboxed, \(str(off["listener"])) without"
            }
            var ok: Bool? = want ? allowedOn : (!allowedOn && allowedOff)
            // A service that this login session does not have (1102,
            // BOOTSTRAP_UNKNOWN_SERVICE), as the pasteboard over SSH without
            // a GUI login: the control proves nothing, so no verdict.
            if !want && !allowedOn && !allowedOff && str(off["detail"]).contains("1102") {
                ok = nil
                detail += "; the service does not exist in this login session (no GUI login), so the control cannot show the rule"
            }
            record(String(format: "S%d", n), "sandbox", "\(want ? "Can" : "Cannot") \(name)", ok, detail)
        }
    }

    func helperFolders() {
        // FreeRDP's folder is the helper's own; nothing like known_hosts2
        // should appear there with external certificate management.
        let fm = FileManager.default
        let dirs = ((try? fm.contentsOfDirectory(atPath: lab.work)) ?? []).filter { $0.hasPrefix("helper-") && !$0.hasSuffix(".log") }
        var files: [String] = []
        for d in dirs.sorted() {
            if let e = fm.enumerator(atPath: "\(lab.work)/\(d)") {
                for case let f as String in e { files.append("\(d)/\(f)") }
            }
        }
        let real = files.filter { !$0.contains("selftest") }
        record("S0", "sandbox", "FreeRDP writes nothing into the helpers' folders during sessions (no known_hosts, no certificate store)",
               real.isEmpty, real.isEmpty ? "no files" : "files: \(real)")
    }

    // MARK: run

    func runAll() -> [Row] {
        var steps: [(String, () throws -> Void)] = [
            ("first use", firstUse),
            ("wrong identity", wrongIdentity),
            ("login and picture", {
                let (server, s, pw) = try self.login(by: "certificate", fingerprint: self.lab.certSha256)
                self.passwordNotInArgsOrEnv(s)
                self.picture(s, server: server)
                self.idleFps(s)
                self.crash(s, server: server, how: "kill")
                s.close(); server.stop(); pw.closeAll()
            }),
            ("login by key", {
                let (server, s, pw) = try self.login(by: "public key", fingerprint: self.lab.keySha256)
                s.close(); server.stop(); pw.closeAll()
            }),
            ("wrong password", wrongPassword),
            ("reject after NLA", rejectAfterLogin),
            ("drop", dropMidSession),
            ("moving picture, input, crash", movingFps),
            ("sandbox", sandboxProbes),
        ] + secondSlice() + thirdSlice() + fourthSlice() + [("folders", helperFolders)]
        // P6_ONLY=NAME,... runs only the steps whose names start with one of
        // them, while a test is being written.
        if let only = ProcessInfo.processInfo.environment["P6_ONLY"] {
            let names = only.split(separator: ",").map(String.init)
            steps = steps.filter { s in names.contains { s.0.hasPrefix($0) } }
        }
        for (name, f) in steps {
            do { try f() } catch {
                record("E", "run", "Step \(name) could not run", false, "\(error)")
            }
        }
        return rows
    }
}
