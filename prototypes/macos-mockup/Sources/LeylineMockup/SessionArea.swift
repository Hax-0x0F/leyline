import AppKit

// The session area: editor-style tabs in one or more side-by-side panes.
// Tabs can be dragged between panes, to a pane's edge to split it, to another
// window, or out of every window to open in a new one.

extension NSPasteboard.PasteboardType {
    static let leylineTab = NSPasteboard.PasteboardType("com.example.leyline-mockup.tab")
    static let leylinePanel = NSPasteboard.PasteboardType("com.example.leyline-mockup.panel")
}

extension Notification.Name {
    static let tabsChanged = Notification.Name("LeylineMockupTabsChanged")
}

enum PanelKind: String, CaseIterable {
    case info, claude

    var titleKey: String { self == .info ? "Info" : "Claude" }
    var symbol: String { self == .info ? "info.circle" : "bubble.left.and.text.bubble.right" }
}

enum TabContent: Equatable {
    case session(resourceID: String, accessID: String)
    case document(String)
    case panel(PanelKind)
}

@MainActor
final class SessionTab: NSObject {
    let id = UUID()
    let content: TabContent
    weak var pane: PaneViewController?
    private var controller: NSViewController?

    init(_ content: TabContent) {
        self.content = content
    }

    var resource: Resource? {
        switch content {
        case let .session(rid, _): MockData.resource(rid)
        case let .document(did): MockData.doc(did)?.resourceIDs.first.flatMap(MockData.resource)
        case .panel: nil
        }
    }

    var access: Access? {
        if case let .session(rid, aid) = content { return MockData.resource(rid)?.access(aid) }
        return nil
    }

    var isTerminal: Bool { access?.proto == .ssh }

    var title: String {
        switch content {
        case .session:
            guard let r = resource, let a = access else { return "?" }
            return "\(r.name) — \(L(a.titleKey))"
        case let .document(did): return MockData.doc(did)?.title ?? "?"
        case let .panel(kind): return L(kind.titleKey)
        }
    }

    var symbol: String {
        switch content {
        case .session: access?.proto.symbol ?? "questionmark"
        case let .document(did):
            switch MockData.doc(did)?.kind {
            case .procedure: "list.number"
            case .note: "note.text"
            default: "book"
            }
        case let .panel(kind): kind.symbol
        }
    }

    var kindDescription: String {
        switch content {
        case .session: L(access?.proto.nameKey ?? "Session")
        case let .document(did):
            switch MockData.doc(did)?.kind {
            case .procedure: L("Procedure")
            case .note: L("Note")
            default: L("Documentation")
            }
        case .panel: L("Panel")
        }
    }

    var subtitle: String {
        guard let r = resource else { return "" }
        let p = MockData.path(of: r.id)
        return [p.space, p.location].compactMap { $0 }.joined(separator: " › ")
    }

    var viewController: NSViewController {
        if let controller { return controller }
        let made: NSViewController
        switch content {
        case .session: made = SessionViewController(tab: self)
        case let .document(did): made = ReadingViewController(doc: MockData.doc(did)!)
        case let .panel(kind): made = AppState.shared.panels.controller(kind)
        }
        controller = made
        return made
    }

    var sessionController: SessionViewController? { controller as? SessionViewController }

    /// The window that shows this tab.
    var window: NSWindow? { pane?.view.window }
}

@MainActor
enum TabRegistry {
    private(set) static var tabs: [SessionTab] = []

    static func register(_ tab: SessionTab) {
        if !tabs.contains(tab) { tabs.append(tab) }
        NotificationCenter.default.post(name: .tabsChanged, object: nil)
    }

    static func unregister(_ tab: SessionTab) {
        tabs.removeAll { $0 === tab }
        NotificationCenter.default.post(name: .tabsChanged, object: nil)
    }

    static func tab(_ id: UUID) -> SessionTab? { tabs.first { $0.id == id } }
    static func existing(_ content: TabContent) -> SessionTab? { tabs.first { $0.content == content } }
    static var terminals: [SessionTab] { tabs.filter(\.isTerminal) }
    static func hasSession(for resourceID: String) -> Bool {
        tabs.contains { if case let .session(rid, _) = $0.content { return rid == resourceID }; return false }
    }
}

// MARK: - Session area (a split of panes)

enum SplitSide { case leading, trailing }

