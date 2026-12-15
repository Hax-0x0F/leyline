import AppKit
import LeylineFFI
import LeylineKit

/// A resource row's buttons at its trailing edge: one for each access entry
/// that opens in this version, with its protocol's symbol (issue #99). They
/// show on the row under the pointer and on the selected rows, and one click
/// opens that entry; with Option, in a new tab, as a double click does.
///
/// HIG, Buttons: image buttons without a border, a help tag for each (HIG,
/// Offering help: where it connects, in a short fragment). HIG,
/// Accessibility: each button is 20×20 pt, the macOS minimum, and has a
/// label. The buttons never take focus: the keyboard and VoiceOver reach the
/// same entries through the row's Connect With menu (HIG, Context menus).
/// Entries that do not open here get no button, since a click could only
/// refuse; the menu lists them.
///
/// The resource's name comes first (HIG, Sidebars: a row keeps its title;
/// Layout: give the content the room it needs). The cell measures what is
/// left beside the name (`SidebarCell.fitAccessory`): too narrow for a
/// button for each entry, the row shows one button that opens the entries
/// as a menu, as Connect With does; narrower still, nothing, and Connect
/// With and the double click still open them.
final class SidebarAccessButtons: NSStackView {
    /// How much of the row's width the buttons take.
    enum Fit: Equatable { case expanded, compact, none }

    /// The resource's id, or its file, for identifiers.
    let resourceKey: String
    private let entries: () -> [AccessDetails]
    private let open: (_ access: String, _ newTab: Bool) -> Void
    private var built = false
    /// Whether the row asks for the buttons (hover or selection), also when
    /// it has no room for them.
    private(set) var wantsShown = false
    private var compactButton: NSButton?
    /// What the row has room for; the cell sets it.
    var fit: Fit = .expanded {
        didSet {
            guard fit != oldValue else { return }
            applyFit()
        }
    }

    /// `entries` is read the first time the buttons show, so rows that never
    /// show them never resolve their entries.
    init(resourceKey: String, entries: @escaping () -> [AccessDetails], open: @escaping (_ access: String, _ newTab: Bool) -> Void) {
        self.resourceKey = resourceKey
        self.entries = entries
        self.open = open
        super.init(frame: .zero)
        orientation = .horizontal
        spacing = 2
        isHidden = true
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// Whether the buttons show. A row without an entry that opens shows
    /// nothing, and keeps no gap for it.
    var isShown: Bool {
        get { !isHidden }
        set {
            wantsShown = newValue
            if newValue { build() }
            applyFit()
        }
    }

    /// The buttons that show, in the entries' order: one for each entry, or
    /// the one that opens the menu, once they have shown.
    var buttons: [NSButton] { arrangedSubviews.compactMap { $0 as? NSButton }.filter { !$0.isHidden } }

    /// How many entry buttons there are, to measure the room they need.
    var entryCount: Int { arrangedSubviews.filter { $0 !== compactButton }.count }

    /// The width of one button for each entry.
    var expandedWidth: CGFloat {
        let n = CGFloat(entryCount)
        return n > 0 ? n * Self.buttonSize + (n - 1) * 2 : 0
    }

    static let buttonSize: CGFloat = 20

    private func build() {
        guard !built else { return }
        built = true
        for entry in entries() where SessionOpening.opens(entry.protocol) {
            addArrangedSubview(button(entry))
        }
        // One entry needs no menu: its own button is as narrow.
        if entryCount > 1 {
            let more = menuButton()
            more.isHidden = true
            compactButton = more
            addArrangedSubview(more)
        }
    }

    private func applyFit() {
        let compact = fit == .compact && compactButton != nil
        for view in arrangedSubviews { view.isHidden = compact ? view !== compactButton : view === compactButton }
        isHidden = !wantsShown || arrangedSubviews.isEmpty || fit == .none
    }

    /// The one button of a narrow row: it opens the entries as a menu.
    private func menuButton() -> NSButton {
        let image = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .regular))
        let button = NSButton(image: image ?? NSImage(), target: self, action: #selector(showMenu(_:)))
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleNone
        button.contentTintColor = .secondaryLabelColor
        button.refusesFirstResponder = true
        button.identifier = NSUserInterfaceItemIdentifier("connectWith")
        button.toolTip = LO("Connect With")
        button.setAccessibilityLabel(LO("Connect With"))
        button.setAccessibilityIdentifier("sidebar.access.\(resourceKey).connectWith")
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: Self.buttonSize),
            button.heightAnchor.constraint(equalToConstant: Self.buttonSize),
        ])
        return button
    }

    /// The entries as a menu, for the one button and for the Debug bridge.
    var entriesMenu: NSMenu {
        SessionOpening.connectMenu(entries: entries(), open: open)
    }

    @objc private func showMenu(_ sender: NSButton) {
        DebugBridge.log("sidebar access menu")
        entriesMenu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 2), in: sender)
    }

    /// Runs `access` as a press on its button does, or as its menu item
    /// does when the row shows the one button. For the Debug bridge.
    /// It sends the button's action and does not call `performClick`: in the
    /// test process, where no `NSApplication.run` is going, `performClick`
    /// leaves something behind that stops the main run loop a moment later.
    /// The process then ends with exit code 0 in the middle of the serialized
    /// suite and no summary line (docs/testing.md#a-test-run-that-ends-early).
    @discardableResult
    func press(access: String) -> Bool {
        if let button = buttons.first(where: { $0.identifier?.rawValue == access }) {
            _ = button.sendAction(button.action, to: button.target)
            return true
        }
        guard fit == .compact, let item = entriesMenu.items.first(where: { !$0.isAlternate && $0.accessibilityIdentifier() == "access.\(access)" }) as? ClosureMenuItem
        else { return false }
        _ = item.target?.perform(item.action, with: item)
        return true
    }

    private func button(_ entry: AccessDetails) -> NSButton {
        let name = SessionOpening.name(entry)
        let image = NSImage(systemSymbolName: Format.protocolSymbol(entry.protocol), accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .regular))
        let button = NSButton(image: image ?? NSImage(), target: self, action: #selector(press(_:)))
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleNone
        // Emergency access in orange, as the resource's details show it;
        // its help tag and label say it in words.
        button.contentTintColor = entry.emergency ? .systemOrange : .secondaryLabelColor
        // A click opens the entry and leaves the focus in the tree.
        button.refusesFirstResponder = true
        button.identifier = NSUserInterfaceItemIdentifier(entry.id)
        var help = [name, SessionOpening.place(entry)].compactMap { $0 }.joined(separator: " · ")
        if entry.emergency { help += " — " + LS("Emergency access") }
        button.toolTip = help
        button.setAccessibilityLabel(Lf("Connect %@", name) + (entry.emergency ? ", " + LS("Emergency access") : ""))
        button.setAccessibilityIdentifier("sidebar.access.\(resourceKey).\(entry.id)")
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: Self.buttonSize),
            button.heightAnchor.constraint(equalToConstant: Self.buttonSize),
        ])
        return button
    }

    @objc private func press(_ sender: NSButton) {
        guard let access = sender.identifier?.rawValue else { return }
        DebugBridge.log("sidebar access button access=\(access)")
        open(access, NSApp.currentEvent?.modifierFlags.contains(.option) ?? false)
    }
}

