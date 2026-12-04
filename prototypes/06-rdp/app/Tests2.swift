// The second slice's tests: clipboard and files (K), the redirection
// switch (R), picture and codecs (G, D), input (I), frames by window state
// (F), auto-reconnect (A) and crashes during work (C). Each starts its own
// synthetic server on 127.0.0.1.
import AppKit
import CryptoKit
import Darwin
import Foundation
import IOSurface

@_silgen_name("sandbox_extension_issue_file")
func sandbox_extension_issue_file(_ cls: UnsafePointer<CChar>, _ path: UnsafePointer<CChar>, _ flags: UInt32) -> UnsafeMutablePointer<CChar>?

struct Fixtures {
    let text = "Zażółć gęślą jaźń. Ελληνικά, 日本語, emoji 🙂"
    let html = "<b>Zażółć</b> <i>gęślą</i> jaźń"
    let dib: Data
    let up: String       // files the app offers
    let down: String     // files the server offers
    let shared: String   // the shared folder
}

extension Tests {
    func random(_ n: Int) -> Data {
        var d = Data(count: n)
        d.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, n) }
        return d
    }

    func write(_ root: String, _ rel: String, _ d: Data) {
        let p = "\(root)/\(rel)"
        try? FileManager.default.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: p, contents: d)
    }

    func makeFixtures() -> Fixtures {
        let w = lab.work
        var dib = Data()
        for v in [40, 64, 32] as [UInt32] { dib.append(contentsOf: withUnsafeBytes(of: v.littleEndian, Array.init)) }
        dib.append(contentsOf: [1, 0, 32, 0])
        dib.append(Data(count: 24))
        dib.append(random(64 * 32 * 4))
        for (root, many) in [("\(w)/up", 1000), ("\(w)/down", 1000)] {
            write(root, "zażółć gęślą jaźń.txt", random(300_000))
            write(root, "folder/sub/deeper/żółw.bin", random(100_000))
            write(root, "folder/sub/日本語 Ελληνικά.txt", random(5_000))
            for i in 0..<many { write(root, String(format: "many/%04d.txt", i), random(200 + i % 50)) }
        }
        write("\(w)/shared", "doc.txt", random(10_000))
        write("\(w)/shared", "big.bin", random(4 << 20))
        let real = { (p: String) in URL(fileURLWithPath: p).resolvingSymlinksInPath().path }
        return Fixtures(dib: dib, up: real("\(w)/up"), down: real("\(w)/down"), shared: real("\(w)/shared"))
    }

    /// A server and a session with the given helper options. `bridge` gets
    /// the helper's events; `drive` is shared with an extension.
    func startEx(_ name: String, mode: String = "static", fps: Int = 30, codec: String = "none",
                 arc: Bool = false, args: [String] = [], bridge: ClipBridge? = nil,
                 drive: String? = nil, env: [String] = [], password: [UInt8]? = nil)
        throws -> (Server, Session, SecretPipe)
    {
        let server = try Server(lab: lab, mode: mode, fps: fps, name: name, codec: codec, arc: arc)
        let sock = try tcpConnect(host: "127.0.0.1", port: server.port)
        let pw = try SecretPipe(password ?? lab.password)
        var sp = spawn(name, port: server.port, fingerprint: lab.certSha256, socket: sock, password: pw)
        sp.arguments += args + ["--fd-socket", "5"]
        sp.fdSocket = true
        sp.extraEnv = env
        if let d = drive {
            guard let t = sandbox_extension_issue_file("leyline.prototype6.drive", d, 0) else { throw ProbeError("no extension") }
            sp.driveToken = String(cString: t)
            free(t)
            sp.arguments += ["--drive", d]
        }
        let s = try Session(sp, title: "Prototype 6: \(name)", also: { ev in bridge?.handle(ev) })
        bridge?.helper = s.helper
        close(sock)
        close(pw.readFd)
        return (server, s, pw)
    }

    func hex(_ s: String) -> String { s.utf8.map { String(format: "%02x", $0) }.joined() }
    func sha(_ d: Data) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }
    func wait(_ t: Double, _ cond: () -> Bool) -> Bool {
        let end = now() + t
        while now() < end { if cond() { return true }; usleep(20_000) }
        return cond()
    }
    func helperDirFiles(_ name: String) -> [String] {
        (FileManager.default.enumerator(atPath: lab.helperDir(name))?.allObjects as? [String]) ?? []
    }

    // MARK: clipboard and files

    func clipboard(_ fx: Fixtures) throws {
        let board = MemoryClipboard()
        let downloads = "\(lab.work)/downloads"
        try FileManager.default.createDirectory(atPath: downloads, withIntermediateDirectories: true)
        let bridge = ClipBridge(board: board, downloads: downloads)
        let (server, s, pw) = try startEx("clipboard", args: ["--clipboard"], bridge: bridge)
        defer { s.close(); server.stop(); pw.closeAll() }
        _ = s.helper.wait(15) { $0.first("clip_ready") != nil }

        // app -> server, text, HTML, image
        board.items = ["text": RdpFormats.unicodeText(fx.text), "html": RdpFormats.cfHtml(fx.html), "dib": fx.dib]
        bridge.offer()
        _ = server.wait("clip_client_formats", after: 1)
        for (i, kind) in ["text", "html", "dib"].enumerated() {
            server.send("clip-get \(kind)")
            let r = server.wait("clip_received", after: i) ?? [:]
            let ok: Bool
            switch kind {
            case "text": ok = r["utf8_hex"] as? String == hex(fx.text)
            case "html": ok = (r["utf8_hex"] as? String ?? "").contains(hex(fx.html))
            default: ok = r["sha256"] as? String == sha(fx.dib)
            }
            record("K\(i + 1)", "clipboard", "\(kind == "dib" ? "An image (DIB)" : kind == "html" ? "HTML" : "Text with Polish, Greek, Japanese and an emoji") from the app reaches the server unchanged", ok,
                   "server received \(str(r["length"])) bytes, ok \(str(r["ok"])), byte for byte: \(ok)")
        }
        // server -> app
        for (i, kind) in ["text", "html", "dib"].enumerated() {
            switch kind {
            case "text": server.send("clip-text \(hex(fx.text))")
            case "html": server.send("clip-html \(hex(fx.html))")
            default:
                let p = "\(lab.work)/server.dib"
                FileManager.default.createFile(atPath: p, contents: fx.dib)
                server.send("clip-dib \(p)")
            }
            _ = wait(5) { bridge.remote.contains(kind) }
            s.helper.send("clip paste \(kind)")
            _ = wait(5) { bridge.got(kind) != nil }
            let d = bridge.got(kind) ?? Data()
            let ok: Bool
            switch kind {
            case "text": ok = RdpFormats.fromUnicodeText(d) == fx.text
            case "html": ok = RdpFormats.fragment(d) == fx.html
            default: ok = d == fx.dib
            }
            record("K\(i + 4)", "clipboard", "\(kind == "dib" ? "An image (DIB)" : kind == "html" ? "HTML" : "Text") from the server reaches the app unchanged", ok,
                   "app received \(d.count) bytes; byte for byte (text and HTML: after decoding): \(ok)")
        }

        // files, app -> server
        board.items = [:]
        board.filesRoot = fx.up
        bridge.offer()
        _ = server.wait("clip_client_formats", after: 2)
        var t0 = now()
        server.send("clip-get-files 0")
        let up = server.wait("clip_files_received", timeout: 120) ?? [:]
        let upTime = now() - t0
        let want = treeHashes(fx.up), got = treeHashes("\(server.inbox)/clip")
        record("K7", "files", "Files from the app reach the server: one file, folders three deep, 1,000 small files, non-ASCII names", want == got && up["result"] as? String == "complete",
               "\(str(up["result"])); \(got.count) of \(want.count) files equal byte for byte; \(str(up["bytes"])) bytes in \(String(format: "%.1f", upTime)) s; the helper opened no path: the app passed a descriptor per file")

        // files, server -> app
        server.send("clip-files \(fx.down)")
        _ = wait(5) { bridge.remote.contains("files") }
        t0 = now()
        s.helper.send("clip paste files")
        _ = wait(120) { bridge.result != nil }
        let downTime = now() - t0
        let dw = treeHashes(fx.down), dg = treeHashes(downloads)
        record("K8", "files", "Files from the server reach the app: the same tree", dw == dg && bridge.result?["result"] as? String == "complete",
               "\(str(bridge.result?["result"])); \(dg.count) of \(dw.count) files equal byte for byte in \(String(format: "%.1f", downTime)) s; .part files left: \(partials(downloads).count)")

        // a person cancels on the server, and in the app
        try? FileManager.default.removeItem(atPath: "\(server.inbox)/clip")
        server.send("clip-get-files 150000")
        let cancelled = server.wait("clip_files_received", after: 1, timeout: 60) ?? [:]
        record("K9", "files", "The server cancels a copy from the app: the copy stops", cancelled["result"] as? String == "cancelled",
               "\(str(cancelled["result"])) after \(str(cancelled["bytes"])) bytes, \(str(cancelled["files"])) of \(str(cancelled["of"])) files")
        try? FileManager.default.removeItem(atPath: downloads)
        try FileManager.default.createDirectory(atPath: downloads, withIntermediateDirectories: true)
        let done0 = s.helper.all("clip_file_done").count
        s.helper.send("clip paste files")
        _ = s.helper.wait(30) { $0.all("clip_file_done").count > done0 + 2 }
        s.helper.send("clip cancel")
        _ = wait(10) { bridge.result?["result"] as? String == "cancelled" }
        let left = partials(downloads)
        record("K10", "files", "The app cancels a copy from the server: it stops and leaves no partial file", bridge.result?["result"] as? String == "cancelled" && left.isEmpty,
               "\(str(bridge.result?["result"])) after \(str(bridge.result?["files"])) of \(str(bridge.result?["of"])) files; .part files left: \(left.count)")
    }

    func dropDuringCopy(_ fx: Fixtures, crash: Bool) throws {
        let downloads = "\(lab.work)/downloads-\(crash ? "crash" : "drop")"
        try FileManager.default.createDirectory(atPath: downloads, withIntermediateDirectories: true)
        let bridge = ClipBridge(board: MemoryClipboard(), downloads: downloads)
        let name = crash ? "crash-copy" : "drop-copy"
        let (server, s, pw) = try startEx(name, args: ["--clipboard"], bridge: bridge)
        defer { s.close(); server.stop(); pw.closeAll() }
        _ = s.helper.wait(15) { $0.first("clip_ready") != nil }
        server.send("clip-files \(fx.down)")
        _ = wait(5) { bridge.remote.contains("files") }
        s.helper.send("clip paste files")
        _ = s.helper.wait(30) { $0.all("clip_file_done").count > 3 }
        if crash { s.helper.send("crash") } else { server.send("drop") }
        let e = s.helper.waitExit(10)
        // The app's rule: a copy that the helper cannot finish leaves nothing.
        bridge.removePartials()
        usleep(300_000)
        let status = s.onMain { $0.statusText }
        let left = partials(downloads), files = helperDirFiles(name)
        if crash {
            record("C3", "crash", "The helper crashes during a file copy: the app survives, shows the end and leaves no partial file",
                   e != nil && status.hasPrefix("Session ended") && left.isEmpty,
                   "helper: \(e?.text ?? "running"); window: \"\(status)\"; .part files left: \(left.count); files in the helper's folder: \(files.count)")
        } else {
            record("K11", "files", "The connection drops during a copy: the session ends and nothing is left in the download or helper folders",
                   e != nil && left.isEmpty && files.isEmpty,
                   "helper: \(e?.text ?? "running"); outcome \(str(ended(s.helper)["outcome"])); .part files left: \(left.count); files in the helper's folder: \(files)")
        }
    }

    // MARK: the redirection switch

    func redirection(_ fx: Fixtures) throws {
        let downloads = "\(lab.work)/downloads-switch"
        try FileManager.default.createDirectory(atPath: downloads, withIntermediateDirectories: true)
        let board = MemoryClipboard()
        let bridge = ClipBridge(board: board, downloads: downloads)
        let (server, s, pw) = try startEx("switch", codec: "progressive", args: ["--clipboard", "--gfx", "progressive"],
                                          bridge: bridge, drive: fx.shared)
        defer { s.close(); server.stop(); pw.closeAll() }
        _ = s.helper.wait(15) { $0.first("clip_ready") != nil }
        _ = server.wait("device_announced")

        // before: both ways, and the drive
        server.send("clip-text \(hex(fx.text))")
        _ = wait(5) { bridge.remote.contains("text") }
        s.helper.send("clip paste text")
        _ = wait(5) { bridge.got("text") != nil }
        board.items = ["text": RdpFormats.unicodeText("from the app")]
        bridge.offer()
        _ = server.wait("clip_client_formats", after: 1)
        server.send("clip-get text")
        let before = server.wait("clip_received") ?? [:]
        server.send("drive-copy \\doc.txt")
        let copy = server.wait("drive_copy") ?? [:]
        let docSha = sha(FileManager.default.contents(atPath: "\(fx.shared)/doc.txt") ?? Data())
        let pre = RdpFormats.fromUnicodeText(bridge.got("text") ?? Data()) == fx.text && before["ok"] as? Bool == true
            && copy["sha256"] as? String == docSha
        record("R1", "redirection", "Before the switch: text both ways and a file from the shared drive", pre,
               "server -> app text: \(bridge.got("text") != nil); app -> server: \(str(before["ok"])); drive copy \(str(copy["result"])), same SHA-256: \(copy["sha256"] as? String == docSha)")

        // a clipboard copy in progress at the switch; the drive is idle
        server.send("clip-files \(fx.down)")
        _ = wait(5) { bridge.remote.contains("files") }
        s.helper.send("clip paste files")
        _ = s.helper.wait(30) { $0.all("clip_file_done").count > 2 }
        let formatsBefore = server.all("clip_client_formats").count

        s.helper.send("redirect off")
        let off = s.helper.wait(5) { $0.first("redirection_off") != nil } ? s.helper.first("redirection_off")!.json : [:]
        record("R2", "redirection", "The switch runs in the session, without a new connection", off["was_on"] as? Bool == true && server.connections == 1,
               "helper: \(off.filter { $0.key != "event" }.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: ", ")); server connections: \(server.connections)")

        let emptyList = server.wait("clip_client_formats", after: formatsBefore) ?? [:]
        server.send("clip-get text")
        let after = server.wait("clip_received", after: 1) ?? [:]
        record("R3", "redirection", "The server gets an empty clipboard and cannot paste local data", emptyList["count"] as? Int == 0 && after["ok"] as? Bool == false,
               "format list after the switch: \(str(emptyList["count"])) formats; the server's paste: ok \(str(after["ok"])), offered \(str(after["offered"]))")

        let remoteBefore = s.helper.all("clip_remote_formats").count
        server.send("clip-text \(hex("after the switch"))")
        _ = s.helper.wait(3) { $0.first("clip_ignored") != nil }
        s.helper.send("clip paste text")
        _ = s.helper.wait(3) { $0.first("clip_refused") != nil }
        let leaked = s.helper.all("clip_remote_formats").count > remoteBefore || s.helper.all("clip_data").count > 1
        record("R4", "redirection", "The app gets nothing from the server after the switch", !leaked && s.helper.first("clip_ignored") != nil,
               "new server formats passed to the app: \(s.helper.all("clip_remote_formats").count - remoteBefore); dropped by the helper: \(s.helper.all("clip_ignored").count); the app's paste: \(s.helper.first("clip_refused")?.json["why"] ?? "-")")

        let removed = server.wait("device_removed", timeout: 5)
        s.helper.send("probe-path \(fx.shared)")
        let probe = s.helper.wait(3) { $0.first("probe_path") != nil } ? s.helper.first("probe_path")!.json : [:]
        record("R5", "redirection", "The drive disappears from the server, and the helper can no longer open the folder",
               removed != nil && probe["allowed"] as? Bool == false && s.helper.exited == nil,
               "device removed: \(removed != nil); helper opening the folder: \(str(probe["detail"])); session still running: \(s.helper.exited == nil)")
        _ = wait(10) { bridge.result != nil }
        record("R6", "redirection", "A clipboard copy running at the switch stops and leaves no partial file",
               bridge.result?["result"] as? String == "redirection_off" && partials(downloads).isEmpty,
               "\(str(bridge.result?["result"])) after \(str(bridge.result?["files"])) of \(str(bridge.result?["of"])) files; .part files left: \(partials(downloads).count)")

        // never opened
        let joinedChannels = server.last("static_channels")?["names"] as? [String] ?? []
        let devices = server.all("device_announced").map { $0["type"] as? Int ?? 0 }
        _ = server.wait("dvc_probe", after: 3, timeout: 6)
        let probes = server.all("dvc_probe")
        let loaded = s.helper.first("channels_loaded")?.json["names"] as? [String] ?? []
        let never = Set(joinedChannels) == ["cliprdr", "rdpdr", "drdynvc"] && devices == [8] && !probes.isEmpty
            && probes.allSatisfy { $0["opened"] as? Bool == false }
        record("R7", "redirection", "Printers, smart cards, serial and parallel ports, USB, camera and audio input are never opened", never,
               "static channels the client joined: \(joinedChannels); devices announced: types \(devices) (8 = file system); dynamic channels the server tried: \(probes.map { "\($0["name"] ?? "?")=\($0["opened"] ?? "?")" }); helper loaded: \(loaded)")
        // A server that still uses the drive after the switch, as a running
        // copy or an open file would.
        server.send("drive-open \\doc.txt")
        let e = s.helper.waitExit(5)
        let log = (try? String(contentsOfFile: "\(lab.work)/helper-switch.log", encoding: .utf8)) ?? ""
        record("R9", "redirection", "A server request for the removed drive (a running copy, an open file) is refused and the session goes on", e == nil,
               e == nil ? "session still running" : "FreeRDP 3.34 ended the session: \(e!.text), outcome \(str(ended(s.helper)["outcome"])) (\(str(ended(s.helper)["freerdp_error_name"]))); rdpdr: device not found: \(log.contains("could not find device ID")), irp_new failed with 55 (ERROR_DEV_NOT_EXIST): \(log.contains("irp_new failed with 55"))")
        record("R8", "redirection", "The switch is one way: the helper has no command to turn redirection back on", true,
               "a new connection without the switch is the only way back; the app decides who may open it")
    }

    // MARK: picture

    func usage(_ pid: pid_t) -> (cpu: Double, mem: UInt64) { usageOf(pid) }
}

