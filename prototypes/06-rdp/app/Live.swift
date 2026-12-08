// The opt-in live run against a real server. A person starts it from a
// normal terminal (not herdr) with ./run.sh live, or live_all.py drives it
// with --machine; nothing else calls it.
import AppKit
import CryptoKit
import Darwin
import Foundation

enum Live {
    /// --machine: every helper event as `EVENT <json>`, and the app's own
    /// results as `APP <json>`, one per line, for live_all.py.
    nonisolated(unsafe) static var machine = false

    static func say(_ s: String) {
        if machine { app("say", ["text": s]) } else { print(s) }
        fflush(stdout)
    }

    /// One result of the app's, for live_all.py (machine mode only).
    static func app(_ what: String, _ fields: [String: Any] = [:]) {
        guard machine else { return }
        var f = fields
        f["what"] = what
        if let d = try? JSONSerialization.data(withJSONObject: f, options: [.sortedKeys]) {
            print("APP " + String(decoding: d, as: UTF8.self))
            fflush(stdout)
        }
    }

    static func fail(_ s: String) -> Never {
        say("error: \(s)")
        exit(2)
    }

    /// The password from the terminal without echo, or from standard input
    /// when it is not a terminal (its first line). Never from arguments or
    /// the environment.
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

    /// One line from standard input, read byte by byte so that nothing is
    /// buffered past it (the password line comes first).
    static func readCommand() -> String? {
        var out: [UInt8] = []
        var c: UInt8 = 0
        while true {
            let n = read(0, &c, 1)
            if n != 1 { return out.isEmpty ? nil : String(decoding: out, as: UTF8.self) }
            if c == 0x0A { return String(decoding: out, as: UTF8.self) }
            out.append(c)
        }
    }

    static func run() {
        machine = CommandLine.arguments.contains("--machine")
        guard let helperPath = argValue("--helper"), let profile = argValue("--profile"),
              let host = argValue("--host"), let user = argValue("--user")
        else { fail("usage: --live --helper P --profile P --host H --user U [--port N] [--fingerprint F] [--gateway G --gateway-transport T [--gateway-fingerprint F] [--gateway-user U]]") }
        let port = UInt16(argValue("--port") ?? "3389") ?? 3389
        let fingerprint = argValue("--fingerprint")
        // RD Gateway (fourth-slice.md): every socket goes to the gateway.
        let gateway = argValue("--gateway")
        let gatewayPort = UInt16(argValue("--gateway-port") ?? "443") ?? 443
        let transport = argValue("--gateway-transport") ?? "http"
        let gatewayFingerprint = argValue("--gateway-fingerprint")
        let gatewayUser = argValue("--gateway-user")
        if gateway != nil && !["http", "websocket", "rpc"].contains(transport) {
            fail("--gateway-transport: http, websocket or rpc")
        }
        // Reconnection as decided on 2026-12-08, unless --no-reconnect.
        let reconnect = fingerprint != nil && !CommandLine.arguments.contains("--no-reconnect")
            && (gateway == nil || gatewayFingerprint != nil)
        // The gateway takes the session's password unless it has its own
        // account; a gateway on first use gets none.
        let gatewayFirstUse = gateway != nil && gatewayFingerprint == nil
        let gatewayOwn = gateway != nil && gatewayUser != nil && !gatewayFirstUse
        let needsPassword = !gatewayFirstUse && (fingerprint != nil || (gateway != nil && gatewayUser == nil))

        var password: [UInt8] = []
        var gatewayPassword: [UInt8] = []
        if needsPassword {
            password = readPassword(prompt: "Password for \(user) on \(host): ")
            if password.isEmpty { fail("the password is empty") }
        } else {
            say("First use: no password is asked for and none is sent.")
        }
        if gatewayOwn, let g = gateway, let u = gatewayUser {
            gatewayPassword = readPassword(prompt: "Password for \(u) on the gateway \(g): ")
            if gatewayPassword.isEmpty { fail("the gateway's password is empty") }
        }

        var template = Array("\(NSTemporaryDirectory())leyline-p6-live.XXXXXX".utf8CString)
        guard let dirPtr = mkdtemp(&template) else { fail("mkdtemp") }
        let dir = String(cString: dirPtr)

        let (connectHost, connectPort) = gateway.map { ($0, gatewayPort) } ?? (host, port)
        say("Connecting to \(connectHost):\(connectPort) from the app (the helper has no network).")
        let sock: Int32
        do { sock = try tcpConnect(host: connectHost, port: connectPort) } catch { fail("\(error)") }
        let pipe: SecretPipe
        do { pipe = try SecretPipe(password) } catch { fail("\(error)") }
        var gatewayPipe: SecretPipe?
        if gatewayOwn { gatewayPipe = try? SecretPipe(gatewayPassword) }
        let length = password.count
        // The app holds the passwords for this session only, to reconnect.
        let rc = Reconnector(host: connectHost, port: connectPort, password: reconnect ? password : nil,
                             gatewayPassword: reconnect && gatewayOwn ? gatewayPassword : nil,
                             perAttempt: gateway == nil || transport == "websocket" ? 1 : 2)
        password.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
        gatewayPassword.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }

