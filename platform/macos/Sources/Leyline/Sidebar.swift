import AppKit
import LeylineFFI
import LeylineKit

/// One row of the sidebar.
final class SidebarNode: NSObject {
    enum Kind {
        case workspace(LoadedWorkspace)
        case space(LoadedWorkspace, SpaceNode)
        case location(LoadedWorkspace, space: String, LocationNode)
        case resource(LoadedWorkspace, ResourceNode)
        /// A git workspace's status line (ADR 0029): not selectable, no tab.
        case git(LoadedWorkspace)
        /// New Space… under the header of a workspace without spaces (issue
        /// #91): a button, not selectable.
        case newSpace(LoadedWorkspace)
    }

    let kind: Kind
    /// Stable across reloads: the workspace's folder and the file of the row.
    let key: String
    /// The space folder of a space's, location's or resource's row.
    let space: String?
    var children: [SidebarNode] = []

    init(_ kind: Kind, key: String, space: String? = nil) {
        self.kind = kind
        self.key = key
        self.space = space
    }

    var isGroup: Bool { if case .workspace = kind { true } else { false } }

    /// The tab that selecting this row shows.
    var content: TabContent? {
        switch kind {
        case .workspace: nil
        case let .space(w, s): .overview(workspace: w.id, space: s.folder, locationFile: nil)
        case let .location(w, space, l): .overview(workspace: w.id, space: space, locationFile: l.file)
        case let .resource(w, r): .resource(workspace: w.id, file: r.file)
        case .git, .newSpace: nil
        }
    }

    /// The object id, if the row has one, for automation.
    @MainActor var objectID: String? {
        switch kind {
        case .workspace(let w): w.tree.workspace.id
        case .space(_, let s): s.id
        case .location(_, _, let l): l.id
        case .resource(_, let r): r.id
        case .git, .newSpace: nil
        }
    }
}

/// The outline: each workspace is a section with its spaces, locations and
/// resources, and a filter field above it.
@MainActor
final class SidebarViewController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSSearchFieldDelegate {
    var onSelect: ((TabContent) -> Void)?
    /// Whether resources of a workspace can be moved: it can be written.
    var canMove: ((LoadedWorkspace) -> Bool)?
    /// A resource was dropped where it can go (issue #97).
    var onMove: ((LoadedWorkspace, ResourceNode, ResourceMoveTarget) -> Void)?
    /// A resource was dropped where it cannot go: the reason is shown.
    var onRefusedMove: ((ResourceNode, ResourceMoveRefusal) -> Void)?
    /// The header of a workspace without spaces was selected.
    var onSelectWorkspace: ((LoadedWorkspace) -> Void)?
    /// Double-click, Return or the context menu on a resource row (ADR 0020).
    var onOpenResource: ((LoadedWorkspace, ResourceNode, String?, Bool) -> Void)?
    /// The New Space… row of a workspace without spaces.
    var onNewSpace: ((LoadedWorkspace) -> Void)?
    /// Log In As… on an SSH or SFTP entry of a resource (its context menu).
    var onLogInAs: ((LoadedWorkspace, ResourceNode, String) -> Void)?
    /// New and Edit items for spaces and resources, for a row's context menu.
    var objectItems: ((SidebarNode.Kind) -> [NSMenuItem])?
    private let filterField = NSSearchField()
    private let outline = SidebarOutlineView()
    private var roots: [SidebarNode] = []
    private var filter = ""
    private var reloading = false
    /// Rows the person collapsed, kept on this computer only (HIG, Outline
    /// views: retain expansion state).
    private var collapsed = Set(UserDefaults.standard.stringArray(forKey: SidebarViewController.collapsedKey) ?? []) {
        didSet { UserDefaults.standard.set(Array(collapsed.sorted().suffix(2000)), forKey: Self.collapsedKey) }
    }
    static let collapsedKey = "SidebarCollapsedRows"
    /// A drop that the last check refused, and the row it was over: if the
    /// drag ends there, the reason is shown.
    private var refusedDrop: (row: Int, node: ResourceNode, reason: ResourceMoveRefusal)?

