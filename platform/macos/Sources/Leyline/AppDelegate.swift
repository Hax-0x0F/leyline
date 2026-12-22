import AppKit
import LeylineFFI
import UniformTypeIdentifiers

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSMenuItemValidation {
    private(set) var main: MainWindowController!
    private let recentMenu = NSMenu()
    /// Files and folders that the Finder or the Dock asked to open before
    /// the window existed.
    private var pendingOpen: [URL] = []

    func applicationWillFinishLaunching(_ notification: Notification) {
        AppActivation.keepAllWindowsBehind()
        NSWindow.allowsAutomaticWindowTabbing = false
        NSApp.mainMenu = buildMainMenu()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        main = MainWindowController()
        // Quick unlock items left behind, for example by a crash, go first:
        // the first unlock of each run takes the password (ADR 0004).
        QuickUnlockHub.shared.start()
        LoginsHub.shared.start()
        OpenQuickly.shared.main = main
        main.showWindow(nil)
        // A GUI loop's launch stays behind the person's work (open -g).
        AppActivation.activateAtLaunch()
        DebugBridge.start(main: main)

        Task {
            // Debug launch arguments open a named state instead.
            if await DebugBridge.applyLaunchArguments(main: main) { return }
            await restore(WorkspaceStore.shared.previouslyOpen)
            // What the Finder or the Dock asked to open goes last, so it is
            // the one shown.
            let asked = pendingOpen
            pendingOpen = []
            // The tabs of the last quit come back, none of them connected;
            // without any, the last workspace's first space shows.
            let came = asked.isEmpty && main.restoreTabs()
            main.remembersTabs = true
            if asked.isEmpty, let last = WorkspaceStore.shared.workspaces.last {
                main.didOpen(last, showingStart: !came)
            }
            for url in asked { await open(url) }
            main.sidebar.focusTree()
        }
    }

    /// A `.leyline` file or a workspace folder dropped on the Dock icon or
    /// opened from the Finder. It can come before the window exists, at
    /// launch: then it waits.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard main != nil else {
            pendingOpen += urls
            return
        }
        Task { for url in urls { await open(url) } }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { main.showWindow(nil) }
        return true
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    /// Whether the person already answered about unsaved changes for this
    /// quit.
    private var reviewedForQuit = false

    /// Asks about notes with unsaved changes and running SSH sessions
    /// before quitting. Closing the window quits too, so it asks then as
    /// well. The quit is cancelled while the sheets ask, and started again
    /// after the answers: `.terminateLater` would run a modal loop in which
    /// the sheets never appear.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let main, !reviewedForQuit,
              !main.unsavedTabs().isEmpty || !main.runningSessions().isEmpty else { return .terminateNow }
        Task {
            guard await main.reviewBeforeClosing() else { return }
            reviewedForQuit = true
            NSApp.terminate(nil)
        }
        return .terminateCancel
    }

    /// The sessions end with the app: hang up, and remove their folders.
    func applicationWillTerminate(_ notification: Notification) {
        for tab in main?.tabs ?? [] {
            (tab.controller as? SSHTabController)?.quitting()
            (tab.controller as? RDPTabController)?.quitting()
        }
        // Vaults lock and their helpers end; open sessions end with the app.
        LoginsHub.shared.lockAll(.person)
        // Quick unlock items live only while the app runs.
        QuickUnlockHub.shared.quit()
    }

    // MARK: Opening workspaces

    @objc func openWorkspace(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.folder, FilePlace.contentType]
        panel.allowsMultipleSelection = false
        panel.prompt = L("Open")
        panel.message = LF("Choose a workspace folder, the folder that holds leyline.yml, or a .leyline file.")
        guard let window = main.window else { return }
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in await self?.open(url, offerGit: true) }
        }
    }

    @objc func openExampleWorkspace(_ sender: Any?) {
        Task { await openExample() }
    }

    /// Opens the example's copy in Documents, made at the first use, and
    /// never the example inside the bundle (issue #72, `ExampleCopy`).
    @discardableResult
    func openExample() async -> LoadedWorkspace? {
        guard let example = WorkspaceStore.exampleURL else { return nil }
        let documents = ExampleCopy.documents
        let outcome = await Task.detached(priority: .userInitiated) {
            ExampleCopy.prepare(example: example, in: documents)
        }.value
        switch outcome {
        case let .success(.copied(url)):
            DebugBridge.log("example copied path=\(url.path.debugDescription)")
            return await open(url)
        case let .success(.opened(url)):
            DebugBridge.log("example copy found path=\(url.path.debugDescription)")
            return await open(url)
        case let .failure(failure):
            DebugBridge.log("example failed")
            await showOpenFailure(L("The example could not be opened"), failure.message)
            return nil
        }
    }

    // MARK: New workspace

    /// File › New Workspace…: a git repository on this computer, one from a
    /// git server, or a `.leyline` file (ADR 0030, section 1;
    /// WorkspaceFlows.swift). A plain folder is not offered any more.
    @objc func newWorkspace(_ sender: Any?) {
        Task { await chooseNewWorkspaceKind() }
    }

    /// Join a Team…: a workspace from a remote's address (ADR 0033,
    /// section 9; ADR 0030, section 3).
    @objc func joinTeam(_ sender: Any?) {
        Task { await cloneWorkspace() }
    }

    /// Opens the workspaces that were open when the app last quit. A folder
    /// that has lost its `leyline.yml` since is not skipped without a word
    /// (the user's decision in issue #75): the person is told that it is no
    /// longer a workspace and may add the file again. Other folders that
    /// cannot be read are left out, as before.
    func restore(_ urls: [URL]) async {
        for url in urls {
            guard case let .failure(failure) = await WorkspaceStore.shared.open(url, refusingSecondCopy: true), failure.noWorkspaceFile else { continue }
            DebugBridge.log("restored folder has no workspace file path=\(url.path.debugDescription)")
            _ = await offerWorkspace(at: url, restored: true)
        }
    }

    /// Offers to make a folder without `leyline.yml` a workspace, with a
    /// name that the person can change. Nothing is written without Create.
    /// `restored`: the folder was a workspace that was open at the last
    /// quit, and its file is gone.
    func offerWorkspace(at url: URL, restored: Bool = false) async -> LoadedWorkspace? {
        let folder = url.lastPathComponent
        let field = NSTextField(string: folder)
        field.placeholderString = L("Name")
        field.setAccessibilityLabel(L("Name"))
        field.setAccessibilityIdentifier("newWorkspace.name")
        field.widthAnchor.constraint(greaterThanOrEqualToConstant: 260).isActive = true
        let grid = NSGridView(views: [[NSTextField(labelWithString: L("Name:")), field]])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.frame = NSRect(x: 0, y: 0, width: 340, height: 28)
        let alert = NSAlert()
        if restored {
            alert.messageText = Lf("“%@” is no longer a workspace", D(folder))
            alert.informativeText = L("This folder was open when Leyline last quit, but its leyline.yml is gone, so it is no longer a Leyline workspace. Leyline can add the file again with the name below. Nothing else in the folder changes.")
        } else {
            alert.messageText = Lf("“%@” is not a workspace yet", D(folder))
            alert.informativeText = L("The folder has no leyline.yml, the file that makes a folder a Leyline workspace. Leyline can add it with the name below. Nothing else in the folder changes.")
        }
        alert.accessoryView = grid
        alert.addButton(withTitle: L("Create Workspace"))
        alert.addButton(withTitle: L("Cancel"))
        alert.window.initialFirstResponder = field
        guard Alerts.index(await Alerts.run(alert, in: main?.window)) == 0 else { return nil }
        return await createWorkspace(in: url, newFolder: nil, name: NewWorkspace.name(field.stringValue, fallback: folder), offerGit: !restored)
    }

    @discardableResult
    func createWorkspace(in parent: URL, newFolder: String?, name: String, offerGit: Bool = false) async -> LoadedWorkspace? {
        switch await NewWorkspace.create(in: parent, newFolder: newFolder, name: name) {
        case let .success(folder):
            DebugBridge.log("workspace created path=\(folder.path.debugDescription)")
            return await open(folder, offerGit: offerGit)
        case let .failure(failure):
            DebugBridge.log("workspace not created error=\(String(describing: failure.error).debugDescription)")
            await showOpenFailure(L("The workspace was not created"), failure.message)
            return nil
        }
    }

    private func showOpenFailure(_ title: String, _ message: String) async {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        // Through Alerts, so the Debug bridge reads and answers it.
        _ = await Alerts.run(alert, in: main?.window)
    }

    @objc func openRecent(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        Task { await open(URL(fileURLWithPath: path), offerGit: true) }
    }

    @objc func clearRecent(_ sender: Any?) { WorkspaceStore.shared.clearRecent() }

    /// The Settings window (HIG, Settings: the App menu, ⌘,).
    @objc func showSettings(_ sender: Any?) {
        SettingsWindowController.shared.show(current: main?.currentWorkspace)
    }

    /// Opens a folder and shows it. A folder that cannot be read gets an
    /// alert; problems inside a workspace never stop it from opening.
    /// `offerGit`: the person opened it (Open Workspace…, Open Recent), so a
    /// folder workspace without git gets the offer to become a repository
    /// (ADR 0030, section 4); a restore or a launch argument does not.
    /// A workspace with the id of one that is open now from another place is
    /// not opened beside it (`showAlreadyOpen`).
    @discardableResult
    func open(_ url: URL, offerGit: Bool = false) async -> LoadedWorkspace? {
        // A recent item or a launch argument can still name the example
        // inside the bundle: its copy opens instead.
        if ExampleCopy.inBundle(url), WorkspaceStore.exampleURL != nil { return await openExample() }
        switch await WorkspaceStore.shared.open(url, refusingSecondCopy: true) {
        case let .success(workspace):
            main?.didOpen(workspace)
            DebugBridge.log("workspace opened name=\(workspace.name.debugDescription) problems=\(Format.counts(workspace.report.summary.problems).debugDescription) file=\(workspace.isFile) writable=\(workspace.writing.refusal == nil) git=\(workspace.writing.gitWorkingTree)")
            if offerGit { await offerGitRepository(workspace) }
            return workspace
        case let .failure(failure) where failure.noWorkspaceFile:
            DebugBridge.log("workspace file missing path=\(failure.url.path.debugDescription)")
            return await offerWorkspace(at: url)
        case let .failure(failure) where failure.openElsewhere != nil:
            DebugBridge.log("workspace already open path=\(failure.url.path.debugDescription)")
            await Self.showAlreadyOpen(failure, in: main?.window) { [weak self] open in self?.main?.didOpen(open) }
            return nil
        case let .failure(failure):
            DebugBridge.log("workspace failed path=\(failure.url.path.debugDescription)")
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = Lf("“%@” could not be opened", failure.url.lastPathComponent)
            alert.informativeText = failure.message
            // Through Alerts, so the Debug bridge reads and answers it.
            _ = await Alerts.run(alert, in: main?.window)
            return nil
        }
    }

    @objc func showFileBackups(_ sender: Any?) {
        guard let workspace = main?.currentWorkspace else { return }
        Task { await FileBackupsCommand.show(workspace, window: main.window) }
    }

    // MARK: Open Recent

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === recentMenu else { return }
        menu.removeAllItems()
        let recent = WorkspaceStore.shared.recent
        for url in recent {
            // Recognisable names, not paths (HIG, The menu bar); the path is in the tooltip.
            let item = NSMenuItem(title: D(url.lastPathComponent), action: #selector(openRecent(_:)), keyEquivalent: "")
            item.representedObject = url.path
            item.target = self
            item.toolTip = D(url.path)
            item.image = NSImage(systemSymbolName: FilePlace.looksLikeFile(url) ? "doc" : "folder", accessibilityDescription: nil)
            menu.addItem(item)
        }
        if !recent.isEmpty { menu.addItem(.separator()) }
        let clear = NSMenuItem(title: L("Clear Menu"), action: recent.isEmpty ? nil : #selector(clearRecent(_:)), keyEquivalent: "")
        clear.target = self
        menu.addItem(clear)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(openExampleWorkspace(_:)) { return WorkspaceStore.exampleURL != nil }
        if item.action == #selector(showFileBackups(_:)) { return main?.currentWorkspace?.isFile ?? false }
        if let valid = validateWorkspaceCommand(item.action) { return valid }
        return true
    }

    // MARK: Menu bar

    private func buildMainMenu() -> NSMenu {
        let bar = NSMenu()
        let appName = L("Leyline")

        let app = NSMenu(title: appName)
        app.add(Lf("About %@", appName), #selector(NSApplication.orderFrontStandardAboutPanel(_:)))
        app.separator()
        app.add(LT("Settings…"), #selector(showSettings(_:)), ",", target: self)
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

        let file = NSMenu(title: L("File"))
        file.add(L("New Workspace…"), #selector(newWorkspace(_:)), target: self)
        file.add(L("Join a Team…"), #selector(joinTeam(_:)), target: self)
        file.add(L("Open Workspace…"), #selector(openWorkspace(_:)), "o", target: self)
        let recentItem = NSMenuItem(title: L("Open Recent"), action: nil, keyEquivalent: "")
        recentMenu.title = L("Open Recent")
        recentMenu.delegate = self
        recentItem.submenu = recentMenu
        file.addItem(recentItem)
        file.add(L("Open Example Workspace"), #selector(openExampleWorkspace(_:)), target: self)
        file.separator()
        file.add(L("Open Quickly…"), #selector(MainWindowController.openQuickly(_:)), "k")
        file.separator()
        file.add(LN("New Note…"), #selector(MainWindowController.newNote(_:)), "n")
        file.add(LN("Edit Note"), #selector(MainWindowController.editNote(_:)))
        // Spaces and resources (ADR 0023): New asks for a name and opens the
        // form; unlike New Note, the file is made at the first Save. Save and
        // Cancel Editing serve both.
        file.add(LO("New Space…"), #selector(MainWindowController.newSpace(_:)))
        file.add(LO("New Resource…"), #selector(MainWindowController.newResource(_:)))
        file.add(LO("New Location…"), #selector(MainWindowController.newLocation(_:)))
        file.add(LO("Edit…"), #selector(MainWindowController.editObjectCommand(_:)), "i")
        // Procedures (issue #98): New saves the file at once, with the
        // sections the check expects, and opens its text, as New Note does.
        file.add(LP("New Procedure…"), #selector(MainWindowController.newProcedure(_:)))
        file.add(LP("Edit Procedure Details…"), #selector(MainWindowController.editProcedureDetails(_:)))
        file.add(LN("Save"), #selector(MainWindowController.saveNote(_:)), "s")
        file.add(LN("Cancel Editing"), #selector(MainWindowController.cancelNoteEditing(_:)))
        file.separator()
        // ⌘⌫, as in the Finder. Only while not editing, so that it never
        // takes ⌘⌫ from the editor: a disabled item lets the key through.
        file.add(LN("Move to Trash"), #selector(MainWindowController.moveNoteToTrash(_:)), "\u{8}")
        file.add(LN("Rename or Move…"), #selector(MainWindowController.moveNoteCommand(_:)))
        file.separator()
        // A `.leyline` file's backups on this computer (ADR 0015, Saving).
        file.add(LF("Show Backups in Finder"), #selector(showFileBackups(_:)), target: self)
        file.separator()
        file.add(L("Close Tab"), #selector(MainWindowController.closeTab(_:)), "w")
        file.add(L("Close Window"), #selector(NSWindow.performClose(_:)), "w", [.command, .shift])
        file.add(L("Close Workspace"), #selector(MainWindowController.closeWorkspace(_:)))
        // ADR 0030: the workspace's own commands, for the one in front.
        file.add(LWS("Rename Workspace…"), #selector(renameWorkspaceCommand(_:)), target: self)
        file.add(LWS("Make It a Git Repository…"), #selector(makeGitRepositoryCommand(_:)), target: self)
        file.add(LWS("Add Remote…"), #selector(addGitServerCommand(_:)), target: self)
        file.add(LWS("Remove Workspace…"), #selector(removeWorkspaceCommand(_:)), target: self)
        bar.addItem(submenu(file, L("File")))

        let edit = NSMenu(title: L("Edit"))
        edit.add(L("Undo"), Selector(("undo:")), "z")
        edit.add(L("Redo"), Selector(("redo:")), "z", [.command, .shift])
        edit.separator()
        edit.add(L("Cut"), #selector(NSText.cut(_:)), "x")
        edit.add(L("Copy"), #selector(NSText.copy(_:)), "c")
        edit.add(L("Paste"), #selector(NSText.paste(_:)), "v")
        edit.add(L("Select All"), #selector(NSText.selectAll(_:)), "a")
        edit.separator()
        // Deletes the space, location or resource of the tab (issues #92,
        // #93). No shortcut: ⌘⌫ is Move to Trash for a note, and a
        // deletion that needs a confirmation is not one to press by habit.
        edit.add(LO("Delete…"), #selector(MainWindowController.deleteObject(_:)))
        edit.separator()
        // No shortcut: ⌘K is Open Quickly. Only while a note is edited.
        edit.add(LN("Insert Link…"), #selector(MainWindowController.insertLink(_:)))
        edit.separator()
        let find = NSMenu(title: L("Find"))
        find.add(L("Filter Sidebar"), #selector(MainWindowController.filterSidebar(_:)), "f", [.command, .option])
        edit.addItem(submenu(find, L("Find")))
        bar.addItem(submenu(edit, L("Edit")))

        let view = NSMenu(title: L("View"))
        view.add(L("Hide Sidebar"), #selector(MainWindowController.toggleSidebarPanel(_:)), "s", [.command, .control])
        view.add(L("Show Check Report"), #selector(MainWindowController.showCheckReport(_:)), "r", [.command, .shift])
        view.add(LN("Show Links to Fix"), #selector(MainWindowController.showLinksToFixCommand(_:)))
        view.separator()
        view.add(L("Enter Full Screen"), #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control])
        bar.addItem(submenu(view, L("View")))

        bar.addItem(submenu(SessionMenu.make(), LS("Session")))

        // Sync (ADR 0033, section 10): every command opens the workspace's
        // details window, where its sheets and questions appear. No git
        // words. HIG, The menu bar: titles are short, items are verbs, and
        // an ellipsis says that something is asked before it happens.
        let sync = NSMenu(title: LG("Sync"))
        sync.add(LG("Send…"), #selector(MainWindowController.gitPush(_:)))
        sync.add(LG("Get Changes"), #selector(MainWindowController.gitPull(_:)))
        sync.add(LG("Check for Changes"), #selector(MainWindowController.gitFetch(_:)))
        sync.separator()
        sync.add(LG("Add to History…"), #selector(MainWindowController.gitCommit(_:)))
        sync.separator()
        sync.add(LG("Sync Details"), #selector(MainWindowController.showGit(_:)))
        bar.addItem(submenu(sync, LG("Sync")))

        let window = NSMenu(title: L("Window"))
        window.add(L("Minimize"), #selector(NSWindow.performMiniaturize(_:)), "m")
        window.add(L("Zoom"), #selector(NSWindow.performZoom(_:)))
        window.separator()
        window.add(L("Show Previous Tab"), #selector(MainWindowController.selectPreviousTab(_:)), "[", [.command, .shift])
        window.add(L("Show Next Tab"), #selector(MainWindowController.selectNextTab(_:)), "]", [.command, .shift])
        window.separator()
        // Tab groups (ADR 0020, Layout), as Xcode's editors: New Editor is
        // Control-Command-T there. The brackets follow Show Previous and
        // Next Tab. None of these is a standard or system shortcut (HIG,
        // Keyboards), and Option-Command-Grave, Xcode's focus key, is the
        // system's Focus window drawer, so it is not used.
        window.add(L("Move Tab to New Group"), #selector(MainWindowController.moveTabToNewGroup(_:)), "t", [.command, .control])
        window.add(L("Move Tab to Previous Group"), #selector(MainWindowController.moveTabToPreviousGroup(_:)), "[", [.command, .option, .control])
        window.add(L("Move Tab to Next Group"), #selector(MainWindowController.moveTabToNextGroup(_:)), "]", [.command, .option, .control])
        window.add(L("Move Focus to Previous Tab Group"), #selector(MainWindowController.focusPreviousTabGroup(_:)), "[", [.command, .option])
        window.add(L("Move Focus to Next Tab Group"), #selector(MainWindowController.focusNextTabGroup(_:)), "]", [.command, .option])
        window.separator()
        window.add(L("Bring All to Front"), #selector(NSApplication.arrangeInFront(_:)))
        bar.addItem(submenu(window, L("Window")))
        NSApp.windowsMenu = window

        // The system adds its search field to the Help menu. Leyline has no
        // help book yet, so the menu has no items of its own.
        let help = NSMenu(title: L("Help"))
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

extension NSMenu {
    @discardableResult
    func add(_ title: String, _ action: Selector?, _ key: String = "", _ mods: NSEvent.ModifierFlags = [.command], target: AnyObject? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = key.isEmpty ? [] : mods
        item.target = target
        addItem(item)
        return item
    }

    func separator() { addItem(.separator()) }
}
