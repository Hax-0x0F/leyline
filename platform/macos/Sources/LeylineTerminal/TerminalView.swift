import AppKit
internal import CGhosttyVT

/// Leyline's own terminal view on libghostty-vt (ADR 0008), carried over
/// from prototype 16: it draws text, colours, the cursor and the selection
/// with AppKit; takes keys, dead keys and input methods through
/// `NSTextInputClient`; scrolls, selects, copies, pastes and resizes; and is
/// an accessibility text area whose value is the screen.
///
/// Output is parsed off the main thread (`TerminalEngine.feed`), and the main
/// thread only copies a render state under the engine's lock.
///
/// Not done yet (prototype 16, "What drawing it yourself needs"): italic,
/// inverse, faint, strikethrough and blink, font fallback beyond AppKit's,
/// a cached or GPU renderer, mouse reporting, a scroller, find, link hover,
/// focus reporting and announcements of new output.
///
/// The view records no keys. What a person types, including a password at
/// a prompt, goes to `output` and nowhere else.
public final class TerminalView: NSView, NSTextInputClient {
    nonisolated public let engine: TerminalEngine
    /// Where typed and pasted bytes, and the terminal's replies, go: the PTY.
    public var output: (([UInt8]) -> Void)?
    /// Called on the main thread with the new grid after a resize.
    public var onResize: ((Int, Int) -> Void)?
    /// Whether keys reach `output`. Off when no program is running.
    public var acceptsInput = true
    /// Whether the cursor is drawn. Off when no program is running: a
    /// cursor says that typing goes somewhere (issue #89).
    public var showsCursor = true {
        didSet { if showsCursor != oldValue { needsDisplay = true } }
    }

    private var renderState: GhosttyRenderState?
    private var rowIterator: GhosttyRenderStateRowIterator?
    private var rowCells: GhosttyRenderStateRowCells?
    private var keyEncoder: GhosttyKeyEncoder?
    private var font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    private var boldFont = NSFont.monospacedSystemFont(ofSize: 13, weight: .bold)
    public private(set) var cellSize = CGSize.zero
    /// What is added after each character of a run, so that it advances by
    /// whole cells, whatever the font's own advance is.
    private var kern: CGFloat = 0
    /// The person's palettes, font and size. Without it the view keeps SF
    /// Mono at 13 pt and the system's text colours.
    public var style: TerminalStyle? {
        didSet { if style != oldValue { applyStyle() } }
    }
    /// Whether macOS has Increase Contrast on. A test gives its own answer,
    /// so it does not depend on the computer's setting.
    var systemIncreasesContrast: () -> Bool = {
        #if DEBUG
        if let debug = TerminalView.debugIncreasesContrast { return debug }
        #endif
        return NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    }
    #if DEBUG
    /// The Debug bridge's answer in place of the system's setting, for every
    /// terminal; nil asks the system.
    public static var debugIncreasesContrast: Bool?
    #endif
    /// A view over the terminal, such as a note in an empty one. It takes a
    /// forced light or dark theme, so it stays readable on the background.
    public weak var overlay: NSView? {
        didSet { applyColors() }
    }
    /// Room between the view's edges and the grid, filled with the
    /// terminal's background, so text never touches the edge (as in
    /// Terminal; issue #75). The grid is what fits inside it.
    public var contentInset = CGSize.zero {
        didSet { needsLayout = true; needsDisplay = true }
    }
    private var marked = NSAttributedString()
    private var markedSelection = NSRange(location: 0, length: 0)
    private let redrawLock = NSLock()
    nonisolated(unsafe) private var redrawPending = false
    private var lastAccessibilityPost = Date.distantPast
    private var scrollRemainder: CGFloat = 0
    private var selectionAnchor: (x: Int, y: Int)?