    override func loadView() {
        let v = NSView()
        filterField.placeholderString = L("Filter")
        filterField.setAccessibilityLabel(L("Filter the sidebar"))
        filterField.setAccessibilityIdentifier("sidebar.filter")
        filterField.toolTip = L("Filter by name, address, platform or id (⌥⌘F)")
        filterField.sendsSearchStringImmediately = true
        filterField.target = self
        filterField.action = #selector(filterChanged)
        filterField.delegate = self
        filterField.translatesAutoresizingMaskIntoConstraints = false

        let column = NSTableColumn(identifier: .init("main"))
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.style = .sourceList
        outline.floatsGroupRows = false
        outline.allowsEmptySelection = true
        outline.dataSource = self
        outline.delegate = self
        outline.setAccessibilityLabel(L("Workspaces"))
        outline.setAccessibilityIdentifier("sidebar.tree")
        outline.target = self
        outline.doubleAction = #selector(openClickedRow)
        outline.onReturn = { [weak self] option in self?.openSelectedRow(newTab: option) }
        outline.menuForRow = { [weak self] row in self?.rowMenu(row: row) }
        outline.onHoverChange = { [weak self] in self?.updateAccessButtons() }
        // Dragging a resource onto another row sets its parent or location
        // (HIG, Drag and drop: the context menu offers the same moves).
        outline.registerForDraggedTypes([Self.resourceType])
        outline.setDraggingSourceOperationMask(.move, forLocal: true)
        outline.setDraggingSourceOperationMask([], forLocal: false)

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
        NotificationCenter.default.addObserver(self, selector: #selector(reachabilityChanged), name: ReachabilityCenter.changed, object: nil)
        reload()
    }

    /// Updates the marks of the rows that have views, without a reload.
    @objc private func reachabilityChanged() {
        outline.enumerateAvailableRowViews { _, row in
            guard let node = outline.item(atRow: row) as? SidebarNode, case let .resource(w, r) = node.kind,
                  let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarCell else { return }
            cell.setReachability(ReachabilityCenter.shared.state(w.id, resource: r.id))
        }
    }

    /// The resources whose rows are on screen, by workspace.
    var shownResources: [(LoadedWorkspace, [String])] {
        let rows = outline.rows(in: outline.visibleRect)
        var found: [UUID: (LoadedWorkspace, [String])] = [:]
        for row in rows.location..<(rows.location + rows.length) {
            guard let node = outline.item(atRow: row) as? SidebarNode, case let .resource(w, r) = node.kind, let id = r.id else { continue }
            found[w.id, default: (w, [])].1.append(id)
        }
        return Array(found.values)
    }

    // MARK: Tree

    private func buildTree() -> [SidebarNode] {
        WorkspaceStore.shared.workspaces.map { workspace in
            let base = workspace.url.path
            let root = SidebarNode(.workspace(workspace), key: base)
            let tree = TreeFilter.apply(filter, to: workspace.tree)
            // The git line comes first under the header, and no filter hides it.
            let line = GitWorkspaceModel.isGitWorkspace(workspace) ? [SidebarNode(.git(workspace), key: "\(base)#git")] : []
            root.children = line + tree.spaces.map { space in
                // A resource is nested under its parent among the rows that
                // the filter keeps (issue #97).
                func resources(_ list: [ResourceBranch]) -> [SidebarNode] {
                    list.map { branch in
                        let node = SidebarNode(.resource(workspace, branch.node), key: "\(base)/\(branch.node.file)", space: space.folder)
                        node.children = resources(branch.children)
                        return node
                    }
                }
                let nested = ResourceTree.nest(space)
                let node = SidebarNode(.space(workspace, space), key: "\(base)/spaces/\(space.folder)", space: space.folder)
                node.children = zip(space.locations, nested.locations).map { location, list in
                    let l = SidebarNode(.location(workspace, space: space.folder, location), key: "\(base)/\(location.file)", space: space.folder)
                    l.children = resources(list)
                    return l
                } + resources(nested.top)
                return node
            }
            // Without spaces the header alone does not look like anything to
            // click: the next step is a row (HIG, Writing).
            if workspace.tree.spaces.isEmpty, workspace.writing.refusal == nil, filter.isEmpty {
                root.children.append(SidebarNode(.newSpace(workspace), key: "\(base)#newSpace"))
            }
            return root
        }
    }

    func reload() {
        let selectedKey = (outline.item(atRow: outline.selectedRow) as? SidebarNode)?.key
        roots = buildTree()
        // A git workspace's line has appeared: read its status and start its
        // fetch by itself (ADR 0029). Does nothing a second time.
        for workspace in WorkspaceStore.shared.workspaces { GitAutos.shared.begin(workspace) }
        // Nothing to filter with no workspace open (HIG, Search fields: a
        // control that cannot act is dimmed).
        filterField.isEnabled = !WorkspaceStore.shared.workspaces.isEmpty
        reloading = true
        outline.reloadData()
        func expand(_ nodes: [SidebarNode]) {
            for n in nodes where !n.children.isEmpty {
                if !filter.isEmpty || !collapsed.contains(n.key) {
                    outline.expandItem(n)
                    expand(n.children)
                }
            }
        }
        expand(roots)
        if let selectedKey, let node = find(selectedKey) {
            outline.selectRowIndexes([outline.row(forItem: node)], byExtendingSelection: false)
        }
        reloading = false
    }

    private func find(_ key: String, in nodes: [SidebarNode]? = nil) -> SidebarNode? {
        for n in nodes ?? roots {
            if n.key == key { return n }
            if let c = find(key, in: n.children) { return c }
        }
        return nil
    }

    private func find(where test: (SidebarNode) -> Bool, in nodes: [SidebarNode]? = nil) -> SidebarNode? {
        for n in nodes ?? roots {
            if test(n) { return n }
            if let c = find(where: test, in: n.children) { return c }
        }
        return nil
    }

    /// Selects the row for a tab's content without opening anything, so the
    /// tree follows the active tab.
    /// A note or procedure has no row, so nothing is selected then.
    func reveal(_ content: TabContent?) {
        guard let content = content?.sidebarContent, let node = find(where: { $0.content == content }) else {
            reloading = true
            outline.deselectAll(nil)
            reloading = false
            return
        }
        select(node, notify: false)
    }

    /// Selects a workspace's header row without opening anything.
    func reveal(workspace id: UUID) {
        guard let node = roots.first(where: { if case let .workspace(w) = $0.kind { w.id == id } else { false } }) else { return }
        select(node, notify: false)
    }

    /// Selects the row of the object with this id, and opens it. For automation.
    @discardableResult
    func select(objectID: String) -> Bool {
        guard let node = find(where: { $0.objectID == objectID }), outlineView(outline, shouldSelectItem: node) else { return false }
        select(node, notify: true)
        return true
    }

    private func select(_ node: SidebarNode, notify: Bool) {
        var chain: [SidebarNode] = []
        var parent = outline.parent(forItem: node) as? SidebarNode
        while let p = parent {
            chain.insert(p, at: 0)
            parent = outline.parent(forItem: p) as? SidebarNode
        }
        reloading = !notify
        for p in chain { outline.expandItem(p) }
        let row = outline.row(forItem: node)
        if row >= 0 {
            outline.selectRowIndexes([row], byExtendingSelection: false)
            outline.scrollRowToVisible(row)
        }
        reloading = false
        if notify, let content = node.content { onSelect?(content) }
    }

    /// The first space of the most recently opened workspace, for a new window.
    var firstSpace: TabContent? {
        find(where: { if case .space = $0.kind { true } else { false } })?.content
    }

    func focusTree() { view.window?.makeFirstResponder(outline) }

    /// A row's context menu: a resource's Connect With first, then New and
    /// Edit for spaces and resources (ADR 0023).
    private func rowMenu(row: Int) -> NSMenu? {
        // The git status line and the New Space… row have no menu.
        if let node = outline.item(atRow: row) as? SidebarNode, !Self.isContent(node) { return nil }
        let menu = NSMenu()
        for item in connectItems(row: row) { menu.addItem(item) }
        if let node = outline.item(atRow: row) as? SidebarNode, let items = objectItems?(node.kind), !items.isEmpty {
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            for item in items { menu.addItem(item) }
        }
        return menu.items.isEmpty ? nil : menu
    }
    func focusFilter() { view.window?.makeFirstResponder(filterField) }

    /// The workspace of the selected row, if any.
    var selectedWorkspace: LoadedWorkspace? {
        guard let node = outline.item(atRow: outline.selectedRow) as? SidebarNode else { return nil }
        switch node.kind {
        case let .workspace(w), let .space(w, _), let .location(w, _, _), let .resource(w, _), let .git(w), let .newSpace(w): return w
        }
    }

    @objc private func filterChanged() {
        filter = filterField.stringValue
        reload()
    }

    func setFilter(_ text: String) {
        filterField.stringValue = text
        filterChanged()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(NSResponder.moveDown(_:)) {
            focusTree()
            if outline.selectedRow < 0, let first = (0..<outline.numberOfRows).first(where: { row in
                guard let node = outline.item(atRow: row) as? SidebarNode, !node.isGroup else { return false }
                return Self.isContent(node)
            }) {
                outline.selectRowIndexes([first], byExtendingSelection: false)
            }
            return true
        }
        if sel == #selector(NSResponder.cancelOperation(_:)), !filterField.stringValue.isEmpty {
            setFilter("")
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

    /// A workspace's header is selectable only when it has no spaces: it is
    /// then the only row that leads to the workspace.
    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        if let node = item as? SidebarNode, !Self.isContent(node) { return false }
        guard case let .workspace(w)? = (item as? SidebarNode)?.kind else { return true }
        return w.tree.spaces.isEmpty
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? SidebarNode else { return nil }
        switch node.kind {
        case let .workspace(w):
            let cell = SidebarCell(symbol: nil, symbolLabel: nil,
                                   title: Self.headerTitle(w, among: WorkspaceStore.shared.workspaces), group: true)
            cell.setProblems(w.report.summary.problems, extra: nil)
            cell.toolTip = Self.headerHelp(w)
            return cell
        case let .space(_, s):
            let cell = SidebarCell(symbol: "square.3.layers.3d", symbolLabel: L("Space"), title: D(s.name), tint: s.colour?.system)
            cell.setProblems(s.problems, extra: nil)
            return cell
        case let .location(w, space, l):
            let cell = SidebarCell(symbol: "building.2", symbolLabel: L("Location"), title: D(l.name),
                                   tint: (l.colour ?? w.space(space)?.colour)?.system)
            cell.setProblems(l.problems, extra: nil)
            return cell
        case let .newSpace(w):
            return NewSpaceCell { [weak self] in self?.onNewSpace?(w) }
        case let .git(w):
            let cell = GitStatusCell(workspaceID: w.id)
            cell.onAction = { [weak self] action in GitLineActions.perform(action, in: w.id, host: self?.view.window) }
            return cell
        case let .resource(w, r):
            let cell = SidebarCell(
                symbol: Format.resourceSymbol(r, in: w),
                symbolLabel: r.resourceType.map(Format.resourceType) ?? L("Resource"),
                title: D(r.name),
                tint: r.colour?.system,
                accessory: accessButtons(w, r)
            )
            cell.setProblems(r.problems, extra: r.status == .discovered ? L("Discovered, not confirmed by a person") : nil)
            cell.toolTip = [r.name, r.address, r.platform].compactMap { $0.map(D) }.joined(separator: " · ")
            cell.setReachability(ReachabilityCenter.shared.state(w.id, resource: r.id))
            return cell
        }
    }

    /// Whether a row shows an object: not the git line or the New Space… row,
    /// which only hold a button.
    private static func isContent(_ node: SidebarNode) -> Bool {
        switch node.kind {
        case .git, .newSpace: false
        default: true
        }
    }

    /// A workspace header's title: its name, and the name of its folder or
    /// file after it when another open workspace has the same name (a clone
    /// beside its original), so the two can be told apart.
    static func headerTitle(_ workspace: LoadedWorkspace, among all: [LoadedWorkspace]) -> String {
        let same = all.filter { $0.name == workspace.name }.count
        guard same > 1 else { return workspace.name }
        return Lf("%@ · %@", workspace.name, D(workspace.url.lastPathComponent))
    }

    /// A workspace header's help tag: the name of its folder or file, then
    /// where it is (HIG, Offering help: say what the control is).
    static func headerHelp(_ workspace: LoadedWorkspace) -> String {
        D(workspace.url.lastPathComponent) + "\n" + D(workspace.url.path)
    }

    /// The height of a source list's group row, at every sidebar icon size.
    /// With `heightOfRowByItem`, AppKit no longer chooses it, and the section
    /// headers would be as high as the other rows.
    private static let groupRowHeight: CGFloat = 19

    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        if case .git? = (item as? SidebarNode)?.kind { return GitStatusCell.rowHeight }
        return (item as? SidebarNode)?.isGroup == true ? Self.groupRowHeight : outlineView.rowHeight
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        SidebarRowView()
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        updateAccessButtons()
        guard !reloading, let node = outline.item(atRow: outline.selectedRow) as? SidebarNode else { return }
        if case let .workspace(w) = node.kind {
            onSelectWorkspace?(w)
        } else if let content = node.content {
            onSelect?(content)
        }
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        if !reloading, filter.isEmpty, let node = notification.userInfo?["NSObject"] as? SidebarNode { collapsed.insert(node.key) }
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        if !reloading, filter.isEmpty, let node = notification.userInfo?["NSObject"] as? SidebarNode { collapsed.remove(node.key) }
    }

