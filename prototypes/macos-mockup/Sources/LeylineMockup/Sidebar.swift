import AppKit

@MainActor
final class SidebarNode: NSObject {
    enum Kind {
        case favourites
        case workspace(Workspace)
        case space(Space)
        case location(Location)
        case resource(Resource)
    }

    let kind: Kind
    let persistentID: String
    var children: [SidebarNode] = []

    init(_ kind: Kind, id: String) {
        self.kind = kind
        persistentID = id
    }

    var isGroup: Bool {
        switch kind {
        case .favourites, .workspace: true
        default: false
        }
    }

    var resource: Resource? {
        if case let .resource(r) = kind { return r }
        return nil
    }
}

/// An outline view where Return opens the selected resource.
final class SidebarOutlineView: NSOutlineView {
    var onReturn: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if event.specialKey == .carriageReturn || event.specialKey == .enter {
            onReturn?()
        } else {
            super.keyDown(with: event)
        }
    }
}

@MainActor
final class SidebarViewController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSSearchFieldDelegate, NSMenuDelegate {
    weak var main: MainWindowController?
    private let filterField = NSSearchField()
    private let outline = SidebarOutlineView()
    private var roots: [SidebarNode] = []
    private var filter = ""
    private var restoring = false
    private let defaults = UserDefaults.standard
    private let expandedKey = "LeylineMockupExpandedSidebarItems"
    private let favouritesKey = "LeylineMockupFavourites"

    private var favourites: [String] {
        get { defaults.stringArray(forKey: favouritesKey) ?? MockData.defaultFavourites }
        set { defaults.set(newValue, forKey: favouritesKey) }
    }

    private var expanded: Set<String> {
        get { Set(defaults.stringArray(forKey: expandedKey) ?? []) }
        set { defaults.set(Array(newValue), forKey: expandedKey) }
    }

