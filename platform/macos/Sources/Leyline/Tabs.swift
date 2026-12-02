import AppKit

/// What a tab shows.
enum TabContent: Hashable {
    /// A space's overview, narrowed to a location if one is given.
    case overview(workspace: UUID, space: String, location: String?)
    /// A resource's details.
    case resource(workspace: UUID, file: String)
    /// A note or procedure, for reading.
    case document(workspace: UUID, path: String)

    var workspace: UUID {
        switch self {
        case let .overview(w, _, _), let .resource(w, _), let .document(w, _): w
        }
    }

    /// Overviews and resources share one tab that follows the sidebar, so the
    /// window shows the tree and one tab by default. Each note or procedure
    /// opens in its own tab.
    var followsSidebar: Bool {
        if case .document = self { return false }
        return true
    }

    /// A stable name for automation and accessibility.
    var kindName: String {
        switch self {
        case .overview: "overview"
        case .resource: "resource"
        case .document: "document"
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
/// editor tabs. Selection is drawn by the system as the button's on state.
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
            item.state = tab === selected ? .on : .off
            item.setAccessibilityIdentifier("tab.\(index)")
            stack.addArrangedSubview(item)
        }
        layoutSubtreeIfNeeded()
        if let item = stack.arrangedSubviews.first(where: { ($0 as? TabItemView)?.state == .on }) {
            item.scrollToVisible(item.bounds)
        }
        window?.recalculateKeyViewLoop()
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
        setButtonType(.pushOnPushOff)
        bezelStyle = .accessoryBarAction
        title = tab.title
        imagePosition = .imageLeading
        imageHugsTitle = true
        lineBreakMode = .byTruncatingTail
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(lessThanOrEqualToConstant: 240).isActive = true
        toolTip = tab.subtitle.isEmpty ? tab.title : "\(tab.title)\n\(tab.subtitle)"
        target = self
        action = #selector(clicked)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
        setAccessibilityRole(.radioButton)
        setAccessibilityLabel(tab.title)
        setAccessibilityHelp(tab.subtitle)
        updateImage()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var acceptsFirstResponder: Bool { true }

    private func updateImage() {
        let name = hovering ? "xmark" : tab.symbol
        image = NSImage(systemSymbolName: name, accessibilityDescription: hovering ? L("Close Tab") : nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: hovering ? .semibold : .regular))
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

    override func accessibilityValue() -> Any? { state == .on ? 1 : 0 }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        let close = NSMenuItem(title: L("Close Tab"), action: #selector(closeFromMenu), keyEquivalent: "")
        close.target = self
        menu.addItem(close)
        return menu
    }

    @objc private func closeFromMenu() { bar?.close(tab) }
}
