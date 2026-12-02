import AppKit

// MARK: - Localisation

/// UI strings come from Resources/Localizable.xcstrings (EN and PL). The key is
/// the English text. The language follows the system, or `-AppleLanguages '(pl)'`.
enum L10n {
    static let bundle: Bundle = {
        let module = Bundle.module
        let preferred = Bundle.preferredLocalizations(from: module.localizations, forPreferences: Locale.preferredLanguages)
        for lang in preferred + ["en"] {
            if let path = module.path(forResource: lang, ofType: "lproj"), let b = Bundle(path: path) { return b }
        }
        return module
    }()

    static var language: String {
        Bundle.preferredLocalizations(from: Bundle.module.localizations, forPreferences: Locale.preferredLanguages).first ?? "en"
    }

    static var locale: Locale { Locale(identifier: language) }
}

func L(_ key: String) -> String {
    L10n.bundle.localizedString(forKey: key, value: nil, table: nil)
}

func Lf(_ key: String, _ args: CVarArg...) -> String {
    String(format: L(key), locale: L10n.locale, arguments: args)
}

/// A clock time a given number of minutes ago, in the UI language.
func clockTime(minutesAgo: Int) -> String {
    let f = DateFormatter()
    f.locale = L10n.locale
    f.dateStyle = .none
    f.timeStyle = .short
    return f.string(from: Date().addingTimeInterval(TimeInterval(-60 * minutesAgo)))
}

var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

// MARK: - Small view factories

@MainActor
enum UI {
    static func label(_ s: String, font: NSFont = .systemFont(ofSize: NSFont.systemFontSize), color: NSColor = .labelColor) -> NSTextField {
        let t = NSTextField(labelWithString: s)
        t.font = font
        t.textColor = color
        t.lineBreakMode = .byTruncatingTail
        t.translatesAutoresizingMaskIntoConstraints = false
        return t
    }

    static func secondary(_ s: String, small: Bool = true) -> NSTextField {
        label(s, font: .systemFont(ofSize: small ? NSFont.smallSystemFontSize : NSFont.systemFontSize), color: .secondaryLabelColor)
    }

    static func wrapping(_ s: String, font: NSFont = .systemFont(ofSize: NSFont.systemFontSize), color: NSColor = .labelColor, selectable: Bool = false) -> NSTextField {
        let t = NSTextField(wrappingLabelWithString: s)
        t.font = font
        t.textColor = color
        t.isSelectable = selectable
        t.translatesAutoresizingMaskIntoConstraints = false
        t.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        t.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return t
    }

    static func sectionHeader(_ s: String) -> NSTextField {
        let t = label(s, font: .boldSystemFont(ofSize: NSFont.systemFontSize))
        t.setAccessibilityRole(.staticText)
        return t
    }

    static func symbol(_ name: String, label: String?, color: NSColor? = nil, pointSize: CGFloat = 13, weight: NSFont.Weight = .regular) -> NSImageView {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: label) ?? NSImage()
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        let v = NSImageView(image: image.withSymbolConfiguration(config) ?? image)
        v.translatesAutoresizingMaskIntoConstraints = false
        if let color { v.contentTintColor = color }
        v.setContentHuggingPriority(.required, for: .horizontal)
        v.setContentCompressionResistancePriority(.required, for: .horizontal)
        if let label {
            v.setAccessibilityLabel(label)
            v.toolTip = label
        } else {
            v.setAccessibilityElement(false)
        }
        return v
    }

    static func button(_ title: String, target: AnyObject?, action: Selector?, symbol: String? = nil) -> NSButton {
        let b = NSButton(title: title, target: target, action: action)
        b.bezelStyle = .push
        b.controlSize = .regular
        if let symbol { b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil); b.imagePosition = .imageLeading }
        b.translatesAutoresizingMaskIntoConstraints = false
        b.setContentCompressionResistancePriority(.defaultHigh + 1, for: .horizontal)
        return b
    }

    static func smallButton(_ title: String, target: AnyObject?, action: Selector?, symbol: String? = nil) -> NSButton {
        let b = button(title, target: target, action: action, symbol: symbol)
        b.controlSize = .small
        b.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        return b
    }

    /// A borderless button that looks like a link but is a real, focusable button.
    static func linkButton(_ title: String, target: AnyObject?, action: Selector?) -> NSButton {
        let b = NSButton(title: title, target: target, action: action)
        b.isBordered = false
        b.bezelStyle = .inline
        b.attributedTitle = NSAttributedString(string: title, attributes: [
            .foregroundColor: NSColor.linkColor,
            .font: NSFont.systemFont(ofSize: NSFont.systemFontSize),
        ])
        b.alignment = .left
        b.lineBreakMode = .byTruncatingTail
        b.translatesAutoresizingMaskIntoConstraints = false
        b.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return b
    }

    static func vstack(_ views: [NSView] = [], spacing: CGFloat = 8, alignment: NSLayoutConstraint.Attribute = .leading) -> NSStackView {
        let s = NSStackView(views: views)
        s.orientation = .vertical
        s.alignment = alignment
        s.spacing = spacing
        s.translatesAutoresizingMaskIntoConstraints = false
        s.detachesHiddenViews = true
        return s
    }

    static func hstack(_ views: [NSView] = [], spacing: CGFloat = 6, alignment: NSLayoutConstraint.Attribute = .centerY) -> NSStackView {
        let s = NSStackView(views: views)
        s.orientation = .horizontal
        s.alignment = alignment
        s.spacing = spacing
        s.translatesAutoresizingMaskIntoConstraints = false
        s.detachesHiddenViews = true
        return s
    }

    static func separator() -> NSBox {
        let b = NSBox()
        b.boxType = .separator
        b.translatesAutoresizingMaskIntoConstraints = false
        return b
    }

    static func spacer() -> NSView {
        let v = NSView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.setContentHuggingPriority(.init(1), for: .horizontal)
        v.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        return v
    }

    /// A command in a monospaced, selectable block. Long commands wrap at any
    /// character and keep every character.
    static func code(_ text: String) -> NSView {
        let box = RoundedBackgroundView(color: .quaternaryLabelColor.withAlphaComponent(0.18))
        let t = NSTextField(wrappingLabelWithString: text)
        t.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize - 1, weight: .regular)
        t.isSelectable = true
        t.lineBreakMode = .byCharWrapping
        t.translatesAutoresizingMaskIntoConstraints = false
        t.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        t.setAccessibilityLabel(Lf("Command: %@", text))
        box.addSubview(t)
        NSLayoutConstraint.activate([
            t.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 8),
            t.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -8),
            t.topAnchor.constraint(equalTo: box.topAnchor, constant: 6),
            t.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -6),
        ])
        return box
    }
}

