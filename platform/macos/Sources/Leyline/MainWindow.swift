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
        tabBar.onClose = { [weak self] tab in self?.close(tab) }

        sidebar.onSelect = { [weak self] content in self?.show(content) }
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
            tabs.append(made)
            select(made)
        }
        return true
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
                       controller: ReadingViewController(document: document, actions: actions))
        }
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
        tabs.remove(at: index)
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
        window?.subtitle = selected?.subtitle ?? ""
    }

    // MARK: Commands

    @objc func closeTab(_ sender: Any?) {
        if let selected { close(selected) }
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
        CheckReportWindows.shared.close(w.id)
        WorkspaceStore.shared.close(w.id)
    }

    @objc func openQuickly(_ sender: Any?) { OpenQuickly.shared.toggle() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(toggleSidebarPanel(_:)):
            item.title = sidebarItem.isCollapsed ? L("Show Sidebar") : L("Hide Sidebar")
            return true
        case #selector(closeTab(_:)): return selected != nil
        case #selector(selectNextTab(_:)), #selector(selectPreviousTab(_:)): return tabs.count > 1
        case #selector(showCheckReport(_:)), #selector(closeWorkspace(_:)): return currentWorkspace != nil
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
            Text(L("Open a workspace folder to browse its spaces, resources, notes and procedures. Leyline only reads it."))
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