extension SidebarViewController {
    private var accessOutline: SidebarOutlineView? {
        view.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? SidebarOutlineView }.first
    }

    /// The buttons for a resource row.
    func accessButtons(_ workspace: LoadedWorkspace, _ node: ResourceNode) -> SidebarAccessButtons {
        SidebarAccessButtons(resourceKey: node.id ?? node.file,
                             entries: { SessionOpening.entries(workspace, node.file) ?? [] },
                             open: { [weak self] access, newTab in self?.onOpenResource?(workspace, node, access, newTab) })
    }

    /// Shows the buttons on the row under the pointer and on the selected
    /// rows, and hides them elsewhere. Only rows on screen have views, and a
    /// row that comes on screen gets its state in `didAdd`.
    func updateAccessButtons() {
        guard let outline = accessOutline else { return }
        let visible = outline.rows(in: outline.visibleRect)
        guard visible.length > 0 else { return }
        for row in visible.location..<(visible.location + visible.length) {
            updateAccessButtons(row: row, in: outline)
        }
    }

    private func updateAccessButtons(row: Int, in outline: SidebarOutlineView) {
        guard let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarCell,
              let buttons = cell.accessory as? SidebarAccessButtons else { return }
        buttons.isShown = row == outline.hoveredRow || outline.selectedRowIndexes.contains(row)
    }

    func outlineView(_ outlineView: NSOutlineView, didAdd rowView: NSTableRowView, forRow row: Int) {
        guard let outline = outlineView as? SidebarOutlineView else { return }
        updateAccessButtons(row: row, in: outline)
    }

    /// The resource rows that show their buttons, and each button's
    /// identifier, label and help tag, for the Debug bridge and tests.
    var debugAccessButtons: [String: [String]] {
        guard let outline = accessOutline else { return [:] }
        var shown: [String: [String]] = [:]
        for row in 0..<outline.numberOfRows {
            guard let node = outline.item(atRow: row) as? SidebarNode, case let .resource(_, r) = node.kind,
                  let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarCell,
                  let buttons = cell.accessory as? SidebarAccessButtons, buttons.isShown else { continue }
            shown[r.name] = buttons.buttons.map {
                "\($0.identifier?.rawValue ?? "-")|\($0.accessibilityLabel() ?? "-")|\($0.toolTip ?? "-")"
            }
        }
        return shown
    }

    /// Shows the buttons as the pointer over the row of `objectID` would, or
    /// over no row with `nil`. For the Debug bridge and tests: the bridge
    /// never moves the pointer.
    @discardableResult
    func debugHover(objectID: String?) -> Bool {
        guard let outline = accessOutline else { return false }
        guard let objectID else {
            outline.hoverPinned = false
            outline.hoveredRow = -1
            return true
        }
        let row = (0..<outline.numberOfRows).first { (outline.item(atRow: $0) as? SidebarNode)?.objectID == objectID } ?? -1
        // Never scrolls: a pointer only rests over rows on screen.
        guard row >= 0 else { return false }
        outline.hoverPinned = true
        outline.hoveredRow = row
        return true
    }

    /// Presses a shown button of the row of `objectID`, as a click does
    /// (`press(access:)` sends the action, see there).
    @discardableResult
    func debugPressAccess(objectID: String, access: String) -> Bool {
        guard let outline = accessOutline,
              let row = (0..<outline.numberOfRows).first(where: { (outline.item(atRow: $0) as? SidebarNode)?.objectID == objectID }),
              let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarCell,
              let buttons = cell.accessory as? SidebarAccessButtons, buttons.isShown else { return false }
        return buttons.press(access: access)
    }

    /// The items of the menu that a narrow row's one button opens, by
    /// identifier, or `nil` when the row shows a button for each entry.
    func debugCompactMenu(objectID: String) -> [String]? {
        guard let outline = accessOutline,
              let row = (0..<outline.numberOfRows).first(where: { (outline.item(atRow: $0) as? SidebarNode)?.objectID == objectID }),
              let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarCell,
              let buttons = cell.accessory as? SidebarAccessButtons, buttons.isShown, buttons.fit == .compact else { return nil }
        return buttons.entriesMenu.items.filter { !$0.isAlternate }.map { $0.accessibilityIdentifier() }
    }

    /// The row's name as shown, with its width, and how its buttons fit, for
    /// the Debug bridge and tests: `name|nameWidth|fit`.
    func debugRowFit(objectID: String) -> String? {
        guard let outline = accessOutline,
              let row = (0..<outline.numberOfRows).first(where: { (outline.item(atRow: $0) as? SidebarNode)?.objectID == objectID }),
              let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarCell,
              let name = cell.textField else { return nil }
        let fit = (cell.accessory as? SidebarAccessButtons).map { "\($0.isShown ? "\($0.fit)" : "hidden")" } ?? "-"
        return "\(name.stringValue)|\(Int(name.frame.width))|\(Int(name.attributedStringValue.size().width.rounded(.up)))|\(fit)"
    }

    /// One snapshot of the sidebar for `.baseline/layout_diff.py`: each
    /// row, its title, its status symbol and its shown access buttons, in
    /// window points (y down). The buttons count as row content (type
    /// `cell`), which hovering may show or hide; everything else must stay.
    func debugLayoutSnapshot(step: String, kind: String, field: String) -> [String: Any] {
        guard let outline = accessOutline, let scroll = outline.enclosingScrollView, let window = view.window,
              let content = window.contentView else { return [:] }
        let height = content.bounds.height
        func frame(_ view: NSView) -> [Double] {
            let r = view.convert(view.bounds, to: nil)
            return [r.minX, height - r.maxY, r.width, r.height].map { Double($0.rounded()) }
        }
        var elements: [[String: Any]] = [["type": "field", "id": "sidebar.filter", "frame": frame(view.subviews.first { $0 is NSSearchField } ?? view), "scroll": false]]
        for row in 0..<outline.numberOfRows {
            guard let node = outline.item(atRow: row) as? SidebarNode,
                  let rowView = outline.rowView(atRow: row, makeIfNecessary: false) else { continue }
            elements.append(["type": "cell", "id": "row \(node.key)", "frame": frame(rowView), "scroll": true])
            guard let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarCell else { continue }
            if let icon = cell.imageView { elements.append(["type": "image", "id": "icon \(node.key)", "frame": frame(icon), "scroll": true]) }
            if let title = cell.textField { elements.append(["type": "text", "id": "title \(node.key)", "frame": frame(title), "scroll": true]) }
            if let buttons = cell.accessory as? SidebarAccessButtons, buttons.isShown {
                for b in buttons.buttons {
                    elements.append(["type": "cell", "id": b.accessibilityIdentifier(), "label": b.accessibilityLabel() ?? "",
                                     "frame": frame(b), "scroll": true])
                }
            }
        }
        return ["screen": "sidebar", "step": step, "kind": kind, "field": field, "viewport": frame(scroll.contentView),
                "elements": elements]
    }

    /// Scrolls the sidebar by `dy` points, as the scroll wheel does.
    func debugScroll(by dy: CGFloat) {
        guard let outline = accessOutline, let clip = outline.enclosingScrollView?.contentView else { return }
        let maxY = max(0, outline.frame.height - clip.bounds.height)
        clip.scroll(to: NSPoint(x: 0, y: min(maxY, max(0, clip.bounds.origin.y + dy))))
        outline.enclosingScrollView?.reflectScrolledClipView(clip)
        outline.updateHover()
    }

    /// The row's context menu, items and Connect With's items, by title,
    /// for the Debug bridge and tests.
    func debugRowMenu(objectID: String) -> NSMenu? {
        guard let outline = accessOutline,
              let row = (0..<outline.numberOfRows).first(where: { (outline.item(atRow: $0) as? SidebarNode)?.objectID == objectID })
        else { return nil }
        return outline.menuForRow?(row)
    }
}
