import AppKit
import LeylineFFI
import SwiftUI

extension NSToolbarItem.Identifier {
    static let openQuickly = Self("openQuickly")
    static let checkReport = Self("checkReport")
}

/// The main window: the sidebar tree and the tab area, in a split view with
/// the system's sidebar, toolbar and glass.
@MainActor
final class MainWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate, NSMenuItemValidation {
    let split = NSSplitViewController()
    let sidebar = SidebarViewController()
    private let area = NSViewController()
    private let tabBar = TabBarView()
    private let container = NSView()
    private var welcome: NSView?
    private var sidebarItem: NSSplitViewItem!
    private let checkButton = NSButton(title: "", target: nil, action: nil)

    private(set) var tabs: [Tab] = []
    private(set) var selected: Tab?

    static let eventLimit: UInt32 = 5

    init() {
        let w = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1200, height: 780),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        w.isReleasedWhenClosed = false
        w.tabbingMode = .disallowed
        w.collectionBehavior.insert(.fullScreenPrimary)
        w.minSize = NSSize(width: 720, height: 460)
        w.toolbarStyle = .unified
        w.identifier = NSUserInterfaceItemIdentifier("main.window")
        super.init(window: w)
        w.delegate = self

        let areaView = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        areaView.addSubview(tabBar)
        areaView.addSubview(container)
        NSLayoutConstraint.activate([
            tabBar.topAnchor.constraint(equalTo: areaView.safeAreaLayoutGuide.topAnchor),
            tabBar.leadingAnchor.constraint(equalTo: areaView.leadingAnchor),
            tabBar.trailingAnchor.constraint(equalTo: areaView.trailingAnchor),
            container.topAnchor.constraint(equalTo: tabBar.bottomAnchor),
            container.leadingAnchor.constraint(equalTo: areaView.leadingAnchor),
            container.trailingAnchor.constraint(equalTo: areaView.trailingAnchor),
            container.bottomAnchor.constraint(equalTo: areaView.bottomAnchor),
        ])
        area.view = areaView
        tabBar.onSelect = { [weak self] tab in self?.select(tab) }
        tabBar.onClose = { [weak self] tab in self?.requestClose(tab) }

        sidebar.onSelect = { [weak self] content in self?.show(content) }
        sidebar.onOpenResource = { [weak self] w, r, access, newTab in self?.openResource(w, r, access: access, newTab: newTab) }
        sidebar.onLogInAs = { [weak self] w, r, access in self?.openAccess(w, file: r.file, accessID: access, logInAs: true) }
        sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        sidebarItem.minimumThickness = 200
        sidebarItem.maximumThickness = 420
        sidebarItem.canCollapse = true
        let areaItem = NSSplitViewItem(viewController: area)
        areaItem.minimumThickness = 420
        split.splitViewItems = [sidebarItem, areaItem]
        split.splitView.autosaveName = "LeylineMainSplit"
        w.contentViewController = split
        w.setContentSize(NSSize(width: 1200, height: 780))