    override func loadView() {
        let v = NSView()
        filterField.placeholderString = L("Filter")
        filterField.setAccessibilityLabel(L("Filter resources"))
        filterField.toolTip = L("Filter resources by name, address or platform (⌥⌘F)")
        filterField.sendsSearchStringImmediately = true
        filterField.target = self
        filterField.action = #selector(filterChanged)
        filterField.delegate = self
        filterField.translatesAutoresizingMaskIntoConstraints = false

        let column = NSTableColumn(identifier: .init("main"))
        column.title = L("Resources")
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.style = .sourceList
        outline.rowSizeStyle = .default
        outline.floatsGroupRows = false
        outline.allowsEmptySelection = true
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.doubleAction = #selector(doubleClicked)
        outline.onReturn = { [weak self] in self?.openSelected() }
        outline.setAccessibilityLabel(L("Resources"))
        let menu = NSMenu()
        menu.delegate = self
        outline.menu = menu

        let scroll = NSScrollView()
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false

        v.addSubview(filterField)
        v.addSubview(scroll)
        NSLayoutConstraint.activate([
            filterField.topAnchor.constraint(equalTo: v.safeAreaLayoutGuide.topAnchor, constant: 6),
            filterField.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 10),
            filterField.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -10),
            scroll.topAnchor.constraint(equalTo: filterField.bottomAnchor, constant: 6),
            scroll.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: v.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: v.bottomAnchor),
        ])
        view = v
        NotificationCenter.default.addObserver(self, selector: #selector(tabsChanged), name: .tabsChanged, object: nil)
        reload()
    }

    // MARK: Tree

    private func buildTree() -> [SidebarNode] {
        let q = filter.lowercased()
        func matches(_ r: Resource) -> Bool {
            q.isEmpty || r.name.lowercased().contains(q) || r.address.contains(q) || r.platform.lowercased().contains(q)
        }
        func resourceNodes(_ ids: [String], prefix: String, parentMatches: Bool) -> [SidebarNode] {
            var nodes: [SidebarNode] = []
            for id in ids {
                guard let r = MockData.resource(id), parentMatches || matches(r) else { continue }
                nodes.append(SidebarNode(.resource(r), id: "\(prefix)/\(r.id)"))
            }
            return nodes
        }
        var result: [SidebarNode] = []
        let favs = resourceNodes(favourites, prefix: "fav", parentMatches: false)
        if !favs.isEmpty {
            let f = SidebarNode(.favourites, id: "favourites")
            f.children = favs
            result.append(f)
        }
        for w in MockData.workspaces {
            let wn = SidebarNode(.workspace(w), id: w.id)
            let wMatch = !q.isEmpty && w.name.lowercased().contains(q)
            for s in w.spaces {
                let sn = SidebarNode(.space(s), id: s.id)
                let sMatch = wMatch || (!q.isEmpty && s.name.lowercased().contains(q))
                for l in s.locations {
                    let ln = SidebarNode(.location(l), id: l.id)
                    let lMatch = sMatch || (!q.isEmpty && l.name.lowercased().contains(q))
                    ln.children = resourceNodes(l.resourceIDs, prefix: l.id, parentMatches: lMatch)
                    if !ln.children.isEmpty || q.isEmpty { sn.children.append(ln) }
                }
                sn.children += resourceNodes(s.looseResourceIDs, prefix: s.id, parentMatches: sMatch)
                if !sn.children.isEmpty || q.isEmpty { wn.children.append(sn) }
            }
            if !wn.children.isEmpty || q.isEmpty { result.append(wn) }
        }
        return result
    }

    func reload() {
        let selectedID = (outline.item(atRow: outline.selectedRow) as? SidebarNode)?.persistentID
        roots = buildTree()
        restoring = true
        outline.reloadData()
        let firstLaunch = defaults.object(forKey: expandedKey) == nil
        let saved = expanded
        func restore(_ nodes: [SidebarNode]) {
            for n in nodes where !n.children.isEmpty {
                if !filter.isEmpty || firstLaunch || saved.contains(n.persistentID) {
                    outline.expandItem(n)
                    restore(n.children)
                }
            }
        }
        restore(roots)
        restoring = false
        if firstLaunch { saveExpansion() }
        if let selectedID, let node = find(selectedID) {
            outline.selectRowIndexes([outline.row(forItem: node)], byExtendingSelection: false)
        }
    }

    private func find(_ id: String, in nodes: [SidebarNode]? = nil) -> SidebarNode? {
        for n in nodes ?? roots {
            if n.persistentID == id { return n }
            if let c = find(id, in: n.children) { return c }
        }
        return nil
    }

    private func saveExpansion() {
        guard filter.isEmpty else { return }
        var ids = Set<String>()
        func walk(_ nodes: [SidebarNode]) {
            for n in nodes where outline.isItemExpanded(n) {
                ids.insert(n.persistentID)
                walk(n.children)
            }
        }
        walk(roots)
        expanded = ids
    }

    func select(resourceID: String) {
        func walk(_ nodes: [SidebarNode]) -> SidebarNode? {
            for n in nodes {
                if n.resource?.id == resourceID, !n.persistentID.hasPrefix("fav/") { return n }
                if let f = walk(n.children) { return f }
            }
            return nil
        }
        guard let node = walk(roots) else { return }
        var parent = outline.parent(forItem: node)
        var chain: [Any] = []
        while let p = parent { chain.insert(p, at: 0); parent = outline.parent(forItem: p) }
        for p in chain { outline.expandItem(p) }
        let row = outline.row(forItem: node)
        if row >= 0 {
            outline.selectRowIndexes([row], byExtendingSelection: false)
            outline.scrollRowToVisible(row)
        }
    }

    var selectedResource: Resource? {
        (outline.item(atRow: outline.selectedRow) as? SidebarNode)?.resource
    }

    func focusList() { view.window?.makeFirstResponder(outline) }

    func focusFilter() { view.window?.makeFirstResponder(filterField) }

    @objc private func filterChanged() {
        filter = filterField.stringValue.trimmingCharacters(in: .whitespaces)
        reload()
    }

    @objc private func tabsChanged() {
        // Session state changes the status symbols, so redraw the rows.
        for row in 0..<outline.numberOfRows {
            if let node = outline.item(atRow: row) as? SidebarNode, node.resource != nil {
                outline.reloadData(forRowIndexes: [row], columnIndexes: [0])
            }
        }
    }

    // MARK: Search field

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(NSResponder.moveDown(_:)) {
            view.window?.makeFirstResponder(outline)
            if outline.selectedRow < 0 {
                let first = (0..<outline.numberOfRows).first { (outline.item(atRow: $0) as? SidebarNode)?.resource != nil }
                if let first { outline.selectRowIndexes([first], byExtendingSelection: false) }
            }
            return true
        }
        return false
    }

    // MARK: Data source and delegate

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        (item as? SidebarNode)?.children.count ?? roots.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        (item as? SidebarNode)?.children[index] ?? roots[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        !((item as? SidebarNode)?.children.isEmpty ?? true)
    }

    func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool {
        (item as? SidebarNode)?.isGroup ?? false
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        !((item as? SidebarNode)?.isGroup ?? false)
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? SidebarNode else { return nil }
        switch node.kind {
        case .favourites:
            return groupCell(L("Favourites"))
        case let .workspace(w):
            return groupCell(w.name)
        case let .space(s):
            return SidebarCell(symbol: "square.3.layers.3d", symbolLabel: L("Space"), title: s.name)
        case let .location(l):
            return SidebarCell(symbol: "building.2", symbolLabel: L("Location"), title: l.name)
        case let .resource(r):
            let cell = SidebarCell(symbol: r.kind.symbol, symbolLabel: L(r.kind.nameKey), title: r.name)
            cell.setStatus(Self.status(of: r))
            cell.toolTip = "\(r.name) · \(r.address) · \(r.platform)"
            return cell
        }
    }

    private func groupCell(_ title: String) -> NSView {
        let cell = NSTableCellView()
        let t = UI.label(title, font: .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold), color: .secondaryLabelColor)
        cell.addSubview(t)
        cell.textField = t
        NSLayoutConstraint.activate([
            t.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
            t.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -2),
            t.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    static func status(of r: Resource) -> ResourceStatus {
        switch r.status {
        case .warning, .routeProblem: return r.status
        default: return TabRegistry.hasSession(for: r.id) ? .sessionOpen : .none
        }
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !restoring, let node = outline.item(atRow: outline.selectedRow) as? SidebarNode else { return }
        switch node.kind {
        case let .space(s):
            AppState.shared.openOverview(spaceID: s.id, locationID: nil)
        case let .location(l):
            if let parent = outline.parent(forItem: node) as? SidebarNode, case let .space(s) = parent.kind {
                AppState.shared.openOverview(spaceID: s.id, locationID: l.id)
            }
        default:
            main?.resourceSelectedInSidebar(selectedResource)
        }
    }

    func outlineViewItemDidExpand(_ notification: Notification) { if !restoring { saveExpansion() } }
    func outlineViewItemDidCollapse(_ notification: Notification) { if !restoring { saveExpansion() } }

    @objc private func doubleClicked() {
        if outline.clickedRow >= 0, let node = outline.item(atRow: outline.clickedRow) as? SidebarNode, let r = node.resource {
            AppState.shared.openSession(r)
        }
    }

    private func openSelected() {
        if let r = selectedResource {
            AppState.shared.openSession(r)
        } else if let node = outline.item(atRow: outline.selectedRow) {
            if outline.isItemExpanded(node) { outline.collapseItem(node) } else { outline.expandItem(node) }
        }
    }

    // MARK: Context menu

    private var menuNode: SidebarNode?

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = outline.clickedRow >= 0 ? outline.clickedRow : outline.selectedRow
        guard row >= 0, let node = outline.item(atRow: row) as? SidebarNode else { return }
        menuNode = node
        if let r = node.resource {
            for a in r.accesses where a.proto != .mcp {
                let title = a.proto == .winbox ? L("Open in WinBox") : Lf("Open %@", L(a.titleKey))
                let item = menu.add(title, #selector(menuConnect(_:)), target: self, symbol: a.proto.symbol)
                item.representedObject = a.id
                if a.emergency { item.title = Lf("Open %@ (emergency access)", L("SSH")) }
            }
            menu.separator()
            menu.add(L("Open Beside"), #selector(menuOpenBeside), target: self, symbol: "rectangle.split.2x1")
            menu.add(L("Open in New Window"), #selector(menuOpenInWindow), target: self, symbol: "macwindow.badge.plus")
            menu.separator()
            let fav = favourites.contains(r.id)
            menu.add(fav ? L("Remove from Favourites") : L("Add to Favourites"), #selector(menuToggleFavourite), target: self, symbol: fav ? "star.slash" : "star")
            menu.add(L("Show Info"), #selector(menuShowInfo), target: self, symbol: "info.circle")
            menu.add(L("Ask Claude for Help…"), #selector(menuAskClaude), target: self, symbol: "questionmark.bubble")
            menu.separator()
            menu.add(L("Copy Address"), #selector(menuCopyAddress), target: self, symbol: "doc.on.doc")
        } else {
            menu.add(L("Expand All"), #selector(menuExpandAll), target: self)
            menu.add(L("Collapse All"), #selector(menuCollapseAll), target: self)
        }
    }

    @objc private func menuConnect(_ sender: NSMenuItem) {
        guard let r = menuNode?.resource, let aid = sender.representedObject as? String else { return }
        AppState.shared.openSession(r, access: r.access(aid))
    }

    @objc private func menuOpenBeside() { if let r = menuNode?.resource { AppState.shared.openSession(r, beside: true) } }
    @objc private func menuOpenInWindow() { if let r = menuNode?.resource { AppState.shared.openSession(r, newWindow: true) } }
    @objc private func menuShowInfo() { if let r = menuNode?.resource { main?.showInfo(for: r) } }
    @objc private func menuAskClaude() { if let r = menuNode?.resource { main?.askClaude(for: r, from: nil) } }

    @objc private func menuToggleFavourite() {
        guard let r = menuNode?.resource else { return }
        var f = favourites
        if let i = f.firstIndex(of: r.id) { f.remove(at: i) } else { f.append(r.id) }
        favourites = f
        reload()
    }

    @objc private func menuCopyAddress() {
        guard let r = menuNode?.resource else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(r.address, forType: .string)
    }

    @objc private func menuExpandAll() { if let n = menuNode { outline.expandItem(n, expandChildren: true) } }
    @objc private func menuCollapseAll() { if let n = menuNode { outline.collapseItem(n, collapseChildren: true) } }
}

// MARK: - Cell

final class SidebarCell: NSTableCellView {
    private let statusImage = NSImageView()
    private var statusLabel: String?

    init(symbol: String, symbolLabel: String, title: String) {
        super.init(frame: .zero)
        let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: symbolLabel) ?? NSImage())
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.setContentHuggingPriority(.required, for: .horizontal)
        let t = UI.label(title)
        t.setContentCompressionResistancePriority(.defaultLow + 20, for: .horizontal)
        statusImage.translatesAutoresizingMaskIntoConstraints = false
        statusImage.setContentHuggingPriority(.required, for: .horizontal)
        statusImage.setContentCompressionResistancePriority(.required, for: .horizontal)
        imageView = icon
        textField = t
        let stack = UI.hstack([icon, t, UI.spacer(), statusImage], spacing: 5)
        stack.setClippingResistancePriority(.defaultLow, for: .horizontal)
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        statusImage.isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func setStatus(_ status: ResourceStatus) {
        let label: String?
        let color: NSColor
        switch status {
        case .none: label = nil; color = .clear
        case .sessionOpen: label = L("Session open"); color = .tertiaryLabelColor
        case let .warning(key): label = Lf("Warning: %@", L(key)); color = .systemOrange
        case .routeProblem: label = L("Route not confirmed"); color = .systemRed
        }
        statusLabel = label
        if let symbol = status.symbol, let label {
            let size: CGFloat = { if case .sessionOpen = status { return 6 } else { return 11 } }()
            statusImage.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?
                .withSymbolConfiguration(.init(pointSize: size, weight: .regular))
            statusImage.contentTintColor = color
            statusImage.toolTip = label
            statusImage.isHidden = false
        } else {
            statusImage.isHidden = true
        }
    }

    override func accessibilityLabel() -> String? {
        [textField?.stringValue, imageView?.image?.accessibilityDescription, statusLabel].compactMap { $0 }.joined(separator: ", ")
    }
}
