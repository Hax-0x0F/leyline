import AppKit
import LeylineKit

/// What a tab shows.
enum TabContent: Hashable {
    /// A space's overview, narrowed to a location, named by its file, if one
    /// is given.
    case overview(workspace: UUID, space: String, locationFile: String?)
    /// A resource's details.
    case resource(workspace: UUID, file: String)
    /// A note or procedure, for reading.
    case document(workspace: UUID, path: String)
    /// A session to a resource's access entry: SSH (SSHTab.swift) or web
    /// (WebTab.swift).
    case session(workspace: UUID, file: String, access: String)

    var workspace: UUID {
        switch self {
        case let .overview(w, _, _), let .resource(w, _), let .document(w, _), let .session(w, _, _): w
        }
    }

    /// Whether the content can sit in the preview tab (ADR 0033, section 2):
    /// a resource's details, an overview or a document. Sessions and new
    /// objects always have tabs of their own.
    var isPreviewable: Bool {
        switch self {
        case .overview, .resource, .document: true
        case .session: false
        }
    }

    var isDocument: Bool { if case .document = self { true } else { false } }

    /// The sidebar row that this tab's content belongs to: its own, or the
    /// resource of a session, so the tree follows the active tab.
    var sidebarContent: TabContent? {
        switch self {
        case let .session(w, file, _): .resource(workspace: w, file: file)
        case .document: nil
        default: self
        }
    }

    /// A stable name for automation and accessibility.
    var kindName: String {
        switch self {
        case .overview: "overview"
        case .resource: "resource"
        case .document: "document"
        case .session: "session"
        }
    }
}

/// What a session tab says about its link, beside its title and on its
/// colour bar.
enum TabLink: Equatable {
    /// Not a session.
    case none
    case connected
    case connecting
    /// Never connected, or the session ended.
    case notConnected
    /// The connection or the login failed, or Leyline stopped it.
    case failed

    /// Whether the tab says that it is not connected. A tab that is still
    /// connecting shows that itself, with its step and Cancel.
    var isDown: Bool { self == .notConnected || self == .failed }

    /// The mark beside the title, a shape of its own in each state; `failed`
    /// is the status line's symbol (HIG, Color: not by colour alone).
    @MainActor var mark: (symbol: String, colour: NSColor)? {
        switch self {
        case .notConnected: ("bolt.slash", .secondaryLabelColor)
        case .failed: (SSHTabController.failedSymbol, .systemRed)
        case .none, .connected, .connecting: nil
        }
    }
}

/// The thin bar in an object's colour under its tab. It is dashed while the
/// tab's session is not up, so it does not read as a running connection and
/// the colour stays the object's.
final class TabColourBar: NSView {
    var colour: NSColor = .clear { didSet { needsDisplay = true } }
    var dashed = false { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        colour.set()
        guard dashed else { return NSBezierPath(roundedRect: bounds, xRadius: 1, yRadius: 1).fill() }
        let line = NSBezierPath()
        line.move(to: NSPoint(x: bounds.minX, y: bounds.midY))
        line.line(to: NSPoint(x: bounds.maxX, y: bounds.midY))
        line.lineWidth = bounds.height
        line.setLineDash([3, 3], count: 2, phase: 0)
        line.stroke()
    }
}

/// One tab.
@MainActor
final class Tab {
    let id = UUID()
    var content: TabContent
    var title: String
    var subtitle: String
    /// Where it is, for the window title: the space, and the location if
    /// it has one (ADR 0033, section 3).
    var place: String?
    var symbol: String
    /// The colour of what the tab shows, drawn as a thin bar.
    var colour: NSColor?
    /// Whether its session is up.
    var link = TabLink.none
    var controller: NSViewController
    /// Whether the tab has changes that are not saved.
    var edited = false
    /// What the tab is, when another tab of the window has the same title,
    /// such as "Note" for the note router01 next to the resource router01.
    var qualifier: String?
    /// The preview tab: the one tab that the next resource, overview or
    /// document replaces (ADR 0033, section 2). Its title is in italics. A
    /// document keeps it as an ordinary tab ("kept").
    var isPreview = false

