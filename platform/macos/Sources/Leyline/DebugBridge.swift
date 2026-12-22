import AppKit
import LeylineFFI
import LeylineKit

/// Lets scripts on this computer drive and look at a Debug build without a
/// person: platform/macos/scripts/ui.sh. Release builds contain none of it:
/// every function below is empty unless the build defines `DEBUG`.
///
/// Requests are distributed notifications whose name carries this checkout's
/// channel, which run.sh writes into the Debug bundle's Info.plist, so two
/// checkouts never drive each other's app. The app answers in a log file in
/// this checkout's `.build/ui` folder. It renders its own windows into PNG
/// files, which needs no permission.
///
/// The channel only keeps checkouts apart. It is not access control: any
/// process of this user can post to it. That includes answering an alert, such as
/// Save Anyway in the question about suspected secrets (ADR 0018), so a
/// Debug build must not be used for real notes. The log can hold names from the
/// workspace that is open, so it is emptied each time the app starts.
@MainActor
enum DebugBridge {
    #if DEBUG
    private static weak var main: MainWindowController?
    private static var outputFolder: URL?
    private static var observer: NSObjectProtocol?

    static var channel: String? { Bundle.main.object(forInfoDictionaryKey: "LeylineDebugChannel") as? String }

    /// This checkout's `.build/ui` folder, where the app answers.
    static var uiFolder: String? { outputFolder?.path }

    /// The name of a request on a channel: the app's bundle id, which
    /// scripts/signing.sh defines once, then the channel. uitool's `post`
    /// reads the bundle id from the app it names and builds the same name.
    nonisolated static func requestName(bundleID: String, channel: String) -> Notification.Name {
        Notification.Name("\(bundleID).\(channel).request")
    }

    static func start(main: MainWindowController) {
        self.main = main
        guard let channel, let bundleID = Bundle.main.bundleIdentifier,
              let output = Bundle.main.object(forInfoDictionaryKey: "LeylineDebugOutput") as? String else { return }
        outputFolder = URL(fileURLWithPath: output, isDirectory: true)
        try? FileManager.default.createDirectory(at: outputFolder!, withIntermediateDirectories: true)
        try? Data().write(to: outputFolder!.appendingPathComponent("bridge.log"))
        let name = requestName(bundleID: bundleID, channel: channel)
        observer = DistributedNotificationCenter.default().addObserver(forName: name, object: nil, queue: .main) { note in
            let info = (note.userInfo as? [String: String]) ?? [:]
            MainActor.assumeIsolated { handle(info) }
        }
        log("bridge ready pid=\(ProcessInfo.processInfo.processIdentifier)")
    }

    /// Whether a snapshot name is a plain file name, so it cannot point
    /// outside the snapshot folder.
    nonisolated static func isSafeName(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 64 && name != "." && name != ".."
            && name.unicodeScalars.allSatisfy { CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-").contains($0) }
    }

    static func log(_ message: @autoclosure () -> String, request: String? = nil) {
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(request.map { "req=\($0) " } ?? "")\(message())\n"
        print(line, terminator: "")
        guard let file = outputFolder?.appendingPathComponent("bridge.log") else { return }
        if let handle = try? FileHandle(forWritingTo: file) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? Data(line.utf8).write(to: file)
        }
    }