        let toolbar = NSToolbar(identifier: "LeylineMainToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        w.toolbar = toolbar

        w.center()
        w.setFrameAutosaveName("LeylineMainWindow")
        WorkspaceStore.shared.onChange = { [weak self] in self?.workspacesChanged() }
        WorkspaceStore.shared.onReplace = { [weak self] id in self?.workspaceReplaced(id) }
        workspacesChanged()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: Workspaces

    private func workspacesChanged() {
        let open = Set(WorkspaceStore.shared.workspaces.map(\.id))
        for tab in tabs where !open.contains(tab.content.workspace) { close(tab) }
        sidebar.reload()
        updateWelcome()
        updateCheckButton()
        updateTitle()
    }

    private func updateWelcome() {
        let empty = WorkspaceStore.shared.workspaces.isEmpty
        tabBar.isHidden = empty
        if empty, welcome == nil {
            let host = NSHostingView(rootView: WelcomeView())
            host.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(host)
            NSLayoutConstraint.activate([
                host.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                host.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                host.topAnchor.constraint(equalTo: container.topAnchor),
                host.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            ])
            welcome = host
        } else if !empty {
            welcome?.removeFromSuperview()
            welcome = nil
        }
    }

    /// The workspace that commands act on: the active tab's, the selected
    /// row's, or the only one.
    var currentWorkspace: LoadedWorkspace? {
        if let selected, let w = WorkspaceStore.shared.workspace(selected.content.workspace) { return w }
        return sidebar.selectedWorkspace ?? WorkspaceStore.shared.workspaces.last
    }

    /// Shows a workspace that has just opened: its first space's overview,
    /// or, if it has no space, its check report, which says why.
    func didOpen(_ workspace: LoadedWorkspace) {
        if let first = workspace.tree.spaces.first {
            show(.overview(workspace: workspace.id, space: first.folder, locationFile: nil))
        } else {
            showNoSpaces(workspace)
            CheckReportWindows.shared.show(workspace, main: self)
        }
        window?.makeKeyAndOrderFront(nil)
        Task { await recoverDrafts(workspace) }
    }

    /// Drafts of this workspace's notes that were kept before a crash or
    /// quit open in their notes, in the editor and not saved (ADR 0018). A
    /// draft of a note that is gone asks what to do with its text. Drafts
    /// that cannot be opened now (a workspace or note that cannot be
    /// edited) stay, and the person is told that they wait.
    func recoverDrafts(_ workspace: LoadedWorkspace) async {
        guard let drafts = workspace.drafts else { return }
        let found = await DraftWrites.shared.list(drafts)
        DebugBridge.log("drafts found count=\(found.count)")
        var waiting: [NoteDraft] = []
        for draft in found {
            guard WorkspaceStore.shared.workspace(workspace.id) != nil else { return }
            guard workspace.writing.refusal == nil else {
                waiting.append(draft)
                continue
            }
            if let document = workspace.core.document(path: draft.note) {
                guard document.editable else {
                    waiting.append(draft)
                    continue
                }
                guard show(.document(workspace: workspace.id, path: draft.note)) else {
                    waiting.append(draft)
                    continue
                }
                selectedDocument?.recover(draft)
            } else {
                await recoverOrphan(draft, in: workspace, drafts: drafts)
            }
        }
        if !waiting.isEmpty { await tellDraftsWait(waiting, in: workspace) }
    }

    /// Says that drafts of this workspace are kept but cannot be opened now.
    private func tellDraftsWait(_ waiting: [NoteDraft], in workspace: LoadedWorkspace) async {
        DebugBridge.log("drafts waiting count=\(waiting.count)")
        let names = waiting.prefix(8).map { draft in
            "“" + D(draft.note.split(separator: "/").last.map(String.init) ?? draft.note) + "”"
        }
        let alert = NSAlert()
        alert.messageText = LNf("Drafts in “%@” are waiting", workspace.name)
        alert.informativeText = LNf("Drafts of these notes were kept, but the notes cannot be edited now: %@. The drafts stay on this computer and open when the notes can be edited again.", names.joined(separator: ", "))
            + (workspace.writing.refusal.map { "\n\n" + NoteText.refusal($0) } ?? "")
        alert.addButton(withTitle: LN("OK"))
        _ = await Alerts.run(alert, in: window)
    }

    /// A draft of a note that is no longer in the workspace: save its text as
    /// a new note in the same folder, keep the draft, or discard it.
    private func recoverOrphan(_ draft: NoteDraft, in workspace: LoadedWorkspace, drafts: NoteDrafts) async {
        let name = D(draft.note.split(separator: "/").last.map(String.init) ?? draft.note)
        let alert = NSAlert()
        alert.messageText = LNf("Unsaved text of “%@” was recovered", name)
        alert.informativeText = LN("The note is no longer in the workspace. You can save the text as a new note in the same folder, or discard it.")
        alert.addButton(withTitle: LN("Save as New Note"))
        // Keep for Later changes nothing: it is the cancel button.
        let later = alert.addButton(withTitle: LN("Keep for Later"))
        later.keyEquivalent = "\u{1b}"
        let discard = alert.addButton(withTitle: LN("Discard"))
        discard.hasDestructiveAction = true
        switch Alerts.index(await Alerts.run(alert, in: window)) {
        case 0:
            let title = String(name.dropLast(name.hasSuffix(".md") ? 3 : 0))
            guard let path = workspace.core.suggestNotePath(folder: NoteText.folder(of: draft.note), title: title) else {
                await failCreate(.Other(message: LN("No name for the note was found.")))
                return
            }
            var accept = false
            while true {
                switch await NoteWrites.shared.save(workspace.core, path: path, text: draft.text, base: nil, accept: accept) {
                case let .saved(path, _, read):
                    // A removal with the next generation: drafts kept after
                    // it, of this path too, are kept as usual.
                    await DraftWrites.shared.remove(drafts, note: draft.note, generation: DraftGeneration.nextRemoval())
                    WorkspaceStore.shared.replace(workspace.id, with: read)
                    show(.document(workspace: workspace.id, path: path))
                    DebugBridge.log("draft saved as new note path=\(path.debugDescription)")
                    return
                case let .failed(.SuspectedSecrets(found)):
                    let ask = NSAlert()
                    ask.alertStyle = .warning
                    ask.messageText = LN("This note may contain a secret")
                    ask.informativeText = NoteText.secrets(found) + "\n\n"
                        + LN("Notes are not for secrets: everyone with access to the workspace can read them, and a saved secret can stay in copies and history. If this is a false alarm, save anyway. Otherwise choose Cancel: the draft is kept on this computer, and nothing is saved in the workspace.")
                    ask.addButton(withTitle: LN("Cancel"))
                    let anyway = ask.addButton(withTitle: LN("Save Anyway"))
                    anyway.hasDestructiveAction = true
                    anyway.keyEquivalent = ""
                    guard Alerts.index(await Alerts.run(ask, in: window)) == 1 else { return }
                    accept = true
                case let .failed(error):
                    await failCreate(error)
                    return
                }
            }
        case 2:
            await DraftWrites.shared.remove(drafts, note: draft.note, generation: DraftGeneration.nextRemoval())
            DebugBridge.log("draft discarded path=\(draft.note.debugDescription)")
        default:
            break
        }
    }

    /// The tab area of a workspace without spaces.
    private func showNoSpaces(_ workspace: LoadedWorkspace) {
        guard tabs.isEmpty else { return }
        for v in container.subviews where v !== welcome { v.removeFromSuperview() }
        let host = NSHostingView(rootView: NoSpacesView(name: workspace.name, problems: workspace.report.summary.problems))
        host.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            host.topAnchor.constraint(equalTo: container.topAnchor),
            host.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        DebugBridge.log("workspace has no spaces")
    }

    // MARK: Opening

    /// Opens what a search match names.
    func open(_ target: OpenTarget, in workspace: LoadedWorkspace) {
        switch target {
        case let .resource(file): show(.resource(workspace: workspace.id, file: file))
        case let .document(path): show(.document(workspace: workspace.id, path: path))
        case let .overview(space, locationFile): show(.overview(workspace: workspace.id, space: space, locationFile: locationFile))
        case .workspace:
            if let first = workspace.tree.spaces.first { show(.overview(workspace: workspace.id, space: first.folder, locationFile: nil)) }
        }
    }

    func canOpenFile(_ file: String, in workspace: LoadedWorkspace) -> Bool {
        workspace.resourceNode(file) != nil || workspace.core.hasDocument(path: file)
    }

    /// Opens a file from the check report, if it is a resource, note or procedure.
    func openFile(_ file: String, in workspace: LoadedWorkspace) -> Bool {
        if workspace.resourceNode(file) != nil {
            show(.resource(workspace: workspace.id, file: file))
        } else if workspace.core.hasDocument(path: file) {
            show(.document(workspace: workspace.id, path: file))
        } else {
            return false
        }
        window?.makeKeyAndOrderFront(nil)
        return true
    }

    /// Shows content in a tab: overviews and resources in the tab that follows
    /// the sidebar, a note or procedure in its own tab.
    /// Returns whether it could be shown.
    @discardableResult
    func show(_ content: TabContent) -> Bool {
        guard let workspace = WorkspaceStore.shared.workspace(content.workspace) else { return false }
        if let existing = tabs.first(where: { $0.content == content }) {
            select(existing)
            return true
        }
        guard let made = makeTab(content, workspace) else {
            DebugBridge.log("open failed content=\(content)")
            return false
        }
        if content.followsSidebar, let reused = tabs.first(where: { $0.content.followsSidebar }) {
            reused.content = content
            reused.title = made.title
            reused.subtitle = made.subtitle
            reused.symbol = made.symbol
            reused.controller = made.controller
            select(reused, force: true)
        } else {
            wire(made)
            tabs.append(made)
            select(made)
        }
        return true
    }

    /// Lets a note's tab say when editing starts or ends, its text changes,
    /// or the note is gone.
    private func wire(_ tab: Tab) {
        guard let document = tab.controller as? DocumentTabController else { return }
        document.onStateChange = { [weak self, weak tab] in
            guard let self, let tab else { return }
            self.documentStateChanged(tab)
        }
        document.onGone = { [weak self, weak tab] in
            guard let self, let tab else { return }
            self.close(tab)
        }
    }

    private func documentStateChanged(_ tab: Tab) {
        guard let document = tab.controller as? DocumentTabController else { return }
        tab.title = D(document.document.reference.title)
        tab.edited = document.isDirty
        tab.symbol = document.editing
            ? (document.isDirty ? "pencil.circle.fill" : "pencil")
            : Format.documentSymbol(document.document.reference.kind)
        window?.isDocumentEdited = tabs.contains { ($0.controller as? DocumentTabController)?.isDirty == true }
        tabBar.reload(tabs: tabs, selected: selected)
        updateTitle()
    }

    /// The workspace was read again after a write: every tab of it shows what
    /// it has now. A note that is being edited keeps the person's text.
    private func workspaceReplaced(_ id: UUID) {
        guard let workspace = WorkspaceStore.shared.workspace(id) else { return }
        for tab in tabs where tab.content.workspace == id {
            if case .session = tab.content { continue }
            if let document = tab.controller as? DocumentTabController {
                document.workspaceReplaced()
                continue
            }
            guard let made = makeTab(tab.content, workspace) else {
                close(tab)
                continue
            }
            tab.title = made.title
            tab.subtitle = made.subtitle
            tab.symbol = made.symbol
            tab.controller = made.controller
            if tab === selected { select(tab, force: true) }
        }
        sidebar.reload()
        sidebar.reveal(selected?.content)
        tabBar.reload(tabs: tabs, selected: selected)
        updateCheckButton()
        updateTitle()
    }

    private func actions(for workspace: LoadedWorkspace) -> ViewActions {
        let id = workspace.id
        return ViewActions(
            openDocument: { [weak self] path in self?.show(.document(workspace: id, path: path)) },
            openResource: { [weak self] file in self?.show(.resource(workspace: id, file: file)) },
            openOverview: { [weak self] space, locationFile in self?.show(.overview(workspace: id, space: space, locationFile: locationFile)) },
            showReport: { [weak self] in
                guard let self, let w = WorkspaceStore.shared.workspace(id) else { return }
                CheckReportWindows.shared.show(w, main: self)
            }
        )
    }

    /// Reads what the tab shows from the core. Every call reads memory only.
    private func makeTab(_ content: TabContent, _ workspace: LoadedWorkspace) -> Tab? {
        let actions = actions(for: workspace)
        let core = workspace.core
        switch content {
        case let .overview(_, space, locationFile):
            guard let overview = core.overview(space: space, locationFile: locationFile, eventLimit: Self.eventLimit) else { return nil }
            let view = OverviewView(overview: overview, actions: actions) {
                core.overview(space: space, locationFile: locationFile, eventLimit: 10_000)?.events ?? []
            }
            let title = D(overview.location?.name ?? overview.name)
            let subtitle = overview.location == nil ? workspace.name : "\(workspace.name) › \(D(overview.name))"
            return Tab(content: content, title: title, subtitle: subtitle,
                       symbol: overview.location == nil ? "square.3.layers.3d" : "building.2",
                       controller: NSHostingController(rootView: view))
        case let .resource(_, file):
            guard let details = core.resource(file: file) else { return nil }
            let spaceName = workspace.spaceName(details.spaceFolder)
            let node = workspace.resourceNode(file)
            let view = ResourceView(details: details, spaceName: spaceName, actions: actions)
            return Tab(content: content, title: D(details.name), subtitle: "\(workspace.name) › \(spaceName)",
                       symbol: Format.resourceSymbol(category: node?.category, type: node?.resourceType),
                       controller: NSHostingController(rootView: view))
        case let .document(_, path):
            guard let document = core.document(path: path) else { return nil }
            let place = document.reference.space.map { workspace.spaceName($0) } ?? L("Shared procedures")
            return Tab(content: content, title: D(document.reference.title), subtitle: "\(workspace.name) › \(place)",
                       symbol: Format.documentSymbol(document.reference.kind),
                       controller: DocumentTabController(document: document, workspaceID: workspace.id, actions: actions))
        case .session:
            // Sessions are made by openAccess (SessionOpening.swift).
            return nil
        }
    }

    /// Adds a tab made elsewhere, such as an SSH session, and selects it.
    func addTab(_ tab: Tab) {
        tabs.append(tab)
        select(tab)
    }

    /// Redraws the tab bar after a tab's title or symbol changed.
    func tabChanged() {
        tabBar.reload(tabs: tabs, selected: selected)
    }

    // MARK: Tabs

    func select(_ tab: Tab, force: Bool = false) {
        guard force || tab !== selected || container.subviews.isEmpty else { return }
        selected = tab
        for v in container.subviews where v !== welcome { v.removeFromSuperview() }
        let v = tab.controller.view
        v.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(v)
        NSLayoutConstraint.activate([
            v.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            v.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            v.topAnchor.constraint(equalTo: container.topAnchor),
            v.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        tabBar.reload(tabs: tabs, selected: selected)
        sidebar.reveal(tab.content)
        updateTitle()
        updateCheckButton()
        DebugBridge.log("tab selected kind=\(tab.content.kindName) title=\(tab.title.debugDescription)")
    }

    func close(_ tab: Tab) {
        guard let index = tabs.firstIndex(where: { $0 === tab }) else { return }
        (tab.controller as? DocumentTabController)?.closing()
        tabs.remove(at: index)
        (tab.controller as? SSHTabController)?.tabClosed()
        (tab.controller as? WebTabController)?.tabClosed()
        window?.isDocumentEdited = !unsavedTabs().isEmpty
        if selected === tab {
            selected = nil
            tab.controller.view.removeFromSuperview()
            if !tabs.isEmpty {
                select(tabs[min(index, tabs.count - 1)])
                return
            }
        }
        tabBar.reload(tabs: tabs, selected: selected)
        updateTitle()
    }

    private func updateTitle() {
        window?.title = selected?.title ?? L("Leyline")
        let subtitle = selected?.subtitle ?? ""
        window?.subtitle = selected?.edited == true ? LNf("%@ — Edited", subtitle) : subtitle
    }

    // MARK: Unsaved changes

    /// The note's tab, if the selected tab is one.
    var selectedDocument: DocumentTabController? { selected?.controller as? DocumentTabController }

    /// Tabs with changes that are not saved, of one workspace or of all.
    func unsavedTabs(in workspace: UUID? = nil) -> [Tab] {
        tabs.filter { tab in
            (tab.controller as? DocumentTabController)?.isDirty == true
                && (workspace == nil || tab.content.workspace == workspace)
        }
    }

    /// Session tabs with a running SSH session, of one workspace or of all.
    func runningSessions(in workspace: UUID? = nil) -> [SSHTabController] {
        tabs.compactMap { tab in
            guard let session = tab.controller as? SSHTabController, session.state.isRunning,
                  workspace == nil || tab.content.workspace == workspace else { return nil }
            return session
        }
    }

    /// Asks before closing a workspace or quitting: first about unsaved
    /// notes, then once about the running SSH sessions, as closing one tab
    /// does. Returns whether to go on.
    func reviewBeforeClosing(in workspace: UUID? = nil) async -> Bool {
        guard await reviewUnsaved(in: workspace) else { return false }
        let sessions = runningSessions(in: workspace)
        guard !sessions.isEmpty else { return true }
        if sessions.count == 1, let tab = tabs.first(where: { $0.controller === sessions[0] }) { select(tab) }
        return await SSHTabController.confirmEnding(sessions, reason: workspace == nil ? .quit : .workspace, window: window)
    }

    /// Closes a tab after asking what to do with unsaved changes.
    func requestClose(_ tab: Tab) {
        Task {
            if await mayClose(tab) { close(tab) }
        }
    }

    private func mayClose(_ tab: Tab) async -> Bool {
        if let session = tab.controller as? SSHTabController {
            select(tab)
            return await session.mayClose()
        }
        guard let document = tab.controller as? DocumentTabController, document.isDirty else { return true }
        select(tab)
        return await document.mayClose()
    }

    /// Asks about every tab with unsaved changes, as the system does when an
    /// app with several documents quits. Returns whether to go on.
    func reviewUnsaved(in workspace: UUID? = nil) async -> Bool {
        let unsaved = unsavedTabs(in: workspace)
        guard !unsaved.isEmpty else { return true }
        if unsaved.count > 1 {
            let alert = NSAlert()
            alert.messageText = LNf("You have unsaved changes in %lld notes.", Int64(unsaved.count))
            alert.informativeText = LN("If you don’t review them, all your changes are lost.")
            alert.addButton(withTitle: LN("Review Changes…"))
            alert.addButton(withTitle: LN("Cancel"))
            let discard = alert.addButton(withTitle: LN("Discard Changes"))
            discard.hasDestructiveAction = true
            switch Alerts.index(await Alerts.run(alert, in: window)) {
            case 0: break
            case 2:
                // The changes are discarded, so are their drafts.
                for tab in unsaved {
                    await (tab.controller as? DocumentTabController)?.discardDraft().value
                }
                return true
            default: return false
            }
        }
        for tab in unsaved {
            guard await mayClose(tab) else { return false }
        }
        return true
    }

    // MARK: Commands

    @objc func closeTab(_ sender: Any?) {
        if let selected { requestClose(selected) }
    }

    @objc func editNote(_ sender: Any?) { selectedDocument?.beginEditing() }
    @objc func saveNote(_ sender: Any?) { selectedDocument?.saveNote(sender) }
    @objc func cancelNoteEditing(_ sender: Any?) { selectedDocument?.cancelEditing(sender) }
    @objc func moveNoteToTrash(_ sender: Any?) { selectedDocument?.moveToTrash(sender) }
    @objc func newNote(_ sender: Any?) { Task { await createNote() } }

    /// The space that a new note goes to by default: the active tab's, or
    /// the selected row's.
    private func currentSpace(_ workspace: LoadedWorkspace) -> String? {
        switch selected?.content {
        case let .overview(_, space, _)?: return space
        case let .resource(_, file)?: return workspace.core.resource(file: file)?.spaceFolder
        case .document?: return selectedDocument?.document.reference.space
        case let .session(_, file, _)?: return workspace.core.resource(file: file)?.spaceFolder
        case nil: return workspace.tree.spaces.first?.folder
        }
    }

    /// Asks for a space and a title, saves the note at once (ADR 0018), and
    /// opens it for editing.
    func createNote(title presetTitle: String? = nil) async {
        guard let workspace = currentWorkspace, workspace.writing.refusal == nil, !workspace.tree.spaces.isEmpty else { return }
        let spaces = workspace.tree.spaces
        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        for space in spaces { popup.addItem(withTitle: D(space.name)) }
        if let current = currentSpace(workspace), let index = spaces.firstIndex(where: { $0.folder == current }) {
            popup.selectItem(at: index)
        }
        popup.setAccessibilityIdentifier("newNote.space")
        let field = NSTextField(string: presetTitle ?? "")
        field.placeholderString = LN("Untitled")
        field.setAccessibilityIdentifier("newNote.title")
        field.widthAnchor.constraint(greaterThanOrEqualToConstant: 260).isActive = true
        let spaceLabel = NSTextField(labelWithString: LN("Space:"))
        let titleLabel = NSTextField(labelWithString: LN("Title:"))
        popup.setAccessibilityLabel(LN("Space"))
        field.setAccessibilityLabel(LN("Title"))
        let grid = NSGridView(views: [[spaceLabel, popup], [titleLabel, field]])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.frame = NSRect(x: 0, y: 0, width: 340, height: 56)
        let alert = NSAlert()
        alert.messageText = LN("New Note")
        alert.informativeText = LNf("The note is saved in the space at once. %@", NoteText.audience(workspace.writing))
        alert.accessoryView = grid
        alert.addButton(withTitle: LN("Create"))
        alert.addButton(withTitle: LN("Cancel"))
        alert.window.initialFirstResponder = field
        guard Alerts.index(await Alerts.run(alert, in: window)) == 0 else { return }
        let space = spaces[max(0, popup.indexOfSelectedItem)].folder
        let typed = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = typed.isEmpty ? LN("Untitled") : typed
        guard let path = workspace.core.suggestNotePath(folder: "spaces/\(space)/notes", title: title) else {
            await failCreate(.Other(message: LN("No name for the note was found.")))
            return
        }
        var accept = false
        while true {
            switch await NoteWrites.shared.save(workspace.core, path: path, text: "# \(title)\n\n", base: nil, accept: accept) {
            case let .saved(path, _, read):
                WorkspaceStore.shared.replace(workspace.id, with: read)
                show(.document(workspace: workspace.id, path: path))
                selectedDocument?.beginEditing(cursorAtEnd: true)
                DebugBridge.log("note created path=\(path.debugDescription)")
                return
            case .failed(.SuspectedSecrets):
                // Only the title is in the text; say so and let the person
                // choose, as for any save.
                let ask = NSAlert()
                ask.alertStyle = .warning
                ask.messageText = LN("This note may contain a secret")
                ask.informativeText = LN("The title looks like it holds a password or other secret. Notes are not for secrets.")
                ask.addButton(withTitle: LN("Cancel"))
                let anyway = ask.addButton(withTitle: LN("Save Anyway"))
                anyway.hasDestructiveAction = true
                guard Alerts.index(await Alerts.run(ask, in: window)) == 1 else { return }
                accept = true
            case let .failed(error):
                await failCreate(error)
                return
            }
        }
    }

    private func failCreate(_ error: NoteWriteError) async {
        let alert = NSAlert()
        alert.messageText = LN("The note was not created")
        if case let .Conflict(kind, _, other, otherIsFolder, _, _) = error {
            alert.informativeText = switch (kind, otherIsFolder) {
            case (.similarName, true):
                LNf("A folder on the note’s path is named “%@”, which differs only in case or accents from the name the note needs. Rename that folder.", D(other ?? ""))
            case (.similarName, false):
                LNf("The folder already has a note named “%@”, which differs only in case or accents. Choose another title.", D(other ?? ""))
            default:
                LN("A file with this name appeared in the folder. Choose another title.")
            }
        } else {
            alert.informativeText = NoteText.failure(error).info
        }
        alert.addButton(withTitle: LN("OK"))
        _ = await Alerts.run(alert, in: window)
    }

    @objc func selectNextTab(_ sender: Any?) { step(1) }
    @objc func selectPreviousTab(_ sender: Any?) { step(-1) }

    private func step(_ d: Int) {
        guard let selected, let i = tabs.firstIndex(where: { $0 === selected }), tabs.count > 1 else { return }
        select(tabs[(i + d + tabs.count) % tabs.count])
    }

    @objc func toggleSidebarPanel(_ sender: Any?) {
        if reduceMotion { sidebarItem.isCollapsed.toggle() } else { sidebarItem.animator().isCollapsed.toggle() }
    }

    @objc func filterSidebar(_ sender: Any?) {
        if sidebarItem.isCollapsed { sidebarItem.isCollapsed = false }
        sidebar.focusFilter()
    }

    @objc func showCheckReport(_ sender: Any?) {
        if let w = currentWorkspace { CheckReportWindows.shared.show(w, main: self) }
    }

    @objc func closeWorkspace(_ sender: Any?) {
        guard let w = currentWorkspace else { return }
        Task {
            guard await reviewBeforeClosing(in: w.id) else { return }
            CheckReportWindows.shared.close(w.id)
            WorkspaceStore.shared.close(w.id)
        }
    }

    @objc func openQuickly(_ sender: Any?) { OpenQuickly.shared.toggle() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(toggleSidebarPanel(_:)):
            item.title = sidebarItem.isCollapsed ? L("Show Sidebar") : L("Hide Sidebar")
            return true
        case #selector(closeTab(_:)): return selected != nil
        case #selector(newNote(_:)):
            return currentWorkspace.map { $0.writing.refusal == nil && !$0.tree.spaces.isEmpty } ?? false
        case #selector(editNote(_:)):
            return selectedDocument.map { $0.document.editable && !$0.editing } ?? false
        case #selector(moveNoteToTrash(_:)):
            return selectedDocument?.canMoveToTrash ?? false
        case #selector(saveNote(_:)), #selector(cancelNoteEditing(_:)):
            return selectedDocument?.editing ?? false
        case #selector(selectNextTab(_:)), #selector(selectPreviousTab(_:)): return tabs.count > 1
        case #selector(showCheckReport(_:)), #selector(closeWorkspace(_:)): return currentWorkspace != nil
        case #selector(openAccessOfSelection(_:)), #selector(openAccessInNewTab(_:)), #selector(disconnectSession(_:)), #selector(reconnectSession(_:)),
             #selector(webBack(_:)), #selector(webForward(_:)), #selector(webStop(_:)), #selector(logInAsSession(_:)),
             #selector(fillHereInSession(_:)):
            return validateSessionItem(item)
        case #selector(filterSidebar(_:)), #selector(openQuickly(_:)): return !WorkspaceStore.shared.workspaces.isEmpty
        default: return true
        }
    }

    // MARK: Check status in the toolbar

    private func updateCheckButton() {
        guard let w = currentWorkspace else {
            checkButton.title = ""
            checkButton.isHidden = true
            return
        }
        checkButton.isHidden = false
        let counts = w.report.summary.problems
        checkButton.title = Format.counts(counts)
        let symbol = counts.errors > 0 ? "xmark.octagon" : counts.warnings > 0 ? "exclamationmark.triangle" : "checkmark.circle"
        checkButton.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        checkButton.toolTip = Lf("Check report of %@", w.name)
        checkButton.setAccessibilityLabel(Lf("Check report of %@: %@", w.name, Format.counts(counts)))
    }

    // MARK: Window

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // Closing the only window quits, as with a document-less app.
        NSApp.terminate(nil)
        return false
    }

    // MARK: Toolbar

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, .flexibleSpace, .checkReport, .openQuickly]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: id)
        switch id {
        case .openQuickly:
            item.label = L("Open Quickly")
            item.paletteLabel = L("Open Quickly")
            item.toolTip = L("Find and open a resource, space, procedure or note (⌘K)")
            item.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: L("Open Quickly"))
            item.action = #selector(openQuickly(_:))
            item.target = self
            item.isBordered = true
            return item
        case .checkReport:
            checkButton.bezelStyle = .toolbar
            checkButton.imagePosition = .imageLeading
            checkButton.target = self
            checkButton.action = #selector(showCheckReport(_:))
            checkButton.setAccessibilityIdentifier("toolbar.check")
            item.view = checkButton
            item.label = L("Check Report")
            item.paletteLabel = L("Check Report")
            updateCheckButton()
            return item
        default:
            return nil
        }
    }
}