    // MARK: Moving resources

    /// The pasteboard type of a resource's row while it is dragged. Only
    /// this window takes it; the drag carries the row's key.
    static let resourceType = NSPasteboard.PasteboardType((Bundle.main.bundleIdentifier ?? "leyline") + ".sidebar-resource")

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> (any NSPasteboardWriting)? {
        guard let node = item as? SidebarNode, case let .resource(w, _) = node.kind, canMove?(w) ?? false else { return nil }
        let item = NSPasteboardItem()
        item.setString(node.key, forType: Self.resourceType)
        return item
    }

    private func dragged(_ info: any NSDraggingInfo) -> SidebarNode? {
        guard (info.draggingSource as? NSOutlineView) === outline,
              let key = info.draggingPasteboard.string(forType: Self.resourceType) else { return nil }
        return find(key)
    }

    /// What a drop of `node` on `target` does.
    private enum Drop {
        case move(LoadedWorkspace, ResourceNode, ResourceMoveTarget)
        case refused(ResourceNode, ResourceMoveRefusal)
        /// Nothing to do, such as onto its own parent.
        case nothing
    }

    private func drop(_ node: SidebarNode, on target: SidebarNode) -> Drop {
        guard case let .resource(w, resource) = node.kind, let folder = node.space else { return .nothing }
        let targetWorkspace: LoadedWorkspace
        switch target.kind {
        case .workspace, .git, .newSpace: return .nothing
        case let .space(tw, _), let .location(tw, _, _), let .resource(tw, _): targetWorkspace = tw
        }
        // A parent stays in its space; links cover other spaces (data model).
        guard targetWorkspace.id == w.id, target.space == folder else { return .refused(resource, .otherSpace) }
        guard let space = w.space(folder) else { return .nothing }
        switch target.kind {
        case .workspace, .git, .newSpace:
            return .nothing
        case .space:
            return resource.parent == nil ? .nothing : .move(w, resource, .topLevel)
        case let .location(_, _, location):
            guard let id = location.id else { return .nothing }
            let there = location.resources.contains { $0.file == resource.file }
            return there && resource.parent == nil ? .nothing : .move(w, resource, .location(id: id, name: location.name))
        case let .resource(_, parent):
            switch ResourceTree.refusal(moving: resource, under: parent, in: space) {
            case nil: return .move(w, resource, .parent(id: parent.id ?? "", name: parent.name))
            case .alreadyThere?: return .nothing
            case let reason?: return .refused(resource, reason == .targetWithoutID ? .targetWithoutID(parent.name) : .refusal(reason, parent.name))
            }
        }
    }