    private static func handle(_ info: [String: String]) {
        let id = info["id"] ?? "-"
        let action = info["action"] ?? ""
        guard let main else { return log("error no window", request: id) }
        switch action {
        case "select":
            let ok = main.sidebar.select(objectID: info["id_value"] ?? "")
            log(ok ? "selected \(info["id_value"] ?? "")" : "error no tree item with id \(info["id_value"] ?? "")", request: id)
        case "open":
            guard let w = main.currentWorkspace else { return log("error no workspace", request: id) }
            let value = info["value"] ?? ""
            let shown: Bool
            switch info["kind"] {
            case "overview": shown = main.show(.overview(workspace: w.id, space: value, locationFile: info["location"]))
            case "resource": shown = main.show(.resource(workspace: w.id, file: value))
            case "document": shown = main.show(.document(workspace: w.id, path: value))
            case "report": main.showCheckReport(nil); shown = true
            default: return log("error unknown kind \(info["kind"] ?? "")", request: id)
            }
            log(shown ? "opened \(info["kind"] ?? "") \(value)" : "error cannot open \(info["kind"] ?? "") \(value)", request: id)
        case "palette":
            OpenQuickly.shared.show(query: info["query"])
            Task {
                try? await Task.sleep(for: .milliseconds(400))
                log("palette results=\(OpenQuickly.shared.resultTitles.prefix(8).joined(separator: " | "))", request: id)
            }
        case "palette-open":
            OpenQuickly.shared.openSelected()
            log("palette opened \(main.selected?.title ?? "-")", request: id)
        case "filter":
            main.sidebar.setFilter(info["query"] ?? "")
            log("filter \(info["query"] ?? "")", request: id)
        case "appearance":
            switch info["value"] {
            case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
            case "light": NSApp.appearance = NSAppearance(named: .aqua)
            // The Increase Contrast variants. While the system's setting is
            // off, macOS 27.2 gives the plain appearance for these names: say
            // so, so that a plain picture never passes as a contrast check.
            case "dark-contrast", "light-contrast":
                let name: NSAppearance.Name = info["value"] == "dark-contrast"
                    ? .accessibilityHighContrastDarkAqua : .accessibilityHighContrastAqua
                guard let high = NSAppearance(named: name), high.name == name else {
                    return log("error no high-contrast appearance: a person turns on Increase Contrast in System Settings", request: id)
                }
                NSApp.appearance = high
            default: NSApp.appearance = nil
            }
            log("appearance \(info["value"] ?? "system") effective=\(NSApp.effectiveAppearance.name.rawValue)", request: id)
        case "snapshot":
            let name = info["name"] ?? "window"
            guard isSafeName(name) else { return log("error snapshot name must be letters, digits, '.', '_' or '-'", request: id) }
            Task { await snapshot(name: name, request: id) }
        case "reading":
            if let reading = main.selectedDocument?.readingController {
                log("reading loaded=\(reading.loaded) truncated=\(reading.truncated)", request: id)
            } else {
                log("error the selected tab is not a reading tab", request: id)
            }
        case "state":
            let tabs = main.tabs.map { "\($0.content.kindName):\($0.title)" }.joined(separator: " | ")
            log("state tabs=[\(tabs)] selected=\(main.selected?.title ?? "-") workspaces=\(WorkspaceStore.shared.workspaces.map(\.name))", request: id)
        case "close-tab":
            main.closeTab(nil)
            log("closed tab", request: id)
        case "new-tab":
            // Session › Open in New Tab, as the menu item runs it.
            main.openAccessInNewTab(nil)
            log("new tab asked tabs=\(main.tabs.count)", request: id)
        case "groups":
            log("groups \(main.debugGroups)", request: id)
        case "group-move":
            // new | next | previous: Move Tab to New, Next or Previous Group.
            switch info["value"] {
            case "new": main.moveTabToNewGroup(nil)
            case "next": main.moveTabToNextGroup(nil)
            case "previous": main.moveTabToPreviousGroup(nil)
            default: return log("error new, next or previous", request: id)
            }
            log("groups \(main.debugGroups)", request: id)
        case "group-focus":
            if info["value"] == "previous" { main.focusPreviousTabGroup(nil) } else { main.focusNextTabGroup(nil) }
            log("groups \(main.debugGroups)", request: id)
        case "group-select":
            // A tab by its group and place, both from 1, as a click on it.
            guard let g = Int(info["group"] ?? ""), let t = Int(info["tab"] ?? ""), main.debugSelect(group: g - 1, tab: t - 1) else {
                return log("error no tab \(info["tab"] ?? "") in group \(info["group"] ?? "")", request: id)
            }
            log("groups \(main.debugGroups)", request: id)
        case "group-drop":
            // As dropping the selected tab on group <n>: at its leading or
            // trailing edge (split), in its middle (center), or in its bar
            // at a place from 1 (bar:<n>). Drags themselves are not driven.
            guard let g = Int(info["group"] ?? ""), let result = main.debugDrop(group: g - 1, where: info["value"] ?? "") else {
                return log("error group and leading, trailing, center or bar:<n>", request: id)
            }
            log(result ? "groups \(main.debugGroups)" : "drop refused groups \(main.debugGroups)", request: id)
        case "new-note":
            main.newNote(nil)
            log("new note asked", request: id)
        case "trash":
            main.moveNoteToTrash(nil)
            log("trash asked", request: id)
        case "drafts":
            guard let drafts = main.currentWorkspace?.drafts else { return log("drafts none", request: id) }
            Task {
                let found = await DraftWrites.shared.list(drafts)
                log("drafts count=\(found.count) notes=\(found.map(\.note))", request: id)
            }
        case "edit", "editor-set", "editor-append", "save", "cancel-edit", "editor":
            guard let document = main.selectedDocument else { return log("error the selected tab is not a document", request: id) }
            switch action {
            case "edit": document.beginEditing()
            case "editor-set": document.debugSetText(info["value"] ?? "", append: false)
            case "editor-append": document.debugSetText(info["value"] ?? "", append: true)
            case "save": main.saveNote(nil)
            case "cancel-edit": main.cancelNoteEditing(nil)
            default: break
            }
            log("editor \(action) \(document.debugState)", request: id)
        case "links":
            // The links of the selected note as the core resolved them.
            guard let document = main.selectedDocument else { return log("error the selected tab is not a document", request: id) }
            let rows = document.links.enumerated().map { i, l in
                "\(i) line=\(l.line) \(l.form) \(LinkClick(l)) mark=\(LinkMark(l))"
            }
            log("links count=\(rows.count) counts=\(document.linkCounts) [\(rows.joined(separator: " | "))]", request: id)
        case "link-click":
            // A click on link N of the selected note; a broken link opens a
            // menu, which waits for the pointer, so it is not driven here.
            guard let document = main.selectedDocument, let w = main.currentWorkspace,
                  let index = Int(info["value"] ?? ""), document.links.indices.contains(index)
            else { return log("error no such link in the selected note", request: id) }
            if case .broken = LinkClick(document.links[index]) { return log("error a broken link opens a menu", request: id) }
            main.followLink(document.links[index], in: document.path, workspace: w, anchor: nil)
            log("link followed \(index) selected=\(main.selected?.title ?? "-")", request: id)
        case "insert-link":
            // kind resource | access | note, value the file or path, and
            // access the entry, at the end of the text being edited.
            guard let document = main.selectedDocument, let editor = document.editor, let w = main.currentWorkspace else {
                return log("error the selected note is not being edited", request: id)
            }
            let value = info["value"] ?? ""
            let pick: LinkPick?
            switch info["kind"] {
            case "resource", "access":
                if let fields = w.core.resource(file: value)?.fields {
                    let name = D(w.core.resource(file: value)?.name ?? value)
                    pick = info["kind"] == "access" ? .access(id: fields.id, name: name, access: info["access"] ?? "") : .resource(id: fields.id, name: name)
                } else { pick = nil }
            case "note": pick = .note(path: value, title: Format.stem(value))
            default: pick = nil
            }
            guard let pick else { return log("error nothing to link to", request: id) }
            let end = (editor.string as NSString).length
            document.insert(pick, replacing: NSRange(location: end, length: 0))
            log("insert-link done \(document.debugState)", request: id)
        case "fix-paths":
            guard let document = main.selectedDocument else { return log("error the selected tab is not a document", request: id) }
            document.fixOutOfDatePaths(nil)
            log("fix-paths asked", request: id)
        case "links-window":
            guard let w = main.currentWorkspace else { return log("error no workspace", request: id) }
            LinksToFixWindows.shared.show(w, main: main)
            log("links window count=\(w.core.linksToFix().count)", request: id)
        case "move-note":
            guard let document = main.selectedDocument else { return log("error the selected tab is not a document", request: id) }
            main.moveNoteCommand(nil)
            log("move-note asked canMove=\(document.canMove)", request: id)
        case "alert":
            // Every open alert and sheet of every window (GUI round 5b, O1, O2).
            for line in DebugSheets.lines(DebugSheets.all()) { log(line, request: id) }
        case "alert-press":
            guard let index = Int(info["value"] ?? "") else { return log("error no button index", request: id) }
            switch DebugSheets.target(DebugSheets.all(), number: info["sheet"].flatMap { Int($0) }) {
            case let .failure(refusal): log(refusal.message, request: id)
            case let .success(sheet):
                guard sheet.buttons.indices.contains(index) else {
                    return log("error no button \(index) in \(sheet.title.debugDescription): \(sheet.buttons)", request: id)
                }
                sheet.press(index)
                log("alert pressed \(sheet.buttons[index].debugDescription)", request: id)
            }
        case "alert-field":
            switch DebugSheets.target(DebugSheets.all(), number: info["sheet"].flatMap { Int($0) }) {
            case let .failure(refusal): log(refusal.message, request: id)
            case let .success(sheet):
                guard let field = sheet.field else { return log("error no text field in \(sheet.title.debugDescription)", request: id) }
                field.stringValue = info["value"] ?? ""
                log("alert field set", request: id)
            }
        case "window-close":
            // A window with a sheet ignores Close, and AppKit says nothing:
            // name what blocks it instead (GUI round 5b, O1).
            if let blockers = DebugSheets.blockers(DebugSheets.all(), window: main.window) {
                return log("error window-close blocked by: \(blockers)", request: id)
            }
            log("window close asked", request: id)
            main.window?.performClose(nil)
            reportAfterQuitAsked("window-close", request: id)
        case "close-workspace":
            main.closeWorkspace(nil)
            log("close workspace asked", request: id)
        case "quit":
            if let blockers = DebugSheets.blockers(DebugSheets.all()) {
                return log("error quit blocked by: \(blockers)", request: id)
            }
            log("quitting", request: id)
            NSApp.terminate(nil)
            reportAfterQuitAsked("quit", request: id)
        default:
            if WorkspaceDebug.handle(action, info, request: id) { return }
            if SSHDebug.handle(action, info, request: id, main: main) { return }
            if WebDebug.handle(action, info, request: id, main: main) { return }
            if RDPDebug.handle(action, info, request: id, main: main) { return }
            if SettingsDebug.handle(action, info, request: id, main: main) { return }
            if ObjectsDebug.handle(action, info, request: id, main: main) { return }
            if SidebarDebug.handle(action, info, request: id, main: main) { return }
            if GitDebug.handle(action, info, request: id, main: main) { return }
            if NotesDebug.handle(action, info, request: id, main: main) { return }
            if ReachabilityDebug.handle(action, info, request: id, main: main) { return }
            if ProceduresDebug.handle(action, info, request: id, main: main) { return }
            log("error unknown action \(action)", request: id)
        }
    }

