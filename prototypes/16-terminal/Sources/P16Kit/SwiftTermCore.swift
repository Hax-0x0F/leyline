import Foundation
import SwiftTerm

/// SwiftTerm 1.21.0's `Terminal`, without a view. The view (`TerminalView`)
/// uses the same `Terminal` and delegate calls, so the hooks are the same.
public final class SwiftTermCore: TerminalCore, TerminalDelegate {
    public let name = "SwiftTerm"
    public private(set) var terminal: Terminal!
    public var events = TerminalEvents()

    public init(cols: Int, rows: Int, scrollback: Int = 10_000) {
        var options = TerminalOptions(cols: cols, rows: rows, scrollback: scrollback)
        // The default already accepts direct Kitty payloads only. Kept explicit.
        options.kittyGraphics.localMediaPolicy = []
        terminal = Terminal(delegate: self, options: options)
    }

    // MARK: TerminalDelegate: everything the library hands to the host.

    public func send(source: Terminal, data: ArraySlice<UInt8>) {
        events.replies.append(Array(data))
    }

    public func setTerminalTitle(source: Terminal, title: String) {
        events.titles.append(title)
    }

    public func bell(source: Terminal) {
        events.bells += 1
    }

    public func clipboardCopy(source: Terminal, content: Data) {
        // Recorded only. Leyline offers the text in its own UI for a person
        // to copy; the library never writes to the pasteboard itself here.
        events.clipboardWrites.append(String(decoding: content, as: UTF8.self))
    }

    public func clipboardRead(source: Terminal) -> Data? {
        events.clipboardReads += 1
        return nil
    }

    public func notify(source: Terminal, title: String, body: String) {
        events.notifications.append(title + "|" + body)
    }

    public func windowCommand(source: Terminal, command: Terminal.WindowManipulationCommand) -> [UInt8]? {
        events.other.append("window command \(command)")
        return nil
    }

    public func isProcessTrusted(source: Terminal) -> Bool {
        false
    }

    // MARK: TerminalCore

    public var cols: Int { terminal.cols }
    public var rows: Int { terminal.rows }

    public var totalRows: Int {
        var n = 0
        for byte in terminal.getBufferAsData() where byte == 0x0A { n += 1 }
        return n
    }

    public func feed(_ bytes: [UInt8]) {
        terminal.feed(byteArray: bytes)
    }

    public func resize(cols: Int, rows: Int) {
        terminal.resize(cols: cols, rows: rows)
    }

    /// Uses `getText`, the call behind copying a selection: it handles wide
    /// characters and joins wrapped rows. Rows are buffer rows, 0 the oldest.
    /// `getBufferAsData` was tried first: it puts a space after each wide
    /// character, so text with CJK or emoji does not match.
    public func text(from: Int, to: Int, unwrap: Bool) -> String {
        let total = totalRows
        guard from <= to, total > 0 else { return "" }
        let first = max(0, from), last = min(to, total - 1)
        var out: String
        if unwrap {
            out = terminal.getText(start: Position(col: 0, row: first), end: Position(col: cols, row: last))
        } else {
            out = (first...last).map { row in
                terminal.getText(start: Position(col: 0, row: row), end: Position(col: cols, row: row))
                    .trimmingCharacters(in: .newlines)
            }.joined(separator: "\n")
        }
        out = out.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression) }
            .joined(separator: "\n")
        while out.hasSuffix("\n") { out.removeLast() }
        return out
    }

    public func hyperlink(row: Int, col: Int) -> String? {
        terminal.link(at: .screen(Position(col: col, row: row)), mode: .explicitOnly)
    }

    public var bracketedPaste: Bool { terminal.bracketedPasteMode }
    public var cursorX: Int { terminal.buffer.x }

    /// SwiftTerm's paste (TerminalView.paste) wraps the text in bracketed
    /// paste markers when the mode is on, and sends it otherwise unchanged.
    public func libraryPaste(_ text: String) -> [UInt8] {
        let body = Array(text.utf8)
        return bracketedPaste ? [0x1B, 0x5B, 0x32, 0x30, 0x30, 0x7E] + body + [0x1B, 0x5B, 0x32, 0x30, 0x31, 0x7E] : body
    }
}