    init(content: TabContent, title: String, subtitle: String, place: String? = nil, symbol: String, controller: NSViewController) {
        self.content = content
        self.title = title
        self.subtitle = subtitle
        self.place = place
        self.symbol = symbol
        self.controller = controller
    }
}


/// The bar at the top of a space's, resource's, note's or procedure's tab:
/// where it is saved and its commands. Each kind of tab uses the same
/// insets, height, text and buttons, so the content does not jump when
/// another tab is selected (issue #75; HIG, Layout: be consistent; HIG,
/// Buttons: Save, the preferred action, is the most prominent).
@MainActor
enum ContentBar {
    /// The bar's text and buttons start at the page's margin, so the line
    /// above a page lines up with the title below it (HIG, Layout).
    static let insets = NSEdgeInsets(top: 6, left: ViewLayout.margin, bottom: 6, right: ViewLayout.margin)
    /// One line of the place text with the insets: the bar is never lower,
    /// so a short text does not make it jump.
    static let minimumHeight: CGFloat = 40

    static func stylePlace(_ label: NSTextField) {
        label.font = .preferredFont(forTextStyle: .subheadline)
        label.textColor = .secondaryLabelColor
        label.isSelectable = true
    }

    /// Shows where something is saved: one line that is cut in the middle
    /// when it does not fit, with who gets a change as its help. With a
    /// notice, a second line that wraps. While editing, the line says who
    /// gets a change too, as ADR 0018 requires of the editor.
    static func show(_ place: PlaceLine, editing: Bool = false, in label: NSTextField) {
        var place = place
        if editing { place.notice = [place.notice, place.help].compactMap { $0 }.joined(separator: " ") }
        show(text: place.text, wraps: place.notice != nil, help: place.help, in: label)
    }

    /// Shows a sentence that a person should read: why nothing can be
    /// edited, or that nothing is saved yet. It wraps as far as it needs.
    static func show(notice: String, help: String? = nil, in label: NSTextField) {
        show(text: notice, wraps: true, help: help, in: label)
    }

    private static func show(text: String, wraps: Bool, help: String?, in label: NSTextField) {
        label.maximumNumberOfLines = wraps ? 0 : 1
        label.lineBreakMode = wraps ? .byWordWrapping : .byTruncatingMiddle
        label.stringValue = text
        label.toolTip = help
        label.setAccessibilityLabel(text)
        label.setAccessibilityHelp(help)
    }

