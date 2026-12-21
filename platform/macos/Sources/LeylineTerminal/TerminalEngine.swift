internal import CGhosttyVT
import Foundation

/// libghostty-vt 1.0.2 through its documented C API: it parses what a
/// server sends and keeps the terminal's state. It draws nothing, reads no
/// keyboard and opens no PTY (ADR 0008); `TerminalView` and `PTYProcess` do.
///
/// Every call takes `lock`, so the PTY queue can parse while the main thread
/// draws. Output is parsed in small pieces, so drawing never waits long.
///
/// What a server can ask for, and what happens:
/// - **Clipboard** writes and reads (OSC 52) are refused, and only counted.
///   Leyline never lets the library remember a grant. Consent in the
///   interface is not built yet (ADR 0008).
/// - **Links** (OSC 8) are data; nothing opens them.
/// - **Titles** and **notifications** are counted, never shown or reported
///   back (title reports are off).
/// - **Kitty graphics** are not in the build (scripts/build-vt.sh).
public final class TerminalEngine: @unchecked Sendable {
    let terminal: GhosttyTerminal
    private var formatter: GhosttyFormatter?
    public let lock = NSLock()
    /// Bytes that the terminal sends back to the server, such as answers to
    /// cursor position queries. Called with `lock` held.
    public var onReply: (([UInt8]) -> Void)?

    /// What the server asked for that was refused or ignored.
    public private(set) var clipboardWrites = 0
    public private(set) var clipboardReads = 0
    public private(set) var bells = 0
    public private(set) var titleChanges = 0

    /// Largest piece of output parsed while holding the lock.
    public static let pieceSize = 4096
    /// Rows of history kept.
    public static let scrollbackLines = 10_000

