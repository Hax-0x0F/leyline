// The fourth slice's tests: RD Gateway through a synthetic gateway
// (server/stub-gateway.py) with its HTTP transport over WebSocket and over
// two HTTP connections (W), and the minimum link settings (P5). Each test
// starts its own synthetic server and gateway. RPC over HTTP has no stub:
// the lab's Windows gateway covers it (live_all.py).
import Darwin
import Foundation

/// The synthetic gateway, one process per test, so that its log counts
/// only that test's connections and logins.
final class StubGateway: @unchecked Sendable {
    let process = Process()
    let log: String
    let port: UInt16
    private let input = Pipe()

    init(lab: Lab, name: String, server: Server, mode: String = "ok") throws {
        log = "\(lab.work)/gateway-\(name).jsonl"
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", "-I", lab.gatewayStub, "--cert", lab.gatewayCert,
                             "--key", lab.gatewayKey, "--sam", lab.gatewaySam, "--log", log,
                             "--mode", mode,
                             "--resource", "rdp.example.com:\(server.port)=127.0.0.1:\(server.port)"]
        process.standardInput = input
        process.standardError = FileHandle(forWritingAtPath: "/dev/null")
        try process.run()
        var p: UInt16 = 0
        let end = now() + 10
        while now() < end && p == 0 {
            if let first = Server.read(log).first, first["event"] as? String == "listening" {
                p = UInt16(first["port"] as? Int ?? 0)
            } else {
                usleep(20_000)
            }
        }
        guard p != 0 else { throw ProbeError("the synthetic gateway did not start") }
        port = p
    }

    var events: [[String: Any]] { Server.read(log) }
    func all(_ name: String) -> [[String: Any]] { events.filter { $0["event"] as? String == name } }
    var connections: Int { all("accept").count }
    var logins: [Bool] { all("login").map { $0["ok"] as? Bool == true } }
    var loginUsers: [String] { all("login").map { $0["user"] as? String ?? "?" } }

    func send(_ command: String) {
        input.fileHandleForWriting.write(Data((command + "\n").utf8))
    }

    func stop() {
        process.terminate()
        process.waitUntilExit()
    }
}

extension Tests {
    struct GatewayRun {
        let session: Session
        let password: SecretPipe
        let gatewayPassword: SecretPipe?
        let rc: Reconnector
    }

    /// A session to the synthetic server through `gw`. `separate` is the
    /// gateway's own password (with lab.gatewayUser); without it the
    /// gateway gets the session's account and password.
    func gatewaySession(_ name: String, server: Server, gw: StubGateway, transport: String,
                        gatewayFingerprint: String?, fingerprint: String?,
                        separate: [UInt8]? = nil, rc: Reconnector? = nil,
                        extra: [String] = []) throws -> GatewayRun {
        let sock = try tcpConnect(host: "127.0.0.1", port: gw.port)
        let pw = try SecretPipe(lab.password)
        var sp = spawn(name, port: server.port, fingerprint: fingerprint, socket: sock, password: pw)
        sp.arguments += ["--fd-socket", "5", "--gateway", "gateway.example.com",
                         "--gateway-port", String(gw.port), "--gateway-transport", transport]
        sp.arguments += gatewayFingerprint.map { ["--gateway-fingerprint", $0] } ?? ["--gateway-first-use"]
        var gpw: SecretPipe?
        if let separate {
            let p = try SecretPipe(separate)
            gpw = p
            sp.gatewayPasswordFd = p.readFd
            sp.arguments += ["--gateway-user", lab.gatewayUser]
        }
        sp.arguments += extra
        sp.fdSocket = true
        // Every socket goes to the gateway; the app opens each one.
        let rc = rc ?? Reconnector(host: "127.0.0.1", port: gw.port, password: nil,
                                   perAttempt: transport == "websocket" ? 1 : 2)
        let s = try Session(sp, title: "Prototype 6: \(name)", also: { ev in rc.handle(ev) })
        rc.helper = s.helper
        rc.adopt(socket: sock)
        close(sock)
        close(pw.readFd)
        if let gpw { close(gpw.readFd) }
        return GatewayRun(session: s, password: pw, gatewayPassword: gpw, rc: rc)
    }

