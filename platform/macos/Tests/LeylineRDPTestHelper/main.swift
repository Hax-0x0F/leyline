// A stand-in for leyline-rdp-helper in LeylineRDPTests. It speaks the real
// helper's protocol (core/crates/leyline-rdp-helper/src/main.rs) without
// FreeRDP or a server, so the tests check the app's side alone: descriptors,
// event lines, IOSurfaces through the registered Mach port, descriptors
// over SCM_RIGHTS, reconnection, the clipboard and the end.
//
// The scenario is the --user argument, because the session gives the helper
// no other free text. What it saw goes to standard error, which the session
// keeps as the log, one "seen ..." line each.
import Darwin
import Foundation
import IOSurface

setvbuf(stdout, nil, _IOLBF, 0)
signal(SIGPIPE, SIG_IGN)

var args: [String: String] = [:]
var flags: Set<String> = []
do {
    var it = CommandLine.arguments.dropFirst().makeIterator()
    let bare: Set<String> = ["--first-use", "--to-app", "--clipboard", "--disp", "--reconnect",
                             "--ask-reconnect"]
    while let a = it.next() {
        if bare.contains(a) { flags.insert(a) } else { args[a] = it.next() ?? "" }
    }
}
let scenario = args["--user"] ?? "session"

func json(_ s: String) -> String {
    let d = try! JSONSerialization.data(withJSONObject: [s], options: [.withoutEscapingSlashes])
    return String(String(decoding: d, as: UTF8.self).dropFirst().dropLast())
}

func emit(_ name: String, _ fields: [(String, String)] = []) {
    var line = "{\"event\":\(json(name))"
    for (k, v) in fields { line += ",\(json(k)):\(v)" }
    print(line + "}")
}

func seen(_ what: String) {
    FileHandle.standardError.write(Data("seen \(what)\n".utf8))
}

func readAll(_ fd: Int32) -> [UInt8] {
    var out: [UInt8] = []
    var b = [UInt8](repeating: 0, count: 4096)
    while true {
        let n = read(fd, &b, b.count)
        if n <= 0 { break }
        out += b[0..<n]
    }
    close(fd)
    return out
}

func isOpen(_ fd: Int32) -> Bool { fcntl(fd, F_GETFD) != -1 }

// Which descriptors the app gave, and nothing above them: every number up
// to the process's limit, since the app's staging copies sit above the
// highest of its own descriptors (HelperProcess.init).
seen("fds " + (0..<getdtablesize()).filter(isOpen).map(String.init).joined(separator: ","))

// ---- descriptors from the app (fdpass.rs) ----

var tag: UInt32 = 0

/// Waits for the descriptor tagged `t`, or nil when the app refused.
func receiveFd(_ t: UInt32) -> Int32? {
    while true {
        var data = UInt32(0)
        var ctrl = [UInt8](repeating: 0, count: 32)
        let n: Int = withUnsafeMutableBytes(of: &data) { db in
            var iov = iovec(iov_base: db.baseAddress, iov_len: 4)
            return withUnsafeMutablePointer(to: &iov) { iovp in
                ctrl.withUnsafeMutableBytes { cb in
                    var msg = msghdr()
                    msg.msg_iov = iovp
                    msg.msg_iovlen = 1
                    msg.msg_control = cb.baseAddress
                    msg.msg_controllen = 32
                    let r = recvmsg(5, &msg, 0)
                    if msg.msg_controllen < 16 { cb.storeBytes(of: UInt32(0), toByteOffset: 0, as: UInt32.self) }
                    return r
                }
            }
        }
        if n <= 0 { return nil }
        let len = ctrl.withUnsafeBytes { $0.load(fromByteOffset: 0, as: UInt32.self) }
        let fd: Int32? = len >= 16 ? ctrl.withUnsafeBytes { $0.load(fromByteOffset: 12, as: Int32.self) } : nil
        if UInt32(littleEndian: data) == t { return fd }
        if let fd { close(fd) }
    }
}

func ask(_ event: String, _ fields: [(String, String)] = []) -> Int32? {
    tag += 1
    emit(event, [("tag", String(tag))] + fields)
    return receiveFd(tag)
}

// ---- surfaces (surface.rs) ----

var generation: UInt32 = 0
var surfaces: [IOSurface] = []