    public init(cols: Int, rows: Int) {
        var t: GhosttyTerminal?
        let r = ghostty_terminal_new(nil, &t, UInt16(max(2, cols)), UInt16(max(2, rows)))
        precondition(r == GHOSTTY_SUCCESS && t != nil, "ghostty_terminal_new: \(r)")
        terminal = t!
        var f: GhosttyFormatter?
        _ = ghostty_formatter_terminal_new(nil, &f, terminal)
        formatter = f
        // The library's own default keeps about one page of history by
        // bytes; Leyline sets the limit in lines (prototype 16).
        var bytes = Int.max
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_BYTES, &bytes)
        var lines = Self.scrollbackLines
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_LINES, &lines)
        // Mode 2027: emoji sequences and other grapheme clusters take the
        // cells that they show in, as in prototype 16 (V2).
        var config = GhosttyTerminalModeConfig(mode: ghostty_mode_new(2027, false), value: true)
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_MODE_DEFAULT, &config)
        install()
    }

    deinit {
        ghostty_formatter_free(formatter)
        ghostty_terminal_free(terminal)
    }

    private static func me(_ userdata: UnsafeMutableRawPointer?) -> TerminalEngine {
        Unmanaged<TerminalEngine>.fromOpaque(userdata!).takeUnretainedValue()
    }

    private func set(_ option: GhosttyTerminalOption, _ value: UnsafeRawPointer?) {
        let r = ghostty_terminal_set(terminal, option, value)
        precondition(r == GHOSTTY_SUCCESS, "ghostty_terminal_set(\(option.rawValue)): \(r)")
    }

    private func install() {
        set(GHOSTTY_TERMINAL_OPT_USERDATA, UnsafeRawPointer(Unmanaged.passUnretained(self).toOpaque()))
        let writePty: GhosttyTerminalWritePtyFn = { _, ud, data, len in
            guard let data else { return }
            TerminalEngine.me(ud).onReply?(Array(UnsafeBufferPointer(start: data, count: len)))
        }
        set(GHOSTTY_TERMINAL_OPT_WRITE_PTY, unsafeBitCast(writePty, to: UnsafeRawPointer.self))
        let bell: GhosttyTerminalBellFn = { _, ud in TerminalEngine.me(ud).bells += 1 }
        set(GHOSTTY_TERMINAL_OPT_BELL, unsafeBitCast(bell, to: UnsafeRawPointer.self))
        let title: GhosttyTerminalTitleChangedFn = { _, ud in TerminalEngine.me(ud).titleChanges += 1 }
        set(GHOSTTY_TERMINAL_OPT_TITLE_CHANGED, unsafeBitCast(title, to: UnsafeRawPointer.self))
        // The VT stream waits for these answers, so they are given at once:
        // refused, and never remembered.
        let clipWrite: GhosttyTerminalClipboardWriteFn = { _, ud, write in
            guard let write else { return }
            TerminalEngine.me(ud).clipboardWrites += 1
            var reply = GhosttyClipboardWriteReply()
            reply.size = MemoryLayout<GhosttyClipboardWriteReply>.size
            reply.result = GHOSTTY_CLIPBOARD_WRITE_RESULT_DENIED
            reply.remember = false
            write.pointee.reply(write, &reply)
        }
        set(GHOSTTY_TERMINAL_OPT_CLIPBOARD_WRITE, unsafeBitCast(clipWrite, to: UnsafeRawPointer.self))
        let clipRead: GhosttyTerminalClipboardReadFn = { _, ud, read in
            guard let read else { return }
            TerminalEngine.me(ud).clipboardReads += 1
            var reply = GhosttyClipboardReadReply()
            reply.size = MemoryLayout<GhosttyClipboardReadReply>.size
            reply.result = GHOSTTY_CLIPBOARD_READ_RESULT_DENIED
            read.pointee.reply(read, &reply)
        }
        set(GHOSTTY_TERMINAL_OPT_CLIPBOARD_READ, unsafeBitCast(clipRead, to: UnsafeRawPointer.self))
        var unknownMax = 256
        set(GHOSTTY_TERMINAL_OPT_UNKNOWN_MAX_BYTES, &unknownMax)
    }

    // MARK: Output from the server

    /// Parses server output in pieces of `pieceSize`, taking the lock for
    /// each, so the main thread can draw in between.
    public func feed(_ bytes: [UInt8]) {
        var offset = 0
        while offset < bytes.count {
            let end = min(bytes.count, offset + Self.pieceSize)
            lock.lock()
            bytes[offset..<end].withUnsafeBufferPointer { ghostty_terminal_vt_write(terminal, $0.baseAddress, $0.count) }
            lock.unlock()
            offset = end
        }
    }

    // MARK: State, with the lock held by the caller or taken here

    func get<T: BitwiseCopyable>(_ key: GhosttyTerminalData, _ initial: T) -> T {
        var value = initial
        _ = ghostty_terminal_get(terminal, key, &value)
        return value
    }

    public var cols: Int { locked { Int(get(GHOSTTY_TERMINAL_DATA_COLS, UInt16(0))) } }
    public var rows: Int { locked { Int(get(GHOSTTY_TERMINAL_DATA_ROWS, UInt16(0))) } }
    public var cursor: (x: Int, y: Int) {
        locked { (Int(get(GHOSTTY_TERMINAL_DATA_CURSOR_X, UInt16(0))), Int(get(GHOSTTY_TERMINAL_DATA_CURSOR_Y, UInt16(0)))) }
    }

    func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    /// Changes the grid, reflowing wrapped lines.
    public func resize(cols: Int, rows: Int, cellWidth: Int = 8, cellHeight: Int = 16) {
        locked {
            _ = ghostty_terminal_resize(terminal, UInt16(max(2, cols)), UInt16(max(2, rows)),
                                        UInt32(max(1, cellWidth)), UInt32(max(1, cellHeight)))
        }
    }

    /// Sets the default colours, which programs see as the terminal's own.
    public func setDefaultColors(foreground: (UInt8, UInt8, UInt8), background: (UInt8, UInt8, UInt8)) {
        locked {
            var fg = GhosttyColorRgb(r: foreground.0, g: foreground.1, b: foreground.2)
            var bg = GhosttyColorRgb(r: background.0, g: background.1, b: background.2)
            _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_COLOR_FOREGROUND, &fg)
            _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_COLOR_BACKGROUND, &bg)
        }
    }

    /// Sets a palette as the terminal's default colours. Colours 16 to 255
    /// stay the library's. A program's own changes (OSC 4, 10, 11, 12) win.
    public func setColors(_ colors: TerminalColors) {
        setDefaultColors(foreground: (colors.foreground.r, colors.foreground.g, colors.foreground.b),
                         background: (colors.background.r, colors.background.g, colors.background.b))
        locked {
            var cursor = GhosttyColorRgb(r: colors.cursor.r, g: colors.cursor.g, b: colors.cursor.b)
            _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_COLOR_CURSOR, &cursor)
            // Back to the built-in palette, to read it.
            _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_COLOR_PALETTE, nil)
            var palette = [GhosttyColorRgb](repeating: GhosttyColorRgb(), count: 256)
            palette.withUnsafeMutableBufferPointer { p in
                guard ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_COLOR_PALETTE_DEFAULT, p.baseAddress) == GHOSTTY_SUCCESS
                else { return }
                for (i, c) in colors.ansi.prefix(16).enumerated() { p[i] = GhosttyColorRgb(r: c.r, g: c.g, b: c.b) }
                _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_COLOR_PALETTE, p.baseAddress)
            }
        }
    }

    /// The palette entry that a program's colour `index` shows as.
    public func paletteColor(_ index: Int) -> TerminalRGB {
        locked {
            var palette = [GhosttyColorRgb](repeating: GhosttyColorRgb(), count: 256)
            palette.withUnsafeMutableBufferPointer { p in
                _ = ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_COLOR_PALETTE, p.baseAddress)
            }
            let c = palette[index]
            return TerminalRGB(c.r, c.g, c.b)
        }
    }

    private func screenRef(row: Int, col: Int) -> GhosttyGridRef? {
        var point = GhosttyPoint()
        point.tag = GHOSTTY_POINT_TAG_SCREEN
        point.value.coordinate = GhosttyPointCoordinate(x: UInt16(col), y: UInt32(row))
        var out = GhosttyGridRef()
        return ghostty_terminal_grid_ref(terminal, point, &out) == GHOSTTY_SUCCESS ? out : nil
    }

    private func format(_ selection: inout GhosttySelection, unwrap: Bool) -> String? {
        var unwrapValue = unwrap
        _ = ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_UNWRAP, &unwrapValue)
        _ = ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_SELECTION, &selection)
        var buf: UnsafeMutablePointer<UInt8>?
        var len = 0
        let r = ghostty_formatter_format_alloc(formatter, nil, &buf, &len)
        _ = ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_SELECTION, nil)
        guard r == GHOSTTY_SUCCESS, let buf else { return nil }
        defer { ghostty_free(nil, buf, len) }
        return String(decoding: UnsafeBufferPointer(start: buf, count: len), as: UTF8.self)
    }

    /// The active screen as text, one row per line.
    public func screenText() -> String {
        locked {
            let total = get(GHOSTTY_TERMINAL_DATA_TOTAL_ROWS, Int(0))
            let rows = Int(get(GHOSTTY_TERMINAL_DATA_ROWS, UInt16(0)))
            let cols = Int(get(GHOSTTY_TERMINAL_DATA_COLS, UInt16(0)))
            guard let start = screenRef(row: max(0, total - rows), col: 0),
                  let end = screenRef(row: max(0, total - 1), col: max(0, cols - 1)) else { return "" }
            var selection = GhosttySelection(start: start, end: end, rectangle: false)
            return format(&selection, unwrap: false) ?? ""
        }
    }

    /// The selected text, as a person would copy it.
    public func selectionText() -> String? {
        locked {
            var selection = GhosttySelection()
            guard ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_SELECTION, &selection) == GHOSTTY_SUCCESS else { return nil }
            return format(&selection, unwrap: true)
        }
    }

    /// Whether the program asked for bracketed paste (mode 2004).
    public var bracketedPaste: Bool {
        locked {
            var config = GhosttyTerminalModeConfig(mode: ghostty_mode_new(2004, false), value: false)
            _ = ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_MODE, &config)
            return config.value
        }
    }

    /// The bytes for a paste of `text` by a person, with bracketed paste
    /// markers when the program asked for them. Never used for Insert or a
    /// password (ADR 0008).
    public func pasteBytes(_ text: String) -> [UInt8] {
        let bracketed = bracketedPaste
        var data = Array(text.utf8).map { CChar(bitPattern: $0) }
        var out = [UInt8](repeating: 0, count: data.count * 2 + 64)
        var written = 0
        let r = data.withUnsafeMutableBufferPointer { d in
            out.withUnsafeMutableBufferPointer { o in
                ghostty_paste_encode(d.baseAddress, d.count, bracketed, o.baseAddress, o.count, &written)
            }
        }
        return r == GHOSTTY_SUCCESS ? Array(out[0..<written]) : []
    }

    /// The library's version, as it reports it.
    public static var version: String { String(cString: ghostty_version()) }
}