@MainActor
final class SessionAreaViewController: NSViewController, NSSplitViewDelegate {
    let splitView = NSSplitView()
    private(set) var panes: [PaneViewController] = []
    var onEmpty: (() -> Void)?
    var onSelectionChange: ((SessionTab?) -> Void)?
    static let maxPanes = 4
    static let minPaneWidth: CGFloat = 280

    weak var activePane: PaneViewController? {
        didSet {
            for p in panes { p.isActive = (p === activePane) }
            onSelectionChange?(activePane?.selected)
        }
    }

    var selectedTab: SessionTab? { activePane?.selected }
    var allTabs: [SessionTab] { panes.flatMap(\.tabs) }

    override func loadView() {
        splitView.isVertical = true
        splitView.dividerStyle = .thin
        splitView.delegate = self
        splitView.setAccessibilityLabel(L("Session area"))
        view = splitView
        view.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        activePane = addPane()
    }

    @discardableResult
    func addPane(at index: Int? = nil) -> PaneViewController {
        let p = PaneViewController()
        p.area = self
        addChild(p)
        let i = min(index ?? panes.count, panes.count)
        panes.insert(p, at: i)
        splitView.insertArrangedSubview(p.view, at: i)
        equalize()
        return p
    }

    func equalize() {
        splitView.layoutSubtreeIfNeeded()
        let width = splitView.bounds.width
        guard panes.count > 1, width > 0 else { return }
        for i in 0..<(panes.count - 1) {
            splitView.setPosition(width * CGFloat(i + 1) / CGFloat(panes.count), ofDividerAt: i)
        }
    }

    private func removePane(_ p: PaneViewController) {
        guard let i = panes.firstIndex(of: p) else { return }
        panes.remove(at: i)
        splitView.removeArrangedSubview(p.view)
        p.view.removeFromSuperview()
        p.removeFromParent()
        splitView.adjustSubviews()
        if activePane === p || activePane == nil { activePane = panes[min(i, panes.count - 1)] }
    }

    func paneBecameEmpty(_ p: PaneViewController) {
        if panes.count > 1 {
            removePane(p)
        } else {
            onSelectionChange?(nil)
            onEmpty?()
        }
    }

    func otherPane(than p: PaneViewController?) -> PaneViewController? {
        guard let p, let i = panes.firstIndex(of: p) else { return panes.count > 1 ? panes[1] : nil }
        return panes.count > 1 ? panes[(i + 1) % panes.count] : nil
    }

    func canSplit(_ tab: SessionTab, from pane: PaneViewController) -> Bool {
        panes.count < Self.maxPanes && !(tab.pane === pane && pane.tabs.count == 1)
    }

    /// Puts a tab in a new pane next to `pane`.
    func split(_ tab: SessionTab, side: SplitSide, of pane: PaneViewController) {
        guard let i = panes.firstIndex(of: pane) else { return }
        guard canSplit(tab, from: pane) else {
            pane.insert(tab)
            activePane = pane
            return
        }
        let new = addPane(at: side == .leading ? i : i + 1)
        new.insert(tab)
        activePane = new
        equalize()
    }

    /// Opens a tab in this area. With `beside`, it goes next to the active pane.
    func open(_ tab: SessionTab, beside: Bool = false) {
        let pane = activePane ?? panes[0]
        if beside {
            if let other = otherPane(than: pane) {
                other.insert(tab)
                activePane = other
            } else {
                split(tab, side: .trailing, of: pane)
            }
        } else {
            pane.insert(tab)
            activePane = pane
        }
    }

    func selectionChanged(in pane: PaneViewController) {
        if pane === activePane { onSelectionChange?(pane.selected) }
    }

    // MARK: Split view delegate

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        splitView.arrangedSubviews[dividerIndex].frame.minX + Self.minPaneWidth
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        splitView.arrangedSubviews[dividerIndex + 1].frame.maxX - Self.minPaneWidth
    }
}

// MARK: - Pane

@MainActor
final class PaneViewController: NSViewController {
    weak var area: SessionAreaViewController?
    private(set) var tabs: [SessionTab] = []
    private(set) var selected: SessionTab?
    let tabBar = TabBarView()
    let content = PaneContentView()
    private let empty = EmptyStateView()

    var isActive = false {
        didSet { tabBar.isActivePane = isActive }
    }

