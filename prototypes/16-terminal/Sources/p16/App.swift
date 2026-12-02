import AppKit
import P16Kit
import SwiftTerm

// The window with both candidates side by side, each on its own PTY with
// server/echo-keys.sh. Strings here are test-app text, not Leyline's UI.

/// SwiftTerm's view, counting frames for the speed test. `draw(_:)` is not
/// open in SwiftTerm, so the count is added through the Objective-C runtime.
final class CountingTerminalView: TerminalView {
    @objc dynamic var frames = 0

    static let installCounter: Void = {
        let selector = #selector(NSView.draw(_:))
        guard let original = class_getInstanceMethod(TerminalView.self, selector) else { return }
        typealias Draw = @convention(c) (AnyObject, Selector, NSRect) -> Void
        let originalIMP = unsafeBitCast(method_getImplementation(original), to: Draw.self)
        let block: @convention(block) (CountingTerminalView, NSRect) -> Void = { view, rect in
            view.frames += 1
            originalIMP(view, selector, rect)
        }
        class_addMethod(CountingTerminalView.self, selector, imp_implementationWithBlock(block), method_getTypeEncoding(original))
    }()
}

/// One terminal pane: its PTY, the bytes it sent, and what the host saw.
protocol Pane: AnyObject {
    var name: String { get }
    var view: NSView { get }
    var pty: PTYProcess? { get set }
    var keyLog: String { get }
    var frames: Int { get }
    var status: [String] { get set }
    func receive(_ bytes: [UInt8])
    func visibleText() -> String
}

final class GhosttyPane: Pane {
    let name = "libghostty-vt"
    let terminalView: GhosttyTerminalView
    var view: NSView { terminalView }
    var pty: PTYProcess? { didSet { terminalView.pty = pty } }
    let keyLog: String
    var status: [String] = []
    var frames: Int { terminalView.frames }

    init(keyLog: String) {
        self.keyLog = keyLog
        let core = GhosttyCore(cols: 80, rows: 24, graphemeClustering: true)
        terminalView = GhosttyTerminalView(frame: NSRect(x: 0, y: 0, width: 600, height: 400), core: core)
        core.clipboardPolicy = { [weak self] text in
            DispatchQueue.main.async { self?.status.append("server asked to copy: \(text)") }
            return false
        }
    }

    func receive(_ bytes: [UInt8]) { terminalView.receive(bytes) }

    func visibleText() -> String {
        terminalView.lock.lock()
        defer { terminalView.lock.unlock() }
        return terminalView.core.screenText()
    }
}

final class SwiftTermPane: NSObject, Pane, TerminalViewDelegate {
    let name = "SwiftTerm"
    let terminalView: CountingTerminalView
    var view: NSView { terminalView }
    var pty: PTYProcess?
    let keyLog: String
    var status: [String] = []
    var frames: Int { terminalView.frames }

    init(keyLog: String) {
        self.keyLog = keyLog
        CountingTerminalView.installCounter
        terminalView = CountingTerminalView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        terminalView.font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        super.init()
        terminalView.terminalDelegate = self
    }

    // SwiftTerm's view must be fed on the main thread, so its parser runs there.
    func receive(_ bytes: [UInt8]) {
        DispatchQueue.main.async { self.terminalView.feed(byteArray: bytes[...]) }
    }

    func visibleText() -> String {
        let terminal = terminalView.getTerminal()
        return (0..<terminal.rows).compactMap {
            terminal.getLine(row: $0)?.translateToString(trimRight: true, skipNullCellsFollowingWide: true)
        }.joined(separator: "\n")
    }

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        pty?.resize(cols: UInt16(newCols), rows: UInt16(newRows))
    }
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func send(source: TerminalView, data: ArraySlice<UInt8>) { pty?.write(Array(data)) }
    func scrolled(source: TerminalView, position: Double) {}
    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        status.append("server link, not opened without consent: \(link)")
    }
    func clipboardCopy(source: TerminalView, content: Data) {
        status.append("server asked to copy: \(String(decoding: content, as: UTF8.self))")
    }
    func clipboardRead(source: TerminalView) -> Data? { nil }
    func bell(source: TerminalView) {}
    func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}

final class AppController: NSObject, NSApplicationDelegate {
    let args: [String]
    var window: NSWindow!
    var panes: [Pane] = []
    let serverDir: String
    let workDir = NSTemporaryDirectory() + "p16-app-\(getpid())"

    init(args: [String]) {
        self.args = args
        if let i = args.firstIndex(of: "--server"), i + 1 < args.count {
            serverDir = args[i + 1]
        } else {
            serverDir = "server"
        }
        super.init()
    }

    func start(_ pane: Pane, argv: [String]) {
        let queue = DispatchQueue(label: "p16.pty.\(pane.name)")
        pane.pty = try? PTYProcess(argv: argv, env: ["PATH": "/usr/bin:/bin", "TERM": "xterm-256color", "LANG": "en_US.UTF-8"],
            cols: 80, rows: 24, queue: queue, onData: { [weak pane] in pane?.receive($0) }, onExit: {})
        // Tell the PTY the real size of the view.
        pane.view.setFrameSize(pane.view.frame.size)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        try? FileManager.default.createDirectory(atPath: workDir, withIntermediateDirectories: true)
        window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 1240, height: 460),
                          styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "Prototype 16: libghostty-vt (left) and SwiftTerm (right)"
        let split = NSSplitView(frame: window.contentView!.bounds)
        split.isVertical = true
        split.dividerStyle = .thin
        split.autoresizingMask = [.width, .height]
        panes = [GhosttyPane(keyLog: workDir + "/keys-ghostty.txt"), SwiftTermPane(keyLog: workDir + "/keys-swiftterm.txt")]
        for pane in panes {
            pane.view.frame = NSRect(x: 0, y: 0, width: 615, height: 460)
            split.addArrangedSubview(pane.view)
        }
        window.contentView!.addSubview(split)
        for pane in panes {
            start(pane, argv: ["/bin/sh", serverDir + "/echo-keys.sh", pane.keyLog])
        }
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(panes[0].view)
        NSApp.activate(ignoringOtherApps: true)
        if args.contains("--selftest") || args.contains("--snapshot") {
            Task { @MainActor in
                await SelfTest(app: self).run()
                NSApp.terminate(nil)
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

func runApp(_ args: [String]) {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    let controller = AppController(args: args)
    app.delegate = controller
    let menu = NSMenu()
    let appItem = NSMenuItem()
    menu.addItem(appItem)
    let appMenu = NSMenu()
    appMenu.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    appItem.submenu = appMenu
    let editItem = NSMenuItem()
    menu.addItem(editItem)
    let editMenu = NSMenu(title: "Edit")
    editMenu.addItem(withTitle: "Copy", action: Selector(("copy:")), keyEquivalent: "c")
    editMenu.addItem(withTitle: "Paste", action: Selector(("paste:")), keyEquivalent: "v")
    editItem.submenu = editMenu
    app.mainMenu = menu
    withExtendedLifetime(controller) { app.run() }
}
