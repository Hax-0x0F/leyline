import AppKit

/// The bar above a terminal tab: the state in words (with its symbol), the
/// target under it, and the buttons on the right.
///
/// It lays out its parts by hand and gives the height its contents need at
/// the width it has: the state wraps inside the room the buttons leave, and
/// the bar grows to hold every line of it and the target line, at any width.
/// Auto Layout could not do this reliably: a wrapping label's height follows
/// its width, and the stack view that held it kept the one-line height, which
/// cut the state and clipped the target line (GUI findings F-BAR1, F-BAR2).
///
/// HIG: Layout (text is never truncated where there is room to wrap it; the
/// layout adapts to the window's width) and Labels (a label keeps its whole
/// text; the bar's state is the one that matters, so it wraps).
@MainActor
final class ConnectionBar: NSView {
    static let insets = NSEdgeInsets(top: 6, left: 12, bottom: 6, right: 12)
    static let spacing: CGFloat = 8
    /// The gap between the state and the target line.
    static let lineGap: CGFloat = 1
    /// The state never gets less room than this, so a very narrow bar grows
    /// taller instead of squeezing it to nothing.
    static let minimumStateWidth: CGFloat = 120

    let icon = NSImageView()
    let stateLabel = NSTextField(wrappingLabelWithString: "")
    let targetLabel = NSTextField(wrappingLabelWithString: "")
    /// Left to right; hidden ones take no room.
    let buttons: [NSButton]

    init(buttons: [NSButton]) {
        self.buttons = buttons
        super.init(frame: .zero)
        icon.setContentHuggingPriority(.required, for: .horizontal)
        icon.setAccessibilityElement(false)
        icon.imageScaling = .scaleNone
        stateLabel.font = .systemFont(ofSize: NSFont.systemFontSize)
        stateLabel.lineBreakMode = .byWordWrapping
        stateLabel.setAccessibilityIdentifier("ssh.state")
        targetLabel.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        targetLabel.textColor = .secondaryLabelColor
        // A long address wraps too (it has no spaces, so AppKit breaks it by
        // character when one word is wider than the line) rather than being
        // cut in the middle. Word wrapping, not character wrapping, so a line
        // never starts with a space (F-BAR3).
        targetLabel.lineBreakMode = .byWordWrapping
        targetLabel.setAccessibilityIdentifier("ssh.target")
        for label in [stateLabel, targetLabel] {
            label.isSelectable = true
            label.drawsBackground = false
        }
        for view in [icon, stateLabel, targetLabel] + buttons { addSubview(view) }
        setContentHuggingPriority(.defaultHigh, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .vertical)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// Sets the state's text; it is also the accessibility value, as the
    /// target's is.
    func set(state: String, target: String) {
        stateLabel.stringValue = state
        stateLabel.setAccessibilityValue(state)
        targetLabel.stringValue = Self.wrappable(target)
        targetLabel.setAccessibilityValue(target)
        invalidateLayoutForContent()
    }

    /// The target line for display: the space before a final "(protocol)"
    /// cannot break, so "SSH (ssh)" stays whole and a line breaks before the
    /// word that goes with it. A person who selects the line copies that
    /// space as a no-break space; the address itself is untouched.
    static func wrappable(_ target: String) -> String {
        guard target.hasSuffix(")"), let open = target.range(of: " (", options: .backwards) else { return target }
        var text = target
        text.replaceSubrange(open, with: "\u{00A0}(")
        return text
    }

    func invalidateLayoutForContent() {
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    // MARK: Geometry

    private var shownButtons: [NSButton] { buttons.filter { !$0.isHidden } }

    private func buttonsWidth() -> CGFloat {
        let widths = shownButtons.map { $0.fittingSize.width }
        guard !widths.isEmpty else { return 0 }
        return widths.reduce(0, +) + Self.spacing * CGFloat(widths.count - 1)
    }

    private func iconSize() -> NSSize {
        icon.image?.size ?? .zero
    }

    /// The width the state and the target have at this bar width.
    func textWidth(forBarWidth width: CGFloat) -> CGFloat {
        let buttons = buttonsWidth()
        let gaps = Self.spacing * (buttons > 0 ? 2 : 1)
        let iconWidth = iconSize().width
        return Self.textWidth(bar: width, fixed: iconWidth + buttons, gaps: gaps, insets: Self.insets.left + Self.insets.right)
    }

    /// Room for the texts: the bar's width less the insets, the icon, the
    /// buttons and the gaps between them, never below the minimum.
    static func textWidth(bar: CGFloat, fixed: CGFloat, gaps: CGFloat, insets: CGFloat, minimum: CGFloat = minimumStateWidth) -> CGFloat {
        max(minimum, bar - insets - gaps - fixed)
    }

    private func height(of label: NSTextField, width: CGFloat) -> CGFloat {
        guard !label.stringValue.isEmpty, let cell = label.cell else { return 0 }
        let size = cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude))
        return ceil(size.height)
    }

    /// The height the bar needs at `width`.
    func fittingHeight(forWidth width: CGFloat) -> CGFloat {
        let text = textWidth(forBarWidth: width)
        let state = height(of: stateLabel, width: text)
        let target = height(of: targetLabel, width: text)
        let texts = state + (state > 0 && target > 0 ? Self.lineGap : 0) + target
        let buttonHeight = shownButtons.map { $0.fittingSize.height }.max() ?? 0
        return ceil(max(texts, buttonHeight, iconSize().height)) + Self.insets.top + Self.insets.bottom
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: fittingHeight(forWidth: bounds.width))
    }

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = abs(newSize.width - frame.width) > 0.5
        super.setFrameSize(newSize)
        // The height depends on the width: ask for it again.
        if widthChanged { invalidateIntrinsicContentSize() }
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        let text = textWidth(forBarWidth: width)
        let stateHeight = height(of: stateLabel, width: text)
        let targetHeight = height(of: targetLabel, width: text)
        let contentTop = Self.insets.top
        let barHeight = bounds.height
        let textsHeight = stateHeight + (stateHeight > 0 && targetHeight > 0 ? Self.lineGap : 0) + targetHeight
        // The bar is flipped so that y grows downwards, like the text.
        let textsTop = contentTop + max(0, (barHeight - Self.insets.top - Self.insets.bottom - textsHeight) / 2)
        let iconSize = iconSize()
        var x = Self.insets.left
        icon.frame = NSRect(x: x, y: round((barHeight - iconSize.height) / 2), width: iconSize.width, height: iconSize.height)
        if iconSize.width > 0 { x += iconSize.width + Self.spacing }
        stateLabel.preferredMaxLayoutWidth = text
        targetLabel.preferredMaxLayoutWidth = text
        stateLabel.frame = NSRect(x: x, y: textsTop, width: text, height: stateHeight)
        targetLabel.frame = NSRect(x: x, y: textsTop + stateHeight + (stateHeight > 0 && targetHeight > 0 ? Self.lineGap : 0),
                                   width: text, height: targetHeight)
        // Buttons stand on the right, centred on the bar.
        var right = width - Self.insets.right
        for button in shownButtons.reversed() {
            let size = button.fittingSize
            right -= size.width
            button.frame = NSRect(x: right, y: round((barHeight - size.height) / 2), width: size.width, height: size.height)
            right -= Self.spacing
        }
    }

    override var isFlipped: Bool { true }
}
