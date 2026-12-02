// WebProbe: the macOS test app for prototype 4. Not the macOS shell.
//
//   WebProbe --lab RUN/lab.json --phase main|persist|cleanup --out results.jsonl
//   WebProbe --google [--shared]       (opt-in, a person signs in by hand)
import AppKit

let args = CommandLine.arguments
func arg(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var window: NSWindow!
    var google: GoogleProbe?

    func applicationDidFinishLaunching(_ n: Notification) {
        window = NSWindow(
            contentRect: NSRect(x: 80, y: 80, width: 1100, height: 760),
            styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        if args.contains("--google") {
            google = GoogleProbe(window: window, shared: args.contains("--shared"))
            google?.start()
            return
        }
        guard let labPath = arg("--lab"), let phase = arg("--phase") else {
            FileHandle.standardError.write(Data("usage: WebProbe --lab lab.json --phase main|persist|cleanup [--out file]\n".utf8))
            exit(2)
        }
        Task { @MainActor in
            do {
                let lab = try Lab(path: labPath)
                currentLab = lab
                let results = Results(path: arg("--out"), phase: phase)
                let runner = Runner(lab: lab, results: results, window: window)
                switch phase {
                case "ats": await runner.phaseATS()
                case "main": await runner.phaseMain()
                case "persist": await runner.phasePersist()
                case "cleanup": await runner.phaseCleanup()
                default:
                    FileHandle.standardError.write(Data("unknown phase \(phase)\n".utf8))
                    exit(2)
                }
                runner.closeAll()
                let c = results.count
                print("phase \(phase): \(c[.pass] ?? 0) PASS, \(c[.fail] ?? 0) FAIL, \(c[.notTested] ?? 0) NOT TESTED, \(c[.info] ?? 0) INFO")
                exit(0)
            } catch {
                FileHandle.standardError.write(Data("error: \(error)\n".utf8))
                exit(1)
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
