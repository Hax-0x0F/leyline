import CGhosttyVT
import Foundation

/// libghostty-vt 1.0.2 through its C API. Only documented `ghostty_*` calls.
public final class GhosttyCore: TerminalCore {
    public let name = "libghostty-vt"
    public let terminal: GhosttyTerminal
    private var formatter: GhosttyFormatter?
    public var events = TerminalEvents()
    /// When false, clipboard writes and reads are denied and only recorded.
    /// Leyline never sets `remember` and never lets the library hold a grant.
    public var clipboardPolicy: (String) -> Bool = { _ in false }
    /// When set, replies go to the PTY as well as into `events.replies`.
    public var onReply: (([UInt8]) -> Void)?

    /// `scrollbackLines` as in SwiftTermCore. libghostty-vt's own default is
    /// a 10,000 byte limit (about one page), so the byte limit is lifted.
    public init(cols: Int, rows: Int, scrollbackLines: Int = 10_000, graphemeClustering: Bool = false) {
        var t: GhosttyTerminal?
        let r = ghostty_terminal_new(nil, &t, UInt16(cols), UInt16(rows))
        precondition(r == GHOSTTY_SUCCESS && t != nil, "ghostty_terminal_new: \(r)")
        terminal = t!
        var f: GhosttyFormatter?
        _ = ghostty_formatter_terminal_new(nil, &f, terminal)
        formatter = f
        var unwrap = true
        _ = ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_UNWRAP, &unwrap)
        var bytes = Int.max
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_BYTES, &bytes)
        var lines = scrollbackLines
        _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_LINES, &lines)
        install()
        if graphemeClustering {
            // Mode 2027: emoji sequences and other clusters take one cell.
            var config = GhosttyTerminalModeConfig(mode: ghostty_mode_new(2027, false), value: true)
            _ = ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_MODE_DEFAULT, &config)
        }
    }

    deinit {
        ghostty_formatter_free(formatter)
        ghostty_terminal_free(terminal)
    }

    private static func me(_ userdata: UnsafeMutableRawPointer?) -> GhosttyCore {
        Unmanaged<GhosttyCore>.fromOpaque(userdata!).takeUnretainedValue()
    }

    private static func string(_ s: GhosttyString) -> String {
        guard let ptr = s.ptr, s.len > 0 else { return "" }
        return String(decoding: UnsafeBufferPointer(start: ptr, count: s.len), as: UTF8.self)
    }

    private func set(_ option: GhosttyTerminalOption, _ value: UnsafeRawPointer?) {
        let r = ghostty_terminal_set(terminal, option, value)
        precondition(r == GHOSTTY_SUCCESS, "ghostty_terminal_set(\(option.rawValue)): \(r)")
    }

    private func install() {
        set(GHOSTTY_TERMINAL_OPT_USERDATA, UnsafeRawPointer(Unmanaged.passUnretained(self).toOpaque()))
        let writePty: GhosttyTerminalWritePtyFn = { _, ud, data, len in
            guard let data else { return }
            let bytes = Array(UnsafeBufferPointer(start: data, count: len))
            let core = GhosttyCore.me(ud)
            if let onReply = core.onReply {
                onReply(bytes)
            } else {
                core.events.replies.append(bytes)
            }
        }
        set(GHOSTTY_TERMINAL_OPT_WRITE_PTY, unsafeBitCast(writePty, to: UnsafeRawPointer.self))
        let bell: GhosttyTerminalBellFn = { _, ud in GhosttyCore.me(ud).events.bells += 1 }
        set(GHOSTTY_TERMINAL_OPT_BELL, unsafeBitCast(bell, to: UnsafeRawPointer.self))
        let title: GhosttyTerminalTitleChangedFn = { t, ud in
            var s = GhosttyString()
            _ = ghostty_terminal_get(t, GHOSTTY_TERMINAL_DATA_TITLE, &s)
            GhosttyCore.me(ud).events.titles.append(GhosttyCore.string(s))
        }
        set(GHOSTTY_TERMINAL_OPT_TITLE_CHANGED, unsafeBitCast(title, to: UnsafeRawPointer.self))
        let clipWrite: GhosttyTerminalClipboardWriteFn = { _, ud, write in
            guard let write else { return }
            let w = write.pointee
            var parts: [String] = []
            for i in 0..<w.contents_len {
                parts.append(GhosttyCore.string(w.contents[i].data))
            }
            let text = parts.first ?? ""
            let core = GhosttyCore.me(ud)
            core.events.clipboardWrites.append(text)
            // The request is answered now: the VT stream waits for the reply.
            // Leyline denies it to the program and offers the text in its own
            // UI instead, where a person can copy it.
            var reply = GhosttyClipboardWriteReply()
            reply.size = MemoryLayout<GhosttyClipboardWriteReply>.size
            reply.result = core.clipboardPolicy(text)
                ? GHOSTTY_CLIPBOARD_WRITE_RESULT_SUCCESS : GHOSTTY_CLIPBOARD_WRITE_RESULT_DENIED
            reply.remember = false
            w.reply(write, &reply)
        }
        set(GHOSTTY_TERMINAL_OPT_CLIPBOARD_WRITE, unsafeBitCast(clipWrite, to: UnsafeRawPointer.self))
        let clipRead: GhosttyTerminalClipboardReadFn = { _, ud, read in
            guard let read else { return }
            GhosttyCore.me(ud).events.clipboardReads += 1
            var reply = GhosttyClipboardReadReply()
            reply.size = MemoryLayout<GhosttyClipboardReadReply>.size
            reply.result = GHOSTTY_CLIPBOARD_READ_RESULT_DENIED
            read.pointee.reply(read, &reply)
        }
        set(GHOSTTY_TERMINAL_OPT_CLIPBOARD_READ, unsafeBitCast(clipRead, to: UnsafeRawPointer.self))
        let notify: GhosttyTerminalDesktopNotificationFn = { _, ud, n in
            guard let n else { return }
            GhosttyCore.me(ud).events.notifications.append(GhosttyCore.string(n.pointee.title) + "|" + GhosttyCore.string(n.pointee.body))
        }
        set(GHOSTTY_TERMINAL_OPT_DESKTOP_NOTIFICATION, unsafeBitCast(notify, to: UnsafeRawPointer.self))
        let unknown: GhosttyTerminalUnknownSequenceFn = { _, ud, _ in GhosttyCore.me(ud).events.other.append("unknown sequence") }
        set(GHOSTTY_TERMINAL_OPT_UNKNOWN_SEQUENCE, unsafeBitCast(unknown, to: UnsafeRawPointer.self))
        var unknownMax = 256
        set(GHOSTTY_TERMINAL_OPT_UNKNOWN_MAX_BYTES, &unknownMax)
    }

    public var cols: Int { Int(get(GHOSTTY_TERMINAL_DATA_COLS, UInt16(0))) }
    public var rows: Int { Int(get(GHOSTTY_TERMINAL_DATA_ROWS, UInt16(0))) }
    public var cursorX: Int { Int(get(GHOSTTY_TERMINAL_DATA_CURSOR_X, UInt16(0))) }
    public var totalRows: Int { Int(get(GHOSTTY_TERMINAL_DATA_TOTAL_ROWS, Int(0))) }

    public func get<T>(_ key: GhosttyTerminalData, _ initial: T) -> T {
        var value = initial
        _ = ghostty_terminal_get(terminal, key, &value)
        return value
    }

    public func feed(_ bytes: [UInt8]) {
        bytes.withUnsafeBufferPointer { ghostty_terminal_vt_write(terminal, $0.baseAddress, $0.count) }
    }

    public func resize(cols: Int, rows: Int) {
        _ = ghostty_terminal_resize(terminal, UInt16(cols), UInt16(rows), 8, 16)
    }

    private func ref(row: Int, col: Int) -> GhosttyGridRef? {
        var point = GhosttyPoint()
        point.tag = GHOSTTY_POINT_TAG_SCREEN
        point.value.coordinate = GhosttyPointCoordinate(x: UInt16(col), y: UInt32(row))
        var out = GhosttyGridRef()
        return ghostty_terminal_grid_ref(terminal, point, &out) == GHOSTTY_SUCCESS ? out : nil
    }

    public func text(from: Int, to: Int, unwrap: Bool) -> String {
        guard from <= to, let start = ref(row: max(0, from), col: 0),
            let end = ref(row: min(to, totalRows - 1), col: cols - 1)
        else { return "" }
        var unwrapValue = unwrap
        _ = ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_UNWRAP, &unwrapValue)
        var selection = GhosttySelection(start: start, end: end, rectangle: false)
        _ = ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_SELECTION, &selection)
        var buf: UnsafeMutablePointer<UInt8>?
        var len = 0
        let r = ghostty_formatter_format_alloc(formatter, nil, &buf, &len)
        _ = ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_SELECTION, nil)
        guard r == GHOSTTY_SUCCESS, let buf else { return "" }
        defer { ghostty_free(nil, buf, len) }
        return String(decoding: UnsafeBufferPointer(start: buf, count: len), as: UTF8.self)
    }

    public func hyperlink(row: Int, col: Int) -> String? {
        guard var r = ref(row: totalRows - rows + row, col: col) else { return nil }
        var buf = [UInt8](repeating: 0, count: 2048)
        var len = 0
        let result = buf.withUnsafeMutableBufferPointer {
            ghostty_grid_ref_hyperlink_uri(&r, $0.baseAddress, $0.count, &len)
        }
        guard result == GHOSTTY_SUCCESS, len > 0 else { return nil }
        return String(decoding: buf[0..<len], as: UTF8.self)
    }

    public var bracketedPaste: Bool {
        var config = GhosttyTerminalModeConfig(mode: ghostty_mode_new(2004, false), value: false)
        _ = ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_MODE, &config)
        return config.value
    }

    public func libraryPaste(_ text: String) -> [UInt8] {
        var data = Array(text.utf8CString.dropLast()).map { CChar($0) }
        var out = [UInt8](repeating: 0, count: data.count + 64)
        var written = 0
        let bracketed = bracketedPaste
        let r = data.withUnsafeMutableBufferPointer { d in
            out.withUnsafeMutableBufferPointer { o in
                ghostty_paste_encode(d.baseAddress, d.count, bracketed, o.baseAddress, o.count, &written)
            }
        }
        return r == GHOSTTY_SUCCESS ? Array(out[0..<written]) : []
    }

    /// The text of the active selection, as a person would copy it.
    public func selectionText() -> String? {
        var selection = GhosttySelection()
        guard ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_SELECTION, &selection) == GHOSTTY_SUCCESS else { return nil }
        _ = ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_SELECTION, &selection)
        var unwrap = true
        _ = ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_UNWRAP, &unwrap)
        var buf: UnsafeMutablePointer<UInt8>?
        var len = 0
        let r = ghostty_formatter_format_alloc(formatter, nil, &buf, &len)
        _ = ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_SELECTION, nil)
        guard r == GHOSTTY_SUCCESS, let buf else { return nil }
        defer { ghostty_free(nil, buf, len) }
        return String(decoding: UnsafeBufferPointer(start: buf, count: len), as: UTF8.self)
    }

    /// The library's own version, as it reports when it runs.
    public static var version: String {
        String(cString: ghostty_version())
    }

    /// Kitty graphics media switches, read back from the terminal.
    /// The temporary-file medium reports its allowed directory, empty when off.
    public var kittyMedia: (file: Bool, tempFileDir: String, sharedMem: Bool) {
        (get(GHOSTTY_TERMINAL_DATA_KITTY_IMAGE_MEDIUM_FILE, false),
         Self.string(get(GHOSTTY_TERMINAL_DATA_KITTY_IMAGE_MEDIUM_TEMP_FILE, GhosttyString())),
         get(GHOSTTY_TERMINAL_DATA_KITTY_IMAGE_MEDIUM_SHARED_MEM, false))
    }
}