    /// The text of the labels in an alert's accessory view, in the order they
    /// are shown (host key, fingerprints and binding facts live there, not in
    /// the informative text). Fields that a person types into, and secure fields, are left out.
    static func accessoryFacts(of alert: NSAlert) -> [String] {
        func labels(in view: NSView) -> [String] {
            if let field = view as? NSTextField {
                // Facts are labels. A secure field (a vault password filled in
                // and made read-only) or a bezeled field is never a fact, and
                // its value must not reach the log.
                guard !(field is NSSecureTextField), !field.isBezeled, !field.isEditable, !field.isHidden else { return [] }
                return field.stringValue.isEmpty ? [] : [field.stringValue]
            }
            return view.subviews.flatMap(labels(in:))
        }
        return alert.accessoryView.map(labels(in:)) ?? []
    }

    /// After Quit or Close: the app ends, or it asks a question first (unsaved
    /// notes, open sessions). Says which within 3 s, so a loop never waits on
    /// a quit that did nothing.
    private static func reportAfterQuitAsked(_ action: String, request id: String) {
        Task {
            for _ in 0 ..< 15 {
                try? await Task.sleep(for: .milliseconds(200))
                let sheets = DebugSheets.all()
                if !sheets.isEmpty { return log("\(action) asked: \(DebugSheets.summary(sheets))", request: id) }
            }
            log("error \(action) did nothing: no question is shown and the app still runs", request: id)
        }
    }