@MainActor
extension NSStackView {
    /// Adds a view that fills the stack's width (minus insets).
    func addFullWidth(_ v: NSView) {
        addArrangedSubview(v)
        v.widthAnchor.constraint(equalTo: widthAnchor, constant: -(edgeInsets.left + edgeInsets.right)).isActive = true
    }
}

final class RoundedBackgroundView: NSView {
    var color: NSColor { didSet { needsDisplay = true } }
    var borderColor: NSColor?
    var radius: CGFloat = 6

    init(color: NSColor, border: NSColor? = nil) {
        self.color = color
        self.borderColor = border
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        color.setFill()
        path.fill()
        if let borderColor {
            borderColor.setStroke()
            path.lineWidth = 1
            path.stroke()
        }
    }
}

/// A flipped view, so that scrolled content starts at the top.
final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// A vertical stack in a scroll view that tracks the scroll view's width.
@MainActor
func makeScrollingStack(insets: NSEdgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 14, right: 14), spacing: CGFloat = 10) -> (NSScrollView, NSStackView) {
    let scroll = NSScrollView()
    scroll.translatesAutoresizingMaskIntoConstraints = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.drawsBackground = false
    scroll.borderType = .noBorder
    let doc = FlippedView()
    doc.translatesAutoresizingMaskIntoConstraints = false
    scroll.documentView = doc
    let stack = UI.vstack(spacing: spacing)
    stack.edgeInsets = insets
    doc.addSubview(stack)
    NSLayoutConstraint.activate([
        doc.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
        doc.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
        doc.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
        stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
        stack.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
        stack.topAnchor.constraint(equalTo: doc.topAnchor),
        stack.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
    ])
    return (scroll, stack)
}

@MainActor
func pin(_ v: NSView, to container: NSView, insets: NSEdgeInsets = NSEdgeInsetsZero) {
    v.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
        v.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: insets.left),
        v.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -insets.right),
        v.topAnchor.constraint(equalTo: container.topAnchor, constant: insets.top),
        v.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -insets.bottom),
    ])
}

extension NSMenuItem {
    convenience init(_ title: String, _ action: Selector?, _ key: String = "", _ mods: NSEvent.ModifierFlags = [.command], target: AnyObject? = nil, tag: Int = 0) {
        self.init(title: title, action: action, keyEquivalent: key)
        keyEquivalentModifierMask = key.isEmpty ? [] : mods
        self.target = target
        self.tag = tag
    }
}

extension NSMenu {
    @discardableResult
    func add(_ title: String, _ action: Selector?, _ key: String = "", _ mods: NSEvent.ModifierFlags = [.command], target: AnyObject? = nil, tag: Int = 0, symbol: String? = nil) -> NSMenuItem {
        let item = NSMenuItem(title, action, key, mods, target: target, tag: tag)
        if let symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        addItem(item)
        return item
    }

    func separator() { addItem(.separator()) }
}
