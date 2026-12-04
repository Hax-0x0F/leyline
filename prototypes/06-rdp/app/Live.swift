// The opt-in live run against a real server. A person starts it from a
// normal terminal (not herdr) with ./run.sh live; nothing else calls it.
import AppKit
import Darwin
import Foundation

enum Live {
    static func say(_ s: String) {
        print(s)
        fflush(stdout)
    }

    static func fail(_ s: String) -> Never {
        say("error: \(s)")
        exit(2)
    }

    /// The password from the terminal without echo, or from standard input
    /// when it is not a terminal. Never from arguments or the environment.
    static func readPassword(prompt: String) -> [UInt8] {
        var buf = [Int8](repeating: 0, count: 1025)
        defer { memset_s(&buf, buf.count, 0, buf.count) }
        if isatty(0) != 0 {
            guard readpassphrase(prompt, &buf, buf.count, RPP_REQUIRE_TTY) != nil else {
                fail("no password was read")
            }
            let n = strlen(buf)
            return buf[0..<n].map { UInt8(bitPattern: $0) }
        }
        var out: [UInt8] = []
        var c: UInt8 = 0
        while read(0, &c, 1) == 1 && c != 0x0A && out.count < 1024 { out.append(c) }
        if out.last == 0x0D { out.removeLast() }
        return out
    }

    static func run() {
        guard let helperPath = argValue("--helper"), let profile = argValue("--profile"),
              let host = argValue("--host"), let user = argValue("--user")
        else { fail("usage: --live --helper P --profile P --host H --user U [--port N] [--fingerprint F]") }
        let port = UInt16(argValue("--port") ?? "3389") ?? 3389
        let fingerprint = argValue("--fingerprint")

        var password: [UInt8] = []
        if fingerprint != nil {
            password = readPassword(prompt: "Password for \(user) on \(host): ")
            if password.isEmpty { fail("the password is empty") }
        } else {
            say("First use: no password is asked for and none is sent.")
        }

        var template = Array("\(NSTemporaryDirectory())leyline-p6-live.XXXXXX".utf8CString)
        guard let dirPtr = mkdtemp(&template) else { fail("mkdtemp") }
        let dir = String(cString: dirPtr)
        defer { try? FileManager.default.removeItem(atPath: dir) }

        say("Connecting to \(host):\(port) from the app (the helper has no network).")
        let sock: Int32
        do { sock = try tcpConnect(host: host, port: port) } catch { fail("\(error)") }
        let pipe: SecretPipe
        do { pipe = try SecretPipe(password) } catch { fail("\(error)") }
        let length = password.count
        password.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }

        var args = ["--host", host, "--port", String(port), "--user", user, "--config-dir", dir,
                    "--sandbox", profile]
        args += fingerprint.map { ["--fingerprint", $0] } ?? ["--first-use"]
        // The second slice's checks: see README.md, "The live run".
        let checks = Set((argValue("--check") ?? "").split(separator: ",").map(String.init))
        var spawn = Helper.Spawn(executable: helperPath, arguments: args, configDir: dir,
                                 socketFd: sock, passwordFd: fingerprint == nil ? nil : pipe.readFd,
                                 stderrPath: "\(dir)/helper.log")
        spawn.fdSocket = true
        spawn.arguments += ["--fd-socket", "5", "--gfx", argValue("--gfx") ?? "auto", "--disp"]
        spawn.extraEnv = ["WLOG_FILTER=com.freerdp.codec:DEBUG"]
        if let k = argValue("--keyboard-layout") { spawn.arguments += ["--keyboard-layout", k] }
        if checks.contains("clipboard") || checks.contains("redirection") { spawn.arguments.append("--clipboard") }
        if checks.contains("arc") { spawn.arguments += ["--arc", "--arc-password"] }
        if checks.contains("hardware-off") { spawn.arguments.append("--hardware-gdi") }
        if let d = argValue("--drive") {
            let real = URL(fileURLWithPath: d).resolvingSymlinksInPath().path
            guard let t = sandbox_extension_issue_file("leyline.prototype6.drive", real, 0) else { fail("no extension for \(real)") }
            spawn.driveToken = String(cString: t)
            free(t)
            spawn.arguments += ["--drive", real]
        }
        let downloads = NSHomeDirectory() + "/Downloads/leyline-p6"
        try? FileManager.default.createDirectory(atPath: downloads, withIntermediateDirectories: true)
        let bridge = ClipBridge(board: SystemClipboard(), downloads: downloads, putOnPasteboard: true)
        let session: Session
        do {
            session = try Session(spawn, title: "Prototype 6: \(host)", also: { ev in
                bridge.handle(ev)
                serve(ev, host: host, port: port)
            })
        } catch { fail("\(error)") }
        bridge.helper = session.helper
        liveHelper = session.helper
        if !checks.isEmpty { commands(session, bridge: bridge, checks: checks) }
        close(sock)
        close(pipe.readFd)