    func outlineView(_ outlineView: NSOutlineView, validateDrop info: any NSDraggingInfo, proposedItem item: Any?,
                     proposedChildIndex index: Int) -> NSDragOperation {
        refusedDrop = nil
        guard let node = dragged(info), var target = item as? SidebarNode else { return [] }
        // Rows keep their order by name, so a drop between rows is a drop
        // on the row that holds them.
        if index != NSOutlineViewDropOnItemIndex { outlineView.setDropItem(target, dropChildIndex: NSOutlineViewDropOnItemIndex) }
        if target === node { return [] }
        target = find(target.key) ?? target
        switch drop(node, on: target) {
        case .move: return .move
        case let .refused(resource, reason):
            refusedDrop = (outlineView.row(forItem: target), resource, reason)
            return []
        case .nothing: return []
        }
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: any NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        refusedDrop = nil
        guard let node = dragged(info), let target = item as? SidebarNode,
              case let .move(w, resource, to) = drop(node, on: target) else { return false }
        DebugBridge.log("sidebar drop file=\(resource.file.debugDescription) target=\(target.key.debugDescription)")
        onMove?(w, resource, to)
        return true
    }

    /// A drag that ended over a row that refused it says why, as the
    /// keyboard's Move Under… does, so a refusal is never silent.
    func outlineView(_ outlineView: NSOutlineView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint,
                     operation: NSDragOperation) {
        defer { refusedDrop = nil }
        guard operation == [], let refused = refusedDrop, let window = outlineView.window else { return }
        let point = outlineView.convert(window.convertPoint(fromScreen: screenPoint), from: nil)
        guard outlineView.row(at: point) == refused.row else { return }
        DebugBridge.log("sidebar drop refused file=\(refused.node.file.debugDescription) reason=\(refused.reason)")
        onRefusedMove?(refused.node, refused.reason)
    }

