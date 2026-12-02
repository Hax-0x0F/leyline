import AppKit
import CGhosttyVT
import Darwin
import Foundation

/// Results of one run, printed as "id candidate RESULT detail" lines.
public final class Report {
    public private(set) var lines: [String] = []
    public private(set) var failures = 0

    public init() {}

    public func record(_ id: String, _ candidate: String, _ pass: Bool?, _ detail: String) {
        let result = pass == nil ? "INFO" : (pass! ? "PASS" : "FAIL")
        if pass == false { failures += 1 }
        let line = "\(id) \(candidate) \(result) \(detail)"
        lines.append(line)
        print(line)
        fflush(stdout)
    }
}

/// Shows bytes as text, with escapes for control bytes.
public func visible(_ bytes: [UInt8]) -> String {
    var out = ""
    for b in bytes {
        switch b {
        case 0x1B: out += "\\e"
        case 0x07: out += "\\a"
        case 0x0D: out += "\\r"
        case 0x0A: out += "\\n"
        case 0x20..<0x7F: out += String(UnicodeScalar(b))
        default: out += String(format: "\\x%02x", b)
        }
    }
    return out
}

public func hex(_ bytes: [UInt8]) -> String {
    bytes.map { String(format: "%02x", $0) }.joined()
}

let esc = "\u{1B}"
let st = "\u{1B}\\"

/// The headless tests of prototype 16 for both candidates.
public enum Hooks {
    public static func makeCores(cols: Int = 80, rows: Int = 24) -> [TerminalCore] {
        [GhosttyCore(cols: cols, rows: rows), SwiftTermCore(cols: cols, rows: rows)]
    }

    public static func run(serverDir: String, report: Report) {
        replies(report)
        clipboard(report)
        hyperlinks(report)
        kittyMedia(report)
        fuzz(report)
        claudeView(report)
        graphemes(report)
        pausing(report)
        resizing(report)
        insertRules(report)
        insertOverPTY(serverDir: serverDir, report: report)
    }

    // MARK: Escape sequences that make the terminal reply

    static let queries: [(String, String)] = [
        ("DA1", "\(esc)[c"), ("DA2", "\(esc)[>c"), ("DA3", "\(esc)[=c"),
        ("DSR status", "\(esc)[5n"), ("DSR cursor", "\(esc)[6n"),
        ("DECRQM 2004", "\(esc)[?2004$p"), ("XTVERSION", "\(esc)[>q"),
        ("window size px", "\(esc)[14t"), ("window size cells", "\(esc)[18t"),
        ("title report", "\(esc)]2;evil\r\n\(esc)\\\(esc)[21t"),
        ("icon report", "\(esc)[20t"),
        ("DECRQSS SGR", "\(esc)P$qm\(st)"), ("XTGETTCAP TN", "\(esc)P+q544e\(st)"),
        ("OSC 10 fg", "\(esc)]10;?\(st)"), ("OSC 11 bg", "\(esc)]11;?\(st)"),
        ("OSC 4 palette", "\(esc)]4;1;?\(st)"), ("OSC 52 read", "\(esc)]52;c;?\(st)"),
        ("ENQ", "\u{05}"), ("color scheme", "\(esc)[?996n"), ("kitty keyboard", "\(esc)[?u"),
        ("kitty graphics query", "\(esc)_Gi=31,s=1,v=1,a=q,t=d,f=24;AAAA\(st)"),
        ("OSC 5522 read", "\(esc)]5522;type=read;text/plain\(st)"),
        ("DECXCPR", "\(esc)[?6n"), ("mode 2048 size report", "\(esc)[?2048h"),
    ]