    public init(engine: TerminalEngine) {
        self.engine = engine
        super.init(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
        var rs: GhosttyRenderState?
        ghostty_render_state_new(nil, &rs)
        renderState = rs
        var it: GhosttyRenderStateRowIterator?
        ghostty_render_state_row_iterator_new(nil, &it)
        rowIterator = it
        var cells: GhosttyRenderStateRowCells?
        ghostty_render_state_row_cells_new(nil, &cells)
        rowCells = cells
        var enc: GhosttyKeyEncoder?
        ghostty_key_encoder_new(nil, &enc)
        keyEncoder = enc
        measureCells()
        engine.onReply = { [weak self] bytes in self?.output?(bytes) }
        setAccessibilityElement(true)
        setAccessibilityRole(.textArea)
        // A forced theme keeps its appearance name when the setting changes,
        // so the appearance alone does not tell.
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(displayOptionsChanged),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        applyColors()
    }

    @objc private func displayOptionsChanged() {
        applyColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    deinit {
        ghostty_key_encoder_free(keyEncoder)
        ghostty_render_state_row_cells_free(rowCells)
        ghostty_render_state_row_iterator_free(rowIterator)
        ghostty_render_state_free(renderState)
    }

    override public var isFlipped: Bool { true }
    override public var acceptsFirstResponder: Bool { true }

    /// The grid that fits the view.
    public var gridSize: (cols: Int, rows: Int) {
        (max(2, Int((bounds.width - 2 * contentInset.width) / cellSize.width)),
         max(2, Int((bounds.height - 2 * contentInset.height) / cellSize.height)))
    }

    // MARK: Output from the PTY (any thread)

    /// Parses output, then asks for one redraw on the main thread.
    nonisolated public func receive(_ bytes: [UInt8]) {
        engine.feed(bytes)
        redrawLock.lock()
        let schedule = !redrawPending
        redrawPending = true
        redrawLock.unlock()
        guard schedule else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.redrawLock.lock()
            self.redrawPending = false
            self.redrawLock.unlock()
            self.needsDisplay = true
            self.announceChange()
        }
    }

    private func announceChange() {
        guard Date().timeIntervalSince(lastAccessibilityPost) > 0.5 else { return }
        lastAccessibilityPost = Date()
        NSAccessibility.post(element: self, notification: .valueChanged)
    }

    // MARK: Appearance and size

    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    private func measureCells() {
        // From the font's glyph, without a text layout. On macOS 27.2 a layout
        // can raise with the system's monospaced font after all holders of
        // that font released it, as when the last terminal view goes
        // (docs/testing.md). The width is the same.
        var letter: UniChar = 0x57 // W
        var glyph = CGGlyph()
        let advance: CGFloat = CTFontGetGlyphsForCharacters(font, &letter, &glyph, 1)
            ? CTFontGetAdvancesForGlyphs(font, .horizontal, &glyph, nil, 1)
            // A font without a W: the layout finds another font for it.
            : ("W" as NSString).size(withAttributes: [.font: font]).width
        // Whole pixels of a Retina screen, so cell backgrounds meet, and as
        // near the font's own advance as that allows.
        cellSize = CGSize(width: max(1, (advance * 2).rounded() / 2), height: ceil(font.ascender - font.descender + font.leading))
        kern = cellSize.width - advance
    }

    private func applyStyle() {
        let fonts = TerminalFont.resolve(style?.fontName ?? TerminalFont.systemName, size: style?.fontSize ?? 13)
        font = fonts.regular
        boldFont = fonts.bold
        let old = cellSize
        measureCells()
        if cellSize != old { fitGrid() }
        applyColors()
    }

    private var appearanceName: NSAppearance.Name? {
        effectiveAppearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua,
                                             .accessibilityHighContrastDarkAqua])
    }

    /// Whether the dark palette is shown.
    public var showsDarkPalette: Bool {
        switch style?.theme ?? .system {
        case .light: false
        case .dark: true
        case .system: appearanceName == .darkAqua || appearanceName == .accessibilityHighContrastDarkAqua
        }
    }

    /// Whether the Increase Contrast variant is shown: macOS has the setting
    /// on, or the view has a high-contrast appearance.
    public var showsIncreasedContrast: Bool {
        systemIncreasesContrast() || appearanceName == .accessibilityHighContrastAqua
            || appearanceName == .accessibilityHighContrastDarkAqua
    }

    /// The palette shown now, when there is a style.
    public var shownColors: TerminalColors? {
        style.map { style in
            switch (showsDarkPalette, showsIncreasedContrast) {
            case (false, false): style.light
            case (true, false): style.dark
            case (false, true): style.lightContrast
            case (true, true): style.darkContrast
            }
        }
    }

    private func applyColors() {
        switch style?.theme ?? .system {
        case .system: overlay?.appearance = nil
        case .light: overlay?.appearance = NSAppearance(named: .aqua)
        case .dark: overlay?.appearance = NSAppearance(named: .darkAqua)
        }
        if let colors = shownColors {
            engine.setColors(colors)
        } else {
            applySystemColors()
        }
        needsDisplay = true
    }

    /// Uses the system's text colours as the terminal's defaults, so it
    /// follows light, dark and Increase Contrast.
    private func applySystemColors() {
        var fg = (UInt8(0), UInt8(0), UInt8(0))
        var bg = (UInt8(255), UInt8(255), UInt8(255))
        effectiveAppearance.performAsCurrentDrawingAppearance {
            func rgb(_ c: NSColor) -> (UInt8, UInt8, UInt8) {
                let s = c.usingColorSpace(.sRGB) ?? .black
                return (UInt8(max(0, min(255, s.redComponent * 255))), UInt8(max(0, min(255, s.greenComponent * 255))),
                        UInt8(max(0, min(255, s.blueComponent * 255))))
            }
            fg = rgb(.textColor)
            bg = rgb(.textBackgroundColor)
        }
        engine.setDefaultColors(foreground: fg, background: bg)
    }

    /// Gives the grid that fits the view to the engine and the program.
    private func fitGrid() {
        let size = gridSize
        engine.resize(cols: size.cols, rows: size.rows, cellWidth: Int(cellSize.width), cellHeight: Int(cellSize.height))
        onResize?(size.cols, size.rows)
        needsDisplay = true
    }

    override public func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        fitGrid()
    }

    // MARK: Drawing

    private func color(_ c: GhosttyColorRgb) -> NSColor {
        NSColor(srgbRed: CGFloat(c.r) / 255, green: CGFloat(c.g) / 255, blue: CGFloat(c.b) / 255, alpha: 1)
    }

    override public func draw(_ dirtyRect: NSRect) {
        guard let renderState, let rowIterator, let rowCells else { return }
        engine.lock.lock()
        ghostty_render_state_update(renderState, engine.terminal)
        engine.lock.unlock()
        var colors = GhosttyRenderStateColors()
        colors.size = MemoryLayout<GhosttyRenderStateColors>.size
        ghostty_render_state_get(renderState, GHOSTTY_RENDER_STATE_DATA_COLORS, &colors)
        color(colors.background).setFill()
        bounds.fill()
        // The grid starts inside the inset; the inset keeps the background.
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current?.cgContext.translateBy(x: contentInset.width, y: contentInset.height)
        var iterator: GhosttyRenderStateRowIterator? = rowIterator
        ghostty_render_state_get(renderState, GHOSTTY_RENDER_STATE_DATA_ROW_ITERATOR, &iterator)
        var cells: GhosttyRenderStateRowCells? = rowCells
        var utf8 = [UInt8](repeating: 0, count: 64)
        var y: CGFloat = 0
        while ghostty_render_state_row_iterator_next(rowIterator) {
            ghostty_render_state_row_get(rowIterator, GHOSTTY_RENDER_STATE_ROW_DATA_CELLS, &cells)
            var col = 0
            var run = ""
            var runStart = 0
            var runAttrs: [NSAttributedString.Key: Any] = [:]
            func flush() {
                if !run.isEmpty {
                    (run as NSString).draw(at: NSPoint(x: CGFloat(runStart) * cellSize.width, y: y), withAttributes: runAttrs)
                }
                run = ""
            }
            while ghostty_render_state_row_cells_next(rowCells) {
                let x = CGFloat(col) * cellSize.width
                var bg = GhosttyColorRgb()
                if ghostty_render_state_row_cells_get(rowCells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_BG_COLOR, &bg) == GHOSTTY_SUCCESS {
                    color(bg).setFill()
                    NSRect(x: x, y: y, width: cellSize.width, height: cellSize.height).fill()
                }
                var selected = false
                ghostty_render_state_row_cells_get(rowCells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_SELECTED, &selected)
                if selected {
                    (shownColors?.selection.color ?? .selectedTextBackgroundColor).setFill()
                    NSRect(x: x, y: y, width: cellSize.width, height: cellSize.height).fill()
                }
                var len = 0
                utf8.withUnsafeMutableBufferPointer { b in
                    var buffer = GhosttyBuffer(ptr: b.baseAddress, cap: b.count, len: 0)
                    if ghostty_render_state_row_cells_get(rowCells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_GRAPHEMES_UTF8, &buffer) == GHOSTTY_SUCCESS {
                        len = buffer.len
                    }
                }
                if len == 0 {
                    flush()
                } else {
                    var fg = colors.foreground
                    _ = ghostty_render_state_row_cells_get(rowCells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_FG_COLOR, &fg)
                    var style = GhosttyStyle()
                    ghostty_render_state_row_cells_get(rowCells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_STYLE, &style)
                    // Bit 0 is bold; bits 8 to 10 hold the underline style (style.h).
                    let bold = style.flags & 1 != 0
                    // Without kerning and ligatures, a run stays on the grid.
                    var attrs: [NSAttributedString.Key: Any] = [.font: bold ? boldFont : font, .foregroundColor: color(fg),
                                                                .kern: kern, .ligature: 0]
                    if (style.flags >> 8) & 0x7 != 0 { attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue }
                    let text = String(decoding: utf8[0..<len], as: UTF8.self)
                    // Narrow Latin text is drawn in runs; anything else alone,
                    // at its own cell, so wide and combined characters align.
                    let narrow = text.unicodeScalars.count == 1 && (text.unicodeScalars.first?.value ?? 0) < 0x0300
                    if narrow && !run.isEmpty && NSDictionary(dictionary: attrs).isEqual(to: runAttrs) {
                        run += text
                    } else {
                        flush()
                        if narrow {
                            run = text
                            runStart = col
                            runAttrs = attrs
                        } else {
                            (text as NSString).draw(at: NSPoint(x: x, y: y), withAttributes: attrs)
                        }
                    }
                }
                col += 1
            }
            flush()
            y += cellSize.height
        }
        if showsCursor { drawCursor(colors: colors) }
        ghostty_render_state_clean(renderState)
    }

    private func cursorRect() -> NSRect? {
        guard let renderState else { return nil }
        var cursor = GhosttyRenderStateCursor()
        cursor.size = MemoryLayout<GhosttyRenderStateCursor>.size
        ghostty_render_state_get(renderState, GHOSTTY_RENDER_STATE_DATA_CURSOR, &cursor)
        guard cursor.viewport_has_value else { return nil }
        return NSRect(x: CGFloat(cursor.viewport_x) * cellSize.width, y: CGFloat(cursor.viewport_y) * cellSize.height,
                      width: cellSize.width, height: cellSize.height)
    }

    private func drawCursor(colors: GhosttyRenderStateColors) {
        guard let rect = cursorRect() else { return }
        if marked.length > 0 {
            // An input method's composition is drawn at the cursor, underlined.
            let text = NSMutableAttributedString(attributedString: marked)
            text.addAttributes([.font: font, .foregroundColor: color(colors.foreground),
                                .underlineStyle: NSUnderlineStyle.single.rawValue, .backgroundColor: color(colors.background)],
                               range: NSRange(location: 0, length: text.length))
            text.draw(at: rect.origin)
            return
        }
        let cursorColor = colors.cursor_has_value ? color(colors.cursor) : color(colors.foreground)
        let focused = window?.isKeyWindow == true && window?.firstResponder === self
        if focused {
            cursorColor.withAlphaComponent(0.7).setFill()
            rect.fill()
        } else {
            cursorColor.withAlphaComponent(0.6).setStroke()
            NSBezierPath(rect: rect.insetBy(dx: 0.5, dy: 0.5)).stroke()
        }
    }

    override public func becomeFirstResponder() -> Bool {
        needsDisplay = true
        return super.becomeFirstResponder()
    }

    override public func resignFirstResponder() -> Bool {
        needsDisplay = true
        return super.resignFirstResponder()
    }

    // MARK: Keys

    private static let keyMap: [UInt16: GhosttyKey] = [
        36: GHOSTTY_KEY_ENTER, 76: GHOSTTY_KEY_NUMPAD_ENTER, 48: GHOSTTY_KEY_TAB, 51: GHOSTTY_KEY_BACKSPACE,
        53: GHOSTTY_KEY_ESCAPE, 117: GHOSTTY_KEY_DELETE, 115: GHOSTTY_KEY_HOME, 119: GHOSTTY_KEY_END,
        116: GHOSTTY_KEY_PAGE_UP, 121: GHOSTTY_KEY_PAGE_DOWN, 123: GHOSTTY_KEY_ARROW_LEFT,
        124: GHOSTTY_KEY_ARROW_RIGHT, 125: GHOSTTY_KEY_ARROW_DOWN, 126: GHOSTTY_KEY_ARROW_UP,
    ]

    private static let letters: [Character: GhosttyKey] = {
        let keys: [GhosttyKey] = [GHOSTTY_KEY_A, GHOSTTY_KEY_B, GHOSTTY_KEY_C, GHOSTTY_KEY_D, GHOSTTY_KEY_E, GHOSTTY_KEY_F,
            GHOSTTY_KEY_G, GHOSTTY_KEY_H, GHOSTTY_KEY_I, GHOSTTY_KEY_J, GHOSTTY_KEY_K, GHOSTTY_KEY_L, GHOSTTY_KEY_M,
            GHOSTTY_KEY_N, GHOSTTY_KEY_O, GHOSTTY_KEY_P, GHOSTTY_KEY_Q, GHOSTTY_KEY_R, GHOSTTY_KEY_S, GHOSTTY_KEY_T,
            GHOSTTY_KEY_U, GHOSTTY_KEY_V, GHOSTTY_KEY_W, GHOSTTY_KEY_X, GHOSTTY_KEY_Y, GHOSTTY_KEY_Z]
        var map: [Character: GhosttyKey] = [:]
        for (i, k) in keys.enumerated() { map[Character(UnicodeScalar(UInt8(97 + i)))] = k }
        return map
    }()

    /// Sends bytes as if typed.
    public func send(_ bytes: [UInt8]) {
        guard acceptsInput, !bytes.isEmpty else { return }
        output?(bytes)
    }

    /// The special keys that automation can name.
    public enum SpecialKey: String, CaseIterable, Sendable {
        case enter, tab, backspace, escape, up, down, left, right
    }

    /// The bytes for a special key, as the encoder makes them now.
    public func bytes(for key: SpecialKey) -> [UInt8] {
        let k: GhosttyKey = switch key {
        case .enter: GHOSTTY_KEY_ENTER
        case .tab: GHOSTTY_KEY_TAB
        case .backspace: GHOSTTY_KEY_BACKSPACE
        case .escape: GHOSTTY_KEY_ESCAPE
        case .up: GHOSTTY_KEY_ARROW_UP
        case .down: GHOSTTY_KEY_ARROW_DOWN
        case .left: GHOSTTY_KEY_ARROW_LEFT
        case .right: GHOSTTY_KEY_ARROW_RIGHT
        }
        return encode(key: k, mods: 0, text: nil, unshifted: 0)
    }

    /// The bytes for Control and a letter.
    public func controlBytes(_ letter: Character) -> [UInt8] {
        guard let key = Self.letters[letter] else { return [] }
        return encode(key: key, mods: GhosttyMods(GHOSTTY_MODS_CTRL), text: nil, unshifted: letter.unicodeScalars.first!.value)
    }

    /// Encodes a key with libghostty-vt's encoder, honouring the modes that
    /// the program set (cursor keys, Kitty keyboard flags).
    private func encode(key: GhosttyKey, mods: GhosttyMods, text: String?, unshifted: UInt32) -> [UInt8] {
        let utf8 = Array((text ?? "").utf8)
        return utf8.withUnsafeBufferPointer { textBuffer in
            var event: GhosttyKeyEvent?
            ghostty_key_event_new(nil, &event)
            defer { ghostty_key_event_free(event) }
            ghostty_key_event_set_action(event, GHOSTTY_KEY_ACTION_PRESS)
            ghostty_key_event_set_key(event, key)
            ghostty_key_event_set_mods(event, mods)
            ghostty_key_event_set_unshifted_codepoint(event, unshifted)
            if !utf8.isEmpty {
                ghostty_key_event_set_utf8(event, GhosttyString(ptr: textBuffer.baseAddress, len: textBuffer.count))
            }
            engine.lock.lock()
            ghostty_key_encoder_set_from_terminal(keyEncoder, engine.terminal)
            engine.lock.unlock()
            var out = [UInt8](repeating: 0, count: 128)
            var written = 0
            ghostty_key_encoder_encode(keyEncoder, event, &out, out.count, &written)
            return Array(out[0..<written])
        }
    }

    override public func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags
        if flags.contains(.command) {
            super.keyDown(with: event)
            return
        }
        var mods: GhosttyMods = 0
        if flags.contains(.shift) { mods |= GhosttyMods(GHOSTTY_MODS_SHIFT) }
        if flags.contains(.control) { mods |= GhosttyMods(GHOSTTY_MODS_CTRL) }
        if flags.contains(.option) { mods |= GhosttyMods(GHOSTTY_MODS_ALT) }
        let composing = marked.length > 0
        if !composing, let key = Self.keyMap[event.keyCode] {
            send(encode(key: key, mods: mods, text: nil, unshifted: 0))
            return
        }
        if !composing, flags.contains(.control), let ch = event.charactersIgnoringModifiers?.lowercased().first,
           let key = Self.letters[ch] {
            send(encode(key: key, mods: mods, text: nil, unshifted: ch.unicodeScalars.first!.value))
            return
        }
        // Text, dead keys and input methods go through the system's input
        // context, which calls insertText or setMarkedText. Option is not
        // Meta, so Option-A on Polish Pro gives "ą" (prototype 16, K3).
        interpretKeyEvents([event])
    }

    // MARK: NSTextInputClient

    public func insertText(_ string: Any, replacementRange: NSRange) {
        let text = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
        marked = NSAttributedString()
        needsDisplay = true
        if !text.isEmpty { send(Array(text.utf8)) }
    }

    public func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        marked = (string as? NSAttributedString) ?? NSAttributedString(string: (string as? String) ?? "")
        markedSelection = selectedRange
        needsDisplay = true
    }

    public func unmarkText() {
        marked = NSAttributedString()
        needsDisplay = true
    }

    public func selectedRange() -> NSRange { marked.length > 0 ? markedSelection : NSRange(location: 0, length: 0) }
    public func markedRange() -> NSRange { marked.length > 0 ? NSRange(location: 0, length: marked.length) : NSRange(location: NSNotFound, length: 0) }
    public func hasMarkedText() -> Bool { marked.length > 0 }
    public func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
    public func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    public func characterIndex(for point: NSPoint) -> Int { 0 }

    /// Where the input method puts its candidate window: at the cursor.
    public func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        let rect = (cursorRect() ?? .zero).offsetBy(dx: contentInset.width, dy: contentInset.height)
        guard let window else { return rect }
        return window.convertToScreen(convert(rect, to: nil))
    }

    override public func doCommand(by selector: Selector) {
        // Keys that the input context did not turn into text, such as Return
        // pressed while a composition ends.
        switch selector {
        case #selector(insertNewline(_:)): send([0x0D])
        case #selector(deleteBackward(_:)): send([0x7F])
        case #selector(insertTab(_:)): send([0x09])
        case #selector(cancelOperation(_:)): send([0x1B])
        default: break
        }
    }

    // MARK: Scrolling, selection, copying, pasting

    override public func scrollWheel(with event: NSEvent) {
        scrollRemainder += event.scrollingDeltaY / (event.hasPreciseScrollingDeltas ? cellSize.height : 1)
        let rows = Int(scrollRemainder)
        guard rows != 0 else { return }
        scrollRemainder -= CGFloat(rows)
        var behavior = GhosttyTerminalScrollViewport()
        behavior.tag = GHOSTTY_TERMINAL_SCROLL_VIEWPORT_DELTA
        behavior.value.delta = -rows
        engine.lock.lock()
        ghostty_terminal_scroll_viewport(engine.terminal, behavior)
        engine.lock.unlock()
        needsDisplay = true
    }

    private func cell(at event: NSEvent) -> (x: Int, y: Int) {
        var p = convert(event.locationInWindow, from: nil)
        p.x -= contentInset.width
        p.y -= contentInset.height
        let size = gridSize
        return (min(max(0, Int(p.x / cellSize.width)), size.cols - 1), min(max(0, Int(p.y / cellSize.height)), size.rows - 1))
    }

    private func viewportRef(_ c: (x: Int, y: Int)) -> GhosttyGridRef {
        var point = GhosttyPoint()
        point.tag = GHOSTTY_POINT_TAG_VIEWPORT
        point.value.coordinate = GhosttyPointCoordinate(x: UInt16(c.x), y: UInt32(c.y))
        var ref = GhosttyGridRef()
        ghostty_terminal_grid_ref(engine.terminal, point, &ref)
        return ref
    }

    override public func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        selectionAnchor = cell(at: event)
        engine.lock.lock()
        ghostty_terminal_set(engine.terminal, GHOSTTY_TERMINAL_OPT_SELECTION, nil)
        engine.lock.unlock()
        needsDisplay = true
    }

    override public func mouseDragged(with event: NSEvent) {
        guard let anchor = selectionAnchor else { return }
        let here = cell(at: event)
        engine.lock.lock()
        var selection = GhosttySelection(start: viewportRef(anchor), end: viewportRef(here), rectangle: false)
        ghostty_terminal_set(engine.terminal, GHOSTTY_TERMINAL_OPT_SELECTION, &selection)
        engine.lock.unlock()
        needsDisplay = true
        NSAccessibility.post(element: self, notification: .selectedTextChanged)
    }

    @objc public func copy(_ sender: Any?) {
        guard let text = engine.selectionText(), !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// A person's paste, with bracketed paste markers when the program asked
    /// for them.
    @objc public func paste(_ sender: Any?) {
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else { return }
        send(engine.pasteBytes(text))
    }

    @objc override public func selectAll(_ sender: Any?) {}

    // MARK: Accessibility: the screen as a text area

    private func screenLines() -> [String] {
        let text = engine.screenText()
        let rows = engine.rows
        var lines = text.components(separatedBy: "\n")
        while lines.count < rows { lines.append("") }
        return lines
    }

    private func lineStarts(_ lines: [String]) -> [Int] {
        var starts: [Int] = []
        var offset = 0
        for line in lines {
            starts.append(offset)
            offset += (line as NSString).length + 1
        }
        return starts
    }

    override public func accessibilityValue() -> Any? { screenLines().joined(separator: "\n") }
    override public func accessibilityNumberOfCharacters() -> Int { (screenLines().joined(separator: "\n") as NSString).length }
    override public func accessibilityVisibleCharacterRange() -> NSRange { NSRange(location: 0, length: accessibilityNumberOfCharacters()) }
    override public func accessibilitySelectedText() -> String? { engine.selectionText() ?? "" }

    /// The cursor, as an empty selection, so VoiceOver can follow it.
    override public func accessibilitySelectedTextRange() -> NSRange {
        let lines = screenLines()
        let starts = lineStarts(lines)
        let cursor = engine.cursor
        guard cursor.y < lines.count else { return NSRange(location: 0, length: 0) }
        return NSRange(location: starts[cursor.y] + min(cursor.x, (lines[cursor.y] as NSString).length), length: 0)
    }

    override public func accessibilityInsertionPointLineNumber() -> Int { engine.cursor.y }

    override public func accessibilityLine(for index: Int) -> Int {
        let starts = lineStarts(screenLines())
        return max(0, (starts.lastIndex { $0 <= index }) ?? 0)
    }

    override public func accessibilityRange(forLine line: Int) -> NSRange {
        let lines = screenLines()
        guard line >= 0, line < lines.count else { return NSRange(location: NSNotFound, length: 0) }
        return NSRange(location: lineStarts(lines)[line], length: (lines[line] as NSString).length)
    }

    override public func accessibilityString(for range: NSRange) -> String? {
        let value = screenLines().joined(separator: "\n") as NSString
        guard range.location >= 0, NSMaxRange(range) <= value.length else { return nil }
        return value.substring(with: range)
    }

    override public func accessibilityFrame(for range: NSRange) -> NSRect {
        let lines = screenLines()
        let line = accessibilityLine(for: range.location)
        let start = lineStarts(lines)[min(line, lines.count - 1)]
        let rect = NSRect(x: contentInset.width + CGFloat(range.location - start) * cellSize.width,
                          y: contentInset.height + CGFloat(line) * cellSize.height,
                          width: CGFloat(max(1, range.length)) * cellSize.width, height: cellSize.height)
        guard let window else { return rect }
        return window.convertToScreen(convert(rect, to: nil))
    }
}