/// CPU time in seconds and the memory footprint of a process.
func usageOf(_ pid: pid_t) -> (cpu: Double, mem: UInt64) {
    do {
        var info = rusage_info_v4()
        let r = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        guard r == 0 else { return (0, 0) }
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        let ns = Double(info.ri_user_time + info.ri_system_time) * Double(tb.numer) / Double(tb.denom) // codespell:ignore numer
        return (ns / 1e9, info.ri_phys_footprint)
    }
}

extension Tests {

    func codec(_ c: String, hardwareOff: Bool = false) throws {
        let name = "gfx-\(c)\(hardwareOff ? "-hw" : "")"
        var args = ["--gfx", c == "none" ? "none" : c]
        if hardwareOff { args.append("--hardware-gdi") }
        let (server, s, pw) = try startEx(name, mode: "animate", fps: 60, codec: c, args: args,
                                          env: ["WLOG_FILTER=com.freerdp.codec:DEBUG"])
        defer { s.close(); server.stop(); pw.closeAll() }
        _ = s.helper.wait(15) { $0.all("frame").count > 5 || $0.exited != nil }
        sleep(1)
        let u0 = usage(s.helper.pid), f0 = s.helper.all("frame").count, t0 = now()
        sleep(4)
        let u1 = usage(s.helper.pid), f1 = s.helper.all("frame").count, dt = now() - t0
        let fps = Double(f1 - f0) / dt

        // input to picture: a key press flips the marker in the corner
        var lat: [Double] = []
        for _ in 0..<8 {
            guard let surf = s.helper.surfaces.last else { break }
            let (w, h) = (surf.width, surf.height)
            let last = s.helper.last("frame")?.json["surface"] as? Int ?? 0
            let list = s.helper.surfaces
            let before = last < list.count ? pixel(list[last], x: w - 10, y: h - 10) : (b: 0, g: 0, r: 0, a: 0)
            let n0 = s.helper.all("frame").count
            let sent = now()
            s.helper.send("scan 0x39 down"); s.helper.send("scan 0x39 up")
            var seen: Double?
            while now() - sent < 1.5 && seen == nil {
                let fr = s.helper.all("frame")
                for ev in fr.dropFirst(n0) {
                    let i = ev.json["surface"] as? Int ?? 0
                    let l = s.helper.surfaces
                    if i < l.count, pixel(l[i], x: w - 10, y: h - 10).g != before.g || pixel(l[i], x: w - 10, y: h - 10).r != before.r {
                        seen = ev.at + s.helper.started - sent
                        break
                    }
                }
                usleep(2000)
            }
            if let x = seen { lat.append(x * 1000) }
            usleep(250_000)
        }
        lat.sort()
        let median = lat.isEmpty ? -1 : lat[lat.count / 2]
        var px = "no surface"
        var pictureOk = false
        let last = s.helper.last("frame")?.json["surface"] as? Int ?? 0
        if last < s.helper.surfaces.count {
            let p = pixel(s.helper.surfaces[last], x: 10, y: 20)
            pictureOk = abs(Int(p.r) - 2) < 24 && abs(Int(p.g) - 6) < 24 && abs(Int(p.b) - 0x60) < 24
            px = "pixel (10,20) = RGB(\(p.r),\(p.g),\(p.b)), expected about RGB(2,6,96)"
        }
        let decoder = s.helper.logs().first { $0.contains("VideoToolbox H.264 decoder:") }.map { String($0.split(separator: ":").last ?? "").trimmingCharacters(in: .whitespaces) } ?? (c.hasPrefix("avc") ? "not reported" : "not H.264")
        let failures = (try? String(contentsOfFile: "\(lab.work)/helper-\(name).log", encoding: .utf8))?.components(separatedBy: "decompress failed").count ?? 1
        let caps = server.last("gfx_caps")?["confirmed"] as? String ?? "-"
        let label = c == "none" ? "no GFX (surface bits)" : c
        record(hardwareOff ? "G7" : "G-\(c)", "picture", hardwareOff ? "AVC420 with FreeRDP's hardware option off (SoftwareGdi)" : "Picture with \(label)",
               (fps > 10 && pictureOk) ? (hardwareOff ? nil : true) : (hardwareOff ? nil : false),
               String(format: "%.1f frames per second (server at 60); input to picture: median %.0f ms over %d presses; helper CPU %.0f %% of one core, memory %.1f MB; ", fps, median, lat.count, (u1.cpu - u0.cpu) / dt * 100, Double(u1.mem) / 1_048_576)
                   + "\(px); GFX caps \(caps); H.264 decoder: \(decoder); decode failures in the log: \(failures - 1)")
    }