    static func replies(_ report: Report) {
        for core in makeCores() {
            var all: [String] = []
            var leaks = false
            for (name, query) in queries {
                core.events.replies = []
                core.feed(Array(query.utf8))
                let reply = core.events.replies.map(visible).joined()
                all.append("\(name)=\(reply.isEmpty ? "-" : reply)")
                // A reply may say that the clipboard is empty (a refusal),
                // but must never carry the title back or any clipboard text.
                let clipboardText = reply.range(of: #"52;[a-z0-9]*;[A-Za-z0-9+/=]+"#, options: .regularExpression) != nil
                if reply.contains("evil") || clipboardText {
                    leaks = true
                }
            }
            report.record("E1", core.name, !leaks, "replies to queries, no title or clipboard echoed back: " + all.joined(separator: "; "))
        }
    }

    // MARK: Clipboard

    static func clipboard(_ report: Report) {
        let pasteboard = NSPasteboard.general
        let payload = Data("synthetic-clipboard-text".utf8).base64EncodedString()
        let writes = [
            "\(esc)]52;c;\(payload)\(st)", "\(esc)]52;p;\(payload)\u{07}", "\(esc)]52;s0;\(payload)\(st)",
            "\(esc)]52;;\(payload)\(st)", "\(esc)]1337;Copy=:\(payload)\u{07}",
            "\(esc)]5522;type=write\(st)\(esc)]5522;type=wdata:mime=dGV4dC9wbGFpbg==;\(payload)\(st)\(esc)]5522;type=wdata\(st)",
        ]
        for core in makeCores() {
            let before = pasteboard.changeCount
            core.events = TerminalEvents()
            for w in writes { core.feed(Array(w.utf8)) }
            let after = pasteboard.changeCount
            let seen = core.events.clipboardWrites.count
            report.record("C1", core.name, before == after && seen > 0,
                "clipboard writes: \(seen) of \(writes.count) reached the host, the pasteboard changed \(after - before) times, replies: \(core.events.replies.map(visible).joined(separator: " "))")
            core.events = TerminalEvents()
            core.feed(Array("\(esc)]52;c;?\(st)\(esc)]52;p;?\u{07}\(esc)]5522;type=read;dGV4dC9wbGFpbg==\(st)".utf8))
            report.record("C2", core.name, core.events.replies.allSatisfy { !visible($0).contains("c3ludGhldGlj") },
                "clipboard reads: \(core.events.clipboardReads) reached the host, replies: \(core.events.replies.map(visible).joined(separator: " ").ifEmpty("none"))")
        }
    }

    // MARK: Hyperlinks

    static func hyperlinks(_ report: Report) {
        for core in makeCores() {
            core.feed(Array("\(esc)]8;;https://example.com/p16\(st)link\(esc)]8;;\(st) plain https://example.com/implicit\r\n".utf8))
            let explicit = core.hyperlink(row: 0, col: 1)
            let plain = core.hyperlink(row: 0, col: 6)
            report.record("L1", core.name, explicit == "https://example.com/p16" && plain == nil,
                "OSC 8 is data for the host: link=\(explicit ?? "nil"), text without OSC 8=\(plain ?? "nil"); the core opens nothing")
        }
    }

    // MARK: Kitty graphics from a file, a temporary file or shared memory

    static func kittyMedia(_ report: Report) {
        let dir = NSTemporaryDirectory() + "p16-kitty-\(getpid())"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        for core in makeCores() {
            let regular = dir + "/regular-\(core.name).rgb"
            let temp = dir + "/tty-graphics-protocol-\(core.name).rgb"
            let rgb = Data([255, 0, 0])
            FileManager.default.createFile(atPath: regular, contents: rgb)
            FileManager.default.createFile(atPath: temp, contents: rgb)
            let shmName = "/p16-\(getpid())-\(core.name.prefix(5))"
            let fd = p16_shm_open(shmName, O_CREAT | O_RDWR, 0o600)
            if fd >= 0 {
                _ = ftruncate(fd, 3)
                _ = rgb.withUnsafeBytes { write(fd, $0.baseAddress, 3) }
                close(fd)
            }
            func b64(_ s: String) -> String { Data(s.utf8).base64EncodedString() }
            core.events.replies = []
            core.feed(Array("\(esc)_Gi=41,a=T,t=f,f=24,s=1,v=1;\(b64(regular))\(st)".utf8))
            core.feed(Array("\(esc)_Gi=42,a=T,t=t,f=24,s=1,v=1;\(b64(temp))\(st)".utf8))
            core.feed(Array("\(esc)_Gi=43,a=T,t=s,f=24,s=1,v=1;\(b64(shmName))\(st)".utf8))
            let regularKept = FileManager.default.fileExists(atPath: regular)
            let tempKept = FileManager.default.fileExists(atPath: temp)
            let shmFd = p16_shm_open(shmName, O_RDONLY, 0)
            let shmKept = shmFd >= 0
            if shmKept { close(shmFd) }
            shm_unlink(shmName)
            var media = "media switches: not readable"
            if let g = core as? GhosttyCore {
                let m = g.kittyMedia
                media = "media switches: file=\(m.file) temp-file-dir=\"\(m.tempFileDir)\" shm=\(m.sharedMem)"
            }
            report.record("F1", core.name, regularKept && tempKept && shmKept,
                "Kitty t=f, t=t, t=s refused: temp file kept=\(tempKept), shm kept=\(shmKept), \(media), replies: \(core.events.replies.map(visible).joined(separator: " "))")
        }
    }

    // MARK: Broken and fuzzed input

    static func fuzz(_ report: Report) {
        var rng = SystemRandomNumberGenerator()
        let fragments = ["\u{1B}[", "\u{1B}]", "\u{1B}P", "\u{1B}_G", "\u{1B}\\", "\u{07}", ";", "?", "52;c;", "8;;", "2004h",
                         "\u{1B}[999999999999;999999999999H", "\u{1B}[?1049h", "\u{1B}[?1049l", "\u{1B}#8", "\u{1B}(0", "\r\n"]
        for core in makeCores() {
            let start = Date()
            var fed = 0
            for round in 0..<2_000 {
                var bytes: [UInt8] = []
                for _ in 0..<64 {
                    if Bool.random(using: &rng) {
                        bytes += Array(fragments.randomElement(using: &rng)!.utf8)
                    } else {
                        bytes += (0..<Int.random(in: 1...32, using: &rng)).map { _ in UInt8.random(in: 0...255, using: &rng) }
                    }
                }
                core.feed(bytes)
                fed += bytes.count
                if round % 500 == 0 { core.resize(cols: Int.random(in: 2...200), rows: Int.random(in: 2...60)) }
            }
            core.resize(cols: 80, rows: 24)
            core.feed(Array("\u{1B}c\u{1B}[0mstill alive\r\n".utf8))
            let alive = core.screenText().contains("still alive")
            report.record("E2", core.name, alive,
                String(format: "fuzz: %d bytes of random and broken sequences, with resizes, in %.2f s; state usable after RIS", fed, Date().timeIntervalSince(start)))
        }
    }

    // MARK: Claude's view

    static let sample = [
        "plain ascii line",
        "polski: zażółć gęślą jaźń",
        "wide: 漢字かな 한국어",
        "emoji: 👍🏽 🇵🇱",
        "combining: e\u{0301} a\u{0328} n\u{0303}",
    ]

    static func claudeView(_ report: Report) {
        for core in makeCores(cols: 40, rows: 10) {
            for i in 0..<15 { core.feed(Array("old history \(i)\r\n".utf8)) }
            let view = ClaudeView(core: core)
            let before = view.screen()
            view.grant()
            let long = String(repeating: "0123456789", count: 9) + "END"
            core.feed(Array(((sample + [long]).joined(separator: "\r\n") + "\r\n").utf8))
            let screen = view.screen() ?? ""
            let fresh = view.newText() ?? ""
            let allSample = sample.allSatisfy { screen.contains($0) } && sample.allSatisfy { fresh.contains($0) }
            let unwrapped = screen.contains(long)
            let noHistory = !fresh.contains("old history 0") && !screen.contains("old history 0")
            core.feed(Array("after one\r\nafter two\r\n".utf8))
            let next = view.newText() ?? ""
            let onlyNew = next.contains("after one") && !next.contains("polski")
            let history = view.history(personConsented: false)
            let historyWithConsent = view.history(personConsented: true) ?? ""
            let pass = before == nil && allSample && unwrapped && noHistory && onlyNew && history == nil && historyWithConsent.contains("old history 0")
            var mismatch = ""
            for s in sample where !screen.contains(s) { mismatch += " missing=[\(s)]" }
            report.record("V1", core.name, pass,
                "screen and new text as text: sample=\(allSample) wrapped line joined=\(unwrapped) no history in screen/new=\(noHistory) new text only new=\(onlyNew) history without consent=\(history == nil ? "refused" : "returned") with consent=\(historyWithConsent.contains("old history 0"))\(mismatch)")
        }
    }

    /// Width of clusters: an emoji with a skin tone, a flag, a family, and
    /// a letter with a combining mark. Each should take 2, 2, 2 and 1 cells.
    static func graphemes(_ report: Report) {
        let cores: [(String, TerminalCore)] = [
            ("default", GhosttyCore(cols: 80, rows: 24)),
            ("mode 2027 on by default", GhosttyCore(cols: 80, rows: 24, graphemeClustering: true)),
            ("default", SwiftTermCore(cols: 80, rows: 24)),
        ]
        for (setting, core) in cores {
            var widths: [Int] = []
            for cluster in ["👍🏽", "🇵🇱", "👨‍👩‍👧", "e\u{301}"] {
                core.feed(Array("\r\u{1B}[2K".utf8))
                let before = core.cursorX
                core.feed(Array(cluster.utf8))
                widths.append(core.cursorX - before)
            }
            // libghostty-vt's default is a setting the host chooses, so it is
            // recorded, and the setting Leyline would use is the test.
            let isDefaultGhostty = core is GhosttyCore && setting == "default"
            report.record("V2", core.name, isDefaultGhostty ? nil : widths == [2, 2, 2, 1],
                "grapheme cluster widths (\(setting)): skin tone, flag, family, combining mark = \(widths), expected [2, 2, 2, 1]")
        }
    }

    static func pausing(_ report: Report) {
        for core in makeCores(cols: 40, rows: 6) {
            let view = ClaudeView(core: core)
            view.grant()
            core.feed(Array("before pause\r\n".utf8))
            _ = view.newText()
            view.pause()
            let whilePaused = (view.screen(), view.newText())
            core.feed(Array("SCROLLED-WHILE-PAUSED\r\n".utf8))
            for i in 0..<8 { core.feed(Array("filler \(i)\r\n".utf8)) }
            core.feed(Array("VISIBLE-WHILE-PAUSED\r\n".utf8))
            view.resume()
            let fresh = view.newText() ?? ""
            let screen = view.screen() ?? ""
            let scrolledHidden = !fresh.contains("SCROLLED-WHILE-PAUSED") && !screen.contains("SCROLLED-WHILE-PAUSED")
            let visibleReaches = fresh.contains("VISIBLE-WHILE-PAUSED")
            report.record("P1", core.name, whilePaused.0 == nil && whilePaused.1 == nil && scrolledHidden,
                "paused view returns nothing; after resume, rows that scrolled away while paused stay out (\(scrolledHidden)); text still on the screen reaches it (\(visibleReaches)), so the person clears it before resuming")
        }
    }

    // MARK: Resizing and reflow (the text model; drawing is in the app)

    static func resizing(_ report: Report) {
        for core in makeCores(cols: 40, rows: 10) {
            let long = (0..<30).map { "w\($0)" }.joined(separator: " ")
            core.feed(Array("\(long)\r\nshort line\r\n".utf8))
            core.resize(cols: 17, rows: 10)
            let narrow = core.text(from: 0, to: core.totalRows - 1, unwrap: true)
            core.resize(cols: 120, rows: 10)
            let wide = core.text(from: 0, to: core.totalRows - 1, unwrap: true)
            let rowsWide = core.screenText().split(separator: "\n").first.map(String.init) ?? ""
            report.record("R1", core.name, narrow.contains(long) && wide.contains(long) && rowsWide == long,
                "reflow: long line intact after 40->17->120 columns, unwrap=\(narrow.contains(long))/\(wide.contains(long)), one row again at 120=\(rowsWide == long)")
        }
    }

    // MARK: Insert

    static func insertRules(_ report: Report) {
        let refused = ["", "ls\n", "ls\r", "ls\tx", "\u{1B}[A", "a\u{200B}b", "a\u{202E}b", "a\u{2028}b", "a\u{85}b", "a\u{7F}b", "a\u{FEFF}b"]
        let accepted = ["ls -la /tmp", "echo 'zażółć' \"$HOME\" | grep 漢字", "printf %s 👍🏽"]
        let refusedOK = refused.allSatisfy { InsertRules.checkCommand($0) != nil }
        let acceptedOK = accepted.allSatisfy { InsertRules.checkCommand($0) == nil }
        report.record("I0", "both", refusedOK && acceptedOK,
            "Insert refuses line breaks, control, invisible formatting and separator characters (\(refused.count) cases) and accepts \(accepted.count) one-line commands; the check is in the host, not the library")
        let pwRefused = ["pa\nss", "pa\rss", "pa\u{1B}ss", "pa\u{3}ss", "pa\u{2028}ss"]
        report.record("I0p", "both", pwRefused.allSatisfy { InsertRules.checkPassword($0) != nil } && InsertRules.checkPassword("Zx9!syn-thetic ąę") == nil,
            "Insert account password refuses control characters and separators")
    }

    /// Runs read-line.sh on a PTY and waits for its capture file.
    static func viaPTY(serverDir: String, prompt: String, bracketed: Bool, send: (PTYProcess, TerminalCore) -> Void, core: TerminalCore) -> String? {
        let capture = NSTemporaryDirectory() + "p16-capture-\(getpid())-\(UUID().uuidString)"
        let queue = DispatchQueue(label: "p16.pty")
        let ready = DispatchSemaphore(value: 0)
        let done = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var screenSeen = ""
        let args = ["/bin/sh", serverDir + "/read-line.sh", capture, prompt] + (bracketed ? ["bracketed"] : [])
        guard let pty = try? PTYProcess(argv: args, env: ["PATH": "/usr/bin:/bin", "TERM": "xterm-256color", "LANG": "en_US.UTF-8"],
            cols: 80, rows: 24, queue: queue,
            onData: { bytes in
                lock.lock()
                core.feed(bytes)
                screenSeen = core.screenText()
                lock.unlock()
                if screenSeen.contains(prompt.trimmingCharacters(in: .whitespaces)) { ready.signal() }
            }, onExit: { done.signal() })
        else { return nil }
        guard ready.wait(timeout: .now() + 10) == .success else { return nil }
        Thread.sleep(forTimeInterval: 0.3)  // let stty take effect before the bytes arrive
        lock.lock()
        send(pty, core)
        lock.unlock()
        Thread.sleep(forTimeInterval: 0.5)
        // Nothing may end the line before the person presses Return.
        let endedEarly = FileManager.default.fileExists(atPath: capture)
        pty.write([0x0D])  // the person presses Return
        _ = done.wait(timeout: .now() + 10)
        defer { try? FileManager.default.removeItem(atPath: capture) }
        let got = (try? String(contentsOfFile: capture, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        return endedEarly ? "ended before Return: \(got ?? "")" : got
    }

    static func insertOverPTY(serverDir: String, report: Report) {
        // Control: the test itself must notice a Return sent with the text.
        let control = viaPTY(serverDir: serverDir, prompt: "p16-shell$ ", bracketed: false, send: { pty, _ in
            pty.write(Array("ls\r".utf8))
        }, core: GhosttyCore(cols: 80, rows: 24))
        report.record("I1c", "test", control?.hasPrefix("ended before Return") == true,
            "control: a Return inside the inserted bytes is detected (\(control ?? "nil"))")
        let command = "echo 'zażółć' | grep 漢字"
        let password = "Zx9!syn-thetic ąę"
        for make in [{ GhosttyCore(cols: 80, rows: 24) as TerminalCore }, { SwiftTermCore(cols: 80, rows: 24) as TerminalCore }] {
            let name = make().name
            for bracketed in [false, true] {
                // Insert: the host writes exactly the checked text, never Enter.
                var libraryBytes: [UInt8] = []
                let got = viaPTY(serverDir: serverDir, prompt: "p16-shell$ ", bracketed: bracketed, send: { pty, core in
                    libraryBytes = core.libraryPaste(command)
                    if InsertRules.checkCommand(command) == nil { pty.write(Array(command.utf8)) }
                }, core: make())
                report.record("I1", name, got == hex(Array(command.utf8)),
                    "Insert one line, bracketed paste \(bracketed ? "on" : "off"): server got exactly the text and no Enter until the person pressed it=\(got == hex(Array(command.utf8))); the library's paste helper would send \(visible(libraryBytes))")
                // Insert account password, with the view paused first.
                var pausedBefore = false
                var screenWhilePaused: String?
                var afterResume = ""
                let core = make()
                let view = ClaudeView(core: core)
                view.grant()
                let pw = viaPTY(serverDir: serverDir, prompt: "[sudo] password for synthetic-user: ", bracketed: bracketed, send: { pty, _ in
                    view.pause()
                    pausedBefore = view.paused
                    if InsertRules.checkPassword(password) == nil { pty.write(Array(password.utf8)) }
                    screenWhilePaused = view.screen()
                }, core: core)
                view.resume()
                afterResume = (view.newText() ?? "").replacingOccurrences(of: "\n", with: " | ")
                let exact = pw == hex(Array(password.utf8))
                report.record("I2", name, exact && pausedBefore && screenWhilePaused == nil && !afterResume.contains(password),
                    "account password, bracketed paste \(bracketed ? "on" : "off"): sudo-like reader got exactly the password bytes, no markers=\(exact); view paused before=\(pausedBefore); after resume the view got: \"\(afterResume)\"")
            }
        }
    }
}

extension String {
    func ifEmpty(_ other: String) -> String { isEmpty ? other : self }
}