    /// Each row's frame by its key, and where the list is scrolled, for the
    /// layout stability test.
    var debugLayout: (rows: [String: NSRect], scroll: NSPoint) {
        var rows: [String: NSRect] = [:]
        for row in 0..<outline.numberOfRows {
            if let node = outline.item(atRow: row) as? SidebarNode { rows[node.key] = outline.rect(ofRow: row) }
        }
        return (rows, outline.enclosingScrollView?.contentView.bounds.origin ?? .zero)
    }

    /// The resource of the selected row, if the row is a resource.
    var selectedResource: (LoadedWorkspace, ResourceNode)? {
        guard let node = outline.item(atRow: outline.selectedRow) as? SidebarNode, case let .resource(w, r) = node.kind else { return nil }
        return (w, r)
    }

    /// The selected row's name, for tests.
    var selectedRowName: String? {
        guard let node = outline.item(atRow: outline.selectedRow) as? SidebarNode, case let .resource(_, r) = node.kind else { return nil }
        return r.name
    }

    /// The rows as shown, indented two spaces a level, with `*` after the
    /// selected one, for the Debug bridge and tests.
    var debugRows: [String] {
        (0..<outline.numberOfRows).compactMap { row in
            guard let node = outline.item(atRow: row) as? SidebarNode else { return nil }
            let name: String = switch node.kind {
            case let .workspace(w): w.name
            case let .space(_, s): s.name
            case let .location(_, _, l): l.name
            case let .resource(_, r): r.name
            case let .git(w): "[git] " + GitLine.of(.live(w.id)).text
            case .newSpace: "[new space]"
            }
            let mark = outline.isExpandable(node) ? (outline.isItemExpanded(node) ? "v " : "> ") : ""
            let selected = row == outline.selectedRow ? " *" : ""
            return String(repeating: "  ", count: outline.level(forRow: row)) + mark + name + selected
        }
    }