    override func loadView() {
        let v = NSView()
        v.setAccessibilityElement(true)
        v.setAccessibilityRole(.group)
        v.setAccessibilityLabel(L("Session pane"))
        tabBar.pane = self
        content.pane = self
        v.addSubview(tabBar)
        v.addSubview(content)
        content.host.addSubview(empty)
        pin(empty, to: content.host)
        NSLayoutConstraint.activate([
            tabBar.topAnchor.constraint(equalTo: v.safeAreaLayoutGuide.topAnchor),
            tabBar.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            tabBar.trailingAnchor.constraint(equalTo: v.trailingAnchor),
            content.topAnchor.constraint(equalTo: tabBar.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: v.trailingAnchor),
            content.bottomAnchor.constraint(equalTo: v.bottomAnchor),
            v.widthAnchor.constraint(greaterThanOrEqualToConstant: SessionAreaViewController.minPaneWidth),
        ])
        view = v
    }

    var selectedIndex: Int? { selected.flatMap { tabs.firstIndex(of: $0) } }

    /// Adds a tab, or moves it here from wherever it is.
    func insert(_ tab: SessionTab, at index: Int? = nil, select: Bool = true) {
        var idx = index ?? (selectedIndex.map { $0 + 1 } ?? tabs.count)
        if tab.pane === self, let current = tabs.firstIndex(of: tab) {
            tabs.remove(at: current)
            if current < idx { idx -= 1 }
            tabs.insert(tab, at: max(0, min(idx, tabs.count)))
            tabBar.reload()
            if select { self.select(tab) }
            return
        }
        if let old = tab.pane { old.detach(tab) }
        tab.pane = self
        tabs.insert(tab, at: max(0, min(idx, tabs.count)))
        TabRegistry.register(tab)
        tabBar.reload()
        if select || selected == nil { self.select(tab) }
    }

    /// Removes a tab from this pane without closing it.
    func detach(_ tab: SessionTab) {
        guard let i = tabs.firstIndex(of: tab) else { return }
        tabs.remove(at: i)
        tab.pane = nil
        let vc = tab.viewController
        if vc.parent === self {
            vc.view.removeFromSuperview()
            vc.removeFromParent()
        }
        if selected === tab {
            selected = nil
            if !tabs.isEmpty { select(tabs[min(i, tabs.count - 1)]) }
        }
        tabBar.reload()
        updateEmptyState()
        if tabs.isEmpty { area?.paneBecameEmpty(self) }
    }

    func close(_ tab: SessionTab) {
        detach(tab)
        if case let .panel(kind) = tab.content {
            AppState.shared.panels.tabClosed(kind)
        } else {
            TabRegistry.unregister(tab)
        }
    }

    func select(_ tab: SessionTab) {
        guard tabs.contains(tab) else { return }
        if let old = selected, old !== tab, old.viewController.parent === self {
            old.viewController.view.removeFromSuperview()
            old.viewController.removeFromParent()
        }
        selected = tab
        let vc = tab.viewController
        if vc.parent !== self {
            vc.view.removeFromSuperview()
            vc.removeFromParent()
            addChild(vc)
        }
        if vc.view.superview !== content.host {
            content.host.addSubview(vc.view)
            pin(vc.view, to: content.host)
        }
        updateEmptyState()
        tabBar.reload()
        area?.selectionChanged(in: self)
    }

    func selectNext(_ step: Int) {
        guard let i = selectedIndex, !tabs.isEmpty else { return }
        select(tabs[(i + step + tabs.count) % tabs.count])
    }

    private func updateEmptyState() {
        empty.isHidden = selected != nil
    }