        var args = ["--host", host, "--port", String(port), "--user", user, "--config-dir", dir,
                    "--sandbox", profile]
        args += fingerprint.map { ["--fingerprint", $0] } ?? ["--first-use"]
        if let g = gateway {
            args += ["--gateway", g, "--gateway-port", String(gatewayPort), "--gateway-transport", transport]
            args += gatewayFingerprint.map { ["--gateway-fingerprint", $0] } ?? ["--gateway-first-use"]
            if gatewayOwn, let u = gatewayUser { args += ["--gateway-user", u] }
        }
        // Link settings (fourth-slice.md, "Link profiles").
        if let l = argValue("--link") { args += ["--link", l] }
        if let d = argValue("--color-depth") { args += ["--color-depth", d] }
        if let z = argValue("--size") { args += ["--size", z] }
        // The live checks: see second-slice.md and README.md.
        let checks = Set((argValue("--check") ?? "").split(separator: ",").map(String.init))
        var spawn = Helper.Spawn(executable: helperPath, arguments: args, configDir: dir,
                                 socketFd: sock, passwordFd: needsPassword ? pipe.readFd : nil,
                                 stderrPath: "\(dir)/helper.log")
        spawn.gatewayPasswordFd = gatewayPipe?.readFd
        spawn.fdSocket = true
        spawn.arguments += ["--fd-socket", "5", "--gfx", argValue("--gfx") ?? "auto", "--disp"]
        // rdpdr's own log says whether the server sent User Logged On and
        // which devices were announced; it goes into the events file
        // when the session ends (third-slice.md).
        spawn.extraEnv = ["WLOG_FILTER=com.freerdp.codec:DEBUG,com.freerdp.channels.rdpdr.client:DEBUG,"
            + "com.freerdp.channels.rdpsnd.client:DEBUG"]
        if let k = argValue("--keyboard-layout") { spawn.arguments += ["--keyboard-layout", k] }
        if checks.contains("clipboard") || checks.contains("redirection") { spawn.arguments.append("--clipboard") }
        if reconnect { spawn.arguments.append("--reconnect") }
        if let d = argValue("--reconnect-delay-ms") { spawn.arguments += ["--reconnect-delay-ms", d] }
        if checks.contains("hardware-off") { spawn.arguments.append("--hardware-gdi") }
        // A diagnostic: the fake audio channel next to rdpdr (channels.rs).
        if CommandLine.arguments.contains("--audio-fake") { spawn.arguments.append("--audio-fake") }
        if let d = argValue("--drive") {
            let real = URL(fileURLWithPath: d).resolvingSymlinksInPath().path
            guard let t = sandbox_extension_issue_file("leyline.prototype6.drive", real, 0) else { fail("no extension for \(real)") }
            spawn.driveToken = String(cString: t)
            free(t)
            spawn.arguments += ["--drive", real]
        }
        let downloads = argValue("--downloads") ?? NSHomeDirectory() + "/Downloads/leyline-p6"
        try? FileManager.default.createDirectory(atPath: downloads, withIntermediateDirectories: true)
        // The Mac's pasteboard needs a GUI login; without one (an account
        // logged in over SSH only) the app's own clipboard in memory stands
        // in, and live_all.py fills it with `local`.
        let memory = argValue("--clipboard-store") == "memory"
        let board: LocalClipboard = memory ? MemoryClipboard() : SystemClipboard()
        let bridge = ClipBridge(board: board, downloads: downloads, putOnPasteboard: !memory)
        let session: Session
        do {
            session = try Session(spawn, title: "Prototype 6: \(host)", also: { ev in
                if machine { print("EVENT " + ev.raw); fflush(stdout) }
                bridge.handle(ev)
                rc.handle(ev)
            })
        } catch { fail("\(error)") }
        bridge.helper = session.helper
        rc.helper = session.helper
        rc.adopt(socket: sock)
        commands(session, bridge: bridge, board: board as? MemoryClipboard, rc: rc)
        close(sock)
        close(pipe.readFd)
        if let g = gatewayPipe { close(g.readFd) }