/// Two new surfaces for a size, under the next generation.
func newSurfaces(_ w: Int, _ h: Int) {
    surfaces = (0..<2).map { i in
        let s = IOSurface(properties: [.width: w, .height: h, .bytesPerElement: 4,
                                       .pixelFormat: 0x4247_5241])!
        s.lock(options: [], seed: nil)
        let p = s.baseAddress.assumingMemoryBound(to: UInt8.self)
        for y in 0..<h {
            for x in 0..<w {
                let o = y * s.bytesPerRow + x * 4
                p[o] = UInt8(i * 200); p[o + 1] = 0x40; p[o + 2] = 0x80; p[o + 3] = 0xFF
            }
        }
        s.unlock(options: [], seed: nil)
        return s
    }
    generation += 1
}

/// Sends the surfaces to the app's Mach port; false when it could not.
func sendSurfaces(_ w: Int, _ h: Int) -> Bool {
    var ports: mach_port_array_t?
    var count: mach_msg_type_number_t = 0
    guard mach_ports_lookup(mach_task_self_, &ports, &count) == KERN_SUCCESS, count > 0,
          let app = ports?[0], app != 0 else { return false }
    let size = 64
    let buf = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 8)
    defer { buf.deallocate() }
    buf.initializeMemory(as: UInt8.self, repeating: 0, count: size)
    buf.storeBytes(of: UInt32(0x8000_0000 | 19), toByteOffset: 0, as: UInt32.self)  // complex, copy send
    buf.storeBytes(of: UInt32(size), toByteOffset: 4, as: UInt32.self)
    buf.storeBytes(of: app, toByteOffset: 8, as: mach_port_t.self)
    buf.storeBytes(of: Int32(0x4C59_0006), toByteOffset: 20, as: Int32.self)
    buf.storeBytes(of: UInt32(2), toByteOffset: 24, as: UInt32.self)
    for (i, s) in surfaces.enumerated() {
        let o = 28 + 12 * i
        buf.storeBytes(of: IOSurfaceCreateMachPort(s), toByteOffset: o, as: mach_port_t.self)
        buf.storeBytes(of: UInt8(17), toByteOffset: o + 10, as: UInt8.self)  // move send
        buf.storeBytes(of: UInt8(0), toByteOffset: o + 11, as: UInt8.self)  // port descriptor
    }
    buf.storeBytes(of: generation, toByteOffset: 52, as: UInt32.self)
    buf.storeBytes(of: UInt32(w), toByteOffset: 56, as: UInt32.self)
    buf.storeBytes(of: UInt32(h), toByteOffset: 60, as: UInt32.self)
    let kr = mach_msg(buf.assumingMemoryBound(to: mach_msg_header_t.self), MACH_SEND_MSG | MACH_SEND_TIMEOUT,
                      mach_msg_size_t(size), 0, 0, 2000, 0)
    return kr == KERN_SUCCESS
}

/// The event that says, among the frames, that the surfaces changed.
func announceSurfaces(_ w: Int, _ h: Int, sent: Bool) {
    emit("surfaces", [("generation", String(generation)), ("width", String(w)), ("height", String(h)),
                      ("sent", sent ? "true" : "false")])
}

/// As the real helper does: the Mach message, then the event.
func makeSurfaces(_ w: Int, _ h: Int) {
    newSurfaces(w, h)
    announceSurfaces(w, h, sent: sendSurfaces(w, h))
}

var resizes = 0

/// New surfaces and a frame on them. The message and the events come over
/// two channels, so the app can see them in either order; the scenarios fix
/// one. "lost-surfaces" and "unsent-surfaces" never deliver the first
/// resize's surfaces.
func resize(_ w: Int, _ h: Int) {
    func frame() { emit("frame", [("n", "2"), ("surface", "1")]) }
    resizes += 1
    newSurfaces(w, h)
    switch scenario {
    case "late-surfaces":
        announceSurfaces(w, h, sent: true)
        frame()
        usleep(300_000)
        _ = sendSurfaces(w, h)
    case "early-surfaces":
        let sent = sendSurfaces(w, h)
        usleep(300_000)
        announceSurfaces(w, h, sent: sent)
        frame()
    case "lost-surfaces" where resizes == 1:
        announceSurfaces(w, h, sent: true)
        frame()
    case "unsent-surfaces" where resizes == 1:
        announceSurfaces(w, h, sent: false)
        frame()
    default:
        announceSurfaces(w, h, sent: sendSurfaces(w, h))
        frame()
    }
}

// ---- the connection ----

let fingerprints: [(String, String)] = [
    ("certificate_sha256", json(Array(repeating: "AB", count: 32).joined(separator: ":"))),
    ("public_key_sha256", json(String(repeating: "cd", count: 32))),
]