    func contextMenu(for tab: SessionTab) -> NSMenu {
        let m = NSMenu()
        let target = TabMenuTarget.shared
        target.tab = tab
        m.add(L("Close Tab"), #selector(TabMenuTarget.closeTab), target: target)
        m.add(L("Close Other Tabs"), #selector(TabMenuTarget.closeOthers), target: target).isEnabled = tabs.count > 1
        m.separator()
        let split = m.add(L("Split Right"), #selector(TabMenuTarget.splitRight), target: target)
        split.isEnabled = area?.canSplit(tab, from: self) ?? false
        let move = m.add(L("Move to Other Side"), #selector(TabMenuTarget.moveToOtherSide), target: target)
        move.isEnabled = (area?.panes.count ?? 0) > 1
        m.add(L("Open in New Window"), #selector(TabMenuTarget.openInNewWindow), target: target)
        if view.window?.windowController is DetachedWindowController {
            m.add(L("Move to Main Window"), #selector(TabMenuTarget.moveToMainWindow), target: target)
        }
        if case .panel = tab.content {
            m.separator()
            m.add(L("Move to Right Panel"), #selector(TabMenuTarget.moveToEdge), target: target)
        } else if tab.resource != nil {
            m.separator()
            m.add(L("Ask Claude for Help…"), #selector(TabMenuTarget.askClaude), target: target)
            m.add(L("Show Info"), #selector(TabMenuTarget.showInfo), target: target)
        }
        return m
    }
}

/// Receives commands from a tab's context menu.
@MainActor
final class TabMenuTarget: NSObject {
    static let shared = TabMenuTarget()
    var tab: SessionTab?

    @objc func closeTab() { if let tab { tab.pane?.close(tab) } }
    @objc func closeOthers() {
        guard let tab, let pane = tab.pane else { return }
        for t in pane.tabs where t !== tab { pane.close(t) }
    }
    @objc func splitRight() {
        guard let tab, let pane = tab.pane else { return }
        pane.area?.split(tab, side: .trailing, of: pane)
    }
    @objc func moveToOtherSide() {
        guard let tab, let pane = tab.pane, let area = pane.area, let other = area.otherPane(than: pane) else { return }
        other.insert(tab)
        area.activePane = other
    }
    @objc func openInNewWindow() { if let tab { AppState.shared.moveToNewWindow(tab, at: nil) } }
    @objc func moveToMainWindow() { if let tab { AppState.shared.moveToMainWindow(tab) } }
    @objc func moveToEdge() {
        if let tab, case let .panel(kind) = tab.content { AppState.shared.panels.moveToEdge(kind) }
    }
    @objc func askClaude() { if let r = tab?.resource { AppState.shared.main?.askClaude(for: r, from: tab) } }
    @objc func showInfo() { if let r = tab?.resource { AppState.shared.main?.showInfo(for: r) } }
}

// MARK: - Empty state

final class EmptyStateView: NSView {
    init() {
        super.init(frame: .zero)
        let icon = UI.symbol("rectangle.on.rectangle", label: nil, color: .quaternaryLabelColor, pointSize: 40, weight: .ultraLight)
        let title = UI.label(L("No Open Sessions"), font: .systemFont(ofSize: 15, weight: .semibold), color: .secondaryLabelColor)
        let hint = UI.wrapping(L("Press ⌘K to open a resource."), color: .tertiaryLabelColor)
        hint.alignment = .center
        let stack = UI.vstack([icon, title, hint], spacing: 8, alignment: .centerX)
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -40),
            hint.widthAnchor.constraint(lessThanOrEqualToConstant: 320),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}

// MARK: - Pane content and drop zones

@MainActor
final class PaneContentView: NSView {
    weak var pane: PaneViewController?
    let host = NSView()
    private let overlay = DropOverlayView()
    private var zone: DropZone?

    enum DropZone { case leading, trailing, center }

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        host.translatesAutoresizingMaskIntoConstraints = false
        addSubview(host)
        pin(host, to: self)
        addSubview(overlay)
        overlay.isHidden = true
        registerForDraggedTypes([.leylineTab, .leylinePanel])
    }

    required init?(coder: NSCoder) { fatalError() }

    private func zone(for info: NSDraggingInfo) -> DropZone? {
        guard let pane, let area = pane.area else { return nil }
        let p = convert(info.draggingLocation, from: nil)
        let x = p.x / max(bounds.width, 1)
        var z: DropZone = x < 0.28 ? .leading : (x > 0.72 ? .trailing : .center)
        if let tab = draggedTab(info) {
            if z != .center && !area.canSplit(tab, from: pane) { z = .center }
            if z == .center && tab.pane === pane { return nil }
        } else if z != .center && area.panes.count >= SessionAreaViewController.maxPanes {
            z = .center
        }
        return z
    }

    private func draggedTab(_ info: NSDraggingInfo) -> SessionTab? {
        info.draggingPasteboard.string(forType: .leylineTab).flatMap(UUID.init(uuidString:)).flatMap(TabRegistry.tab)
    }

    private func show(_ z: DropZone?) {
        zone = z
        guard let z else { overlay.isHidden = true; return }
        var r = bounds.insetBy(dx: 6, dy: 6)
        switch z {
        case .leading: r.size.width = r.width / 2
        case .trailing: r.origin.x += r.width / 2; r.size.width = r.width / 2
        case .center: break
        }
        overlay.frame = r
        overlay.isHidden = false
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let z = zone(for: sender)
        show(z)
        return z == nil ? [] : .move
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { show(nil) }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer { show(nil) }
        guard let pane, let z = zone else { return false }
        let side: SplitSide? = z == .leading ? .leading : (z == .trailing ? .trailing : nil)
        return AppState.shared.drop(sender.draggingPasteboard, into: pane, index: nil, side: side)
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) { show(nil) }
}

final class DropOverlayView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 8, yRadius: 8)
        NSColor.controlAccentColor.withAlphaComponent(0.15).setFill()
        path.fill()
        NSColor.controlAccentColor.setStroke()
        path.lineWidth = 2
        path.stroke()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

// MARK: - Tab bar

/// A scroll view that turns vertical wheel movement into horizontal scrolling.
final class HorizontalScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
        if abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) {
            var origin = contentView.bounds.origin
            let maxX = max(0, (documentView?.frame.width ?? 0) - contentView.bounds.width)
            origin.x = min(max(0, origin.x - event.scrollingDeltaY), maxX)
            contentView.scroll(to: origin)
            reflectScrolledClipView(contentView)
        } else {
            super.scrollWheel(with: event)
        }
    }
}

@MainActor
final class TabBarView: NSView {
    weak var pane: PaneViewController?
    private let scroll = HorizontalScrollView()
    private let stack = NSStackView()
    private let overflow = NSPopUpButton(frame: .zero, pullsDown: true)
    private let indicator = NSView()
    private var dropIndex: Int?
    static let height: CGFloat = 34

    var isActivePane = false {
        didSet { for case let item as TabItemView in stack.arrangedSubviews { item.isActivePane = isActivePane } }
    }

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: Self.height).isActive = true

        stack.orientation = .horizontal
        stack.spacing = 2
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 6, bottom: 0, right: 6)
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = false
        scroll.hasVerticalScroller = false
        scroll.verticalScrollElasticity = .none
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = stack
        addSubview(scroll)

        overflow.bezelStyle = .accessoryBarAction
        overflow.isBordered = false
        overflow.translatesAutoresizingMaskIntoConstraints = false
        (overflow.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
        overflow.setAccessibilityLabel(L("All Tabs"))
        overflow.toolTip = L("All Tabs")
        addSubview(overflow)

        indicator.wantsLayer = true
        indicator.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        indicator.isHidden = true
        addSubview(indicator)

        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.trailingAnchor.constraint(equalTo: overflow.leadingAnchor, constant: -2),
            overflow.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            overflow.centerYAnchor.constraint(equalTo: centerYAnchor),
            overflow.widthAnchor.constraint(equalToConstant: 28),
            stack.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            stack.heightAnchor.constraint(equalTo: scroll.contentView.heightAnchor),
        ])

        setAccessibilityElement(true)
        setAccessibilityRole(.tabGroup)
        setAccessibilityLabel(L("Tabs"))
        registerForDraggedTypes([.leylineTab, .leylinePanel])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func accessibilityChildren() -> [Any]? {
        stack.arrangedSubviews + [overflow]
    }

    override func accessibilityTabs() -> [Any]? { stack.arrangedSubviews }

    func reload() {
        guard let pane else { return }
        let focusedTab = (window?.firstResponder as? TabItemView)?.tab
        for v in stack.arrangedSubviews { stack.removeArrangedSubview(v); v.removeFromSuperview() }
        for tab in pane.tabs {
            let item = TabItemView(tab: tab, bar: self)
            item.isSelected = tab === pane.selected
            item.isActivePane = isActivePane
            stack.addArrangedSubview(item)
            if tab === focusedTab { window?.makeFirstResponder(item) }
        }
        let menu = NSMenu()
        let header = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        header.image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: L("All Tabs"))
        menu.addItem(header)
        for (i, tab) in pane.tabs.enumerated() {
            let item = NSMenuItem(title: tab.title, action: #selector(selectFromMenu(_:)), keyEquivalent: "")
            item.target = self
            item.tag = i
            item.image = NSImage(systemSymbolName: tab.symbol, accessibilityDescription: nil)
            item.state = tab === pane.selected ? .on : .off
            menu.addItem(item)
        }
        overflow.menu = menu
        overflow.isEnabled = !pane.tabs.isEmpty
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.layoutSubtreeIfNeeded()
            if let sel = self.stack.arrangedSubviews.first(where: { ($0 as? TabItemView)?.isSelected == true }) {
                sel.scrollToVisible(sel.bounds)
            }
        }
        window?.recalculateKeyViewLoop()
    }

