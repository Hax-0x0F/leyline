import AppKit
import LeylineFFI
import LeylineKit
import SwiftUI

extension NSToolbarItem.Identifier {
    static let connect = Self("connect")
    static let newObject = Self("newObject")
    static let search = Self("search")
    static let checkReport = Self("checkReport")
}

/// The main window, which says when the keyboard focus moves, so the tab
/// group that holds it gets focus.
final class MainWindow: NSWindow {
    var onFirstResponderChange: (() -> Void)?
    /// A `.leyline` file or workspace folder dropped on the window.
    var onOpen: (([URL]) -> Void)?

    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        let made = super.makeFirstResponder(responder)
        onFirstResponderChange?()
        return made
    }

    /// The window takes a `.leyline` file or a folder dragged from the
    /// Finder where no view of its own takes the drag (tab bars take tabs).
    func acceptOpenDrops() { registerForDraggedTypes([.fileURL]) }

    private func openable(_ info: NSDraggingInfo) -> [URL] {
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.filter { url in
            var folder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &folder) else { return false }
            return folder.boolValue || url.pathExtension.lowercased() == FilePlace.fileExtension
        }
    }

    func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { openable(sender).isEmpty ? [] : .generic }

    func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { openable(sender).isEmpty ? [] : .generic }

    func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = openable(sender)
        guard !urls.isEmpty else { return false }
        onOpen?(urls)
        return true
    }
}