    /// A regular push button; `primary` for Save, in the accent colour.
    static func styleButton(_ button: NSButton, primary: Bool = false) {
        button.bezelStyle = .push
        button.controlSize = .regular
        if primary { makePrimary(button) }
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    /// The prominent style for the most likely action, in the accent colour
    /// (HIG, Buttons: one prominent button for the action a person most
    /// likely takes). Plain `bezelColor` is ignored by the glass bezel of
    /// macOS 26, so the button looked weaker than Edit.
    static func makePrimary(_ button: NSButton) {
        button.bezelColor = .controlAccentColor
        if #available(macOS 26.0, *) { button.tintProminence = .primary }
    }
}

/// What a tab bar or a group needs from the window: the commands that a tab's
/// context menu and a drag run.
@MainActor
protocol TabGroupHost: AnyObject {
    func select(_ tab: Tab, force: Bool)
    func requestClose(_ tab: Tab)
    /// Keeps the preview tab as an ordinary tab, if it holds a document.
    func keep(_ tab: Tab)
    /// The tab's context menu items for moving it between groups.
    func moveItems(for tab: Tab) -> [NSMenuItem]
    func tab(withID id: UUID) -> Tab?
    func canDrop(_ tab: Tab, on target: TabDropTarget, in group: Int) -> Bool
    func drop(_ tab: Tab, on target: TabDropTarget, in group: Int)
}

/// Where a dragged tab goes in a group: a new group at one of its edges, or
/// into the group, at a place in its tab bar or at the end.
enum TabDropTarget: Equatable {
    case split(TabGroups<UUID>.Side)
    case group(position: Int?)
}

/// The tab bar: standard accessory-bar buttons, one per tab, in a row. The
/// symbol of the tab under the pointer turns into a close button, as in
/// editor tabs. Selection is subtle (ADR 0020): the selected tab keeps the
/// button's neutral bezel and the others have none. Only the tab group with
/// focus uses the accent colour, on the selected tab's symbol.
@MainActor
final class TabBarView: NSView {
    weak var host: TabGroupHost?
    private let stack = NSStackView()
    private let scroll = NSScrollView()
    static let height: CGFloat = 34
    /// Whether this bar's group has focus. With the window's key state, it
    /// decides the accent colour.
    private(set) var isFocusedGroup = true
    private var identifierPrefix = "tab"

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: Self.height).isActive = true
        stack.orientation = .horizontal
        stack.spacing = 4
        stack.alignment = .centerY
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 8)
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = false
        scroll.hasVerticalScroller = false
        scroll.verticalScrollElasticity = .none
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = stack
        addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            stack.heightAnchor.constraint(equalTo: scroll.contentView.heightAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.tabGroup)
        setAccessibilityLabel(L("Tabs"))
        setAccessibilityIdentifier("tabs.bar")
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func accessibilityChildren() -> [Any]? { stack.arrangedSubviews }
    override func accessibilityTabs() -> [Any]? { stack.arrangedSubviews }

    /// Names the bar for its group: "Tabs" with one group, "Tabs in Tab
    /// Group 2" with several, so VoiceOver tells the bars apart. Group 1
    /// keeps the identifiers it had before groups (`tabs.bar`, `tab.<n>`).
    func label(group index: Int, of count: Int) {
        setAccessibilityLabel(count > 1 ? Lf("Tabs in Tab Group %lld", Int64(index + 1)) : L("Tabs"))
        setAccessibilityIdentifier(index == 0 ? "tabs.bar" : "tabs.bar.\(index)")
        identifierPrefix = index == 0 ? "tab" : "tab.\(index)"
    }

    /// Shows the tabs. A tab that was shown keeps its view: the window
    /// renders on every change, and a view removed under the pointer left
    /// its help tag on screen (user report in issue #75) and lost its hover
    /// state.
    func reload(tabs: [Tab], selected: Tab?, focused: Bool) {
        isFocusedGroup = focused
        let shown = stack.arrangedSubviews.compactMap { $0 as? TabItemView }
        let items = tabs.map { tab in shown.first { $0.tab === tab } ?? TabItemView(tab: tab, bar: self) }
        for old in shown where !items.contains(where: { $0 === old }) {
            old.removeAllToolTips()
            stack.removeArrangedSubview(old)
            old.removeFromSuperview()
        }
        for (index, item) in items.enumerated() {
            if stack.arrangedSubviews.firstIndex(of: item) != index {
                if item.superview != nil { stack.removeArrangedSubview(item) }
                stack.insertArrangedSubview(item, at: index)
            }
            item.isSelectedTab = item.tab === selected
            item.hasFocus = hasFocus
            item.setAccessibilityIdentifier("\(identifierPrefix).\(index)")
            item.refresh()
        }
        layoutSubtreeIfNeeded()
        if let item = selectedItem { item.scrollToVisible(item.bounds) }
        window?.recalculateKeyViewLoop()
    }

    var selectedItem: TabItemView? {
        stack.arrangedSubviews.first { ($0 as? TabItemView)?.isSelectedTab == true } as? TabItemView
    }

    /// Where a tab dropped at `x` (in this view) goes among the tabs.
    func insertionIndex(at x: CGFloat) -> Int {
        let items = stack.arrangedSubviews
        for (index, item) in items.enumerated() {
            let frame = convert(item.bounds, from: item)
            if x < frame.midX { return index }
        }
        return items.count
    }

    /// The x where a tab dropped at `index` goes, for the insertion mark.
    func insertionX(at index: Int) -> CGFloat {
        let items = stack.arrangedSubviews
        guard !items.isEmpty else { return 8 }
        if index < items.count { return convert(items[index].bounds, from: items[index]).minX - 2 }
        return convert(items[items.count - 1].bounds, from: items[items.count - 1]).maxX + 2
    }

    private var hasFocus: Bool { (window?.isKeyWindow ?? false) && isFocusedGroup }

    private var observers: [NSObjectProtocol] = []

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        guard let window else { return }
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.focusChanged() }
            })
        }
    }

    private func focusChanged() {
        let focus = hasFocus
        for case let item as TabItemView in stack.arrangedSubviews { item.hasFocus = focus }
    }

    fileprivate func select(_ tab: Tab) { host?.select(tab, force: false) }
    fileprivate func close(_ tab: Tab) { host?.requestClose(tab) }
    fileprivate func moveItems(_ tab: Tab) -> [NSMenuItem] { host?.moveItems(for: tab) ?? [] }
}