    func hexOf(_ v: Any?) -> String {
        (v as? String ?? "").replacingOccurrences(of: ":", with: "").lowercased()
    }

    /// Where in the helper's events `a` came before `b` (both present).
    func before(_ h: Helper, _ a: (HelperEvent) -> Bool, _ b: (HelperEvent) -> Bool) -> Bool {
        let evs = h.snapshot()
        guard let i = evs.firstIndex(where: a), let j = evs.firstIndex(where: b) else { return false }
        return i < j
    }

    func peer(_ name: String, _ peer: String, result: String? = nil) -> (HelperEvent) -> Bool {
        { ev in
            ev.name == name && ev.json["peer"] as? String == peer
                && (result == nil || ev.json["result"] as? String == result)
        }
    }

    func gwSummary(_ gw: StubGateway) -> String {
        // How the gateway's connections ended: a failed TLS handshake, or a
        // closed connection with the reason the stub logged.
        let early = gw.all("tls_failed").count + gw.all("closed").count
        let why = Set(gw.all("closed").map { $0["why"] as? String ?? "?" }).sorted()
        return "gateway: \(gw.connections) connections, logins \(gw.logins.map { $0 ? "ok" : "refused" }) as \(Set(gw.loginUsers).sorted()); ended \(early) (TLS failed \(gw.all("tls_failed").count)\(gw.all("tls_failed").first.map { ": \(str($0["error"]))" } ?? ""), ends \(why))"
    }

    // MARK: identity

    func gatewayFirstUse() throws {
        let server = try Server(lab: lab, mode: "static", name: "gw-first-use")
        let gw = try StubGateway(lab: lab, name: "gw-first-use", server: server)
        let r = try gatewaySession("gw-first-use", server: server, gw: gw, transport: "websocket",
                                   gatewayFingerprint: nil, fingerprint: lab.certSha256)
        defer { r.session.close(); gw.stop(); server.stop(); r.password.closeAll() }
        let e = r.session.helper.waitExit(15)
        usleep(300_000)
        let cert = r.session.helper.first("certificate")?.json ?? [:]
        let unread = r.password.unread()
        record("W1", "gateway", "First use of a gateway prints its fingerprints and ends before any login",
               e?.code == 10 && ended(r.session.helper)["outcome"] as? String == "gateway_first_use"
                   && cert["peer"] as? String == "gateway" && hexOf(cert["certificate_sha256"]) == lab.gatewayCertSha256
                   && unread == lab.password.count && gw.logins.isEmpty && server.connections == 0,
               "\(e?.text ?? "running"), outcome \(str(ended(r.session.helper)["outcome"])); the gateway's certificate \(hexOf(cert["certificate_sha256"]) == lab.gatewayCertSha256 ? "matches" : "differs from") openssl's SHA-256; password bytes left unread: \(unread) of \(lab.password.count); \(gwSummary(gw)); server: \(server.connections) connections")
    }

    func gatewayWrongIdentity() throws {
        let server = try Server(lab: lab, mode: "static", name: "gw-wrong-identity")
        let gw = try StubGateway(lab: lab, name: "gw-wrong-identity", server: server)
        let r = try gatewaySession("gw-wrong-identity", server: server, gw: gw, transport: "http",
                                   gatewayFingerprint: wrongFingerprint, fingerprint: lab.certSha256,
                                   separate: lab.gatewayPassword)
        defer { r.session.close(); gw.stop(); server.stop(); r.password.closeAll(); r.gatewayPassword?.closeAll() }
        let e = r.session.helper.waitExit(15)
        usleep(300_000)
        let unread = r.password.unread(), gunread = r.gatewayPassword?.unread() ?? -1
        record("W2", "gateway", "A gateway whose certificate does not match gets no password, and the server is never reached",
               e?.code == 11 && ended(r.session.helper)["outcome"] as? String == "gateway_identity_mismatch"
                   && unread == lab.password.count && gunread == lab.gatewayPassword.count
                   && gw.logins.isEmpty && server.connections == 0,
               "\(e?.text ?? "running"), outcome \(str(ended(r.session.helper)["outcome"])); password bytes left unread: the session's \(unread) of \(lab.password.count), the gateway's \(gunread) of \(lab.gatewayPassword.count); \(gwSummary(gw)); server: \(server.connections) connections; window: \"\(r.session.onMain { $0.statusText })\"")
    }

