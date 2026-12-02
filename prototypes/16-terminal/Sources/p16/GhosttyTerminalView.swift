import AppKit
import CGhosttyVT
import P16Kit

/// A minimal AppKit terminal view on libghostty-vt: what Leyline's shell
/// would have to write and maintain itself. It draws text, colours, the
/// cursor and the selection with AppKit; handles keys, IME composition,
/// scrolling, resizing and copying; and exposes the screen to VoiceOver as a
/// text area. Not done here: ligatures and shaping beyond what AppKit does
/// per cell, italic, inverse video, blinking, images, mouse reporting, a
/// scroller, find, URL hover, and a GPU renderer.
final class GhosttyTerminalView: NSView, NSTextInputClient {
    let core: GhosttyCore
    /// Guards every call into the terminal: the PTY queue writes, the main
    /// thread draws. Held only for short calls, never during I/O.
    let lock = NSLock()
    var pty: PTYProcess?
    private var renderState: GhosttyRenderState?
    private var rowIterator: GhosttyRenderStateRowIterator?
    private var rowCells: GhosttyRenderStateRowCells?
    private var keyEncoder: GhosttyKeyEncoder?
    private let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    private let boldFont = NSFont.monospacedSystemFont(ofSize: 13, weight: .bold)
    let cellSize: CGSize
    private var marked = NSAttributedString()
    private var markedSelection = NSRange(location: 0, length: 0)
    private var redrawPending = false
    private var lastAccessibilityPost = Date.distantPast
    private var scrollRemainder: CGFloat = 0
    private var selectionAnchor: (x: Int, y: Int)?
    /// Frames drawn, for the speed test.
    private(set) var frames = 0
    /// Bytes this view sent to the PTY, for the input tests.
    var sentLog: [[UInt8]] = []

    init(frame: NSRect, core: GhosttyCore) {
        self.core = core
        let advance = ("W" as NSString).size(withAttributes: [.font: font]).width
        cellSize = CGSize(width: ceil(advance), height: ceil(font.ascender - font.descender + font.leading))
        super.init(frame: frame)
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
        core.onReply = { [weak self] bytes in self?.pty?.write(bytes) }
        setAccessibilityElement(true)
        setAccessibilityRole(.textArea)
        setAccessibilityRoleDescription("terminal")
        setAccessibilityLabel("Terminal, libghostty-vt")
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        ghostty_key_encoder_free(keyEncoder)
        ghostty_render_state_row_cells_free(rowCells)
        ghostty_render_state_row_iterator_free(rowIterator)
        ghostty_render_state_free(renderState)
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    var gridSize: (cols: Int, rows: Int) {
        (max(2, Int(bounds.width / cellSize.width)), max(2, Int(bounds.height / cellSize.height)))
    }

    // MARK: Output from the PTY (background queue)

    func receive(_ bytes: [UInt8]) {
        lock.lock()
        core.feed(bytes)
        let schedule = !redrawPending
        redrawPending = true
        lock.unlock()
        if schedule {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.lock.lock()
                self.redrawPending = false
                self.lock.unlock()
                self.needsDisplay = true
                self.announceChange()
            }
        }
    }

    private func announceChange() {
        guard Date().timeIntervalSince(lastAccessibilityPost) > 0.5 else { return }
        lastAccessibilityPost = Date()
        NSAccessibility.post(element: self, notification: .valueChanged)
    }