/// The pasteboard type of a tab dragged inside Leyline: the tab's id, which
/// means nothing outside this run of the app.
extension NSPasteboard.PasteboardType {
    static let leylineTab = Self((Bundle.main.bundleIdentifier ?? "leyline") + ".tab")
}

/// One tab: its kind's symbol and title, and a close button on the leading
/// side, as in window tabs (HIG, Tab bars: a tab closes with its close
/// button). The close button shows on the selected tab and under the
/// pointer, and as a dot while the tab has unsaved changes, as a document
/// window's close button does, so the kind's symbol is never replaced. Two
/// tabs of the same name say what each is (`Tab.qualifier`).
@MainActor
final class TabItemView: NSButton, NSDraggingSource {
    let tab: Tab
    private weak var bar: TabBarView?
    private let closeButton = NSButton()
    private let iconView = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let linkView = NSImageView()
    private let colourBar = TabColourBar()
    private var hovering = false { didSet { update() } }
    private var downPoint: NSPoint?

    init(tab: Tab, bar: TabBarView) {
        self.tab = tab
        self.bar = bar
        super.init(frame: .zero)
        setButtonType(.momentaryPushIn)
        bezelStyle = .accessoryBarAction
        isBordered = false
        title = ""
        imagePosition = .noImage
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(lessThanOrEqualToConstant: 260).isActive = true
        // The button draws the bezel; its close button, symbol and title
        // are views in a row, so the close button has a place of its own.
        iconView.imageScaling = .scaleNone
        iconView.setAccessibilityElement(false)
        iconView.setContentHuggingPriority(.required, for: .horizontal)
        label.lineBreakMode = .byTruncatingTail
        label.setAccessibilityElement(false)
        label.setContentCompressionResistancePriority(.init(749), for: .horizontal)
        label.setContentHuggingPriority(.required, for: .horizontal)
        target = self
        action = #selector(clicked)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
        setAccessibilityRole(.radioButton)

        closeButton.isBordered = false
        closeButton.bezelStyle = .accessoryBarAction
        closeButton.imagePosition = .imageOnly
        closeButton.target = self
        closeButton.action = #selector(closeClicked)
        closeButton.toolTip = L("Close Tab")
        closeButton.setAccessibilityLabel(L("Close Tab"))
        closeButton.refusesFirstResponder = true
        linkView.imageScaling = .scaleNone
        linkView.setAccessibilityElement(false)
        linkView.setContentHuggingPriority(.required, for: .horizontal)
        linkView.setContentCompressionResistancePriority(.required, for: .horizontal)
        let row = NSStackView(views: [closeButton, iconView, label, linkView])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 4
        row.edgeInsets = NSEdgeInsets(top: 0, left: 5, bottom: 0, right: 9)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        colourBar.setAccessibilityElement(false)
        colourBar.translatesAutoresizingMaskIntoConstraints = false
        addSubview(colourBar)
        NSLayoutConstraint.activate([
            colourBar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            colourBar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            colourBar.bottomAnchor.constraint(equalTo: bottomAnchor),
            colourBar.heightAnchor.constraint(equalToConstant: 2),
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: 24),
            closeButton.widthAnchor.constraint(equalToConstant: 14),
            closeButton.heightAnchor.constraint(equalToConstant: 14),
        ])
        refresh()
    }

    /// Shows the tab as it is now: its title, symbol, edited state and help
    /// tag change while the view stays.
    func refresh() {
        var help = tab.subtitle.isEmpty ? tab.title : "\(tab.title)\n\(tab.subtitle)"
        if tab.edited { help += "\n" + LN("Edited") }
        if tab.link.isDown { help += "\n" + LS("Not connected") }
        if toolTip != help { toolTip = help }
        setAccessibilityLabel(accessibilityName)
        setAccessibilityHelp(tab.subtitle)
        closeButton.setAccessibilityHelp(tab.title)
        update()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var acceptsFirstResponder: Bool { true }

    /// The selected tab has the button's neutral bezel; the others none.
    var isSelectedTab = false {
        didSet {
            isBordered = isSelectedTab
            update()
        }
    }

    /// Whether the tab group has focus. Only then is the accent colour used.
    var hasFocus = false { didSet { update() } }

    /// The title as shown: the tab's title, and what it is when another tab
    /// has the same title ("router01 — Note").
    static func shownTitle(_ tab: Tab) -> String {
        guard let qualifier = tab.qualifier else { return tab.title }
        return Lf("%@ — %@", tab.title, qualifier)
    }

    private var accessibilityName: String {
        var name = Self.shownTitle(tab)
        if tab.link.isDown { name = Lf("%@, not connected", name) }
        return tab.edited ? LNf("%@, edited", name) : name
    }

    /// The colour of a tab's symbol: the accent only on the selected tab of
    /// the focused group. `nil` is the system's own colour.
    static func symbolColor(selected: Bool, focused: Bool) -> NSColor? {
        if selected { return focused ? .controlAccentColor : nil }
        return .secondaryLabelColor
    }

    /// What the close button shows: the close mark on the selected tab and
    /// under the pointer, a dot for unsaved changes otherwise, or nothing.
    enum CloseMark: Equatable { case none, close, edited }

    static func closeMark(selected: Bool, hovering: Bool, edited: Bool) -> CloseMark {
        if hovering { return .close }
        if edited { return .edited }
        return selected ? .close : .none
    }

    private func update() {
        var configuration = NSImage.SymbolConfiguration(pointSize: 11, weight: .regular)
        let color = Self.symbolColor(selected: isSelectedTab, focused: hasFocus)
        // `contentTintColor` applies only to borderless buttons (NSButton.h),
        // and the selected tab is bordered: the colour goes into the symbol.
        if isSelectedTab, let color { configuration = configuration.applying(.init(paletteColors: [color])) }
        iconView.image = NSImage(systemSymbolName: tab.symbol, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
        iconView.contentTintColor = isSelectedTab ? nil : color
        label.attributedStringValue = Self.title(tab, selected: isSelectedTab)
        colourBar.isHidden = tab.colour == nil
        colourBar.colour = tab.colour ?? .clear
        colourBar.dashed = tab.link.isDown
        let link = tab.link.mark
        linkView.isHidden = link == nil
        linkView.image = link.flatMap {
            NSImage(systemSymbolName: $0.symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 11, weight: .regular))
        }
        linkView.contentTintColor = link?.colour

        let mark = Self.closeMark(selected: isSelectedTab, hovering: hovering, edited: tab.edited)
        let symbol = mark == .edited ? "circle.fill" : "xmark"
        let size: CGFloat = mark == .edited ? 7 : 9
        closeButton.image = NSImage(systemSymbolName: symbol, accessibilityDescription: L("Close Tab"))?
            .withSymbolConfiguration(.init(pointSize: size, weight: .bold))
        closeButton.contentTintColor = .secondaryLabelColor
        // Hidden, it still takes the room, so the title never moves.
        closeButton.alphaValue = mark == .none ? 0 : 1
        closeButton.isEnabled = mark != .none
    }

    /// The title, with the qualifier of a shared name in the secondary
    /// colour.
    static func title(_ tab: Tab, selected: Bool) -> NSAttributedString {
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        // The preview tab's title is in italics, as in editors.
        let titleFont = tab.isPreview ? NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) : font
        let text = NSMutableAttributedString(string: tab.title, attributes: [
            .font: titleFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: style,
        ])
        if let qualifier = tab.qualifier {
            text.append(NSAttributedString(string: " — " + qualifier, attributes: [
                .font: font, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: style,
            ]))
        }
        return text
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func mouseDown(with event: NSEvent) {
        downPoint = event.locationInWindow
        bar?.select(tab)
        // A double click keeps the preview tab (ADR 0033, section 2).
        if event.clickCount == 2, tab.isPreview { bar?.host?.keep(tab) }
    }

    /// Dragging a tab about three points starts a drag (HIG, Drag and drop):
    /// to another group's tab bar or into a group's content moves it there,
    /// and to a group's leading or trailing edge splits the area.
    override func mouseDragged(with event: NSEvent) {
        guard let start = downPoint else { return }
        let p = event.locationInWindow
        guard hypot(p.x - start.x, p.y - start.y) >= 3 else { return }
        downPoint = nil
        let item = NSPasteboardItem()
        item.setString(tab.id.uuidString, forType: .leylineTab)
        let dragging = NSDraggingItem(pasteboardWriter: item)
        let image = bitmapImageRepForCachingDisplay(in: bounds).map { rep -> NSImage in
            cacheDisplay(in: bounds, to: rep)
            let image = NSImage(size: bounds.size)
            image.addRepresentation(rep)
            return image
        }
        dragging.setDraggingFrame(bounds, contents: image)
        beginDraggingSession(with: [dragging], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        downPoint = nil
    }

    @objc private func closeClicked() { bar?.close(tab) }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }

    /// A middle click closes the tab, as in other editors.
    override func otherMouseUp(with event: NSEvent) { bar?.close(tab) }

    @objc private func clicked() { bar?.select(tab) }

    override func accessibilityPerformPress() -> Bool {
        bar?.select(tab)
        return true
    }

    override func accessibilityValue() -> Any? { isSelectedTab ? 1 : 0 }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        let close = NSMenuItem(title: L("Close Tab"), action: #selector(closeFromMenu), keyEquivalent: "")
        close.target = self
        menu.addItem(close)
        let moves = bar?.moveItems(tab) ?? []
        if !moves.isEmpty {
            menu.addItem(.separator())
            moves.forEach(menu.addItem)
        }
        return menu
    }

    @objc private func closeFromMenu() { bar?.close(tab) }
}