    /// Simulates a drop of one row on another, for the Debug bridge: it
    /// takes the same checks and the same path as a drag.
    @discardableResult
    func debugDrop(file: String, onto targetID: String) -> Bool {
        guard let node = find(where: { if case let .resource(_, r) = $0.kind { r.file == file } else { false } }),
              let target = find(where: { $0.objectID == targetID }) else { return false }
        switch drop(node, on: target) {
        case let .move(w, resource, to):
            DebugBridge.log("sidebar drop file=\(resource.file.debugDescription) target=\(target.key.debugDescription)")
            onMove?(w, resource, to)
            return true
        case let .refused(resource, reason):
            DebugBridge.log("sidebar drop refused file=\(resource.file.debugDescription) reason=\(reason)")
            onRefusedMove?(resource, reason)
            return false
        case .nothing:
            return false
        }
    }
}

/// A row whose selection the system draws in its subtle, unemphasised form,
/// also while the sidebar has focus (ADR 0020: selection is never a loud fill).
final class SidebarRowView: NSTableRowView {
    override var isEmphasized: Bool {
        get { false }
        set {}
    }
}

/// The New Space… row: a link-coloured button, as the git line's step.
@MainActor
final class NewSpaceCell: NSTableCellView {
    private let press: () -> Void

    init(press: @escaping () -> Void) {
        self.press = press
        super.init(frame: .zero)
        let button = NSButton(title: "", target: self, action: #selector(pressed))
        button.isBordered = false
        button.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
        button.imagePosition = .imageLeading
        button.contentTintColor = .linkColor
        button.attributedTitle = NSAttributedString(string: LO("New Space…"), attributes: [
            .font: NSFont.systemFont(ofSize: NSFont.systemFontSize), .foregroundColor: NSColor.linkColor,
        ])
        button.setAccessibilityIdentifier("sidebar.newSpaceRow")
        button.translatesAutoresizingMaskIntoConstraints = false
        addSubview(button)
        NSLayoutConstraint.activate([
            button.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            button.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
            button.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    @objc private func pressed() { press() }
}

/// A row: symbol, name, and a status symbol for problems from the check. The
/// status has a label for VoiceOver and a tooltip; the details say it in text.
final class SidebarCell: NSTableCellView {
    private let status = NSImageView()
    private var statusText: String?
    /// A resource's reachability mark, the only round mark in a row.
    private let mark = NSImageView()
    private var markText: String?
    /// The workspace's name, on its header row.
    private var header: String?
    /// Controls at the trailing edge, after the status: a resource's access
    /// buttons (SidebarAccessButtons.swift).
    private(set) var accessory: NSView?

    init(symbol: String?, symbolLabel: String?, title: String, tint: NSColor? = nil, group: Bool = false, accessory: NSView? = nil) {
        super.init(frame: .zero)
        let text = NSTextField(labelWithString: title)
        // A long name loses its middle, not its end, which often tells
        // names apart (router-core-01, router-core-02), and the whole name
        // shows on hover over a cut one (HIG, Sidebars: keep names short,
        // and show the full text where it is cut).
        text.lineBreakMode = .byTruncatingMiddle
        text.allowsExpansionToolTips = true
        text.translatesAutoresizingMaskIntoConstraints = false
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        if group {
            // The workspace's header. The secondary colour measured about
            // 2.2:1 on the sidebar's material, under HIG's 4.5:1 (HIG, Color
            // and Accessibility); the label colour with the weight still sets
            // it apart from the rows.
            // An attributed string: a source list restyles a group row's
            // plain text field in its own grey, and keeps explicit attributes.
            text.attributedStringValue = NSAttributedString(string: title, attributes: [
                .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold),
                .foregroundColor: NSColor.labelColor,
            ])
        }
        // A source list restyles a group row's `textField` in its own grey
        // (about 2.2:1), so the workspace's header is not one.
        if group { header = title } else { textField = text }
        var views: [NSView] = []
        if let symbol {
            let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: symbolLabel) ?? NSImage())
            icon.setContentHuggingPriority(.required, for: .horizontal)
            // Colour beside the symbol and name, never alone (HIG, Color).
            icon.contentTintColor = tint
            imageView = icon
            views.append(icon)
        }
        status.setContentHuggingPriority(.required, for: .horizontal)
        status.setContentCompressionResistancePriority(.required, for: .horizontal)
        status.isHidden = true
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        mark.setContentHuggingPriority(.required, for: .horizontal)
        mark.setContentCompressionResistancePriority(.required, for: .horizontal)
        mark.isHidden = true
        views += [text, spacer, mark, status]
        if let accessory {
            self.accessory = accessory
            views.append(accessory)
        }
        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.spacing = 5
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.setClippingResistancePriority(.defaultLow, for: .horizontal)
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// The most of its own width that a name keeps beside the buttons: a
    /// short name shows whole, a long one keeps this much (HIG, Sidebars).
    static let nameReserve: CGFloat = 150

    override func layout() {
        super.layout()
        fitAccessory()
    }

    /// Gives the name its room first, then the access buttons what is left:
    /// a button for each entry, else one that opens them as a menu, else
    /// nothing. Sets only what changes, so layout settles after one pass.
    private func fitAccessory() {
        guard let buttons = accessory as? SidebarAccessButtons, buttons.wantsShown,
              let text = textField, bounds.width > 0 else { return }
        var others: CGFloat = 0
        var visible = 3 // the name, the spacer and the buttons
        if let icon = imageView { others += icon.fittingSize.width; visible += 1 }
        if !status.isHidden { others += status.fittingSize.width; visible += 1 }
        if !mark.isHidden { others += mark.fittingSize.width; visible += 1 }
        let name = min(ceil(text.attributedStringValue.size().width) + 4, Self.nameReserve)
        let room = bounds.width - 6 - others - CGFloat(visible - 1) * 5 - name
        let fit: SidebarAccessButtons.Fit
        if buttons.entryCount == 0 || room >= buttons.expandedWidth {
            fit = .expanded
        } else if room >= SidebarAccessButtons.buttonSize {
            fit = .compact
        } else {
            fit = .none
        }
        buttons.fit = fit
    }

    func setReachability(_ state: ReachabilityCenter.State) {
        let text = ReachabilityText.text(state)
        guard text != markText || mark.isHidden else { return }
        markText = text
        mark.image = NSImage(systemSymbolName: ReachabilityText.symbol(state.mark), accessibilityDescription: text)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .regular))
        mark.contentTintColor = ReachabilityText.color(state.mark)
        mark.toolTip = text
        mark.setAccessibilityIdentifier("sidebar.reachability")
        mark.isHidden = false
        needsLayout = true
    }