    @objc private func selectFromMenu(_ sender: NSMenuItem) {
        guard let pane, sender.tag < pane.tabs.count else { return }
        pane.select(pane.tabs[sender.tag])
        pane.area?.activePane = pane
    }

    func focusItem(after item: TabItemView, step: Int) {
        let items = stack.arrangedSubviews.compactMap { $0 as? TabItemView }
        guard let i = items.firstIndex(of: item), !items.isEmpty else { return }
        let next = items[(i + step + items.count) % items.count]
        pane?.select(next.tab)
        if let again = stack.arrangedSubviews.compactMap({ $0 as? TabItemView }).first(where: { $0.tab === next.tab }) {
            window?.makeFirstResponder(again)
        }
    }

    override func mouseDown(with event: NSEvent) {
        if let pane { pane.area?.activePane = pane }
    }

    // MARK: Drop to reorder or move

    private func insertionIndex(for info: NSDraggingInfo) -> Int {
        let p = stack.convert(info.draggingLocation, from: nil)
        for (i, v) in stack.arrangedSubviews.enumerated() where p.x < v.frame.midX { return i }
        return stack.arrangedSubviews.count
    }

    private func showIndicator(at index: Int?) {
        dropIndex = index
        guard let index else { indicator.isHidden = true; return }
        let views = stack.arrangedSubviews
        let x: CGFloat = index < views.count ? views[index].frame.minX : (views.last?.frame.maxX ?? 0)
        let p = convert(NSPoint(x: x, y: 0), from: stack)
        indicator.frame = NSRect(x: max(0, p.x - 1), y: 3, width: 2, height: bounds.height - 6)
        indicator.isHidden = false
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        showIndicator(at: insertionIndex(for: sender))
        return .move
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { showIndicator(at: nil) }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer { showIndicator(at: nil) }
        guard let pane else { return false }
        return AppState.shared.drop(sender.draggingPasteboard, into: pane, index: insertionIndex(for: sender), side: nil)
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) { showIndicator(at: nil) }
}

