import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var main: MainWindowController!
    private var settingsWindow: NSWindow?
    private var mouseMonitor: Any?

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        NSApp.mainMenu = buildMainMenu()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        main = MainWindowController()
        AppState.shared.main = main
        main.showWindow(nil)
        main.openDemoState()
        NSApp.activate()

        // The pane the person clicks in becomes the active one, so tab commands
        // act on it.
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
            if let root = event.window?.contentView?.superview, var v = root.hitTest(event.locationInWindow) {
                while true {
                    if let pane = v.nextResponder as? PaneViewController {
                        if pane.area?.activePane !== pane { pane.area?.activePane = pane }
                        break
                    }
                    guard let s = v.superview else { break }
                    v = s
                }
            }
            return event
        }

        if CommandLine.arguments.contains("--selftest") { SelfTest.run() }
        if let i = CommandLine.arguments.firstIndex(of: "--snapshot"), i + 1 < CommandLine.arguments.count {
            Snapshot.run(into: URL(fileURLWithPath: CommandLine.arguments[i + 1]))
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { main.showWindow(nil) }
        return true
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    // MARK: App-wide commands

    @objc func openQuickly(_ sender: Any?) { CommandPalette.shared.toggle() }

    @objc func showMainWindow(_ sender: Any?) { main.showWindow(nil) }

    @objc func showMockupHelp(_ sender: Any?) {
        main.showWindow(nil)
        AppState.shared.open(.document("help"))
    }

    @objc func showSettings(_ sender: Any?) {
        if settingsWindow == nil {
            let host = NSHostingController(rootView: SettingsView())
            let w = NSWindow(contentViewController: host)
            w.title = L("Settings")
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            settingsWindow = w
        }
        settingsWindow?.center()
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    // MARK: Menu bar

    private func buildMainMenu() -> NSMenu {
        let bar = NSMenu()
        let appName = L("Leyline Mock-up")

        // App menu
        let app = NSMenu(title: appName)
        app.add(Lf("About %@", appName), #selector(NSApplication.orderFrontStandardAboutPanel(_:)))
        app.separator()
        app.add(L("Settings…"), #selector(showSettings(_:)), ",")
        app.separator()
        let services = NSMenu(title: L("Services"))
        app.addItem(withTitle: L("Services"), action: nil, keyEquivalent: "").submenu = services
        NSApp.servicesMenu = services
        app.separator()
        app.add(Lf("Hide %@", appName), #selector(NSApplication.hide(_:)), "h")
        app.add(L("Hide Others"), #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option])
        app.add(L("Show All"), #selector(NSApplication.unhideAllApplications(_:)))
        app.separator()
        app.add(Lf("Quit %@", appName), #selector(NSApplication.terminate(_:)), "q")
        bar.addItem(submenu(app, appName))

        // File
        let file = NSMenu(title: L("File"))
        file.add(L("Open Quickly…"), #selector(openQuickly(_:)), "k")
        file.add(L("Open Selected Resource"), #selector(MainWindowController.openSelectedResource(_:)), "o")
        file.add(L("Open Selected Resource Beside"), #selector(MainWindowController.openSelectedResourceBeside(_:)), "o", [.command, .option])
        file.separator()
        file.add(L("Close Tab"), #selector(SessionWindowController.closeTab(_:)), "w")
        file.add(L("Close Window"), #selector(SessionWindowController.closeWindow(_:)), "w", [.command, .shift])
        bar.addItem(submenu(file, L("File")))

        // Edit
        let edit = NSMenu(title: L("Edit"))
        edit.add(L("Undo"), Selector(("undo:")), "z")
        edit.add(L("Redo"), Selector(("redo:")), "z", [.command, .shift])
        edit.separator()
        edit.add(L("Cut"), #selector(NSText.cut(_:)), "x")
        edit.add(L("Copy"), #selector(NSText.copy(_:)), "c")
        edit.add(L("Paste"), #selector(NSText.paste(_:)), "v")
        edit.add(L("Select All"), #selector(NSText.selectAll(_:)), "a")
        edit.separator()
        let find = NSMenu(title: L("Find"))
        find.add(L("Find…"), #selector(NSTextView.performFindPanelAction(_:)), "f", tag: Int(NSFindPanelAction.showFindPanel.rawValue))
        find.add(L("Find Next"), #selector(NSTextView.performFindPanelAction(_:)), "g", tag: Int(NSFindPanelAction.next.rawValue))
        find.add(L("Find Previous"), #selector(NSTextView.performFindPanelAction(_:)), "g", [.command, .shift], tag: Int(NSFindPanelAction.previous.rawValue))
        find.add(L("Use Selection for Find"), #selector(NSTextView.performFindPanelAction(_:)), "e", tag: Int(NSFindPanelAction.setFindString.rawValue))
        find.separator()
        find.add(L("Filter Resources"), #selector(MainWindowController.filterResources(_:)), "f", [.command, .option])
        edit.addItem(submenu(find, L("Find")))
        bar.addItem(submenu(edit, L("Edit")))

        // View
        let view = NSMenu(title: L("View"))
        view.add(L("Show Sidebar"), #selector(MainWindowController.toggleSidebarPanel(_:)), "s", [.command, .control])
        view.add(L("Show Right Panel"), #selector(MainWindowController.toggleRightPanel(_:)), "i", [.command, .option])
        view.add(L("Info"), #selector(MainWindowController.showInfoPanel(_:)), "1", [.command, .option])
        view.add(L("Claude"), #selector(MainWindowController.showClaudePanel(_:)), "2", [.command, .option])
        view.separator()
        view.add(L("Open Panel as Tab"), #selector(MainWindowController.openPanelAsTab(_:)))
        view.add(L("Open Panel in New Window"), #selector(MainWindowController.openPanelInNewWindow(_:)))
        view.add(L("Move Panel to Right Edge"), #selector(MainWindowController.movePanelToEdge(_:)))
        view.separator()
        view.add(L("Reading Layout"), #selector(MainWindowController.toggleReadingLayout(_:)), "r", [.command, .control])
        view.separator()
        view.add(L("Show Toolbar"), #selector(NSWindow.toggleToolbarShown(_:)), "t", [.command, .option])
        view.add(L("Customize Toolbar…"), #selector(NSWindow.runToolbarCustomizationPalette(_:)))
        view.separator()
        view.add(L("Enter Full Screen"), #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control])
        bar.addItem(submenu(view, L("View")))

        // Session (app-specific)
        let session = NSMenu(title: L("Session"))
        session.add(L("Ask Claude for Help…"), #selector(SessionWindowController.askClaudeForHelp(_:)), "h", [.command, .shift])
        session.add(L("Review Plan…"), #selector(MainWindowController.reviewPlan(_:)))
        session.add(L("Show Info"), #selector(MainWindowController.showSelectedResourceInfo(_:)), "i")
        session.separator()
        session.add(L("Split Right"), #selector(SessionWindowController.splitRight(_:)), "t", [.command, .control])
        session.add(L("Move Tab to Other Side"), #selector(SessionWindowController.moveTabToOtherSide(_:)))
        session.add(L("Focus Other Side"), #selector(SessionWindowController.focusNextPane(_:)), String(UnicodeScalar(NSRightArrowFunctionKey)!), [.command, .control])
        bar.addItem(submenu(session, L("Session")))

        // Window
        let window = NSMenu(title: L("Window"))
        window.add(L("Minimize"), #selector(NSWindow.performMiniaturize(_:)), "m")
        window.add(L("Zoom"), #selector(NSWindow.performZoom(_:)))
        window.separator()
        window.add(L("Show Previous Tab"), #selector(SessionWindowController.selectPreviousTab(_:)), "[", [.command, .shift])
        window.add(L("Show Next Tab"), #selector(SessionWindowController.selectNextTab(_:)), "]", [.command, .shift])
        let select = NSMenu(title: L("Select Tab"))
        for n in 1...8 {
            select.add(Lf("Tab %d", n), #selector(SessionWindowController.selectTabByNumber(_:)), "\(n)", tag: n)
        }
        select.add(L("Last Tab"), #selector(SessionWindowController.selectTabByNumber(_:)), "9", tag: 9)
        window.addItem(submenu(select, L("Select Tab")))
        window.separator()
        window.add(L("Move Tab to New Window"), #selector(SessionWindowController.moveTabToNewWindow(_:)))
        window.add(L("Move Tab to Main Window"), #selector(SessionWindowController.moveTabToMainWindow(_:)))
        window.separator()
        window.add(L("Main Window"), #selector(showMainWindow(_:)), "0")
        window.separator()
        window.add(L("Bring All to Front"), #selector(NSApplication.arrangeInFront(_:)))
        bar.addItem(submenu(window, L("Window")))
        NSApp.windowsMenu = window

        // Help
        let help = NSMenu(title: L("Help"))
        help.add(L("About This Mock-up"), #selector(showMockupHelp(_:)), "?")
        bar.addItem(submenu(help, L("Help")))
        NSApp.helpMenu = help

        return bar
    }

    private func submenu(_ menu: NSMenu, _ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }
}

// MARK: - Settings (SwiftUI)

struct SettingsView: View {
    @AppStorage("LeylineMockupShowStrip") private var showStrip = true
    @AppStorage("LeylineMockupInterval") private var interval = 5

    var body: some View {
        Form {
            Section(L("Status Strip")) {
                Toggle(L("Show the status strip under SSH and RouterOS sessions"), isOn: $showStrip)
                Picker(L("Read every"), selection: $interval) {
                    Text(Lf("%d minutes", 5)).tag(5)
                    Text(Lf("%d minutes", 10)).tag(10)
                    Text(Lf("%d minutes", 15)).tag(15)
                }
                Text(L("The strip uses Leyline's own connection, so the server sees a second login. This mock-up reads nothing."))
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section(L("Language")) {
                Text(L("The mock-up follows the system language. To choose one, start it with -AppleLanguages '(en)' or '(pl)'."))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Help page

extension MockData {
    static var helpDoc: Doc {
        Doc(
            id: "help", kind: .help, title: L("About This Mock-up"),
            summary: L("A clickable mock-up of Leyline's main window, to check the design in a real Mac app. Everything in it is fake."),
            resourceIDs: [],
            sections: [
                DocSection(heading: L("What is fake"), blocks: [
                    .paragraph(L("There is no network, SSH, web engine, remote desktop or Claude session. Terminals show fixed text, web panels are placeholders, and the two sheets have no logic behind them. All names and addresses are made up.")),
                ]),
                DocSection(heading: L("Things to try"), blocks: [
                    .steps([
                        L("Drag a tab to the edge of a pane to split it, or out of the window to open it in its own window."),
                        L("Press ⌘K to find and open a resource, procedure or note."),
                        L("Press ⌥⌘I to show the right panel, and drag its handle into the tab bar."),
                        L("Press ⌃⌘R for the reading layout."),
                        L("Click Insert next to a command in a procedure."),
                        L("Choose Session › Ask Claude for Help, or Session › Review Plan."),
                    ]),
                ]),
            ]
        )
    }
}