        var printed = 0
        var lastCount = 0
        var lastTick = now()
        var firstFrameSaid = false
        while true {
            let evs = session.helper.snapshot()
            for ev in evs[printed...] where ev.name != "frame" { describe(ev) }
            printed = evs.count
            if !firstFrameSaid, let t = session.onMain({ $0.firstFrameAt }) {
                firstFrameSaid = true
                say(String(format: "First frame shown %.0f ms after the helper started.", (t - session.spawnedAt) * 1000))
            }
            if now() - lastTick >= 5, firstFrameSaid {
                let n = session.onMain { $0.shownFrames }
                say(String(format: "Frames shown in the last 5 s: %d (%.1f per second).", n - lastCount, Double(n - lastCount) / (now() - lastTick)))
                lastCount = n
                lastTick = now()
            }
            if let e = session.helper.exited {
                for ev in session.helper.snapshot()[printed...] where ev.name != "frame" { describe(ev) }
                say("The helper ended: \(e.text).")
                if fingerprint != nil {
                    let left = pipe.unread()
                    say("Password bytes the helper did not read: \(left) of \(length).")
                }
                say("Count the logon attempts on the server for this user and time (Windows: Security log, events 4624 and 4625).")
                break
            }
            usleep(100_000)
        }
        pipe.closeAll()
        if fingerprint == nil || session.onMain({ $0.firstFrameAt }) == nil {
            exit(0)
        }
        say("Close the window to quit.")
    }

    nonisolated(unsafe) static var liveHelper: Helper?

    /// A new socket for ARC, and the password again only after the person
    /// typed it.
    static func serve(_ ev: HelperEvent, host: String, port: UInt16) {
        guard let h = liveHelper else { return }
        let tag = UInt32(ev.json["tag"] as? Int ?? 0)
        if ev.name == "socket_needed" {
            say("ARC: the helper asks for a new connection; the app opens it.")
            if let fd = try? tcpConnect(host: host, port: port) { h.sendFd(tag, fd); close(fd) } else { h.sendFd(tag, nil) }
        } else if ev.name == "password_needed" {
            say("ARC: NLA needs the password again. Type it to allow the reconnection, or press Return to refuse.")
            var pw = readPassword(prompt: "Password again: ")
            if pw.isEmpty { h.sendFd(tag, nil); return }
            if let p = try? SecretPipe(pw) { h.sendFd(tag, p.readFd); p.closeAll() }
            pw.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
        }
    }

    /// Commands typed in the terminal during a live check.
    static func commands(_ s: Session, bridge: ClipBridge, checks: Set<String>) {
        say("""
        Commands: offer (send the Mac's clipboard), paste text|html|dib|files, cancel, \
        off (redirection switch), resize W H [SCALE], keys-pl, person-vs-agent, stats, quit.
        Downloads go to ~/Downloads/leyline-p6.
        """)
        Thread.detachNewThread {
            while let line = readLine() {
                let p = line.split(separator: " ").map(String.init)
                guard let verb = p.first else { continue }
                switch verb {
                case "offer": bridge.offer()
                case "paste": s.helper.send("clip paste \(p.dropFirst().first ?? "text")")
                case "cancel": s.helper.send("clip cancel")
                case "off": s.helper.send("redirect off")
                case "resize": s.helper.send("resize " + p.dropFirst().joined(separator: " "))
                case "keys-pl":
                    // Shift+A, AltGr+A (U+0105 on the Polish programmers layout)
                    for (c, d) in [("0x2A", "down"), ("0x1E", "down"), ("0x1E", "up"), ("0x2A", "up"),
                                   ("0x138", "down"), ("0x1E", "down"), ("0x1E", "up"), ("0x138", "up")] {
                        s.helper.send("scan \(c) \(d)")
                    }
                case "person-vs-agent":
                    s.helper.send("agent text " + String(repeating: "agent ", count: 20))
                    usleep(150_000)
                    s.helper.send("scan 0x39 down"); s.helper.send("scan 0x39 up")
                case "stats":
                    s.helper.send("stats")
                    let u = usageOf(s.helper.pid)
                    say(String(format: "Helper CPU time %.1f s, memory %.1f MB.", u.cpu, Double(u.mem) / 1_048_576))
                    for l in s.helper.logs() where l.contains("H.264 decoder") { say("FreeRDP: \(l)") }
                case "quit": s.helper.send("quit")
                default: say("unknown command")
                }
            }
        }
    }

    static func describe(_ ev: HelperEvent) {
        let j = ev.json
        func v(_ k: String) -> String { j[k].map { "\($0)" } ?? "-" }
        switch ev.name {
        case "sandboxed": say("Helper: in its sandbox.")
        case "tcp_connect": say("Helper: FreeRDP took the connection (\(v("t_ms")) ms).")
        case "certificate":
            say("Server certificate SHA-256: \(v("certificate_sha256"))")
            say("Server public key SHA-256:  \(v("public_key_sha256"))")
            switch v("result") {
            case "first_use": say("Compare one of these with the server itself before you use it as --fingerprint.")
            case "matched": say("It matches the expected \(v("by")).")
            default: say("It does NOT match the expected fingerprint \(v("expected")). Nothing was sent.")
            }
        case "password_read": say("Helper: read the password after the identity matched.")
        case "clip_data": say("Clipboard: \(v("format")) from the server, ok \(v("ok")), placed on the Mac's pasteboard.")
        case "clip_file_needed", "socket_needed", "password_needed": break
        case "connected": say("Connected (\(v("t_ms")) ms).")
        case "surfaces": say("Picture: \(v("width")) x \(v("height")).")
        case "ended":
            say("Ended: \(v("outcome")) - \(j["message"].map { "\($0)" } ?? "") FreeRDP: \(v("freerdp_error_name")); second connection refused: \(v("second_connection_refused")).")
        default: say("Helper: \(ev.raw)")
        }
    }
}