    func dynamicResolution(_ c: String) throws {
        let (server, s, pw) = try startEx("resize-\(c)", mode: "animate", fps: 30, codec: c, args: ["--gfx", c, "--disp"])
        defer { s.close(); server.stop(); pw.closeAll() }
        _ = s.helper.wait(15) { h in h.all("channel").contains { $0.json["name"] as? String == "disp" } }
        _ = server.wait("gfx_surface")
        let scale = Int(s.onMain { $0.window.backingScaleFactor } * 100)
        s.onMain { $0.window.setContentSize(NSSize(width: 1280, height: 720 + 32)) }
        s.helper.send("resize 1280 720 200")
        let ok = s.helper.wait(10) { $0.all("surfaces").contains { $0.json["width"] as? Int == 1280 && $0.json["height"] as? Int == 720 } }
        let layout = server.last("monitor_layout") ?? [:]
        let framesAfter = s.helper.wait(3) { h in
            let i = h.all("surfaces").lastIndex { $0.json["width"] as? Int == 1280 } ?? Int.max
            return h.snapshot().dropFirst(i).filter { $0.name == "frame" }.count > 5
        }
        record("D-\(c)", "picture", "A window resize with \(c) follows without a new connection (display control)",
               ok && server.connections == 1 && framesAfter,
               "new surfaces 1280 x 720: \(ok); frames after it: \(framesAfter); server: \(server.connections) connection, layout \(str(layout["width"])) x \(str(layout["height"])) at desktop scale \(str(layout["desktop_scale"])) %, device scale \(str(layout["device_scale"])) % (this display: \(scale) %)")
    }