/// Another certificate with another key, for the scenarios of a changed
/// identity.
let otherFingerprints: [(String, String)] = [
    ("certificate_sha256", json(Array(repeating: "12", count: 32).joined(separator: ":"))),
    ("public_key_sha256", json(String(repeating: "ef", count: 32))),
]

func end(_ outcome: String, _ code: Int32, needsPerson: Bool = false) -> Never {
    emit("ended", [("outcome", json(outcome)), ("needs_person", needsPerson ? "true" : "false")])
    exit(code)
}

seen("socket \(isOpen(4))")
if flags.contains("--first-use") {
    seen("password-fd \(isOpen(3))")
    emit("certificate", [("peer", json("server")), ("result", json("first_use"))] + fingerprints)
    end("first_use", 10)
}
if scenario.hasPrefix("mismatch") {
    emit("certificate", [("peer", json("server")), ("result", json("mismatch"))] + otherFingerprints)
    // The password stays unread in its pipe. "mismatch-stays" ends only
    // when the app ends the session.
    if scenario == "mismatch-stays" {
        while let line = readLine(strippingNewline: true) {
            seen("command \(line)")
            if line == "quit" { break }
        }
    }
    end("identity_mismatch", 11)
}
// The real helper names what the server presented with each result
// (session.rs). "matched-other" reports a match with another key, as a
// helper that breaks the rule might: the core must give it nothing.
emit("certificate", [("peer", json("server")), ("result", json("matched")), ("by", json("certificate"))]
    + (scenario == "matched-other" ? otherFingerprints : fingerprints))
let password = readAll(3)
seen("password \(String(decoding: password, as: UTF8.self))")
if scenario == "refused" { end("logon_failed", 12) }
if scenario == "matched-other" { end(password.isEmpty ? "no_credentials" : "logon_failed", 12) }
// Server redirection: before the first `connected`, FreeRDP opens a new
// connection to the server that the first one named, and the helper asks
// the app for its socket, with no lost link (session.rs, `Sock::Ask`).
// "redirect" names the same host and port, then asks for the password
// twice in that attempt; "redirect-away" names another host, and asks for
// the password anyway, as a helper that breaks the rule might.
if scenario == "redirect" || scenario == "redirect-away" {
    let away = scenario == "redirect-away"
    let host = away ? "rdp2.example.com" : args["--host"] ?? ""
    if let sock = ask("socket_needed", [("host", json(host)), ("port", args["--port"] ?? "3389"),
                                        ("peer", json("server"))]) {
        seen("redirect socket \(sock >= 0)")
        close(sock)
        emit("certificate", [("peer", json("server")), ("result", json("matched")), ("by", json("certificate"))]
            + fingerprints)
    } else {
        seen("redirect socket refused")
    }
    for label in ["redirect password", "redirect password again"] {
        if let fd = ask("password_needed", [("peer", json("server"))]) {
            seen("\(label) \(String(decoding: readAll(fd), as: UTF8.self))")
        } else {
            seen("\(label) refused")
        }
    }
    if away {
        // FreeRDP would fail without the socket; the stand-in waits, so
        // the test sees that the app ends the session.
        while let line = readLine(strippingNewline: true) {
            seen("command \(line)")
            if line == "quit" { break }
        }
        end("disconnected", 0)
    }
}
if let token = args["--drive-token-fd"].flatMap(Int32.init) {
    seen("drive \(args["--drive"] ?? "") token \(readAll(token).count)")
}
let size = (args["--size"] ?? "64x48").split(separator: "x").compactMap { Int($0) }
makeSurfaces(size.count == 2 ? size[0] : 64, size.count == 2 ? size[1] : 48)
emit("connected")
if flags.contains("--clipboard") { emit("channel", [("name", json("cliprdr")), ("connected", "true")]) }
emit("frame", [("n", "1"), ("surface", "0")])

if scenario == "crash" { abort() }

// A line longer than the app reads (HelperProcess.lineLimit, 64 MiB), with
// no newline: the app must end the helper, not keep the line in memory.
if scenario == "long-line" {
    _ = "{\"event\":\"clip_data\",\"data\":\"".withCString { write(1, $0, strlen($0)) }
    let chunk = [UInt8](repeating: 0x41, count: 1 << 20)
    for _ in 0..<80 {
        var off = 0
        while off < chunk.count {
            let n = chunk[off...].withUnsafeBufferPointer { write(1, $0.baseAddress, $0.count) }
            if n <= 0 { break }
            off += n
        }
    }
    seen("long line written")
    while true { sleep(1) }
}

