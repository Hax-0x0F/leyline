import AppKit
import SwiftUI

extension NSToolbarItem.Identifier {
    static let openQuickly = Self("openQuickly")
    static let splitRight = Self("splitRight")
    static let readingLayout = Self("readingLayout")
    static let askClaude = Self("askClaude")
}

@MainActor
final class MainWindowController: SessionWindowController, NSToolbarDelegate {
    let split = NSSplitViewController()
    let sidebar = SidebarViewController()
    let rightPanel = RightPanelViewController()
    private var sidebarItem: NSSplitViewItem!
    private var inspectorItem: NSSplitViewItem!
    private var readingLayoutSaved: (sidebar: Bool, inspector: Bool)?

    init() {
        let w = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        w.isReleasedWhenClosed = false
        w.tabbingMode = .disallowed
        w.collectionBehavior.insert(.fullScreenPrimary)
        w.minSize = NSSize(width: 760, height: 480)
        w.toolbarStyle = .unified
        super.init(window: w)
        w.delegate = self

        sidebar.main = self
        sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        sidebarItem.minimumThickness = 200
        sidebarItem.maximumThickness = 420
        sidebarItem.canCollapse = true
        let areaItem = NSSplitViewItem(viewController: area)
        areaItem.minimumThickness = SessionAreaViewController.minPaneWidth
        inspectorItem = NSSplitViewItem(inspectorWithViewController: rightPanel)
        inspectorItem.minimumThickness = 250
        inspectorItem.maximumThickness = 440
        inspectorItem.canCollapse = true
        inspectorItem.isCollapsed = true  // hidden by default
        split.splitViewItems = [sidebarItem, areaItem, inspectorItem]
        split.splitView.autosaveName = "LeylineMockupMainSplit"
        AppState.shared.panels.rightPanel = rightPanel

        w.contentViewController = split
        w.setContentSize(NSSize(width: 1280, height: 800))

        let toolbar = NSToolbar(identifier: "LeylineMockupMainToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = true
        toolbar.autosavesConfiguration = true
        w.toolbar = toolbar

        w.center()
        w.setFrameAutosaveName("LeylineMockupMainWindow")
        // The right panel starts hidden every time, as the brief asks.
        inspectorItem.isCollapsed = true

        area.onSelectionChange = { [weak self] tab in self?.selectionChanged(tab) }
        selectionChanged(nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: Demo state

    /// The default window: the tree and one session.
    func openDemoState() {
        guard let r1 = MockData.resourceNamed("router01") else { return }
        AppState.shared.openSession(r1, access: r1.access("ssh"))
        sidebar.select(resourceID: r1.id)
        sidebar.focusList()
    }

    /// More tabs, for the checks: a procedure, and WebFig beside the terminal.
    func openMoreDemoTabs() {
        guard let r1 = MockData.resourceNamed("router01") else { return }
        AppState.shared.open(.document("proc-vpn"))
        AppState.shared.openSession(r1, access: r1.access("panel"), beside: true)
        if let first = area.panes.first, let ssh = first.tabs.first {
            first.select(ssh)
            area.activePane = first
        }
    }

    // MARK: Selection

    private func selectionChanged(_ tab: SessionTab?) {
        window?.title = tab?.title ?? L("No Open Sessions")
        window?.subtitle = tab?.subtitle ?? ""
        if let r = tab?.resource { AppState.shared.panels.info.model.resource = r }
    }

    func showInfo(for r: Resource) {
        AppState.shared.panels.info.model.resource = r
        AppState.shared.panels.show(.info)
    }

    func resourceSelectedInSidebar(_ r: Resource?) {
        if let r { AppState.shared.panels.info.model.resource = r }
    }

    // MARK: Sheets

    func askClaude(for r: Resource, from tab: SessionTab?) {
        guard let window else { return }
        window.makeKeyAndOrderFront(nil)
        let terminal = tab?.isTerminal == true ? tab : TabRegistry.terminals.first { $0.resource?.id == r.id }
        let host = NSHostingController(rootView: AnyView(EmptyView()))
        host.rootView = AnyView(AskClaudeSheet(resource: r, terminalTitle: terminal?.title, webTabs: TabRegistry.tabs.filter {
            $0.resource?.id == r.id && ($0.access?.proto == .web || $0.access?.proto == .rdp)
        }.map(\.title)) { [weak host, weak self] asked in
            host?.dismiss(nil)
            if asked { self?.showRightPanel(.claude) }
        })
        host.sizingOptions = [.preferredContentSize]
        host.title = Lf("Ask Claude for Help with %@", r.name)
        split.presentAsSheet(host)
    }

    @objc func reviewPlan(_ sender: Any?) {
        guard window?.attachedSheet == nil else { return }
        let host = NSHostingController(rootView: AnyView(EmptyView()))
        host.rootView = AnyView(PlanApprovalSheet { [weak host] _ in host?.dismiss(nil) })
        host.sizingOptions = [.preferredContentSize]
        host.title = L("Approve Plan")
        window?.makeKeyAndOrderFront(nil)
        split.presentAsSheet(host)
    }

    // MARK: Sidebar, right panel and reading layout

    private func setCollapsed(_ item: NSSplitViewItem, _ collapsed: Bool) {
        if reduceMotion { item.isCollapsed = collapsed } else { item.animator().isCollapsed = collapsed }
    }

    @objc func toggleSidebarPanel(_ sender: Any?) {
        readingLayoutSaved = nil
        setCollapsed(sidebarItem, !sidebarItem.isCollapsed)
    }

    @objc func toggleRightPanel(_ sender: Any?) {
        readingLayoutSaved = nil
        setCollapsed(inspectorItem, !inspectorItem.isCollapsed)
    }

    func showRightPanel(_ kind: PanelKind) {
        rightPanel.select(kind)
        if inspectorItem.isCollapsed {
            readingLayoutSaved = nil
            setCollapsed(inspectorItem, false)
        }
        window?.makeKeyAndOrderFront(nil)
    }

    func collapseInspectorIfEmpty() {
        if PanelKind.allCases.allSatisfy({ AppState.shared.panels.placement($0) != .edge }) {
            setCollapsed(inspectorItem, true)
        }
    }

    @objc func showInfoPanel(_ sender: Any?) { AppState.shared.panels.show(.info) }
    @objc func showClaudePanel(_ sender: Any?) { AppState.shared.panels.show(.claude) }

    /// The panel that panel commands act on: a selected panel tab, or the one
    /// chosen in the right panel.
    private var currentPanel: PanelKind {
        if let tab = selectedTab, case let .panel(kind) = tab.content { return kind }
        return rightPanel.selectedKind
    }

    @objc func openPanelAsTab(_ sender: Any?) { AppState.shared.panels.openAsTab(currentPanel) }
    @objc func openPanelInNewWindow(_ sender: Any?) { AppState.shared.panels.openInNewWindow(currentPanel) }
    @objc func movePanelToEdge(_ sender: Any?) { AppState.shared.panels.moveToEdge(currentPanel) }

    @objc func toggleReadingLayout(_ sender: Any?) {
        if let saved = readingLayoutSaved {
            setCollapsed(sidebarItem, saved.sidebar)
            setCollapsed(inspectorItem, saved.inspector)
            readingLayoutSaved = nil
        } else {
            readingLayoutSaved = (sidebarItem.isCollapsed, inspectorItem.isCollapsed)
            setCollapsed(sidebarItem, true)
            setCollapsed(inspectorItem, true)
        }
    }

    @objc func filterResources(_ sender: Any?) {
        if sidebarItem.isCollapsed { setCollapsed(sidebarItem, false) }
        sidebar.focusFilter()
    }

    @objc func openSelectedResource(_ sender: Any?) {
        if let r = sidebar.selectedResource { AppState.shared.openSession(r) }
    }

    @objc func openSelectedResourceBeside(_ sender: Any?) {
        if let r = sidebar.selectedResource { AppState.shared.openSession(r, beside: true) }
    }

    @objc func showSelectedResourceInfo(_ sender: Any?) {
        if let r = sidebar.selectedResource ?? selectedTab?.resource { showInfo(for: r) }
    }

    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(toggleSidebarPanel(_:)):
            item.title = sidebarItem.isCollapsed ? L("Show Sidebar") : L("Hide Sidebar")
            return true
        case #selector(toggleRightPanel(_:)):
            item.title = inspectorItem.isCollapsed ? L("Show Right Panel") : L("Hide Right Panel")
            return true
        case #selector(toggleReadingLayout(_:)):
            item.state = readingLayoutSaved != nil ? .on : .off
            return true
        case #selector(openPanelAsTab(_:)):
            return AppState.shared.panels.placement(currentPanel) != .tab
        case #selector(openPanelInNewWindow(_:)):
            return AppState.shared.panels.placement(currentPanel) != .window
        case #selector(movePanelToEdge(_:)):
            return AppState.shared.panels.placement(currentPanel) != .edge
        case #selector(openSelectedResource(_:)), #selector(openSelectedResourceBeside(_:)):
            return sidebar.selectedResource != nil
        case #selector(showSelectedResourceInfo(_:)):
            return (sidebar.selectedResource ?? selectedTab?.resource) != nil
        case #selector(reviewPlan(_:)):
            return window?.attachedSheet == nil
        default:
            return super.validateMenuItem(item)
        }
    }

    // MARK: Window

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // The main window hides; the Dock icon or the Window menu shows it again.
        sender.orderOut(nil)
        return false
    }

    // MARK: Toolbar

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, .openQuickly, .flexibleSpace, .splitRight, .readingLayout, .askClaude, .inspectorTrackingSeparator, .flexibleSpace, .toggleInspector]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar) + [.space]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        func item(_ label: String, _ symbol: String, _ action: Selector, _ tip: String) -> NSToolbarItem {
            let i = NSToolbarItem(itemIdentifier: id)
            i.label = label
            i.paletteLabel = label
            i.toolTip = tip
            i.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            i.action = action
            i.isBordered = true
            return i
        }
        switch id {
        case .openQuickly: return item(L("Open Quickly"), "magnifyingglass", #selector(AppDelegate.openQuickly(_:)), L("Find and open a resource, procedure or note (⌘K)"))
        case .splitRight: return item(L("Split Right"), "rectangle.split.2x1", #selector(splitRight(_:)), L("Show the current tab in a new pane on the right"))
        case .readingLayout: return item(L("Reading Layout"), "book", #selector(toggleReadingLayout(_:)), L("Hide the sidebar and the right panel"))
        case .askClaude: return item(L("Ask Claude"), "questionmark.bubble", #selector(askClaudeForHelp(_:)), L("Ask Claude for help with this resource"))
        default: return nil
        }
    }
}