// MARK: - Tab item

@MainActor
final class TabItemView: NSView, NSDraggingSource {
    let tab: SessionTab
    private weak var bar: TabBarView?
    private let icon: NSImageView
    private let title: NSTextField
    private let closeButton: NSButton
    private var hovering = false { didSet { updateClose() } }
    private var downPoint: NSPoint?

    var isSelected = false { didSet { needsDisplay = true; updateText(); updateClose() } }
    var isActivePane = false { didSet { needsDisplay = true } }

    init(tab: SessionTab, bar: TabBarView) {
        self.tab = tab
        self.bar = bar
        icon = UI.symbol(tab.symbol, label: nil, color: .secondaryLabelColor, pointSize: 12)
        title = UI.label(tab.title, font: .systemFont(ofSize: NSFont.systemFontSize - 1))
        closeButton = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: L("Close Tab"))!, target: nil, action: nil)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        closeButton.isBordered = false
        closeButton.bezelStyle = .accessoryBarAction
        closeButton.symbolConfiguration = .init(pointSize: 9, weight: .semibold)
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.target = self
        closeButton.action = #selector(closeClicked)
        closeButton.toolTip = L("Close Tab")
        closeButton.refusesFirstResponder = true
        title.setContentCompressionResistancePriority(.defaultHigh - 1, for: .horizontal)
        title.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        for v in [closeButton, icon, title] as [NSView] { addSubview(v) }
        NSLayoutConstraint.activate([
            closeButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            closeButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 16),
            closeButton.heightAnchor.constraint(equalToConstant: 16),
            icon.leadingAnchor.constraint(equalTo: closeButton.trailingAnchor, constant: 4),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 5),
            title.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            title.centerYAnchor.constraint(equalTo: centerYAnchor),
            widthAnchor.constraint(greaterThanOrEqualToConstant: 110),
            widthAnchor.constraint(lessThanOrEqualToConstant: 220),
        ])
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
        toolTip = "\(tab.title)\n\(tab.kindDescription)"
        updateText()
        updateClose()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func updateText() {
        title.textColor = isSelected ? .labelColor : .secondaryLabelColor
        icon.contentTintColor = isSelected ? .labelColor : .secondaryLabelColor
    }

    private func updateClose() {
        // The close button stays in the layout so that tabs do not shift; it is
        // only drawn while the pointer is over the tab or the tab is selected.
        closeButton.alphaValue = (hovering || isSelected) ? 1 : 0
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    @objc private func closeClicked() { tab.pane?.close(tab) }

    private var pill: NSBezierPath {
        let r = bounds.insetBy(dx: 1, dy: 4)
        return NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2)
    }

    override func draw(_ dirtyRect: NSRect) {
        let fill: CGFloat = isSelected ? (isActivePane ? 0.11 : 0.06) : (hovering ? 0.05 : 0)
        guard fill > 0 else { return }
        NSColor.labelColor.withAlphaComponent(fill).setFill()
        pill.fill()
        if isSelected && NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast {
            NSColor.labelColor.withAlphaComponent(isActivePane ? 0.6 : 0.3).setStroke()
            pill.lineWidth = 1
            pill.stroke()
        }
    }

    // MARK: Mouse and drag

    override func mouseDown(with event: NSEvent) {
        downPoint = event.locationInWindow
        if let pane = tab.pane {
            pane.select(tab)
            pane.area?.activePane = pane
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = downPoint else { return }
        let p = event.locationInWindow
        guard hypot(p.x - start.x, p.y - start.y) > 3 else { return }
        downPoint = nil
        let item = NSPasteboardItem()
        item.setString(tab.id.uuidString, forType: .leylineTab)
        let dragItem = NSDraggingItem(pasteboardWriter: item)
        dragItem.setDraggingFrame(bounds, contents: snapshot())
        beginDraggingSession(with: [dragItem], event: event, source: self)
    }

    private func snapshot() -> NSImage {
        let image = NSImage(size: bounds.size)
        if let rep = bitmapImageRepForCachingDisplay(in: bounds) {
            cacheDisplay(in: bounds, to: rep)
            image.addRepresentation(rep)
        }
        return image
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        guard operation.isEmpty, tab.pane != nil else { return }
        let overWindow = NSApp.windows.contains { $0.isVisible && $0.frame.contains(screenPoint) }
        if !overWindow { AppState.shared.moveToNewWindow(tab, at: screenPoint) }
    }

    override func menu(for event: NSEvent) -> NSMenu? { tab.pane?.contextMenu(for: tab) }

    // MARK: Keyboard (Full Keyboard Access)

    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { NSApp.isFullKeyboardAccessEnabled }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { pill.fill() }

    override func keyDown(with event: NSEvent) {
        switch event.specialKey {
        case .leftArrow: bar?.focusItem(after: self, step: -1)
        case .rightArrow: bar?.focusItem(after: self, step: 1)
        case .carriageReturn, .enter:
            tab.pane?.select(tab)
        default:
            if event.charactersIgnoringModifiers == " " { tab.pane?.select(tab) } else { super.keyDown(with: event) }
        }
    }

    // MARK: Accessibility

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .radioButton }
    override func accessibilityRoleDescription() -> String? { L("tab") }
    override func accessibilityLabel() -> String? { "\(tab.title), \(tab.kindDescription)" }
    override func accessibilityValue() -> Any? { isSelected ? 1 : 0 }
    override func accessibilityPerformPress() -> Bool { tab.pane?.select(tab); return true }
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        [
            NSAccessibilityCustomAction(name: L("Close Tab")) { [weak self] in
                guard let self else { return false }
                self.tab.pane?.close(self.tab)
                return true
            },
            NSAccessibilityCustomAction(name: L("Open in New Window")) { [weak self] in
                guard let self else { return false }
                AppState.shared.moveToNewWindow(self.tab, at: nil)
                return true
            },
        ]
    }
}
