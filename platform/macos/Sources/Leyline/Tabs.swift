import AppKit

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

    /// Overviews and resources share one tab that follows the sidebar, so the
    /// window shows the tree and one tab by default. Each note or procedure
    /// opens in its own tab.
    var followsSidebar: Bool {
        switch self {
        case .document, .session: false
        default: true
        }
    }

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

/// One tab.
@MainActor
final class Tab {
    let id = UUID()
    var content: TabContent
    var title: String
    var subtitle: String
    var symbol: String
    var controller: NSViewController
    /// Whether the tab has changes that are not saved.
    var edited = false

    init(content: TabContent, title: String, subtitle: String, symbol: String, controller: NSViewController) {
        self.content = content
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol
        self.controller = controller
    }
}

/// The tab bar: standard accessory-bar buttons, one per tab, in a row. The
/// symbol of the tab under the pointer turns into a close button, as in
/// editor tabs. Selection is subtle (ADR 0020): the selected tab keeps the
/// button's neutral bezel and the others have none. Only the tab group with
/// focus uses the accent colour, on the selected tab's symbol.
@MainActor
final class TabBarView: NSView {
    var onSelect: ((Tab) -> Void)?
    var onClose: ((Tab) -> Void)?
    private let stack = NSStackView()
    private let scroll = NSScrollView()
    static let height: CGFloat = 34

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

    func reload(tabs: [Tab], selected: Tab?) {
        for v in stack.arrangedSubviews {
            stack.removeArrangedSubview(v)
            v.removeFromSuperview()
        }
        for (index, tab) in tabs.enumerated() {
            let item = TabItemView(tab: tab, bar: self)
            item.isSelectedTab = tab === selected
            item.hasFocus = window?.isKeyWindow ?? false
            item.setAccessibilityIdentifier("tab.\(index)")
            stack.addArrangedSubview(item)
        }
        layoutSubtreeIfNeeded()
        if let item = stack.arrangedSubviews.first(where: { ($0 as? TabItemView)?.isSelectedTab == true }) {
            item.scrollToVisible(item.bounds)
        }
        window?.recalculateKeyViewLoop()
    }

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
        let focus = window?.isKeyWindow ?? false
        for case let item as TabItemView in stack.arrangedSubviews { item.hasFocus = focus }
    }

    fileprivate func select(_ tab: Tab) { onSelect?(tab) }
    fileprivate func close(_ tab: Tab) { onClose?(tab) }
}

@MainActor
final class TabItemView: NSButton {
    let tab: Tab
    private weak var bar: TabBarView?
    private var hovering = false { didSet { updateImage() } }
    private var downOnClose = false

    init(tab: Tab, bar: TabBarView) {
        self.tab = tab
        self.bar = bar
        super.init(frame: .zero)
        setButtonType(.momentaryPushIn)
        bezelStyle = .accessoryBarAction
        isBordered = false
        title = tab.title
        imagePosition = .imageLeading
        imageHugsTitle = true
        lineBreakMode = .byTruncatingTail
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(lessThanOrEqualToConstant: 240).isActive = true
        toolTip = tab.subtitle.isEmpty ? tab.title : "\(tab.title)\n\(tab.subtitle)"
        if tab.edited { toolTip = (toolTip ?? "") + "\n" + LN("Edited") }
        target = self
        action = #selector(clicked)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
        setAccessibilityRole(.radioButton)
        setAccessibilityLabel(tab.edited ? LNf("%@, edited", tab.title) : tab.title)
        setAccessibilityHelp(tab.subtitle)
        updateImage()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var acceptsFirstResponder: Bool { true }

    /// The selected tab has the button's neutral bezel; the others none.
    var isSelectedTab = false {
        didSet {
            isBordered = isSelectedTab
            updateImage()
        }
    }

    /// Whether the tab group has focus. Only then is the accent colour used.
    var hasFocus = false { didSet { updateImage() } }

    private func updateImage() {
        let name = hovering ? "xmark" : tab.symbol
        image = NSImage(systemSymbolName: name, accessibilityDescription: hovering ? L("Close Tab") : nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: hovering ? .semibold : .regular))
        contentTintColor = isSelectedTab && hasFocus && !hovering ? .controlAccentColor : (isSelectedTab ? nil : .secondaryLabelColor)
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    private func isOnSymbol(_ event: NSEvent) -> Bool { convert(event.locationInWindow, from: nil).x < 26 }

    override func mouseDown(with event: NSEvent) {
        downOnClose = hovering && isOnSymbol(event)
        if !downOnClose { bar?.select(tab) }
    }

    override func mouseUp(with event: NSEvent) {
        if downOnClose && isOnSymbol(event) { bar?.close(tab) }
        downOnClose = false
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
        return menu
    }

    @objc private func closeFromMenu() { bar?.close(tab) }
}