/// The main window: the sidebar tree and the session area, in a split view
/// with the system's sidebar, toolbar and glass. The session area holds one
/// or more tab groups side by side (ADR 0020, Layout), in a split view with
/// draggable dividers (HIG, Split views).
@MainActor
final class MainWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate, NSMenuItemValidation, NSToolbarItemValidation,
    NSSplitViewDelegate, TabGroupHost {
    let split = NSSplitViewController()
    let sidebar = SidebarViewController()
    /// The target of Undo and Redo for moves of resources, so that a failed
    /// one can clear only those (ResourceMoves.swift).
    let moveUndoTarget = ResourceMoveUndo()
    let deleteUndoTarget = ObjectDeleteUndo()
    /// Moves a place to the Trash when a deletion runs. Tests set another.
    var deletionTrash: TrashMove = NoteWrites.systemTrash
    private let area = NSViewController()
    /// The tab groups, left to right.
    private let sessionSplit = NSSplitView()
    private var groupViews: [Int: TabGroupView] = [:]
    /// What the session area shows in place of a tab.
    enum PlaceholderContent: Equatable {
        case welcome
        case noSpaces(workspace: UUID, name: String, problems: ProblemCounts, canAdd: Bool)
    }

    /// Whether the open tabs are kept for the next launch: the app's window
    /// does; windows made by tests do not.
    var remembersTabs = false
    var restoringTabs = false
    /// Forms of new objects that are open in a sheet. They have no tab.
    var newForms: [ObjectTabController] = []
    /// The sessions open now, for the state that a resource's details show.
    let openSessions = OpenSessions()
    private var placeholder: NSView?
    /// What `placeholder` shows, or `nil` for the tabs.
    private(set) var placeholderContent: PlaceholderContent?
    /// A workspace without spaces whose empty state is on screen although
    /// tabs may be open: the person has just opened it, selected it in the
    /// sidebar, or closed its last tab. Selecting any tab ends it.
    private var emptyStateWorkspace: UUID?
    private var sidebarItem: NSSplitViewItem!
    private let checkButton = NSButton(title: "", target: nil, action: nil)
    private var checkItem: NSToolbarItem?
    private var mouseMonitor: Any?
    private var rendering = false

    /// Which tab is in which group, and which group has focus.
    private(set) var layout = TabGroups<UUID>()
    private var tabByID: [UUID: Tab] = [:]

    /// Every tab, group by group.
    var tabs: [Tab] { layout.allTabs.compactMap { tabByID[$0] } }
    /// The active tab: the selected tab of the group with focus. `nil` while
    /// a workspace's empty state covers the tabs, so no command acts on a
    /// tab that is not on screen.
    var selected: Tab? { emptyStateWorkspace == nil ? layout.active.flatMap { tabByID[$0] } : nil }

    static let eventLimit: UInt32 = 5
    /// The narrowest a tab group gets by dragging a divider.
    static let minimumGroupWidth: CGFloat = 220

    init() {
        let w = MainWindow(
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
        AppActivation.keepBehind(w)
        w.delegate = self

        let areaView = NSView()
        sessionSplit.isVertical = true
        sessionSplit.dividerStyle = .thin
        sessionSplit.delegate = self
        sessionSplit.translatesAutoresizingMaskIntoConstraints = false
        sessionSplit.setAccessibilityLabel(L("Tab Groups"))
        sessionSplit.setAccessibilityIdentifier("sessions.area")
        areaView.addSubview(sessionSplit)
        NSLayoutConstraint.activate([
            sessionSplit.topAnchor.constraint(equalTo: areaView.safeAreaLayoutGuide.topAnchor),
            sessionSplit.leadingAnchor.constraint(equalTo: areaView.leadingAnchor),
            sessionSplit.trailingAnchor.constraint(equalTo: areaView.trailingAnchor),
            sessionSplit.bottomAnchor.constraint(equalTo: areaView.bottomAnchor),
        ])
        area.view = areaView
        w.onFirstResponderChange = { [weak self] in self?.firstResponderChanged() }
        w.onOpen = { urls in
            guard let delegate = NSApp.delegate as? AppDelegate else { return }
            Task { for url in urls { await delegate.open(url) } }
        }
        w.acceptOpenDrops()

        sidebar.onSelect = { [weak self] content in
            self?.show(content)
            if case let .resource(w, file) = content, let workspace = WorkspaceStore.shared.workspace(w),
               let id = workspace.resourceNode(file)?.id {
                ReachabilityCenter.shared.check(workspace, [id])
            }
        }
        ReachabilityCenter.shared.shown = { [weak self] in self?.shownResources ?? [] }
        ReachabilityCenter.shared.start()
        sidebar.onSelectWorkspace = { [weak self] w in self?.showEmptyState(w) }
        sidebar.onOpenResource = { [weak self] w, r, access, newTab in self?.openResource(w, r, access: access, newTab: newTab) }
        sidebar.onLogInAs = { [weak self] w, r, access in self?.openAccess(w, file: r.file, accessID: access, logInAs: true) }
        sidebar.objectItems = { [weak self] kind in self?.objectMenuItems(for: kind) ?? [] }
        sidebar.canMove = { [weak self] w in self?.objectRefusal(w) == nil }
        sidebar.onMove = { [weak self] w, r, target in self?.moveResource(r, to: target, in: w) }
        sidebar.onRefusedMove = { [weak self] r, reason in self?.refuseMove(r, reason) }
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
        // A click anywhere in a tab group gives it focus, also where the
        // view under the pointer does not take the keyboard.
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            MainActor.assumeIsolated { self?.mouseWentDown(event) }
            return event
        }
        render()
        workspacesChanged()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: Workspaces

    private func workspacesChanged() {
        let open = Set(WorkspaceStore.shared.workspaces.map(\.id))
        for tab in tabs where !open.contains(tab.content.workspace) { close(tab) }
        sidebar.reload()
        render()
        window?.toolbar?.validateVisibleItems()
        ReachabilityCenter.shared.keep(open)
        // After the window has laid out the rows.
        DispatchQueue.main.async { ReachabilityCenter.shared.checkShown() }
    }

    /// The resources on screen: the sidebar's rows, and those of each
    /// overview that a tab group shows.
    private var shownResources: [(LoadedWorkspace, [String])] {
        var shown = sidebar.shownResources
        for group in layout.groups {
            guard let tab = group.selected.flatMap({ tabByID[$0] }), case let .overview(w, space, locationFile) = tab.content,
                  let workspace = WorkspaceStore.shared.workspace(w), let node = workspace.space(space) else { continue }
            let ids = OverviewTable.resources(node, locationFile: locationFile).compactMap(\.id)
            shown.append((workspace, ids))
        }
        return shown
    }

    /// The one rule for what the session area shows when there is nothing
    /// open to show: with no workspace, the welcome view; for a workspace
    /// without spaces, while its empty state is on screen or it is current
    /// and no tab is open, the view that offers New Space… (HIG, Writing: a
    /// blank screen gives a next step). It follows from the state as it is
    /// now, so every way of getting there shows it.
    private func updatePlaceholder() {
        let wanted = wantedPlaceholder
        sessionSplit.isHidden = wanted == .welcome
        // The same view stays: a new one would lose a press in progress.
        guard wanted != placeholderContent else { return }
        placeholderContent = wanted
        switch wanted {
        case nil:
            setPlaceholder(nil, welcome: false)
        case .welcome?:
            setPlaceholder(Self.placeholderHost(WelcomeView()), welcome: true)
        case let .noSpaces(_, name, problems, canAdd)?:
            setPlaceholder(Self.placeholderHost(NoSpacesView(name: name, problems: problems, canAdd: canAdd)), welcome: false)
            DebugBridge.log("workspace has no spaces name=\(name.debugDescription)")
        }
    }

    private var wantedPlaceholder: PlaceholderContent? {
        if WorkspaceStore.shared.workspaces.isEmpty { return .welcome }
        guard emptyStateWorkspace != nil || layout.isEmpty,
              let w = currentWorkspace, w.tree.spaces.isEmpty else { return nil }
        return .noSpaces(workspace: w.id, name: w.name, problems: w.report.summary.problems, canAdd: w.writing.refusal == nil)
    }

    /// The view that hosts a placeholder. It takes the size of the session
    /// area and never sets it.
    static func placeholderHost(_ view: some View) -> NSView {
        let host = NSHostingView(rootView: view)
        // By default the SwiftUI view's minimum, ideal and maximum sizes
        // become constraints, and the host is pinned to every edge of the
        // area, so they resize the window: the welcome view made it taller
        // than the screen, and the view without spaces shrank it.
        host.sizingOptions = []
        return host
    }

    /// Shows the welcome view over the whole session area, or a workspace's
    /// view without spaces under the empty tab bar; `nil` removes it.
    func setPlaceholder(_ view: NSView?, welcome: Bool) {
        placeholder?.removeFromSuperview()
        placeholder = view
        guard let view, let areaView = area.view as NSView? else { return }
        view.translatesAutoresizingMaskIntoConstraints = false
        areaView.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: areaView.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: areaView.trailingAnchor),
            view.topAnchor.constraint(equalTo: areaView.safeAreaLayoutGuide.topAnchor, constant: welcome ? 0 : TabBarView.height),
            view.bottomAnchor.constraint(equalTo: areaView.bottomAnchor),
        ])
    }

    /// The workspace that commands act on: the one whose empty state is on
    /// screen, the active tab's, the selected row's, or the last one opened.
    var currentWorkspace: LoadedWorkspace? {
        if let emptyStateWorkspace, let w = WorkspaceStore.shared.workspace(emptyStateWorkspace) { return w }
        if let selected, let w = WorkspaceStore.shared.workspace(selected.content.workspace) { return w }
        return sidebar.selectedWorkspace ?? WorkspaceStore.shared.workspaces.last
    }

    /// Shows a workspace that has just opened: its first space's overview,
    /// or, if it has no space, a view that says so, and its check report
    /// if the check found problems, which may say why. A new workspace has
    /// none, and gets no report window with nothing in it.
    func didOpen(_ workspace: LoadedWorkspace, showingStart: Bool = true) {
        if showingStart { showStart(of: workspace) }
        if workspace.tree.spaces.isEmpty {
            let problems = workspace.report.summary.problems
            if problems.errors + problems.warnings > 0 {
                CheckReportWindows.shared.show(workspace, main: self)
            }
        }
        AppActivation.show(window)
        Task {
            await FileNotices.afterOpen(workspace, window: window)
            await recoverDrafts(workspace)
        }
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
                guard show(.document(workspace: workspace.id, path: draft.note), keep: true) else {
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
                case let .fileFailed(failure):
                    // The draft stays unless its text is saved somewhere.
                    switch await FileSaveFlow.resolve(failure, in: workspace, window: window) {
                    case .reapply:
                        _ = await WorkspaceStore.shared.reload(workspace.id)
                        continue
                    case .copied:
                        await DraftWrites.shared.remove(drafts, note: draft.note, generation: DraftGeneration.nextRemoval())
                        return
                    case .written:
                        await DraftWrites.shared.remove(drafts, note: draft.note, generation: DraftGeneration.nextRemoval())
                        _ = await WorkspaceStore.shared.reload(workspace.id)
                        return
                    case .reload:
                        _ = await WorkspaceStore.shared.reload(workspace.id)
                        return
                    case .keepEditing:
                        return
                    }
                case let .saved(path, _, read):
                    // A removal with the next generation: drafts kept after
                    // it, of this path too, are kept as usual.
                    await DraftWrites.shared.remove(drafts, note: draft.note, generation: DraftGeneration.nextRemoval())
                    WorkspaceStore.shared.replace(workspace.id, with: read)
                    show(.document(workspace: workspace.id, path: path), keep: true)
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

    /// Where a workspace starts: its first space's overview, or its empty
    /// state if it has no space.
    private func showStart(of workspace: LoadedWorkspace) {
        if let first = workspace.tree.spaces.first {
            show(.overview(workspace: workspace.id, space: first.folder, locationFile: nil))
        } else {
            showEmptyState(workspace)
        }
    }

    /// Shows a workspace without spaces in place of the tabs, which stay
    /// open, and selects it in the sidebar.
    private func showEmptyState(_ workspace: LoadedWorkspace) {
        let responderGroup = groupIndexOfFirstResponder()
        emptyStateWorkspace = workspace.id
        render(reveal: true)
        // The tab that had the keyboard is off screen now.
        if responderGroup != nil { sidebar.focusTree() }
    }

    /// Ends the empty state of a workspace that has closed or has spaces
    /// now. Returns whether it ended one.
    private func dropStaleEmptyState() -> Bool {
        guard let id = emptyStateWorkspace,
              WorkspaceStore.shared.workspace(id)?.tree.spaces.isEmpty != true else { return false }
        emptyStateWorkspace = nil
        return true
    }

    /// The sidebar's selection follows what is on screen.
    private func revealShown() {
        if let emptyStateWorkspace {
            sidebar.reveal(workspace: emptyStateWorkspace)
        } else if let selected {
            sidebar.reveal(selected.content)
        }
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
        AppActivation.show(window)
        return true
    }

    /// Shows content in a tab: a resource's details, an overview or a
    /// document in the one preview tab, which the next one replaces; with
    /// `keep`, a document in a tab that stays. Returns whether it could be
    /// shown.
    @discardableResult
    func show(_ content: TabContent, keep: Bool = false) -> Bool {
        guard let workspace = WorkspaceStore.shared.workspace(content.workspace) else { return false }
        if let existing = tabs.first(where: { $0.content == content }) {
            if keep { self.keep(existing) }
            select(existing)
            return true
        }
        guard let made = makeTab(content, workspace) else {
            DebugBridge.log("open failed content=\(content)")
            return false
        }
        // A tab that is being edited stays, as a note does: opening
        // something else makes another tab instead of replacing the form.
        let preview = content.isPreviewable && !(keep && content.isDocument)
        if preview, let reused = tabs.first(where: { $0.isPreview && !Self.isEditing($0) && !Self.isDirty($0) }) {
            reused.content = content
            reused.title = made.title
            reused.subtitle = made.subtitle
            reused.place = made.place
            reused.symbol = made.symbol
            reused.controller = made.controller
            reused.edited = false
            wire(reused)
            select(reused, force: true)
        } else {
            made.isPreview = preview
            wire(made)
            addTab(made)
        }
        return true
    }

    /// Whether a document's tab has unsaved changes.
    static func isDirty(_ tab: Tab) -> Bool { (tab.controller as? DocumentTabController)?.isDirty ?? false }

    /// Keeps the preview tab as an ordinary tab. Only a document stays: a
    /// resource's details and an overview never do (ADR 0033, section 2).
    func keep(_ tab: Tab) {
        guard tab.isPreview, tab.content.isDocument else { return }
        tab.isPreview = false
        render()
    }

    /// Lets a note's tab say when editing starts or ends, its text changes,
    /// or the note is gone.
    private func wire(_ tab: Tab) {
        if let object = tab.controller as? ObjectTabController {
            wireObject(tab, object)
            return
        }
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
        // Editing or typing keeps the preview tab.
        if document.editing || document.isDirty { tab.isPreview = false }
        // The kind's symbol stays while editing: the close button shows
        // unsaved changes (Tabs.swift).
        tab.symbol = Format.documentSymbol(document.document.reference.kind)
        updateDocumentEdited()
        render()
    }

    /// The close button's dot: any note, space or resource with changes
    /// that are not saved.
    func updateDocumentEdited() {
        window?.isDocumentEdited = !unsavedTabs().isEmpty || !newForms.isEmpty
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
            // A form keeps the person's changes; its bar shows the state.
            if let object = tab.controller as? ObjectTabController, object.editing {
                object.updateBar()
                continue
            }
            guard let made = makeTab(tab.content, workspace) else {
                close(tab)
                continue
            }
            tab.title = made.title
            tab.subtitle = made.subtitle
        tab.place = made.place
            tab.symbol = made.symbol
            // A view built again has no changes: this clears the edited
            // mark of a form that was just saved or discarded.
            tab.edited = false
            tab.controller = made.controller
            wire(tab)
        }
        updateDocumentEdited()
        sidebar.reload()
        render()
        if emptyStateWorkspace == nil { sidebar.reveal(selected?.content) } else { revealShown() }
    }

    /// Builds one tab's view again from the workspace as it is now, such
    /// as after a form was closed without a save.
    func rebuild(_ tab: Tab) {
        guard let workspace = WorkspaceStore.shared.workspace(tab.content.workspace) else { return }
        guard let made = makeTab(tab.content, workspace) else {
            close(tab)
            return
        }
        tab.title = made.title
        tab.subtitle = made.subtitle
        tab.place = made.place
        tab.symbol = made.symbol
        tab.edited = false
        tab.controller = made.controller
        wire(tab)
        updateDocumentEdited()
        render()
    }

    func actions(for workspace: LoadedWorkspace) -> ViewActions {
        let id = workspace.id
        return ViewActions(
            openDocument: { [weak self] path in self?.show(.document(workspace: id, path: path)) },
            keepDocument: { [weak self] path in self?.show(.document(workspace: id, path: path), keep: true) },
            openResource: { [weak self] file in self?.show(.resource(workspace: id, file: file)) },
            openAccess: { [weak self] file, access, newTab in
                // The workspace as it is now: a save replaces what this view
                // was built from.
                guard let self, let w = WorkspaceStore.shared.workspace(id), let node = w.resourceNode(file) else { return }
                self.openResource(w, node, access: access, newTab: newTab)
            },
            openOverview: { [weak self] space, locationFile in self?.show(.overview(workspace: id, space: space, locationFile: locationFile)) },
            connectResource: { [weak self] file in
                guard let self, let w = WorkspaceStore.shared.workspace(id), let node = w.resourceNode(file) else { return }
                self.openResource(w, node, access: nil)
            },
            showReport: { [weak self] in
                guard let self, let w = WorkspaceStore.shared.workspace(id) else { return }
                CheckReportWindows.shared.show(w, main: self)
            },
            noteLinks: { path in WorkspaceStore.shared.workspace(id)?.core.noteLinks(note: path) ?? [] },
            followLink: { [weak self] link, note, anchor in
                guard let self, let w = WorkspaceStore.shared.workspace(id) else { return }
                self.followLink(link, in: note, workspace: w, anchor: anchor)
            },
            fixOutOfDate: { [weak self] note in
                guard let self, let w = WorkspaceStore.shared.workspace(id) else { return }
                Task { await NoteLinkActions.fixOutOfDate(note: note, in: w, window: self.window) }
            },
            showLinksToFix: { [weak self] in
                guard let self, let w = WorkspaceStore.shared.workspace(id) else { return }
                LinksToFixWindows.shared.show(w, main: self)
            },
            moveNote: { [weak self] note in
                guard let self, let w = WorkspaceStore.shared.workspace(id) else { return }
                Task { await self.moveNote(note, in: w) }
            },
            newResourceUnder: objectRefusal(workspace) != nil ? nil : { [weak self] file in
                guard let self, let w = WorkspaceStore.shared.workspace(id), let node = w.resourceNode(file), let parent = node.id else { return }
                Task { await self.createResource(space: w.core.resource(file: file)?.spaceFolder, parent: parent, in: w) }
            },
            newProcedure: workspace.writing.refusal != nil ? nil : { [weak self] space, file in
                guard let self, let w = WorkspaceStore.shared.workspace(id) else { return }
                Task { await self.createProcedure(space: space, resourceFile: file, in: w) }
            },
            newNote: workspace.writing.refusal != nil ? nil : { [weak self] space, file in
                guard let self, let w = WorkspaceStore.shared.workspace(id) else { return }
                Task { await self.createNote(space: space, resourceFile: file, in: w) }
            },
            newResource: workspace.writing.refusal != nil ? nil : { [weak self] space in
                guard let self, let w = WorkspaceStore.shared.workspace(id) else { return }
                Task { await self.createResource(space: space, in: w) }
            },
            addAccess: workspace.writing.refusal != nil ? nil : { [weak self] file, proto in
                guard let self, let w = WorkspaceStore.shared.workspace(id) else { return }
                Task { await self.addAccessEntry(file: file, proto: proto, in: w) }
            },
            editProcedureDetails: { [weak self] path in
                guard let self, let w = WorkspaceStore.shared.workspace(id) else { return }
                Task { await self.editProcedureDetails(path, in: w) }
            },
            moveProcedure: { [weak self] path in
                guard let self, let w = WorkspaceStore.shared.workspace(id) else { return }
                Task { await self.moveProcedure(path, in: w) }
            },
            deleteProcedure: { [weak self] path in
                guard let self, let w = WorkspaceStore.shared.workspace(id) else { return }
                Task { await self.deleteProcedure(path, in: w) }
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
            let defaults: [ProtocolDefault]
            if let locationFile {
                defaults = (try? core.editLocation(file: locationFile).form.defaults) ?? []
            } else {
                defaults = (try? core.editSpace(space: space).form.defaults) ?? []
            }
            let routeName = ObjectTabController.routeNames(core, space: space)
            let table = OverviewTable(workspaceID: workspace.id, workspaceDataID: workspace.dataID,
                                      resources: OverviewTable.build(workspace, space: space, locationFile: locationFile),
                                      open: actions.openResource, connect: actions.connectResource)
            let view = OverviewView(overview: overview, actions: actions, table: table,
                                    defaults: DefaultsRow.rows(defaults, routeName: routeName)) {
                core.overview(space: space, locationFile: locationFile, eventLimit: 10_000)?.events ?? []
            }
            let title = D(overview.location?.name ?? overview.name)
            let subtitle = overview.location == nil ? workspace.name : "\(workspace.name) › \(D(overview.name))"
            let host = Self.tabHost(view)
            // A space's or a location's overview can be edited as that object
            // (ADR 0023).
            let controller = ObjectTabController(object: locationFile.map { .location(file: $0) } ?? .space(folder: space),
                                                 workspaceID: workspace.id, reading: host)
            let place = overview.location == nil ? D(overview.name) : "\(D(overview.name)) › \(D(overview.location?.name ?? ""))"
            return Tab(content: content, title: title, subtitle: subtitle, place: place,
                       symbol: overview.location == nil ? "square.3.layers.3d" : "building.2",
                       controller: controller)
        case let .resource(_, file):
            guard let details = core.resource(file: file) else { return nil }
            let spaceName = workspace.spaceName(details.spaceFolder)
            let node = workspace.resourceNode(file)
            let children = node.flatMap { n in workspace.space(details.spaceFolder).map { ResourceTree.children(of: n, in: $0) } } ?? []
            let resourceID = node?.id
            let view = ResourceView(details: details, actions: actions, children: children,
                                    canHaveChildren: resourceID != nil, notes: NoteMention.naming(id: resourceID, in: core),
                                    workspaceID: workspace.id, resourceID: resourceID, sessions: openSessions,
                                    childSymbol: { Format.resourceSymbol($0, in: workspace) },
                                    chooseEntry: { entries in
                                        guard let w = WorkspaceStore.shared.workspace(workspace.id) else { return nil }
                                        return await SessionOpening.entryToOpen(w, resourceID: resourceID, entries: entries, log: false)
                                    })
            let controller = ObjectTabController(object: .resource(file: file), workspaceID: workspace.id,
                                                 reading: Self.tabHost(view))
            // The window's subtitle is the one place that says where it is:
            // workspace, space and location.
            var place = "\(workspace.name) › \(spaceName)"
            var short = spaceName
            if case let .resolved(_, location, _, _) = details.inheritance, let location {
                place += " › " + D(location.name ?? location.id)
                short += " › " + D(location.name ?? location.id)
            }
            return Tab(content: content, title: D(details.name), subtitle: place, place: short,
                       symbol: node.map { Format.resourceSymbol($0, in: workspace) } ?? Format.resourceSymbol(category: nil, type: nil),
                       controller: controller)
        case let .document(_, path):
            guard let document = core.document(path: path) else { return nil }
            let place = document.reference.space.map { workspace.spaceName($0) } ?? L("Shared procedures")
            return Tab(content: content, title: D(document.reference.title), subtitle: "\(workspace.name) › \(place)", place: place,
                       symbol: Format.documentSymbol(document.reference.kind),
                       controller: DocumentTabController(document: document, workspaceID: workspace.id, actions: actions))
        case .session:
            // Sessions are made by openAccess (SessionOpening.swift).
            return nil
        }
    }

    /// Hosts a tab's SwiftUI view. It takes the size of the tab and never
    /// sets it: by default short content limited the tab's height, and the
    /// bar above it took the rest (issue #66).
    private static func tabHost(_ view: some View) -> NSViewController {
        let host = NSHostingController(rootView: view)
        host.sizingOptions = []
        return host
    }

    /// Adds a tab at the end of the focused group and selects it, such as
    /// an SSH session made elsewhere.
    func addTab(_ tab: Tab) {
        tabByID[tab.id] = tab
        let responderGroup = groupIndexOfFirstResponder()
        emptyStateWorkspace = nil
        layout.add(tab.id)
        render(reveal: true)
        followFocus(from: responderGroup)
        logSelected()
    }

    /// Redraws the tab bars after a tab's title or symbol changed.
    func tabChanged() {
        render()
    }

    func tab(withID id: UUID) -> Tab? { tabByID[id] }

    // MARK: Tabs

    /// Selects a tab in whichever group it is, and gives that group focus.
    func select(_ tab: Tab, force: Bool = false) {
        guard tabByID[tab.id] != nil else { return }
        // Leaving an empty state shows the tab again, also the active one.
        let changed = selected !== tab
        let responderGroup = groupIndexOfFirstResponder()
        emptyStateWorkspace = nil
        layout.select(tab.id)
        render(reveal: changed || force)
        followFocus(from: responderGroup)
        if changed || force { logSelected() }
    }

    func close(_ tab: Tab) {
        guard tabByID[tab.id] != nil else { return }
        (tab.controller as? DocumentTabController)?.closing()
        let wasActive = selected === tab
        let responderGroup = groupIndexOfFirstResponder()
        layout.remove(tab.id)
        tabByID[tab.id] = nil
        (tab.controller as? SSHTabController)?.tabClosed()
        (tab.controller as? WebTabController)?.tabClosed()
        (tab.controller as? RDPTabController)?.tabClosed()
        tab.controller.view.removeFromSuperview()
        window?.isDocumentEdited = !unsavedTabs().isEmpty
        // Closing the last tab of a workspace without spaces, such as the
        // form of its first space, leads back to its empty state.
        // An empty state already on screen stays.
        let leftEmpty = emptyStateWorkspace == nil && layout.isEmpty
            && WorkspaceStore.shared.workspace(tab.content.workspace)?.tree.spaces.isEmpty == true
        if leftEmpty { emptyStateWorkspace = tab.content.workspace }
        render(reveal: wasActive || leftEmpty)
        followFocus(from: responderGroup)
        if wasActive, selected != nil { logSelected() }
    }

    private func logSelected() {
        guard let tab = selected else { return }
        DebugBridge.log("tab selected kind=\(tab.content.kindName) title=\(tab.title.debugDescription) group=\(layout.focused + 1)/\(layout.groups.count)")
    }

    // MARK: Tab groups

    /// Draws the groups from `layout`: one view per group, left to right,
    /// each with its tabs and its selected tab's view. New or closed groups
    /// share the width equally. `reveal`: the tree follows the active tab.
    private func render(reveal: Bool = false) {
        rendering = true
        defer { rendering = false }
        let ended = dropStaleEmptyState()
        var structural = false
        let ids = Set(layout.groups.map(\.id))
        for (id, view) in groupViews where !ids.contains(id) {
            sessionSplit.removeArrangedSubview(view)
            view.removeFromSuperview()
            groupViews[id] = nil
            structural = true
        }
        for (index, group) in layout.groups.enumerated() {
            let view = groupViews[group.id] ?? {
                let made = TabGroupView(groupID: group.id)
                made.host = self
                groupViews[group.id] = made
                return made
            }()
            if index >= sessionSplit.arrangedSubviews.count || sessionSplit.arrangedSubviews[index] !== view {
                if view.superview != nil {
                    sessionSplit.removeArrangedSubview(view)
                    view.removeFromSuperview()
                }
                sessionSplit.insertArrangedSubview(view, at: index)
                structural = true
            }
        }
        qualifySharedTitles()
        for tab in tabs { tab.colour = colour(of: tab.content)?.system }
        for (index, group) in layout.groups.enumerated() {
            // Under an empty state no tab is selected and none has its view
            // in the window, so the keyboard cannot reach a hidden session.
            let shown = emptyStateWorkspace == nil ? group.selected.flatMap { tabByID[$0] } : nil
            groupViews[group.id]?.show(tabs: group.tabs.compactMap { tabByID[$0] }, selected: shown,
                                       focused: index == layout.focused, index: index, of: layout.groups.count)
        }
        if structural { shareWidth() }
        updatePlaceholder()
        rememberTabs()
        openSessions.update(tabs.compactMap { tab in
            guard case let .session(workspace, file, access) = tab.content, SessionOpening.isConnected(tab.controller) else { return nil }
            return (workspace, file, access)
        })
        if reveal || ended { revealShown() }
        updateTitle()
        updateCheckButton()
    }

    /// The colour of what a tab shows: a resource's (also for its
    /// sessions), a location's or a space's. A document has none.
    private func colour(of content: TabContent) -> Colour? {
        guard let workspace = WorkspaceStore.shared.workspace(content.workspace) else { return nil }
        switch content {
        case let .overview(_, space, locationFile):
            let location = locationFile.flatMap { workspace.locationNode($0)?.location.colour }
            return location ?? workspace.space(space)?.colour
        case let .resource(_, file), let .session(_, file, _): return workspace.resourceNode(file)?.colour
        case .document: return nil
        }
    }

    /// Tabs whose titles are the same, such as the resource router01 and
    /// the note router01, say what each is in the tab bar (HIG, Tab bars:
    /// a tab's title says what it shows). Sessions to the same resource
    /// say the access entry.
    private func qualifySharedTitles() {
        let all = tabs
        let counts = Dictionary(all.map { ($0.title, 1) }, uniquingKeysWith: +)
        for tab in all {
            tab.qualifier = counts[tab.title, default: 0] > 1 ? Self.kindName(tab) : nil
        }
    }

    /// What a tab shows, in a word or two: "Note", "Resource", or a session's
    /// access entry (the last part of its subtitle).
    static func kindName(_ tab: Tab) -> String {
        switch tab.content {
        case let .overview(_, _, locationFile): locationFile == nil ? L("Space") : L("Location")
        case .resource: L("Resource")
        case let .document(_, path): path.contains("/procedures/") || path.hasPrefix("procedures/") ? L("Procedure") : L("Note")
        case .session: tab.subtitle.components(separatedBy: " › ").last ?? LS("Session")
        }
    }

    /// Gives every group the same width.
    private func shareWidth() {
        sessionSplit.layoutSubtreeIfNeeded()
        let count = sessionSplit.arrangedSubviews.count
        // Hidden behind the welcome view, or not laid out yet: nothing to share.
        guard count > 1, sessionSplit.bounds.width > 0 else { return }
        let thickness = sessionSplit.dividerThickness
        let width = (sessionSplit.bounds.width - thickness * CGFloat(count - 1)) / CGFloat(count)
        for i in 0..<(count - 1) {
            sessionSplit.setPosition(width * CGFloat(i + 1) + thickness * CGFloat(i), ofDividerAt: i)
        }
    }

    private var focusedGroupView: TabGroupView? { groupViews[layout.groups[layout.focused].id] }

    /// The group that holds the keyboard focus, if one does.
    private func groupIndexOfFirstResponder() -> Int? {
        guard let view = window?.firstResponder as? NSView else { return nil }
        return layout.groups.firstIndex { group in groupViews[group.id].map { view.isDescendant(of: $0) } ?? false }
    }

    /// When the keyboard was in a tab group and focus moved to another
    /// group, the keyboard goes with it, so typing reaches the tab that
    /// shows the accent colour. Focus in the sidebar stays there.
    private func followFocus(from responderGroup: Int?) {
        guard let responderGroup, responderGroup != layout.focused || groupIndexOfFirstResponder() == nil else { return }
        if let view = focusedGroupView?.keyView() { window?.makeFirstResponder(view) }
    }

    private func firstResponderChanged() {
        guard !rendering, let g = groupIndexOfFirstResponder(), g != layout.focused else { return }
        layout.focus(g)
        render(reveal: true)
    }

    private func mouseWentDown(_ event: NSEvent) {
        guard event.window === window, !sessionSplit.isHidden else { return }
        let p = sessionSplit.convert(event.locationInWindow, from: nil)
        guard sessionSplit.bounds.contains(p),
              let g = layout.groups.firstIndex(where: { groupViews[$0.id]?.frame.contains(p) ?? false }),
              g != layout.focused else { return }
        layout.focus(g)
        render(reveal: true)
    }

    /// After a tab moved between groups: draw, and let the keyboard follow
    /// the tab when it was in the session area.
    private func moved(_ tab: Tab, responderGroup: Int?) {
        // A tab dragged from under an empty state is shown where it lands.
        emptyStateWorkspace = nil
        render(reveal: true)
        if responderGroup != nil, let view = focusedGroupView?.keyView() { window?.makeFirstResponder(view) }
        DebugBridge.log("tab moved title=\(tab.title.debugDescription) groups=\(layout.groups.map(\.tabs.count)) focused=\(layout.focused + 1)")
    }

    @objc func moveTabToNewGroup(_ sender: Any?) {
        guard let tab = selected, layout.canMoveToNewGroup(tab.id) else { return }
        let responderGroup = groupIndexOfFirstResponder()
        layout.moveToNewGroup(tab.id)
        moved(tab, responderGroup: responderGroup)
    }

    @objc func moveTabToNextGroup(_ sender: Any?) { moveTab(by: 1) }
    @objc func moveTabToPreviousGroup(_ sender: Any?) { moveTab(by: -1) }

    private func moveTab(by step: Int) {
        guard let tab = selected, layout.canMoveToNeighbour(tab.id, by: step) else { return }
        let responderGroup = groupIndexOfFirstResponder()
        layout.moveToNeighbour(tab.id, by: step)
        moved(tab, responderGroup: responderGroup)
    }

    @objc func focusNextTabGroup(_ sender: Any?) { focusGroup(by: 1) }
    @objc func focusPreviousTabGroup(_ sender: Any?) { focusGroup(by: -1) }

    private func focusGroup(by step: Int) {
        guard layout.groups.count > 1 else { return }
        layout.focusNeighbour(by: step)
        render(reveal: true)
        if let view = focusedGroupView?.keyView() { window?.makeFirstResponder(view) }
        logSelected()
    }

    /// The tab's context menu: the group commands that apply to it.
    func moveItems(for tab: Tab) -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        if layout.canMoveToNewGroup(tab.id) {
            items.append(ClosureMenuItem(title: L("Move Tab to New Group")) { [weak self] in
                guard let self else { return }
                self.select(tab)
                self.moveTabToNewGroup(nil)
            })
        }
        for (step, title) in [(-1, L("Move Tab to Previous Group")), (1, L("Move Tab to Next Group"))]
            where layout.groups.count > 1 && layout.canMoveToNeighbour(tab.id, by: step) {
            items.append(ClosureMenuItem(title: title) { [weak self] in
                guard let self else { return }
                self.select(tab)
                self.moveTab(by: step)
            })
        }
        return items
    }

    func canDrop(_ tab: Tab, on target: TabDropTarget, in group: Int) -> Bool {
        guard let from = layout.group(of: tab.id), layout.groups.indices.contains(group) else { return false }
        switch target {
        case let .split(side): return layout.canSplit(tab.id, side: side, of: group)
        case let .group(position):
            guard from == group else { return true }
            // In its own group, only a place in the bar changes anything.
            return position != nil && layout.groups[group].tabs.count > 1
        }
    }

    func drop(_ tab: Tab, on target: TabDropTarget, in group: Int) {
        guard canDrop(tab, on: target, in: group) else { return }
        let responderGroup = groupIndexOfFirstResponder()
        switch target {
        case let .split(side): layout.split(tab.id, side: side, of: group)
        case let .group(position): layout.move(tab.id, toGroup: group, at: position)
        }
        moved(tab, responderGroup: responderGroup)
    }

    #if DEBUG
    /// The groups for the Debug bridge: `count=2 focused=1 [kind:title*, …] | […]`,
    /// with `*` on each group's selected tab.
    var debugGroups: String {
        let groups = layout.groups.map { group in
            "[" + group.tabs.compactMap { id in
                tabByID[id].map { "\($0.content.kindName):\($0.title)" + (group.selected == id ? "*" : "") }
            }.joined(separator: ", ") + "]"
        }
        return "count=\(layout.groups.count) focused=\(layout.focused + 1) \(groups.joined(separator: " | "))"
    }

    /// Selects a tab by its group and place, from 0. Returns false if there is none.
    func debugSelect(group: Int, tab: Int) -> Bool {
        guard layout.groups.indices.contains(group), layout.groups[group].tabs.indices.contains(tab),
              let found = tabByID[layout.groups[group].tabs[tab]] else { return false }
        select(found)
        return true
    }

    /// Drops the active tab on a group, as a drag that ends there. Returns
    /// whether it was taken, or nil for an unknown place.
    func debugDrop(group: Int, where place: String) -> Bool? {
        guard let tab = selected else { return false }
        let target: TabDropTarget
        switch place {
        case "leading": target = .split(.leading)
        case "trailing": target = .split(.trailing)
        case "center": target = .group(position: nil)
        default:
            guard place.hasPrefix("bar:"), let n = Int(place.dropFirst(4)), n >= 1 else { return nil }
            target = .group(position: n - 1)
        }
        guard canDrop(tab, on: target, in: group) else { return false }
        drop(tab, on: target, in: group)
        return true
    }
    #endif

    // MARK: Split view

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposed: CGFloat, ofSubviewAt index: Int) -> CGFloat {
        guard splitView === sessionSplit, splitView.arrangedSubviews.indices.contains(index) else { return proposed }
        return max(proposed, splitView.arrangedSubviews[index].frame.minX + Self.minimumGroupWidth)
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposed: CGFloat, ofSubviewAt index: Int) -> CGFloat {
        guard splitView === sessionSplit, splitView.arrangedSubviews.indices.contains(index + 1) else { return proposed }
        return min(proposed, splitView.arrangedSubviews[index + 1].frame.maxX - Self.minimumGroupWidth - splitView.dividerThickness)
    }

    private func updateTitle() {
        // The space and location, not the name: the tab has that, and the
        // breadcrumb is gone (ADR 0033, section 3; HIG, Toolbars: the window
        // title can be omitted when content supplies context). With several
        // workspaces open, the subtitle says which one.
        window?.title = selected?.place ?? L("Leyline")
        var subtitle = ""
        if let selected, WorkspaceStore.shared.workspaces.count > 1 {
            subtitle = WorkspaceStore.shared.workspace(selected.content.workspace)?.name ?? ""
        }
        if selected?.edited == true { subtitle = subtitle.isEmpty ? LN("Edited") : LNf("%@ — Edited", subtitle) }
        window?.subtitle = subtitle
    }

    // MARK: Unsaved changes

    /// The note's tab, if the selected tab is one.
    var selectedDocument: DocumentTabController? { selected?.controller as? DocumentTabController }

    /// Tabs with changes that are not saved, of one workspace or of all.
    func unsavedTabs(in workspace: UUID? = nil) -> [Tab] {
        tabs.filter { tab in
            ((tab.controller as? DocumentTabController)?.isDirty == true || (tab.controller as? ObjectTabController)?.isDirty == true)
                && (workspace == nil || tab.content.workspace == workspace)
        }
    }

    /// Session tabs with a running SSH or RDP session, of one workspace or
    /// of all.
    func runningSessions(in workspace: UUID? = nil) -> [any RunningSessionTab] {
        tabs.compactMap { tab in
            guard let session = tab.controller as? any RunningSessionTab, session.sessionIsRunning,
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
        if sessions.count == 1, let tab = tabs.first(where: { $0.controller === sessions[0] as AnyObject }) { select(tab) }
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
        if let session = tab.controller as? RDPTabController {
            select(tab)
            return await session.mayClose()
        }
        if let object = tab.controller as? ObjectTabController {
            guard object.isDirty || object.saving else { return true }
            select(tab)
            return await object.mayClose()
        }
        guard let document = tab.controller as? DocumentTabController, document.isDirty else { return true }
        select(tab)
        return await document.mayClose()
    }

    /// Asks about every tab with unsaved changes, as the system does when an
    /// app with several documents quits. Returns whether to go on.
    func reviewUnsaved(in workspace: UUID? = nil) async -> Bool {
        let unsaved = unsavedTabs(in: workspace)
        let forms = newForms.filter { workspace == nil || $0.workspaceID == workspace }
        guard !unsaved.isEmpty || !forms.isEmpty else { return true }
        if unsaved.count > 1 {
            let alert = NSAlert()
            alert.messageText = unsaved.allSatisfy({ $0.controller is DocumentTabController })
                ? LNf("You have unsaved changes in %lld notes.", Int64(unsaved.count))
                : LOf("You have unsaved changes in %lld tabs.", Int64(unsaved.count))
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
        // A new object's form is open in its sheet.
        for form in forms where form.isDirty || form.saving {
            guard await form.mayClose() else { return false }
        }
        return true
    }

    // MARK: Commands

    @objc func closeTab(_ sender: Any?) {
        if let selected { requestClose(selected) }
    }

    @objc func editNote(_ sender: Any?) { selectedDocument?.beginEditing() }
    @objc func saveNote(_ sender: Any?) {
        if let object = selectedObject, object.editing { object.saveObject(sender) } else { selectedDocument?.saveNote(sender) }
    }

    @objc func cancelNoteEditing(_ sender: Any?) {
        if let object = selectedObject, object.editing { object.cancelEditing(sender) } else { selectedDocument?.cancelEditing(sender) }
    }
    @objc func moveNoteToTrash(_ sender: Any?) { selectedDocument?.moveToTrash(sender) }
    @objc func newNote(_ sender: Any?) { Task { await createNote() } }
    @objc func moveNoteCommand(_ sender: Any?) { selectedDocument?.moveNote(sender) }
    @objc func insertLink(_ sender: Any?) { selectedDocument?.insertLink(sender) }
    @objc func showLinksToFixCommand(_ sender: Any?) {
        if let w = currentWorkspace { LinksToFixWindows.shared.show(w, main: self) }
    }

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
    /// `space` presets the space (a space's page or row); `resourceFile`
    /// is a resource's page, whose note starts with a link to it, so that
    /// its page lists the note.
    func createNote(title presetTitle: String? = nil, space presetSpace: String? = nil, resourceFile: String? = nil, in given: LoadedWorkspace? = nil) async {
        guard let workspace = given ?? currentWorkspace, workspace.writing.refusal == nil, !workspace.tree.spaces.isEmpty else { return }
        let spaces = workspace.tree.spaces
        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        for space in spaces { popup.addItem(withTitle: D(space.name)) }
        let preset = resourceFile.flatMap { workspace.core.resource(file: $0)?.spaceFolder } ?? presetSpace
        if let current = preset ?? currentSpace(workspace), let index = spaces.firstIndex(where: { $0.folder == current }) {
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
        alert.informativeText = LNf("The note is saved in the space at once. %@", NoteText.audience(workspace))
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
        var text = "# \(title)\n\n"
        // From a resource's page: the note names it from its first line.
        if let resourceFile, let node = workspace.resourceNode(resourceFile), let id = node.id,
           let link = LinkInsertion.markdown(.resource(id: id, name: node.name), from: path, selection: "", destination: { id, access in
               workspace.core.linkToObject(from: path, id: id, access: access)
           }) {
            text += link + "\n\n"
        }
        var accept = false
        while true {
            switch await NoteWrites.shared.save(workspace.core, path: path, text: text, base: nil, accept: accept) {
            case let .fileFailed(failure):
                // A new note holds only its title: reapplying opens the
                // file again and creates it there.
                switch await FileSaveFlow.resolve(failure, in: workspace, window: window) {
                case .reapply:
                    _ = await WorkspaceStore.shared.reload(workspace.id)
                    continue
                case .reload, .written:
                    _ = await WorkspaceStore.shared.reload(workspace.id)
                    return
                case .copied, .keepEditing:
                    return
                }
            case let .saved(path, _, read):
                WorkspaceStore.shared.replace(workspace.id, with: read)
                show(.document(workspace: workspace.id, path: path), keep: true)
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

    /// Show Next and Previous Tab move within the focused group.
    private var focusedTabs: [Tab] { layout.groups[layout.focused].tabs.compactMap { tabByID[$0] } }

    private func step(_ d: Int) {
        let tabs = focusedTabs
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
        if let w = currentWorkspace { close(workspace: w) }
    }

    /// File › Close Workspace, and the same command in a workspace row's
    /// context menu, which names its own workspace.
    func close(workspace w: LoadedWorkspace) {
        Task { await closeNow(workspace: w) }
    }

    /// Closes a workspace after the review of unsaved text and running
    /// sessions. `false` when the person kept it open.
    @discardableResult
    func closeNow(workspace w: LoadedWorkspace) async -> Bool {
        guard await reviewBeforeClosing(in: w.id) else { return false }
        CheckReportWindows.shared.close(w.id)
        LinksToFixWindows.shared.close(w.id)
        GitWindows.shared.close(w.id)
        WorkspaceStore.shared.close(w.id)
        // If that left nothing on screen, the next workspace shows.
        if layout.isEmpty, emptyStateWorkspace == nil, let next = currentWorkspace { showStart(of: next) }
        return true
    }

    @objc func openQuickly(_ sender: Any?) { OpenQuickly.shared.toggle() }

    /// Open Quickly in the toolbar is dimmed with nothing to search, as its
    /// menu item is.
    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        switch item.action {
        case #selector(connectSelection(_:)): canConnectSelection
        case #selector(filterSidebar(_:)): !WorkspaceStore.shared.workspaces.isEmpty
        default: true
        }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(toggleSidebarPanel(_:)):
            item.title = sidebarItem.isCollapsed ? L("Show Sidebar") : L("Hide Sidebar")
            return true
        case #selector(closeTab(_:)): return selected != nil
        case #selector(newNote(_:)):
            return currentWorkspace.map { $0.writing.refusal == nil && !$0.tree.spaces.isEmpty } ?? false
        case #selector(editNote(_:)):
            // The same command edits a procedure's text (issue #98).
            item.title = selectedDocument?.isProcedure == true ? LP("Edit Procedure") : LN("Edit Note")
            return selectedDocument.map { $0.document.editable && !$0.editing } ?? false
        case #selector(newProcedure(_:)):
            return currentWorkspace.map { $0.writing.refusal == nil } ?? false
        case #selector(editProcedureDetails(_:)):
            return selectedDocument?.canEditDetails ?? false
        case #selector(moveNoteToTrash(_:)):
            // A `.leyline` file has no Trash: the same command deletes the
            // note for good, after a confirmation that says so (ADR 0015).
            let inFile = selectedDocument.flatMap { WorkspaceStore.shared.workspace($0.workspaceID) }?.isFile ?? false
            let procedure = selectedDocument?.isProcedure == true
            item.title = inFile ? (procedure ? LP("Delete Procedure…") : LF("Delete Note…")) : LN("Move to Trash")
            return selectedDocument?.canMoveToTrash ?? false
        case #selector(insertLink(_:)):
            return selectedDocument?.canInsertLink ?? false
        case #selector(moveNoteCommand(_:)):
            // A dimmed item says why in its tooltip (HIG, Menus).
            let inFile = selectedDocument.flatMap { WorkspaceStore.shared.workspace($0.workspaceID) }?.isFile ?? false
            item.toolTip = inFile ? NoteText.refusal(.archive) : nil
            return selectedDocument?.canMove ?? false
        case #selector(showLinksToFixCommand(_:)):
            return currentWorkspace != nil
        case #selector(saveNote(_:)), #selector(cancelNoteEditing(_:)):
            return selectedDocument?.editing ?? selectedObject?.editing ?? false
        case #selector(newSpace(_:)), #selector(newResource(_:)), #selector(newLocation(_:)), #selector(editObjectCommand(_:)), #selector(deleteObject(_:)):
            return validateObjectItem(item)
        case #selector(selectNextTab(_:)), #selector(selectPreviousTab(_:)): return selected != nil && focusedTabs.count > 1
        case #selector(moveTabToNewGroup(_:)): return selected.map { layout.canMoveToNewGroup($0.id) } ?? false
        case #selector(moveTabToNextGroup(_:)): return selected.map { layout.canMoveToNeighbour($0.id, by: 1) } ?? false
        case #selector(moveTabToPreviousGroup(_:)): return selected.map { layout.canMoveToNeighbour($0.id, by: -1) } ?? false
        case #selector(focusNextTabGroup(_:)), #selector(focusPreviousTabGroup(_:)): return selected != nil && layout.groups.count > 1
        case #selector(showCheckReport(_:)), #selector(closeWorkspace(_:)): return currentWorkspace != nil
        case #selector(showGit(_:)), #selector(gitCommit(_:)), #selector(gitFetch(_:)), #selector(gitPull(_:)), #selector(gitPush(_:)):
            return validateGitItem(item)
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
            checkItem?.isHidden = true
            return
        }
        let counts = w.report.summary.problems
        // Shown only when there are problems (ADR 0033, section 6; HIG,
        // Feedback: status is usually passive and available in context).
        let any = counts.errors + counts.warnings > 0
        checkButton.isHidden = !any
        checkItem?.isHidden = !any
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

    /// Connect, New and Search, and the check status where there are
    /// problems (ADR 0033, section 6; HIG, Toolbars: prioritise the
    /// commands for the main tasks).
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, .connect, .newObject, .flexibleSpace, .checkReport, .search]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch id {
        case .connect:
            let item = NSToolbarItem(itemIdentifier: id)
            item.label = L("Connect")
            item.paletteLabel = L("Connect")
            item.toolTip = L("Connect the selected resource")
            item.image = NSImage(systemSymbolName: "bolt.horizontal", accessibilityDescription: L("Connect"))
            item.action = #selector(connectSelection(_:))
            item.target = self
            item.isBordered = true
            return item
        case .newObject:
            let item = NSMenuToolbarItem(itemIdentifier: id)
            item.label = L("New")
            item.paletteLabel = L("New")
            item.toolTip = L("Add a resource, note, procedure, location or space")
            item.image = NSImage(systemSymbolName: "plus", accessibilityDescription: L("New"))
            item.showsIndicator = false
            let menu = NSMenu(title: L("New"))
            for (title, action, id) in [
                (LO("New Resource…"), #selector(newResource(_:)), "toolbar.newResource"),
                (LN("New Note…"), #selector(newNote(_:)), "toolbar.newNote"),
                (LP("New Procedure…"), #selector(newProcedure(_:)), "toolbar.newProcedure"),
                (LO("New Location…"), #selector(newLocation(_:)), "toolbar.newLocation"),
                (LO("New Space…"), #selector(newSpace(_:)), "toolbar.newSpace"),
            ] {
                let entry = NSMenuItem(title: title, action: action, keyEquivalent: "")
                entry.target = self
                entry.setAccessibilityIdentifier(id)
                menu.addItem(entry)
            }
            item.menu = menu
            return item
        case .search:
            let item = NSToolbarItem(itemIdentifier: id)
            item.label = L("Search")
            item.paletteLabel = L("Search")
            item.toolTip = L("Filter the sidebar by name, address, platform or id (⌥⌘F)")
            item.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: L("Search"))
            item.action = #selector(filterSidebar(_:))
            item.target = self
            item.isBordered = true
            return item
        case .checkReport:
            let item = NSToolbarItem(itemIdentifier: id)
            checkButton.bezelStyle = .toolbar
            checkButton.imagePosition = .imageLeading
            checkButton.target = self
            checkButton.action = #selector(showCheckReport(_:))
            checkButton.setAccessibilityIdentifier("toolbar.check")
            item.view = checkButton
            item.label = L("Check Report")
            item.paletteLabel = L("Check Report")
            checkItem = item
            updateCheckButton()
            return item
        default:
            return nil
        }
    }

    /// Connect in the toolbar: the selected resource, as Return in the
    /// sidebar does, or the resource of the selected session.
    @objc func connectSelection(_ sender: Any?) {
        if let (workspace, node) = sidebar.selectedResource {
            openResource(workspace, node, access: nil)
            return
        }
        switch selected?.content {
        case let .resource(id, file)?, let .session(id, file, _)?:
            if let workspace = WorkspaceStore.shared.workspace(id), let node = workspace.resourceNode(file) {
                openResource(workspace, node, access: nil)
            }
        default: break
        }
    }

    /// Whether Connect has a resource to act on.
    var canConnectSelection: Bool {
        if sidebar.selectedResource != nil { return true }
        switch selected?.content {
        case .resource?, .session?: return true
        default: return false
        }
    }
}

/// Shown for a workspace that has no spaces.
struct NoSpacesView: View {
    let name: String
    let problems: ProblemCounts
    /// Whether spaces can be added here; a new workspace can.
    var canAdd = false

    var body: some View {
        ContentUnavailableView {
            Label(Lf("%@ has no spaces", name), systemImage: "square.3.layers.3d")
        } description: {
            Text(problems.errors + problems.warnings > 0
                ? Lf("The check found %@. The check report lists them.", Format.counts(problems))
                : canAdd
                ? L("A space is a separate area, such as a lab, a site or an organisation. Add one to hold its resources, notes and procedures.")
                : L("A space is a folder in spaces/ with a space.yml file."))
        } actions: {
            if canAdd {
                // To the window's controller itself: the window need not be key.
                Button(LO("New Space…")) {
                    NSApp.sendAction(#selector(MainWindowController.newSpace(_:)), to: (NSApp.delegate as? AppDelegate)?.main, from: nil)
                }
                    .accessibilityIdentifier("workspace.newSpace")
            }
        }
        // A container of its own, so the button keeps its identifier.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workspace.noSpaces")
    }
}

/// Shown when no workspace is open: make one, open one, or open the
/// example's copy.
struct WelcomeView: View {
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "tray.full").font(.system(size: 44)).foregroundStyle(.secondary).accessibilityHidden(true)
            Text(L("No workspace is open")).font(.title2)
            Text(L("Open a workspace folder to browse its spaces, resources, notes and procedures, and to edit its spaces, resources and notes."))
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 420)
                .fixedSize(horizontal: false, vertical: true)
            // Open Workspace… is the default button and comes first; New
            // Workspace… is the second (the user's decision in issue #75).
            // The default is prominent also while the window is not key, so
            // the two never look equal (HIG, Buttons: make the preferred
            // choice the default and give it the most visual weight).
            HStack(spacing: 12) {
                Button(L("Open Workspace…")) { NSApp.sendAction(#selector(AppDelegate.openWorkspace(_:)), to: nil, from: nil) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("welcome.open")
                Button(L("New Workspace…")) { NSApp.sendAction(#selector(AppDelegate.newWorkspace(_:)), to: nil, from: nil) }
                    .accessibilityIdentifier("welcome.new")
            }
            .controlSize(.large)
            if WorkspaceStore.exampleURL != nil {
                // A smaller, quieter way in: it is made-up data, not a workspace of the person's.
                VStack(spacing: 4) {
                    Button(L("Open Example Workspace")) { NSApp.sendAction(#selector(AppDelegate.openExampleWorkspace(_:)), to: nil, from: nil) }
                        .buttonStyle(.link)
                        .accessibilityIdentifier("welcome.example")
                    Text(L("The example is made-up data that comes with Leyline."))
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(.top, 6)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // A container of its own, so the buttons keep their identifiers
        // instead of all taking this one.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("welcome")
    }
}
