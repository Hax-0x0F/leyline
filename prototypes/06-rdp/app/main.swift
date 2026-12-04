// RdpProbe: prototype 6's test app. See ../README.md.
//
//   RdpProbe --test LAB.json --out RESULTS.jsonl
//   RdpProbe --live --helper PATH --profile PATH --host H [--port 3389]
//            --user U [--fingerprint SHA256]
import AppKit
import Darwin
import Foundation

func argValue(_ name: String) -> String? {
    let a = CommandLine.arguments
    guard let i = a.firstIndex(of: name), i + 1 < a.count else { return nil }
    return a[i + 1]
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    // The tests close many windows; only the live run ends with its window.
    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool {
        CommandLine.arguments.contains("--live")
    }
}

// A command to a helper that has just ended must not end the app.
signal(SIGPIPE, SIG_IGN)
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let delegate = AppDelegate()
app.delegate = delegate

func finish(_ code: Int32) -> Never {
    fflush(stdout)
    exit(code)
}

if CommandLine.arguments.contains("--test") {
    guard let labPath = argValue("--test"), let out = argValue("--out") else {
        print("usage: RdpProbe --test LAB.json --out RESULTS.jsonl"); exit(2)
    }
    Thread.detachNewThread {
        do {
            let lab = try Lab.load(labPath)
            let rows = Tests(lab: lab).runAll()
            let enc = JSONEncoder()
            let lines = rows.compactMap { try? enc.encode($0) }.map { String(decoding: $0, as: UTF8.self) }
            try (lines.joined(separator: "\n") + "\n").write(toFile: out, atomically: true, encoding: .utf8)
            finish(0)
        } catch {
            print("the tests could not run: \(error)")
            finish(1)
        }
    }
} else if CommandLine.arguments.contains("--live") {
    Thread.detachNewThread { Live.run() }
} else {
    print("usage: RdpProbe --test LAB.json --out RESULTS.jsonl | --live ... (see README.md)")
    exit(2)
}
app.activate()
app.run()