    // MARK: Resizing

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        let size = gridSize
        lock.lock()
        core.resize(cols: size.cols, rows: size.rows)
        lock.unlock()
        pty?.resize(cols: UInt16(size.cols), rows: UInt16(size.rows))
        needsDisplay = true
    }

    // MARK: Drawing

    private func color(_ c: GhosttyColorRgb) -> NSColor {
        NSColor(srgbRed: CGFloat(c.r) / 255, green: CGFloat(c.g) / 255, blue: CGFloat(c.b) / 255, alpha: 1)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let renderState, let rowIterator, let rowCells else { return }
        lock.lock()
        ghostty_render_state_update(renderState, core.terminal)
        lock.unlock()
        frames += 1
        var colors = GhosttyRenderStateColors()
        colors.size = MemoryLayout<GhosttyRenderStateColors>.size
        ghostty_render_state_get(renderState, GHOSTTY_RENDER_STATE_DATA_COLORS, &colors)
        let background = color(colors.background)
        background.setFill()
        bounds.fill()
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
                    NSColor.selectedTextBackgroundColor.setFill()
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
                    var attrs: [NSAttributedString.Key: Any] = [.font: bold ? boldFont : font, .foregroundColor: color(fg)]
                    if (style.flags >> 8) & 0x7 != 0 { attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue }
                    let text = String(decoding: utf8[0..<len], as: UTF8.self)
                    // Narrow Latin text is drawn in runs; anything else alone,
                    // at its own cell, so wide and combined characters align.
                    let narrow = text.unicodeScalars.count == 1 && text.unicodeScalars.first!.value < 0x0300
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
        drawCursor(colors: colors)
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
            // IME composition is drawn at the cursor, underlined.
            let text = NSMutableAttributedString(attributedString: marked)
            text.addAttributes([.font: font, .foregroundColor: color(colors.foreground),
                                .underlineStyle: NSUnderlineStyle.single.rawValue, .backgroundColor: color(colors.background)],
                               range: NSRange(location: 0, length: text.length))
            text.draw(at: rect.origin)
            return
        }
        let cursorColor = colors.cursor_has_value ? color(colors.cursor) : color(colors.foreground)
        cursorColor.withAlphaComponent(window?.isKeyWindow == true ? 0.7 : 0.3).setFill()
        rect.fill()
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

    func send(_ bytes: [UInt8]) {
        sentLog.append(bytes)
        pty?.write(bytes)
    }

    /// Encodes a key with libghostty-vt's encoder, honouring the modes the
    /// program set (cursor keys, Kitty keyboard flags).
    private func encode(key: GhosttyKey, mods: GhosttyMods, text: String?, unshifted: UInt32) -> [UInt8] {
        // The event does not copy its text, so it lives until encoding ends.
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
            lock.lock()
            ghostty_key_encoder_set_from_terminal(keyEncoder, core.terminal)
            lock.unlock()
            var out = [UInt8](repeating: 0, count: 128)
            var written = 0
            ghostty_key_encoder_encode(keyEncoder, event, &out, out.count, &written)
            return Array(out[0..<written])
        }
    }

    override func keyDown(with event: NSEvent) {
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
        // context, which calls insertText or setMarkedText below.
        interpretKeyEvents([event])
    }

    // MARK: NSTextInputClient (IME and dead keys)

    func insertText(_ string: Any, replacementRange: NSRange) {
        let text = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
        marked = NSAttributedString()
        needsDisplay = true
        if !text.isEmpty { send(Array(text.utf8)) }
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        marked = (string as? NSAttributedString) ?? NSAttributedString(string: (string as? String) ?? "")
        markedSelection = selectedRange
        needsDisplay = true
    }

    func unmarkText() {
        marked = NSAttributedString()
        needsDisplay = true
    }

    func selectedRange() -> NSRange { marked.length > 0 ? markedSelection : NSRange(location: 0, length: 0) }
    func markedRange() -> NSRange { marked.length > 0 ? NSRange(location: 0, length: marked.length) : NSRange(location: NSNotFound, length: 0) }
    func hasMarkedText() -> Bool { marked.length > 0 }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func characterIndex(for point: NSPoint) -> Int { 0 }

    /// Where the input method puts its candidate window: at the cursor.
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        let rect = cursorRect() ?? .zero
        guard let window else { return rect }
        return window.convertToScreen(convert(rect, to: nil))
    }

    override func doCommand(by selector: Selector) {
        // Keys the input context did not turn into text, such as Return
        // pressed while a composition ends; keyDown handles them otherwise.
        switch selector {
        case #selector(insertNewline(_:)): send([0x0D])
        case #selector(deleteBackward(_:)): send([0x7F])
        case #selector(insertTab(_:)): send([0x09])
        case #selector(cancelOperation(_:)): send([0x1B])
        default: break
        }
    }

    // MARK: Scrolling, selection, copying

    override func scrollWheel(with event: NSEvent) {
        scrollRemainder += event.scrollingDeltaY / (event.hasPreciseScrollingDeltas ? cellSize.height : 1)
        let rows = Int(scrollRemainder)
        guard rows != 0 else { return }
        scrollRemainder -= CGFloat(rows)
        var behavior = GhosttyTerminalScrollViewport()
        behavior.tag = GHOSTTY_TERMINAL_SCROLL_VIEWPORT_DELTA
        behavior.value.delta = -rows
        lock.lock()
        ghostty_terminal_scroll_viewport(core.terminal, behavior)
        lock.unlock()
        needsDisplay = true
    }

    private func cell(at event: NSEvent) -> (x: Int, y: Int) {
        let p = convert(event.locationInWindow, from: nil)
        let size = gridSize
        return (min(max(0, Int(p.x / cellSize.width)), size.cols - 1), min(max(0, Int(p.y / cellSize.height)), size.rows - 1))
    }

    private func viewportRef(_ c: (x: Int, y: Int)) -> GhosttyGridRef {
        var point = GhosttyPoint()
        point.tag = GHOSTTY_POINT_TAG_VIEWPORT
        point.value.coordinate = GhosttyPointCoordinate(x: UInt16(c.x), y: UInt32(c.y))
        var ref = GhosttyGridRef()
        ghostty_terminal_grid_ref(core.terminal, point, &ref)
        return ref
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        selectionAnchor = cell(at: event)
        lock.lock()
        ghostty_terminal_set(core.terminal, GHOSTTY_TERMINAL_OPT_SELECTION, nil)
        lock.unlock()
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let anchor = selectionAnchor else { return }
        let here = cell(at: event)
        lock.lock()
        var selection = GhosttySelection(start: viewportRef(anchor), end: viewportRef(here), rectangle: false)
        ghostty_terminal_set(core.terminal, GHOSTTY_TERMINAL_OPT_SELECTION, &selection)
        lock.unlock()
        needsDisplay = true
        NSAccessibility.post(element: self, notification: .selectedTextChanged)
    }

    @objc func copy(_ sender: Any?) {
        lock.lock()
        let text = core.selectionText()
        lock.unlock()
        guard let text, !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    // MARK: Accessibility: the screen as a text area

    /// The rows on screen as text, one line per row.
    private func screenLines() -> [String] {
        lock.lock()
        let text = core.screenText()
        let rows = core.rows
        lock.unlock()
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

    override func accessibilityValue() -> Any? { screenLines().joined(separator: "\n") }
    override func accessibilityNumberOfCharacters() -> Int { (screenLines().joined(separator: "\n") as NSString).length }
    override func accessibilityVisibleCharacterRange() -> NSRange { NSRange(location: 0, length: accessibilityNumberOfCharacters()) }

    override func accessibilitySelectedText() -> String? {
        lock.lock()
        defer { lock.unlock() }
        return core.selectionText() ?? ""
    }

    /// The cursor, as an empty selection, so VoiceOver can follow it.
    override func accessibilitySelectedTextRange() -> NSRange {
        let lines = screenLines()
        let starts = lineStarts(lines)
        lock.lock()
        let x = Int(core.get(GHOSTTY_TERMINAL_DATA_CURSOR_X, UInt16(0)))
        let y = Int(core.get(GHOSTTY_TERMINAL_DATA_CURSOR_Y, UInt16(0)))
        lock.unlock()
        guard y < lines.count else { return NSRange(location: 0, length: 0) }
        return NSRange(location: starts[y] + min(x, (lines[y] as NSString).length), length: 0)
    }

    override func accessibilityInsertionPointLineNumber() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return Int(core.get(GHOSTTY_TERMINAL_DATA_CURSOR_Y, UInt16(0)))
    }

    override func accessibilityLine(for index: Int) -> Int {
        let starts = lineStarts(screenLines())
        return max(0, (starts.lastIndex { $0 <= index }) ?? 0)
    }

    override func accessibilityRange(forLine line: Int) -> NSRange {
        let lines = screenLines()
        guard line >= 0, line < lines.count else { return NSRange(location: NSNotFound, length: 0) }
        return NSRange(location: lineStarts(lines)[line], length: (lines[line] as NSString).length)
    }

    override func accessibilityString(for range: NSRange) -> String? {
        let value = screenLines().joined(separator: "\n") as NSString
        guard range.location >= 0, NSMaxRange(range) <= value.length else { return nil }
        return value.substring(with: range)
    }

    override func accessibilityFrame(for range: NSRange) -> NSRect {
        let line = accessibilityLine(for: range.location)
        let start = lineStarts(screenLines())[line]
        let rect = NSRect(x: CGFloat(range.location - start) * cellSize.width, y: CGFloat(line) * cellSize.height,
                          width: CGFloat(max(1, range.length)) * cellSize.width, height: cellSize.height)
        guard let window else { return rect }
        return window.convertToScreen(convert(rect, to: nil))
    }
}