/// Shown for a workspace that has no spaces.
struct NoSpacesView: View {
    let name: String
    let problems: ProblemCounts

    var body: some View {
        ContentUnavailableView {
            Label(Lf("%@ has no spaces", name), systemImage: "square.3.layers.3d")
        } description: {
            Text(problems.errors + problems.warnings > 0
                ? Lf("The check found %@. The check report lists them.", Format.counts(problems))
                : L("A space is a folder in spaces/ with a space.yml file."))
        }
        .accessibilityIdentifier("workspace.noSpaces")
    }
}

/// Shown when no workspace is open: open one, or the bundled example.
struct WelcomeView: View {
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "tray.full").font(.system(size: 44)).foregroundStyle(.secondary).accessibilityHidden(true)
            Text(L("No workspace is open")).font(.title2)
            Text(L("Open a workspace folder to browse its spaces, resources, notes and procedures, and to edit its notes."))
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 420)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(L("Open Workspace…")) { NSApp.sendAction(#selector(AppDelegate.openWorkspace(_:)), to: nil, from: nil) }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("welcome.open")
                if WorkspaceStore.exampleURL != nil {
                    Button(L("Open Example Workspace")) { NSApp.sendAction(#selector(AppDelegate.openExampleWorkspace(_:)), to: nil, from: nil) }
                        .accessibilityIdentifier("welcome.example")
                }
            }
            if WorkspaceStore.exampleURL != nil {
                Text(L("The example is made-up data that comes with Leyline."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("welcome")
    }
}