    // MARK: transports

    func gatewayConnects(_ id: String, transport: String, separate: Bool) throws {
        let name = "gw-\(transport)\(separate ? "-separate" : "")"
        let server = try Server(lab: lab, mode: "static", name: name)
        let gw = try StubGateway(lab: lab, name: name, server: server)
        let r = try gatewaySession(name, server: server, gw: gw, transport: transport,
                                   gatewayFingerprint: lab.gatewayCertSha256, fingerprint: lab.certSha256,
                                   separate: separate ? lab.gatewayPassword : nil)
        defer { r.session.close(); gw.stop(); server.stop(); r.password.closeAll(); r.gatewayPassword?.closeAll() }
        let h = r.session.helper
        let ok = h.wait(15) { $0.first("connected") != nil || $0.exited != nil } && h.first("connected") != nil
        _ = h.wait(5) { $0.all("frame").count >= 1 }
        usleep(300_000)
        let fromApp = h.first("connected")?.json["sockets_from_app"] as? Int ?? -1
        let wantSockets = transport == "websocket" ? 1 : 2
        // Each password only after its own side matched.
        let gwOrder = before(h, peer("certificate", "gateway", result: "matched"), peer("password_read", "gateway"))
        let srvOrder = before(h, peer("certificate", "server", result: "matched"), peer("password_read", "server"))
        // The session's password stays unread until the server matched when
        // the gateway has its own.
        let users = Set(gw.loginUsers)
        let wantUser = separate ? lab.gatewayUser : lab.user
        let args = processArgsAndEnv(h.pid) ?? []
        let inArgs = contains(args, lab.password) || contains(args, lab.gatewayPassword)
        record(id, "gateway", "\(transport == "websocket" ? "WebSocket" : "HTTP") transport, \(separate ? "separate gateway credentials" : "the same credentials for both"): one login per gateway connection, one at the server",
               ok && h.all("frame").count >= 1 && gw.connections == wantSockets && fromApp == wantSockets - 1
                   && gw.logins == Array(repeating: true, count: wantSockets) && users == [wantUser]
                   && server.logons == 1 && gwOrder && srvOrder && !inArgs,
               "connected: \(ok), frames: \(h.all("frame").count); sockets: 1 at the start and \(fromApp) on request, all opened by the app; \(gwSummary(gw)); server: \(server.connections) connection, \(server.logons) NLA logon as \(lab.user); gateway password read after the gateway matched: \(gwOrder); server password given after the server matched: \(srvOrder)\(separate ? "" : " (read at the gateway's match, held until then)"); a password in the helper's arguments or environment: \(inArgs)")
    }

    // MARK: refusals

    func gatewayWrongPassword() throws {
        let name = "gw-wrong-password"
        let server = try Server(lab: lab, mode: "static", name: name)
        let gw = try StubGateway(lab: lab, name: name, server: server)
        let r = try gatewaySession(name, server: server, gw: gw, transport: "http",
                                   gatewayFingerprint: lab.gatewayCertSha256, fingerprint: lab.certSha256,
                                   separate: Array("wrong-\(UInt32.random(in: 0...UInt32.max))".utf8))
        defer { r.session.close(); gw.stop(); server.stop(); r.password.closeAll(); r.gatewayPassword?.closeAll() }
        let e = r.session.helper.waitExit(15)
        usleep(3_000_000)  // time for a retry, which must not come
        let unread = r.password.unread()
        record("W6", "gateway", "A wrong gateway password: one refused login at the gateway, no retry, and the session's password is never read",
               e?.code == 12 && ended(r.session.helper)["outcome"] as? String == "gateway_logon_failed"
                   && gw.logins == [false] && gw.connections == 1 && unread == lab.password.count
                   && server.connections == 0,
               "\(e?.text ?? "running"), outcome \(str(ended(r.session.helper)["outcome"])) (\(str(ended(r.session.helper)["freerdp_error_name"]))); \(gwSummary(gw)) after 3 s more; the session's password bytes left unread: \(unread) of \(lab.password.count); server: \(server.connections) connections; window: \"\(r.session.onMain { $0.statusText })\"")
    }

    func gatewayServerMismatch() throws {
        let name = "gw-server-mismatch"
        let server = try Server(lab: lab, mode: "static", name: name)
        let gw = try StubGateway(lab: lab, name: name, server: server)
        let r = try gatewaySession(name, server: server, gw: gw, transport: "websocket",
                                   gatewayFingerprint: lab.gatewayCertSha256, fingerprint: wrongFingerprint,
                                   separate: lab.gatewayPassword)
        defer { r.session.close(); gw.stop(); server.stop(); r.password.closeAll(); r.gatewayPassword?.closeAll() }
        let e = r.session.helper.waitExit(15)
        usleep(300_000)
        let unread = r.password.unread()
        record("W7", "gateway", "Behind a gateway that matched, a server whose certificate does not match gets no password",
               e?.code == 11 && ended(r.session.helper)["outcome"] as? String == "identity_mismatch"
                   && gw.logins == [true] && unread == lab.password.count && server.logons == 0,
               "\(e?.text ?? "running"), outcome \(str(ended(r.session.helper)["outcome"])); \(gwSummary(gw)); the session's password bytes left unread: \(unread) of \(lab.password.count); server: \(server.connections) connection through the gateway, \(server.logons) logons")
    }

    func gatewayNoFallback() throws {
        let name = "gw-no-fallback"
        let server = try Server(lab: lab, mode: "static", name: name)
        let gw = try StubGateway(lab: lab, name: name, server: server, mode: "no-websocket")
        let r = try gatewaySession(name, server: server, gw: gw, transport: "websocket",
                                   gatewayFingerprint: lab.gatewayCertSha256, fingerprint: lab.certSha256)
        defer { r.session.close(); gw.stop(); server.stop(); r.password.closeAll() }
        let e = r.session.helper.waitExit(15)
        usleep(1_000_000)
        let refused = r.session.helper.first("second_connection_refused") != nil
        record("W8", "gateway", "WebSocket chosen, and the gateway answers as the older HTTP transport: FreeRDP's switch to a second connection is refused",
               e?.code == 13 && refused && gw.connections == 1 && gw.logins == [true] && server.connections == 0,
               "\(e?.text ?? "running"), outcome \(str(ended(r.session.helper)["outcome"])); a second connection refused: \(refused); \(gwSummary(gw)); server: \(server.connections) connections")
    }

    func gatewayResourceRefused() throws {
        let name = "gw-resource-refused"
        let server = try Server(lab: lab, mode: "static", name: name)
        let gw = try StubGateway(lab: lab, name: name, server: server, mode: "deny-resource")
        let r = try gatewaySession(name, server: server, gw: gw, transport: "http",
                                   gatewayFingerprint: lab.gatewayCertSha256, fingerprint: lab.certSha256)
        defer { r.session.close(); gw.stop(); server.stop(); r.password.closeAll() }
        let e = r.session.helper.waitExit(15)
        usleep(2_000_000)
        record("W9", "gateway", "The gateway's policy refuses the server (RAP): the session ends with that reason and no retry",
               e?.code == 16 && ended(r.session.helper)["outcome"] as? String == "gateway_denied"
                   && gw.connections == 2 && gw.all("channel").count == 1 && server.connections == 0,
               "\(e?.text ?? "running"), outcome \(str(ended(r.session.helper)["outcome"])) (\(str(ended(r.session.helper)["freerdp_error_name"]))); \(gwSummary(gw)), channel requests \(gw.all("channel").count); server: \(server.connections) connections; window: \"\(r.session.onMain { $0.statusText })\"")
    }

    // MARK: reconnection through the gateway

    func gatewayReconnect() throws {
        let name = "gw-reconnect"
        let server = try Server(lab: lab, mode: "static", name: name, arc: true)
        let gw = try StubGateway(lab: lab, name: name, server: server)
        let rc = Reconnector(host: "127.0.0.1", port: gw.port, password: lab.password, perAttempt: 2)
        let r = try gatewaySession(name, server: server, gw: gw, transport: "http",
                                   gatewayFingerprint: lab.gatewayCertSha256, fingerprint: lab.certSha256,
                                   rc: rc, extra: fastReconnect)
        defer { r.session.close(); gw.stop(); server.stop(); r.password.closeAll() }
        let h = r.session.helper
        _ = h.wait(15) { $0.first("arc_cookie") != nil }
        // Let the first connection settle before the gateway drops it.
        _ = h.wait(5) { $0.all("frame").count >= 1 }
        usleep(500_000)
        gw.send("drop")
        _ = h.wait(20) { $0.first("reconnected") != nil || $0.exited != nil }
        usleep(1_000_000)
        let cookies = server.all("post_connect").map { $0["arc_cookie"] as? Bool == true }
        let asked = h.all("password_needed").map { str($0.json["peer"]) }
        record("W10", "gateway", "After the gateway drops the link, the session comes back through it: new gateway logins, one new login at the server, its ARC cookie",
               h.first("reconnected") != nil && h.exited == nil && gw.logins == [true, true, true, true]
                   && server.logons == 2 && cookies == [false, true] && asked == ["gateway", "server"]
                   && rc.passwordsGiven == 2,
               "\(reconnectEvents(h)); \(gwSummary(gw)); passwords asked for, in order: \(asked), given by the app: \(rc.passwordsGiven); server: \(server.connections) connections, \(server.logons) NLA logons, ARC cookie in each connection's info: \(cookies)")
    }

    func gatewayReconnectRefused() throws {
        let name = "gw-reconnect-refused"
        let server = try Server(lab: lab, mode: "static", name: name, arc: true)
        let gw = try StubGateway(lab: lab, name: name, server: server)
        let rc = Reconnector(host: "127.0.0.1", port: gw.port, password: lab.password,
                             gatewayPassword: lab.gatewayPassword, perAttempt: 1)
        let r = try gatewaySession(name, server: server, gw: gw, transport: "websocket",
                                   gatewayFingerprint: lab.gatewayCertSha256, fingerprint: lab.certSha256,
                                   separate: lab.gatewayPassword, rc: rc, extra: fastReconnect)
        defer { r.session.close(); gw.stop(); server.stop(); r.password.closeAll(); r.gatewayPassword?.closeAll() }
        let h = r.session.helper
        _ = h.wait(15) { $0.first("arc_cookie") != nil }
        // Let the first connection settle before the gateway drops it.
        _ = h.wait(5) { $0.all("frame").count >= 1 }
        usleep(500_000)
        // The gateway account's password changed meanwhile.
        rc.replaceGatewayPassword(with: Array("changed-\(UInt32.random(in: 0...UInt32.max))".utf8))
        gw.send("drop")
        let e = h.waitExit(20)
        usleep(3_000_000)
        let status = r.session.onMain { $0.statusText }
        record("W11", "gateway", "A refused gateway login on reconnection stops at once: one refusal at the gateway, no second attempt, the person is asked",
               e?.code == 12 && ended(h)["outcome"] as? String == "gateway_logon_failed"
                   && h.all("reconnect_attempt").count == 1 && gw.logins == [true, false]
                   && server.logons == 1 && status.hasSuffix("Connect again?") && !rc.holdsPassword,
               "\(e?.text ?? "running"), outcome \(str(ended(h)["outcome"])); \(reconnectEvents(h)); \(gwSummary(gw)) after 3 s more; server: \(server.logons) NLA logon; window: \"\(status)\"; the app still holds a password: \(rc.holdsPassword)")
    }

    func gatewayReconnectIdentity() throws {
        let name = "gw-reconnect-identity"
        let server = try Server(lab: lab, mode: "static", name: name, arc: true)
        let gw = try StubGateway(lab: lab, name: name, server: server)
        let rc = Reconnector(host: "127.0.0.1", port: gw.port, password: lab.password, perAttempt: 1)
        let r = try gatewaySession(name, server: server, gw: gw, transport: "websocket",
                                   gatewayFingerprint: lab.gatewayCertSha256, fingerprint: lab.certSha256,
                                   rc: rc, extra: fastReconnect)
        defer { r.session.close(); gw.stop(); server.stop(); r.password.closeAll() }
        let h = r.session.helper
        _ = h.wait(15) { $0.first("arc_cookie") != nil }
        // Let the first connection settle before the gateway drops it.
        _ = h.wait(5) { $0.all("frame").count >= 1 }
        usleep(500_000)
        gw.send("cert \(lab.gatewayCertOther) \(lab.gatewayKeyOther)")
        usleep(200_000)
        gw.send("drop")
        let e = h.waitExit(20)
        usleep(2_000_000)
        let certs = h.all("certificate").filter { $0.json["peer"] as? String == "gateway" }.map { str($0.json["result"]) }
        record("W12", "gateway", "The gateway's identity changed on reconnection: no password goes to it and the attempts stop",
               e?.code == 11 && ended(h)["outcome"] as? String == "gateway_identity_mismatch"
                   && certs == ["matched", "mismatch"] && h.first("password_needed") == nil
                   && rc.passwordsGiven == 0 && gw.logins == [true] && server.logons == 1,
               "\(e?.text ?? "running"), outcome \(str(ended(h)["outcome"])); the gateway's certificate in each connection: \(certs); password asked for: \(h.first("password_needed") != nil), given: \(rc.passwordsGiven); \(gwSummary(gw)); server: \(server.logons) NLA logon")
    }

    // MARK: link settings

    func minimumSettings() throws {
        let name = "link-minimum"
        let server = try Server(lab: lab, mode: "static", name: name)
        let sock = try tcpConnect(host: "127.0.0.1", port: server.port)
        let pw = try SecretPipe(lab.password)
        var sp = spawn(name, port: server.port, fingerprint: lab.certSha256, socket: sock, password: pw)
        sp.arguments += ["--link", "minimum", "--color-depth", "16"]
        let s = try Session(sp, title: "Prototype 6: \(name)")
        close(sock); close(pw.readFd)
        defer { s.close(); server.stop(); pw.closeAll() }
        _ = s.helper.wait(15) { $0.first("connected") != nil || $0.exited != nil }
        let c = s.helper.first("connected")?.json ?? [:]
        let perf = c["performance_flags"] as? Int ?? -1
        // PERF_DISABLE_WALLPAPER, _FULLWINDOWDRAG, _MENUANIMATIONS, _THEMING;
        // no font smoothing (0x80) and no desktop composition (0x100). The
        // cursor's shadow (0x20) and settings (0x40) cannot be sent by
        // FreeRDP 3.34 (see session.rs, configure).
        let want = 0x01 | 0x02 | 0x04 | 0x08
        record("P5", "link", "The minimum settings reach FreeRDP: modem, every performance flag that FreeRDP sends off, 16 bits per pixel",
               perf == want && c["connection_type"] as? Int == 1 && c["color_depth"] as? Int == 16
                   && c["activation_timeout_ms"] as? Int == 60000 && c["gateway_response_timeout_ms"] as? Int == 60000,
               "activation and gateway response timeouts \(str(c["activation_timeout_ms"])) and \(str(c["gateway_response_timeout_ms"])) ms; connection type \(str(c["connection_type"])), performance flags 0x\(String(perf, radix: 16)) (want 0x\(String(want, radix: 16)); the cursor's shadow and blinking are not sent by FreeRDP 3.34), colour depth \(str(c["color_depth"])); these are sent once, in the connection's Client Info and core data, so each needs a new connection")
    }

    func fourthSlice() -> [(String, () throws -> Void)] {
        [
            ("gateway first use", gatewayFirstUse),
            ("gateway wrong identity", gatewayWrongIdentity),
            ("gateway websocket", { try self.gatewayConnects("W3", transport: "websocket", separate: false) }),
            ("gateway http", { try self.gatewayConnects("W4", transport: "http", separate: false) }),
            ("gateway separate", { try self.gatewayConnects("W5", transport: "http", separate: true) }),
            ("gateway wrong password", gatewayWrongPassword),
            ("gateway server mismatch", gatewayServerMismatch),
            ("gateway no fallback", gatewayNoFallback),
            ("gateway resource refused", gatewayResourceRefused),
            ("gateway reconnect", gatewayReconnect),
            ("gateway reconnect refused", gatewayReconnectRefused),
            ("gateway reconnect identity", gatewayReconnectIdentity),
            ("link minimum", minimumSettings),
        ]
    }
}