        var printed = 0
        var lastCount = 0
        var lastTick = now()
        var firstFrameSaid = false
        while true {
            let evs = session.helper.snapshot()
            if !machine { for ev in evs[printed...] where ev.name != "frame" { describe(ev) } }
            printed = evs.count
            if !firstFrameSaid, let t = session.onMain({ $0.firstFrameAt }) {
                firstFrameSaid = true
                let ms = (t - session.spawnedAt) * 1000
                say(String(format: "First frame shown %.0f ms after the helper started.", ms))
                app("first_frame", ["ms": Int(ms)])
            }
            if now() - lastTick >= 5, firstFrameSaid {
                let n = session.onMain { $0.shownFrames }
                let fps = Double(n - lastCount) / (now() - lastTick)
                if !machine { say(String(format: "Frames shown in the last 5 s: %d (%.1f per second).", n - lastCount, fps)) }
                app("fps", ["frames": n - lastCount, "fps": (fps * 10).rounded() / 10])
                lastCount = n
                lastTick = now()
            }
            if let e = session.helper.exited {
                if !machine { for ev in session.helper.snapshot()[printed...] where ev.name != "frame" { describe(ev) } }
                say("The helper ended: \(e.text).")
                let unread = needsPassword ? pipe.unread() : 0
                if needsPassword { say("Password bytes the helper did not read: \(unread) of \(length).") }
                let gatewayUnread = gatewayPipe?.unread() ?? 0
                if gatewayPipe != nil { say("Gateway password bytes the helper did not read: \(gatewayUnread).") }
                gatewayPipe?.closeAll()
                let ended = session.helper.last("ended")?.json ?? [:]
                if ended["needs_person"] as? Bool == true {
                    say("Reconnecting stopped: \(ended["message"] ?? ""). Connect again? Start the command again; the password was dropped.")
                }
                say("Count the logon attempts on the server for this user and time (Windows: Security log, events 4624 and 4625).")
                if gateway != nil {
                    say("And on the gateway: its Security log, and Microsoft-Windows-TerminalServices-Gateway/Operational.")
                }
                // FreeRDP's log is in helper.log, in the folder removed
                // below; the channels' lines go into the events file.
                let channelLog = session.helper.logs()
                    .filter { $0.contains("rdpdr") || $0.contains("rdpsnd") }
                for l in channelLog.suffix(300) {
                    app("freerdp_log", ["line": l])
                }
                rc.drop()
                bridge.removePartials()
                // The helper's folder goes as soon as the helper has ended.
                try? FileManager.default.removeItem(atPath: dir)
                app("ended", ["exit": e.code.map { Int($0) } as Any, "signal": e.signal.map { Int($0) } as Any,
                              "outcome": ended["outcome"] ?? "", "needs_person": ended["needs_person"] ?? false,
                              "password_unread": unread, "password_length": length,
                              "gateway_password_unread": gatewayUnread,
                              "folder_left": FileManager.default.fileExists(atPath: dir),
                              "partials": partials(downloads).count,
                              "window": session.onMain { $0.statusText }])
                break
            }
            usleep(100_000)
        }
        pipe.closeAll()
        if machine || fingerprint == nil || session.onMain({ $0.firstFrameAt }) == nil {
            exit(0)
        }
        say("Close the window to quit.")
    }

    /// Commands on standard input during a session. A person types them;
    /// live_all.py sends them in machine mode.
    static func commands(_ s: Session, bridge: ClipBridge, board: MemoryClipboard?, rc: Reconnector) {
        say("""
        Commands: offer (send the local clipboard), paste text|html|dib|files, cancel, \
        off (redirection switch), resize W H [SCALE], keys-pl, person-vs-agent, stats, \
        bytes, drop (cut the link), crash, end (end the session), quit.
        """)
        Thread.detachNewThread {
            while let line = readCommand() {
                let p = line.split(separator: " ").map(String.init)
                guard let verb = p.first else { continue }
                let rest = p.dropFirst().joined(separator: " ")
                switch verb {
                case "offer": bridge.offer()
                case "paste": s.helper.send("clip paste \(p.dropFirst().first ?? "text")")
                case "cancel": s.helper.send("clip cancel")
                case "off": s.helper.send("redirect off")
                case "resize": s.helper.send("resize " + rest)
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
                    app("stats", ["cpu_s": u.cpu, "mem_mb": Double(u.mem) / 1_048_576,
                                  "frames": s.onMain { $0.shownFrames }])
                    for l in s.helper.logs() where l.contains("H.264 decoder") { say("FreeRDP: \(l)") }
                case "drop":
                    // An outage as the client sees it, without root: the
                    // socket is shut down under the helper.
                    app("dropped", ["ok": rc.cutLink()])
                case "crash": s.helper.send("crash")
                case "end":
                    let t0 = now()
                    let (e, killed) = s.end()
                    app("end", ["exit": e?.code.map { Int($0) } as Any, "killed": killed,
                                "ms": Int((now() - t0) * 1000)])
                case "bytes":
                    // The kernel's counters of the session's sockets, for
                    // the link profiles (fourth-slice.md).
                    let b = rc.bytes()
                    app("bytes", ["tx": b.tx, "rx": b.rx])
                case "gateway-wrong-password":
                    rc.replaceGatewayPassword(with: Array("wrong-\(UInt32.random(in: 0...UInt32.max))".utf8))
                    app("wrong_password_held", ["peer": "gateway"])
                case "wrong-password":
                    // For the refused-login check: the next reconnection
                    // uses a password that the server refuses (one 4625).
                    rc.replacePassword(with: Array("wrong-\(UInt32.random(in: 0...UInt32.max))".utf8))
                    app("wrong_password_held")
                case "helper": s.helper.send(rest)
                case "local":
                    guard let board else { say("local needs --clipboard-store memory"); continue }
                    localCommand(board, p.dropFirst().first ?? "", p.dropFirst(2).joined(separator: " "))
                case "got":
                    got(bridge, rest)
                case "quit": s.helper.send("quit")
                default: say("unknown command")
                }
            }
        }
    }

    /// Fills the app's clipboard in memory: `local text HEX`, `local html
    /// HEX` (UTF-8, hex-encoded), `local dib FILE.bmp`, `local files DIR`,
    /// `local clear`.
    static func localCommand(_ board: MemoryClipboard, _ kind: String, _ value: String) {
        let bytes: (String) -> Data = { hex in
            var d = Data()
            var it = hex.makeIterator()
            while let a = it.next(), let b = it.next(), let v = UInt8(String([a, b]), radix: 16) { d.append(v) }
            return d
        }
        switch kind {
        case "text": board.items["text"] = RdpFormats.unicodeText(String(decoding: bytes(value), as: UTF8.self))
        case "html": board.items["html"] = RdpFormats.cfHtml(String(decoding: bytes(value), as: UTF8.self))
        case "dib":
            if let d = FileManager.default.contents(atPath: value), d.count > 14 { board.items["dib"] = d.subdata(in: 14..<d.count) }
        case "files": board.filesRoot = value
        case "clear": board.items = [:]; board.filesRoot = nil
        default: say("local text|html|dib|files|clear")
        }
        app("local", ["kind": kind, "kinds": board.kinds])
    }

    /// What arrived from the server, for comparison: text and HTML decoded,
    /// a picture by size and SHA-256, files by their hashes.
    static func got(_ bridge: ClipBridge, _ kind: String) {
        switch kind {
        case "files":
            let r = bridge.result ?? [:]
            app("got", ["kind": "files", "result": r["result"] ?? "", "files": r["files"] ?? 0,
                        "hashes": treeHashes(bridge.downloads), "partials": partials(bridge.downloads).count])
        default:
            guard let d = bridge.got(kind) else { app("got", ["kind": kind, "none": true]); return }
            var f: [String: Any] = ["kind": kind, "bytes": d.count,
                                    "sha256": SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined()]
            if kind == "text" { f["value"] = RdpFormats.fromUnicodeText(d) }
            if kind == "html" { f["value"] = RdpFormats.fragment(d) }
            if kind == "dib", d.count >= 12 {
                f["width"] = Int(Int32(littleEndian: d.subdata(in: 4..<8).withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }))
                f["height"] = Int(Int32(littleEndian: d.subdata(in: 8..<12).withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }))
            }
            app("got", f)
        }
    }

    static func describe(_ ev: HelperEvent) {
        let j = ev.json
        func v(_ k: String) -> String { j[k].map { "\($0)" } ?? "-" }
        switch ev.name {
        case "sandboxed": say("Helper: in its sandbox.")
        case "tcp_connect": say("Helper: FreeRDP took the connection (\(v("t_ms")) ms).")
        case "certificate":
            let side = v("peer") == "gateway" ? "Gateway" : "Server"
            say("\(side) certificate SHA-256: \(v("certificate_sha256"))")
            say("\(side) public key SHA-256:  \(v("public_key_sha256"))")
            switch v("result") {
            case "first_use":
                let flag = side == "Gateway" ? "--gateway-fingerprint" : "--fingerprint"
                say("Compare one of these with the \(side.lowercased()) itself before you use it as \(flag).")
            case "matched": say("It matches the expected \(v("by")).")
            default: say("It does NOT match the expected fingerprint \(v("expected")). Nothing was sent.")
            }
        case "password_read": say("Helper: \(v("peer")) password given after the \(v("peer"))'s identity matched.")
        case "gateway_message": say("Gateway message (consent needed: \(v("consent_mandatory"))): \(v("text"))")
        case "clip_data": say("Clipboard: \(v("format")) from the server, ok \(v("ok")), placed on the Mac's pasteboard.")
        case "clip_file_needed", "socket_needed", "password_needed": break
        case "connected": say("Connected (\(v("t_ms")) ms).")
        case "surfaces": say("Picture: \(v("width")) x \(v("height")).")
        case "connection_lost": say("Connection lost (\(v("freerdp_error_name"))). Reconnecting.")
        case "reconnect_attempt": say("Reconnecting: attempt \(v("n")) of \(v("of")).")
        case "reconnect_result": say("Attempt \(v("n")): \(v("ok") == "1" || v("ok") == "true" ? "back" : v("freerdp_error_name")).")
        case "ended":
            say("Ended: \(v("outcome")) - \(j["message"].map { "\($0)" } ?? "") FreeRDP: \(v("freerdp_error_name")); second connection refused: \(v("second_connection_refused")).")
        default: say("Helper: \(ev.raw)")
        }
    }
}