// The helper's standard input is gone, but the helper lives: the app's next
// command goes to a pipe with no reader, as it does in the moment between a
// helper's death and the app noticing it. It ends only when it is killed.
if scenario == "stdin-closed" {
    // Descriptor 0 is the only reader of the pipe: the spawn leaves no
    // other copy of it in the helper.
    close(0)
    seen("stdin closed")
    while true { sleep(1) }
}

// A helper that stalls: its standard input stays open and is never read, so
// the pipe fills and the app's writes would wait. It ends only when it is
// killed.
if scenario == "stops-reading" {
    seen("stopped reading")
    while true { sleep(1) }
}

/// With --ask-reconnect, the question and the wait for the app's answer, with
/// no deadline, as session.rs does: true for "reconnect go", false for
/// "reconnect stop" or "quit".
func waitForAnswer() -> Bool {
    emit("reconnect_question")
    while let line = readLine(strippingNewline: true) {
        seen("command \(line)")
        switch line {
        case "reconnect go": return true
        case "reconnect stop", "quit": return false
        // The real helper keeps other commands for the session; the
        // stand-in only notes them.
        default: break
        }
    }
    return false
}

/// A lost link and the helper's attempts: a new socket from the app for
/// each, the identity again, then the password in a new pipe. A refused
/// socket is a failed attempt, not the end, as FreeRDP's reconnection is.
func loseLink() {
    emit("connection_lost")
    if flags.contains("--ask-reconnect") && !waitForAnswer() { end("disconnected", 0) }
    for n in 1...5 {
        emit("reconnect_attempt", [("n", String(n)), ("of", "5")])
        guard let sock = ask("socket_needed", [("host", json(args["--host"] ?? "")), ("port", args["--port"] ?? "3389"),
                                               ("peer", json("server"))]) else {
            seen("reconnect socket refused")
            emit("reconnect_result", [("n", String(n)), ("ok", "false")])
            continue
        }
        seen("reconnect socket \(sock >= 0)")
        close(sock)
        if scenario == "reconnect-mismatch" {
            emit("certificate", [("peer", json("server")), ("result", json("mismatch"))] + fingerprints)
            // A helper that asks anyway: the app must refuse.
        } else {
            // "reconnect-other": a match reported with another key.
            emit("certificate", [("peer", json("server")), ("result", json("matched"))]
                + (scenario == "reconnect-other" ? otherFingerprints : fingerprints))
        }
        if let fd = ask("password_needed", [("peer", json("server"))]) {
            seen("reconnect password \(String(decoding: readAll(fd), as: UTF8.self))")
            // The server refuses the password that worked before, as after
            // a change of password during the session.
            if scenario == "reconnect-refused" { end("logon_failed", 12) }
            emit("reconnected", [("attempts", String(n))])
            emit("frame", [("n", "3"), ("surface", "0")])
            return
        }
        seen("reconnect password refused")
        end(scenario == "reconnect-mismatch" ? "identity_mismatch" : "no_credentials", 11, needsPerson: true)
    }
    end("reconnect_failed", 15, needsPerson: true)
}

if scenario.hasPrefix("reconnect") { loseLink() }

// ---- commands from the app ----

func b64(_ d: Data) -> String { json(d.base64EncodedString()) }

func download() {
    let files: [[String: Any]] = [
        ["index": 0, "name": "folder", "dir": true],
        ["index": 1, "name": "folder\\zażółć.txt", "dir": false],
        ["index": 2, "name": "..\\escape.txt", "dir": false],
        ["index": 3, "name": "partial.bin", "dir": false],
    ]
    let d = try! JSONSerialization.data(withJSONObject: files)
    emit("clip_file_list", [("files", String(decoding: d, as: UTF8.self))])
    for (index, body) in [(1, "plik z serwera"), (2, "outside"), (3, "half")] {
        guard let fd = ask("clip_file_needed", [("index", String(index)), ("mode", json("write"))]) else {
            seen("download \(index) refused")
            continue
        }
        _ = body.withCString { write(fd, $0, strlen($0)) }
        close(fd)
        if index == 1 { emit("clip_file_done", [("index", "1")]) }
    }
    // File 3 never finishes: the copy stops.
    emit("clip_files_done", [("result", json(scenario == "files-cancel" ? "cancelled" : "complete"))])
}