    /// Renders each visible window of the app into a PNG file. The window
    /// server draws Liquid Glass and the sidebar selection, so these files
    /// can miss them; `ui.sh snapshot --window` captures them instead.
    private static func snapshot(name: String, request: String) async {
        guard let folder = outputFolder?.appendingPathComponent("snapshots", isDirectory: true) else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? await Task.sleep(for: .milliseconds(300))
        var count = 0
        for window in NSApp.windows where window.isVisible {
            guard let view = window.contentView?.superview ?? window.contentView else { continue }
            view.layoutSubtreeIfNeeded()
            view.displayIfNeeded()
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: rep)
            let kind = window.identifier?.rawValue ?? "window"
            let url = folder.appendingPathComponent("\(name)-\(kind).png")
            if let data = rep.representation(using: .png, properties: [:]), (try? data.write(to: url)) != nil {
                log("png \(url.path)", request: request)
                count += 1
            }
        }
        log("snapshot done files=\(count)", request: request)
    }

    /// `--open-example`, `--open <folder>`, `--select <id>`, `--document <path>`,
    /// `--appearance light|dark` and `--palette <query>` open a named state.
    /// Returns whether any was given.
    static func applyLaunchArguments(main: MainWindowController) async -> Bool {
        let args = CommandLine.arguments
        func value(_ flag: String) -> String? {
            guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        var used = false
        if let appearance = value("--appearance") {
            NSApp.appearance = NSAppearance(named: appearance == "dark" ? .darkAqua : .aqua)
            used = true
        }
        guard let delegate = NSApp.delegate as? AppDelegate else { return used }
        let opened: LoadedWorkspace?
        if let path = value("--open") {
            opened = await delegate.open(URL(fileURLWithPath: path))
        } else if args.contains("--open-example") {
            // The example's copy, in the folder that --example-folder names
            // or in .build/ui (ExampleCopy.documents).
            opened = await delegate.openExample()
        } else {
            return used
        }
        guard let workspace = opened else {
            log("launch state applied")
            return true
        }
        if let id = value("--select") { main.sidebar.select(objectID: id) }
        if let path = value("--document") { main.show(.document(workspace: workspace.id, path: path)) }
        if let query = value("--palette") { OpenQuickly.shared.show(query: query) }
        if value("--palette") == nil { main.sidebar.focusTree() }
        log("launch state applied")
        return true
    }
    #else
    static func start(main: MainWindowController) {}
    /// Does nothing, and never builds its message: `@autoclosure`.
    static func log(_ message: @autoclosure () -> String, request: String? = nil) {}
    static func applyLaunchArguments(main: MainWindowController) async -> Bool { false }
    #endif
}
