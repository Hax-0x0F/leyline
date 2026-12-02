import AppKit
import P16Kit
import SwiftTerm

/// Automated checks in the running app. It never captures the screen: it
/// draws its own views into PNG files, and asks its own views for their
/// accessibility values. Prints "id candidate RESULT detail" lines.
@MainActor
final class SelfTest {
    let app: AppController
    let report = Report()

    init(app: AppController) {
        self.app = app
    }

    func sleep(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
    }

    func waitFor(_ pane: Pane, text: String, timeout: Double) async -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if pane.visibleText().contains(text) { return true }
            await sleep(0.05)
        }
        return false
    }

    func run() async {
        for pane in app.panes {
            _ = await waitFor(pane, text: "p16$", timeout: 10)
        }
        if let i = app.args.firstIndex(of: "--snapshot"), i + 1 < app.args.count {
            await snapshots(dir: app.args[i + 1])
            return
        }
        accessibility()
        await textInput()
        await optionCharacters()
        await flood()
        await snapshots(dir: app.workDir + "/snapshots")
        print("SELFTEST done, \(report.failures) failure(s)")
    }

    // MARK: VoiceOver's view of each pane

    func accessibility() {
        for pane in app.panes {
            let v = pane.view
            let value = (v.accessibilityValue() as? String) ?? ""
            let role = v.accessibilityRole()?.rawValue ?? "none"
            let element = v.isAccessibilityElement()
            let readable = element && value.contains("p16$")
            report.record("A1", pane.name, readable,
                "accessibility: element=\(element) role=\(role) label=\(v.accessibilityLabel() ?? "none") value has the screen text=\(value.contains("p16$")) characters=\(v.accessibilityNumberOfCharacters()) insertion line=\(v.accessibilityInsertionPointLineNumber()) cursor range=\(NSStringFromRange(v.accessibilitySelectedTextRange()))")
        }
    }

    // MARK: Text, dead keys and input methods, through NSTextInputClient

    func keyLines(_ pane: Pane) -> [String] {
        ((try? String(contentsOfFile: pane.keyLog, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    func pressReturn(_ pane: Pane) {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                     windowNumber: app.window.windowNumber, context: nil, characters: "\r",
                                     charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
        pane.view.keyDown(with: event)
    }

    func textInput() async {
        let expected = "abcé" + "ąęłńóśźżćĄŻ" + "日本語" + "中"
        for pane in app.panes {
            guard let client = pane.view as? NSTextInputClient else { continue }
            app.window.makeFirstResponder(pane.view)
            let none = NSRange(location: NSNotFound, length: 0)
            client.insertText("abc", replacementRange: none)
            // A dead key: the accent is composed first, then replaced.
            client.setMarkedText("´", selectedRange: NSRange(location: 1, length: 0), replacementRange: none)
            client.insertText("é", replacementRange: none)
            client.insertText("ąęłńóśźżćĄŻ", replacementRange: none)
            // Japanese: kana, then the chosen candidate, then commit.
            client.setMarkedText("にほんご", selectedRange: NSRange(location: 4, length: 0), replacementRange: none)
            let candidateRect = client.firstRect(forCharacterRange: NSRange(location: 0, length: 4), actualRange: nil)
            client.setMarkedText("日本語", selectedRange: NSRange(location: 3, length: 0), replacementRange: none)
            let markedWhileComposing = client.hasMarkedText()
            client.insertText("日本語", replacementRange: none)
            // Chinese pinyin.
            client.setMarkedText("zhong", selectedRange: NSRange(location: 5, length: 0), replacementRange: none)
            client.insertText("中", replacementRange: none)
            pressReturn(pane)
            await sleep(1.5)
            let got = keyLines(pane).last ?? ""
            let want = hex(Array(expected.utf8))
            let viewFrame = pane.view.window!.convertToScreen(pane.view.convert(pane.view.bounds, to: nil))
            report.record("K1", pane.name, got == want && markedWhileComposing,
                "NSTextInputClient: text, a composed dead key, Polish letters, Japanese and Chinese composition reach the server exactly once=\(got == want), marked text while composing=\(markedWhileComposing), candidate window rect \(NSStringFromRect(candidateRect)) inside the view=\(viewFrame.insetBy(dx: -1, dy: -1).contains(candidateRect.origin))\(got == want ? "" : " got=\(got) want=\(want)")")
        }
    }

    /// On Polish Pro and many other layouts, Option types letters: Option-A
    /// is "ą". The event then carries "ą" as its characters. A view that
    /// treats Option as Meta sends Escape and the base key instead.
    func optionCharacters() async {
        for pane in app.panes {
            var settings: [(String, () -> Void)] = [("default", {})]
            if let st = pane as? SwiftTermPane {
                settings.append(("optionAsMetaKey = false", { st.terminalView.optionAsMetaKey = false }))
            }
            for (setting, apply) in settings {
                apply()
                app.window.makeFirstResponder(pane.view)
                let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.option], timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: app.window.windowNumber, context: nil, characters: "ą",
                                             charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0)!
                pane.view.keyDown(with: event)
                pressReturn(pane)
                await sleep(1.0)
                let got = keyLines(pane).last ?? ""
                report.record("K3", pane.name, got == "c485",
                    "Option-A as Polish Pro types it (characters \"ą\"), \(setting): server got \(got), expected c485")
            }
        }
    }

    // MARK: Speed in the app: a flood of output through the PTY

    func flood() async {
        let file = app.workDir + "/flood.txt"
        let megabytes = 50
        FileManager.default.createFile(atPath: file, contents: Data(Bench.workload("logs", megabytes: megabytes)))
        defer { try? FileManager.default.removeItem(atPath: file) }
        for pane in app.panes {
            // Measure how long the main thread is busy between run loop turns.
            var maxGap = 0.0
            var last = Date()
            let timer = Timer(timeInterval: 0.005, repeats: true) { _ in
                let now = Date()
                maxGap = max(maxGap, now.timeIntervalSince(last))
                last = now
            }
            RunLoop.main.add(timer, forMode: .common)
            let frames0 = pane.frames
            let cpu0 = cpuSeconds()
            let start = Date()
            pane.pty?.terminate()
            app.start(pane, argv: ["/bin/sh", app.serverDir + "/flood.sh", file])
            // Resize the window while the output runs.
            var resized = 0
            var done = false
            while Date().timeIntervalSince(start) < 120 {
                if pane.visibleText().contains("flood done") {
                    done = true
                    break
                }
                if resized < 6 {
                    var frame = app.window.frame
                    frame.size.width += resized % 2 == 0 ? -160 : 160
                    app.window.setFrame(frame, display: true)
                    resized += 1
                }
                await sleep(0.25)
            }
            let wall = Date().timeIntervalSince(start)
            timer.invalidate()
            let frames = pane.frames - frames0
            // ADR 0001: the main thread never waits. 100 ms is a visible stall.
            report.record("S1", pane.name, done && maxGap < 0.1,
                String(format: "app: %d MB of logs through the PTY in %.1f s, %d frames (%.0f per second), longest main-thread stall %.0f ms, process CPU %.1f s, peak RSS %.0f MB, %d window resizes during output",
                       megabytes, wall, frames, Double(frames) / wall, maxGap * 1000, cpuSeconds() - cpu0, Double(peakRSS()) / 1e6, resized))
            pane.pty?.terminate()
            app.start(pane, argv: ["/bin/sh", app.serverDir + "/echo-keys.sh", pane.keyLog])
            _ = await waitFor(pane, text: "p16$", timeout: 10)
        }
    }

    func cpuSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
    }

    func peakRSS() -> Int {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return usage.ru_maxrss
    }

    // MARK: Light and dark, drawn by the views themselves

    func snapshots(dir: String) async {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let sample = "\u{1B}[2J\u{1B}[Hplain \u{1B}[1mbold\u{1B}[0m \u{1B}[4munder\u{1B}[0m \u{1B}[31mred\u{1B}[0m \u{1B}[42mgreen bg\u{1B}[0m\r\nzażółć gęślą jaźń 漢字かな 👍🏽 e\u{301}\r\n\u{1B}]8;;https://example.com\u{1B}\\link\u{1B}]8;;\u{1B}\\\r\n"
        for pane in app.panes {
            pane.receive(Array(sample.utf8))
        }
        await sleep(0.5)
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", NSAppearance.Name.darkAqua)] {
            app.window.appearance = NSAppearance(named: appearance)
            for pane in app.panes {
                pane.view.needsDisplay = true
            }
            await sleep(0.3)
            for pane in app.panes {
                let view = pane.view
                guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
                view.cacheDisplay(in: view.bounds, to: rep)
                let path = "\(dir)/\(pane.name)-\(name).png"
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                print("SNAPSHOT \(path) scale=\(app.window.backingScaleFactor)")
            }
        }
    }
}