func upload(_ descriptor: Data) {
    let count = descriptor.count >= 4 ? Int(descriptor.withUnsafeBytes { $0.load(as: UInt32.self) }) : 0
    for i in 0..<count {
        let base = 4 + i * 592
        let attrs = descriptor.withUnsafeBytes { $0.load(fromByteOffset: base + 36, as: UInt32.self) }
        var units: [UInt16] = []
        var j = base + 72
        while j + 1 < descriptor.count {
            let u = UInt16(descriptor[j]) | UInt16(descriptor[j + 1]) << 8
            if u == 0 { break }
            units.append(u)
            j += 2
        }
        let name = String(decoding: units, as: UTF16.self)
        if attrs & 0x10 != 0 { seen("upload dir \(name)"); continue }
        guard let fd = ask("clip_file_needed", [("index", String(i)), ("mode", json("read"))]) else {
            seen("upload \(name) refused")
            continue
        }
        seen("upload file \(name) \(String(decoding: readAll(fd), as: UTF8.self))")
    }
}

while let line = readLine(strippingNewline: true) {
    let parts = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
    seen("command \(line.hasPrefix("clip data") ? parts.prefix(3).joined(separator: " ") : line)")
    switch parts.first ?? "" {
    case "quit":
        // "hang" never ends by itself: the session must kill it.
        if scenario == "hang" { continue }
        end("disconnected", 0)
    case "resize":
        let w = Int(parts.count > 1 ? parts[1] : "") ?? 64, h = Int(parts.count > 2 ? parts[2] : "") ?? 48
        resize(w, h)
    // Typed text that stands for what a server does, for the app's GUI
    // loop: a lost link, or the server ending the session.
    case "text" where parts.count > 1 && parts[1] == "lose-link":
        loseLink()
    case "text" where parts.count > 1 && parts[1] == "log-off":
        end("disconnected", 0)
    case "redirect":
        // "keeps-asking" is a helper that breaks the switch: before it
        // reports it, it asks for the Mac's clipboard and for files both
        // ways, and offers its own clipboard. The app must give nothing.
        if scenario == "keeps-asking" {
            emit("clip_request", [("format", json("text"))])
            emit("clip_request", [("format", json("files"))])
            let read = ask("clip_file_needed", [("index", "1"), ("mode", json("read"))])
            seen("after off read \(read == nil ? "refused" : "given")")
            if let read { close(read) }
            let list: [[String: Any]] = [["index": 0, "name": "after-off", "dir": true],
                                         ["index": 1, "name": "after-off.txt", "dir": false]]
            let d = try! JSONSerialization.data(withJSONObject: list)
            emit("clip_file_list", [("files", String(decoding: d, as: UTF8.self))])
            let write = ask("clip_file_needed", [("index", "1"), ("mode", json("write"))])
            seen("after off write \(write == nil ? "refused" : "given")")
            if let write { close(write) }
            emit("clip_remote_formats", [("formats", "[\"text\"]")])
            emit("clip_data", [("format", json("text")), ("ok", "true"),
                               ("data", b64(Data([0x7A, 0x00, 0x00, 0x00])))])
        }
        emit("redirection_off", [("was_on", "true")])
    case "clip" where parts.count > 1:
        switch parts[1] {
        case "offer":
            let kinds = parts.count > 2 ? parts[2...].joined(separator: " ").split(separator: " ").map(String.init) : []
            for k in kinds { emit("clip_request", [("format", json(k))]) }
        case "data" where parts.count > 3:
            let d = Data(base64Encoded: parts[3]) ?? Data()
            // Data past 1 MiB is reported by its size: its hex would be
            // twice as long again in the app's log.
            if parts[2] == "files" { upload(d) }
            else if d.count > 1 << 20 { seen("data \(parts[2]) \(d.count) bytes") }
            else { seen("data \(parts[2]) \(d.map { String(format: "%02x", $0) }.joined())") }
        case "nodata":
            seen("nodata \(parts.count > 2 ? parts[2] : "")")
        case "paste" where parts.count > 2 && parts[2] == "files":
            download()
        case "paste" where parts.count > 2:
            let text = Data([0x7A, 0x00, 0x05, 0x01, 0x00, 0x00])  // "zą" in UTF-16LE, NUL
            emit("clip_remote_formats", [("formats", "[\"text\",\"files\"]")])
            emit("clip_data", [("format", json(parts[2])), ("ok", "true"), ("data", b64(text))])
        default: break
        }
    default: break
    }
}
end("disconnected", 0)