    func setProblems(_ counts: ProblemCounts, extra: String?) {
        let symbol: String?
        let color: NSColor
        if counts.errors > 0 {
            symbol = "xmark.octagon.fill"
            color = .systemRed
        } else if counts.warnings > 0 {
            symbol = "exclamationmark.triangle.fill"
            color = .systemOrange
        } else if extra != nil {
            // Not round: only the reachability mark is.
            symbol = "questionmark.diamond"
            color = .secondaryLabelColor
        } else {
            symbol = nil
            color = .clear
        }
        let parts = [counts.errors + counts.warnings > 0 ? Format.counts(counts) : nil, extra].compactMap { $0 }
        statusText = parts.isEmpty ? nil : parts.joined(separator: ", ")
        if let symbol, let statusText {
            status.image = NSImage(systemSymbolName: symbol, accessibilityDescription: statusText)?
                .withSymbolConfiguration(.init(pointSize: 11, weight: .regular))
            status.contentTintColor = color
            status.toolTip = statusText
            status.isHidden = false
        } else {
            status.isHidden = true
        }
    }

    override func accessibilityLabel() -> String? {
        [textField?.stringValue ?? header, imageView?.image?.accessibilityDescription, markText, statusText].compactMap { $0 }.joined(separator: ", ")
    }
}