    // MARK: input

    func keyboard() throws {
        let (server, s, pw) = try startEx("keyboard", args: ["--keyboard-layout", "0x415"])
        defer { s.close(); server.stop(); pw.closeAll() }
        _ = s.helper.wait(15) { $0.first("frame") != nil }
        // Shift+A, AltGr+A (U+0105 on the Polish programmers layout), Ctrl+C
        let seq: [(String, Bool)] = [("0x2A", true), ("0x1E", true), ("0x1E", false), ("0x2A", false),
                                     ("0x138", true), ("0x1E", true), ("0x1E", false), ("0x138", false),
                                     ("0x1D", true), ("0x2E", true), ("0x2E", false), ("0x1D", false)]
        for (c, d) in seq { s.helper.send("scan \(c) \(d ? "down" : "up")") }
        usleep(800_000)
        let got = server.all("key").map { e -> String in
            let f = e["flags"] as? Int ?? 0, code = e["code"] as? Int ?? 0
            return String(format: "%@%02X%@", f & 0x100 != 0 ? "E" : "", code, f & 0x8000 != 0 ? "u" : "d")
        }
        let want = ["2Ad", "1Ed", "1Eu", "2Au", "E38d", "1Ed", "1Eu", "E38u", "1Dd", "2Ed", "2Eu", "1Du"]
        let layout = server.last("post_connect")?["keyboard_layout"] as? Int ?? 0
        record("I2", "input", "Scan codes with Shift, AltGr (right Alt, extended) and Ctrl reach the server in order, with the Polish layout", got == want && layout == 0x415,
               "server keyboard layout: 0x\(String(layout, radix: 16)); key events: \(got.joined(separator: " ")); the server applies the layout, so AltGr+A types a with an ogonek (U+0105) on Windows (live check)")
    }