/// One tab group: its tab bar over the selected tab's view. It takes a
/// dragged tab: on its tab bar or in the middle of its content, into the
/// group; at the leading or trailing quarter of its content, into a new
/// group on that side. While a tab is over it, it shows where the tab would
/// go (HIG, Drag and drop: "Show whether a destination accepts the content").
@MainActor
final class TabGroupView: NSView {
    let groupID: Int
    let bar = TabBarView()
    let content = NSView()
    weak var host: TabGroupHost? { didSet { bar.host = host } }
    /// The group's index, set on each layout.
    private(set) var index = 0
    private let highlight = NSView()
    private let insertionMark = NSView()

    init(groupID: Int) {
        self.groupID = groupID
        super.init(frame: .zero)
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(bar)
        addSubview(content)
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: topAnchor),
            bar.leadingAnchor.constraint(equalTo: leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.topAnchor.constraint(equalTo: bar.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        for v in [highlight, insertionMark] {
            v.wantsLayer = true
            v.isHidden = true
            v.setAccessibilityElement(false)
        }
        highlight.layer?.cornerRadius = 6
        insertionMark.layer?.cornerRadius = 1
        registerForDraggedTypes([.leylineTab])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Shows the group's tabs and its selected tab's view, and names the
    /// group for VoiceOver.
    func show(tabs: [Tab], selected: Tab?, focused: Bool, index: Int, of count: Int) {
        self.index = index
        setAccessibilityLabel(count > 1 ? Lf("Tab Group %1$lld of %2$lld", Int64(index + 1), Int64(count)) : L("Tab Group"))
        setAccessibilityIdentifier("tabgroup.\(index)")
        bar.label(group: index, of: count)
        bar.reload(tabs: tabs, selected: selected, focused: focused)
        let view = selected?.controller.view
        for v in content.subviews where v !== view { v.removeFromSuperview() }
        if let view, view.superview !== content {
            view.removeFromSuperview()
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: content.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: content.trailingAnchor),
                view.topAnchor.constraint(equalTo: content.topAnchor),
                view.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            ])
        }
    }

    /// The first view in the selected tab that takes the keyboard, such as
    /// the terminal, or else the selected tab in the bar.
    func keyView() -> NSView? {
        func first(in view: NSView) -> NSView? {
            if view.acceptsFirstResponder && view.canBecomeKeyView && !view.isHiddenOrHasHiddenAncestor { return view }
            for sub in view.subviews { if let found = first(in: sub) { return found } }
            return nil
        }
        return content.subviews.first.flatMap(first) ?? bar.selectedItem
    }

    // MARK: Dropping a tab

    private func dragged(_ info: NSDraggingInfo) -> Tab? {
        guard let text = info.draggingPasteboard.string(forType: .leylineTab), let id = UUID(uuidString: text) else { return nil }
        return host?.tab(withID: id)
    }

    private func target(_ info: NSDraggingInfo) -> TabDropTarget {
        let p = convert(info.draggingLocation, from: nil)
        let barFrame = bar.frame
        if barFrame.contains(p) { return .group(position: bar.insertionIndex(at: convert(p, to: bar).x)) }
        let edge = bounds.width / 4
        if p.x < edge { return .split(.leading) }
        if p.x > bounds.width - edge { return .split(.trailing) }
        return .group(position: nil)
    }

    private func update(_ info: NSDraggingInfo) -> NSDragOperation {
        guard let tab = dragged(info), let host else { return clear() }
        let target = target(info)
        guard host.canDrop(tab, on: target, in: index) else { return clear() }
        let accent = NSColor.controlAccentColor
        highlight.layer?.backgroundColor = accent.withAlphaComponent(0.18).cgColor
        highlight.layer?.borderColor = accent.cgColor
        highlight.layer?.borderWidth = 1
        insertionMark.layer?.backgroundColor = accent.cgColor
        for v in [highlight, insertionMark] where v.superview !== self { addSubview(v, positioned: .above, relativeTo: nil) }
        let area = content.frame.insetBy(dx: 4, dy: 4)
        switch target {
        case let .split(side):
            highlight.frame = NSRect(x: side == .leading ? area.minX : area.midX, y: area.minY, width: area.width / 2, height: area.height)
            highlight.isHidden = false
            insertionMark.isHidden = true
        case let .group(position?):
            let x = bar.convert(NSPoint(x: bar.insertionX(at: position), y: 0), to: self).x
            insertionMark.frame = NSRect(x: x - 1, y: bar.frame.minY + 6, width: 2, height: bar.frame.height - 12)
            insertionMark.isHidden = false
            highlight.isHidden = true
        case .group(position: nil):
            highlight.frame = area
            highlight.isHidden = false
            insertionMark.isHidden = true
        }
        return .move
    }

    private func clear() -> NSDragOperation {
        highlight.isHidden = true
        insertionMark.isHidden = true
        return []
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { update(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { update(sender) }
    override func draggingExited(_ sender: NSDraggingInfo?) { _ = clear() }
    override func draggingEnded(_ sender: NSDraggingInfo) { _ = clear() }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer { _ = clear() }
        guard let tab = dragged(sender), let host else { return false }
        let target = target(sender)
        guard host.canDrop(tab, on: target, in: index) else { return false }
        host.drop(tab, on: target, in: index)
        return true
    }
}
