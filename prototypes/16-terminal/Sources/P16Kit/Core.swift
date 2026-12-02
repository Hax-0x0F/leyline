import Foundation

/// What a candidate's terminal asked for while it parsed server output.
/// The hooks layer decides; nothing here is acted on by the library itself.
public struct TerminalEvents {
    /// Bytes the terminal wanted to send back to the server, in order.
    public var replies: [[UInt8]] = []
    /// Clipboard writes that the server asked for (OSC 52 and others).
    public var clipboardWrites: [String] = []
    /// Clipboard reads that the server asked for (OSC 52 "?" and others).
    public var clipboardReads = 0
    public var titles: [String] = []
    public var bells = 0
    public var notifications: [String] = []
    /// Anything else the candidate reported to the host, as text.
    public var other: [String] = []

    public init() {}
}

/// The calls Leyline's hooks need from a terminal core, implemented once per
/// candidate. A row number is absolute: 0 is the oldest row of history.
public protocol TerminalCore: AnyObject {
    var name: String { get }
    var cols: Int { get }
    var rows: Int { get }
    var events: TerminalEvents { get set }
    /// Rows in history plus the active screen.
    var totalRows: Int { get }
    /// Feeds server output. Must not be called from inside a callback.
    func feed(_ bytes: [UInt8])
    func resize(cols: Int, rows: Int)
    /// Plain text of absolute rows `from...to`. With `unwrap`, a line that the
    /// terminal wrapped onto several rows comes out as one line.
    func text(from: Int, to: Int, unwrap: Bool) -> String
    /// The OSC 8 hyperlink at a cell of the active screen, if there is one.
    func hyperlink(row: Int, col: Int) -> String?
    /// What the library's own paste helper would send for `text` now.
    func libraryPaste(_ text: String) -> [UInt8]
    var bracketedPaste: Bool { get }
    /// Cursor column on the active screen.
    var cursorX: Int { get }
}

extension TerminalCore {
    /// The active screen as text, one row per line, without unwrapping.
    public func screenText() -> String {
        text(from: totalRows - rows, to: totalRows - 1, unwrap: false)
    }
}

/// Leyline's rules for Insert and Insert account password
/// (ADR 0006 "Inserting a suggested command", ADR 0004 "sudo").
public enum InsertRules {
    public enum Refusal: Error, Equatable {
        case empty
        case control(UInt32)
        case invisibleFormat(UInt32)
        case lineSeparator(UInt32)
    }

    /// A command for Insert: one line, no control characters (including Tab
    /// and Escape), no invisible formatting characters. Never cleaned up.
    public static func checkCommand(_ text: String) -> Refusal? {
        if text.isEmpty { return .empty }
        for scalar in text.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .control: return .control(scalar.value)
            case .format: return .invisibleFormat(scalar.value)
            case .lineSeparator, .paragraphSeparator: return .lineSeparator(scalar.value)
            default: continue
            }
        }
        return nil
    }

    /// The account password: refused if it holds a control character,
    /// because one such as a line break could act like Enter.
    public static func checkPassword(_ text: String) -> Refusal? {
        if text.isEmpty { return .empty }
        for scalar in text.unicodeScalars where scalar.properties.generalCategory == .control {
            return .control(scalar.value)
        }
        for scalar in text.unicodeScalars {
            let category = scalar.properties.generalCategory
            if category == .lineSeparator || category == .paragraphSeparator {
                return .lineSeparator(scalar.value)
            }
        }
        return nil
    }
}