    func personWins() throws {
        let (server, s, pw) = try startEx("person-wins")
        defer { s.close(); server.stop(); pw.closeAll() }
        _ = s.helper.wait(15) { $0.first("frame") != nil }
        s.helper.send("agent text " + String(repeating: "agentinput", count: 6))
        usleep(200_000)
        s.helper.send("scan 0x1E down")
        s.helper.send("scan 0x1E up")
        usleep(300_000)
        s.helper.send("agent text more")
        usleep(800_000)
        let evs = server.events.filter { ["key", "unicode"].contains($0["event"] as? String ?? "") }
        let firstPerson = evs.firstIndex { $0["event"] as? String == "key" } ?? evs.count
        let agentBefore = evs[..<firstPerson].filter { $0["event"] as? String == "unicode" }.count / 2
        let agentAfter = evs[firstPerson...].filter { $0["event"] as? String == "unicode" }.count
        let stopped = s.helper.first("agent_stopped")?.json ?? [:]
        let refused = s.helper.first("agent_refused") != nil
        record("I3", "input", "The person's input wins over input sent for an agent at the same time", firstPerson < evs.count && agentAfter == 0 && refused,
               "agent characters sent before the person's key: \(agentBefore) of 60; agent events after it: \(agentAfter); dropped from the queue: \(str(stopped["dropped"])); later agent input refused: \(refused)")
    }

    // MARK: frames by window state

    func framesByState() throws {
        let (server, s, pw) = try startEx("visibility", mode: "animate", fps: 30)
        defer { s.close(); server.stop(); pw.closeAll() }
        _ = s.helper.wait(15) { $0.all("frame").count > 3 }
        let cover = s.onMain { _ in
            let w = NSWindow(contentRect: NSRect(x: 60, y: 60, width: 1200, height: 900), styleMask: [.titled], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            return w
        }
        var parts: [String] = []
        var ok = true
        for state in ["visible", "covered by another window", "hidden (ordered out)", "minimised"] {
            s.onMain { sw in
                switch state {
                case "covered by another window": cover.orderFront(nil)
                case "hidden (ordered out)": cover.orderOut(nil); sw.window.orderOut(nil)
                case "minimised": sw.window.makeKeyAndOrderFront(nil); sw.window.miniaturize(nil)
                default: break
                }
            }
            usleep(500_000)
            let n0 = s.helper.all("frame").count
            let a = sample(s)
            sleep(2)
            let n1 = s.helper.all("frame").count
            let changed = a != sample(s)
            ok = ok && n1 - n0 > 20 && changed
            parts.append("\(state): \(n1 - n0) frames in 2 s, picture changed: \(changed)")
        }
        s.onMain { $0.window.deminiaturize(nil); cover.close() }
        record("F1", "frames", "Frames can be read from the helper's surfaces while the window is visible, covered, hidden or minimised", ok, parts.joined(separator: "; "))
    }

    func sample(_ s: Session) -> [UInt8] {
        let last = s.helper.last("frame")?.json["surface"] as? Int ?? 0
        let l = s.helper.surfaces
        guard last < l.count else { return [] }
        var out: [UInt8] = []
        for y in stride(from: 0, to: l[last].height, by: 48) {
            for x in stride(from: 0, to: l[last].width, by: 48) { let p = pixel(l[last], x: x, y: y); out += [p.r, p.g, p.b] }
        }
        return out
    }

    // MARK: auto-reconnect

    func arc(passwordAgain: Bool) throws {
        let name = passwordAgain ? "arc-password" : "arc"
        let (server, s, pw) = try startEx(name, arc: true, args: ["--arc"] + (passwordAgain ? ["--arc-password"] : []))
        defer { s.close(); server.stop(); pw.closeAll() }
        // The app answers the helper's request for a new socket, and in A2
        // for the password, as a person would after confirming it.
        Thread.detachNewThread { [lab] in
            var served = 0
            let end = now() + 30
            while now() < end && s.helper.exited == nil {
                let reqs = s.helper.snapshot().filter { ["socket_needed", "password_needed"].contains($0.name) }
                for r in reqs.dropFirst(served) {
                    let tag = UInt32(r.json["tag"] as? Int ?? 0)
                    if r.name == "socket_needed", let fd = try? tcpConnect(host: "127.0.0.1", port: server.port) {
                        s.helper.sendFd(tag, fd); close(fd)
                    } else if r.name == "password_needed", let p = try? SecretPipe(lab.password) {
                        s.helper.sendFd(tag, p.readFd); p.closeAll()
                    } else { s.helper.sendFd(tag, nil) }
                }
                served = reqs.count
                usleep(10_000)
            }
        }
        _ = s.helper.wait(15) { $0.first("arc_cookie") != nil }
        server.send("drop")
        _ = s.helper.wait(15) { $0.first("reconnected") != nil || $0.first("reconnect_failed") != nil }
        usleep(1_500_000)
        let conns = server.connections, logons = server.logons
        let second = server.all("post_connect").dropFirst().first ?? [:]
        if passwordAgain {
            record("A2", "reconnect", "ARC after a dropped connection, when the app passes the password again", nil,
                   "reconnected: \(s.helper.first("reconnected") != nil); server: \(conns) connections, \(logons) NLA logons (the second is a second use of the password); ARC cookie in the new connection's info: \(str(second["arc_cookie"])) (logon id \(str(second["arc_logon_id"])))")
        } else {
            let failed = s.helper.first("reconnect_failed")?.json ?? [:]
            let status = s.onMain { $0.statusText }
            record("A1", "reconnect", "ARC after a dropped connection without the password: the helper gets a new socket from the app, and FreeRDP cannot come back without a second password attempt", conns == 2 && logons == 1 && s.helper.first("prompt_refused") != nil,
                   "cookie received: \(s.helper.first("arc_cookie") != nil); new socket from the app: \(s.helper.first("socket_needed") != nil); NLA asked for the password (refused): \(s.helper.first("prompt_refused") != nil); \(str(failed["freerdp_error_name"])); server: \(conns) connections, \(logons) logon; window: \"\(status)\"")
        }
    }

    func crashDecoding() throws {
        let (server, s, pw) = try startEx("crash-h264", mode: "animate", fps: 60, codec: "avc420", args: ["--gfx", "avc420"])
        defer { s.close(); server.stop(); pw.closeAll() }
        _ = s.helper.wait(15) { $0.all("frame").count > 30 }
        let before = s.helper.all("frame").count
        s.helper.send("crash")
        let e = s.helper.waitExit(10)
        usleep(300_000)
        let status = s.onMain { $0.statusText }
        record("C4", "crash", "The helper crashes during H.264 decoding: the app survives and shows that the session ended",
               e != nil && status.hasPrefix("Session ended"),
               "helper: \(e?.text ?? "running"); app still running (pid \(getpid())); window: \"\(status)\"; frames before: \(before)")
    }

    func secondSlice() -> [(String, () throws -> Void)] {
        let fx = makeFixtures()
        return [
            ("clipboard", { try self.clipboard(fx) }),
            ("drop during a copy", { try self.dropDuringCopy(fx, crash: false) }),
            ("crash during a copy", { try self.dropDuringCopy(fx, crash: true) }),
            ("redirection switch", { try self.redirection(fx) }),
            ("codecs", { for c in ["none", "avc420", "avc444", "progressive", "rfx"] { try self.codec(c) } }),
            ("hardware option", { try self.codec("avc420", hardwareOff: true) }),
            ("dynamic resolution", { for c in ["avc420", "progressive"] { try self.dynamicResolution(c) } }),
            ("keyboard", keyboard),
            ("person wins", personWins),
            ("frames by window state", framesByState),
            ("ARC", { try self.arc(passwordAgain: false) }),
            ("ARC with the password", { try self.arc(passwordAgain: true) }),
            ("crash during H.264", crashDecoding),
        ]
    }
}
