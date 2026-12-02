import Foundation

/// Claude's view of one terminal (ADR 0012), as Leyline's shell would build it
/// on top of a candidate. Pull only: Claude reads when it asks. The library
/// has no part in consent or pausing; both live here, in the host.
public final class ClaudeView {
    public let core: TerminalCore
    /// The person confirmed that nothing confidential is visible (view on request).
    public private(set) var granted = false
    public private(set) var paused = false
    /// First absolute row that `newText` has not returned yet.
    private var mark = 0

    public init(core: TerminalCore) {
        self.core = core
    }

    /// Start of the active screen, as an absolute row.
    private var screenTop: Int { max(0, core.totalRows - core.rows) }

    /// The person's confirmation in the native UI. History before the screen
    /// stays out of reach: `newText` starts at the current screen.
    public func grant() {
        granted = true
        paused = false
        mark = screenTop
    }

    public func stop() {
        granted = false
    }

    /// Pauses the view, for example just before Insert account password.
    public func pause() {
        paused = true
    }

    /// Resumes after the person checked the screen. Rows that scrolled into
    /// history while paused are skipped: they never reach `newText`.
    public func resume() {
        paused = false
        mark = max(mark, screenTop)
    }

    private var open: Bool { granted && !paused }

    /// The text on the screen now, with wrapped lines joined.
    public func screen() -> String? {
        guard open else { return nil }
        return core.text(from: screenTop, to: core.totalRows - 1, unwrap: true)
    }

    /// Text that appeared since the last call (or since grant or resume).
    /// The last row is returned again next time, because the program may
    /// still be writing it.
    public func newText() -> String? {
        guard open else { return nil }
        let last = core.totalRows - 1
        guard mark <= last else { return "" }
        let text = core.text(from: mark, to: last, unwrap: true)
        mark = max(mark, lastNonBlankRow(upTo: last))
        return text
    }

    private func lastNonBlankRow(upTo last: Int) -> Int {
        var row = last
        while row > mark, core.text(from: row, to: row, unwrap: false).isEmpty {
            row -= 1
        }
        return row
    }

    /// Older history: a separate call that Leyline makes only after its own,
    /// separate question to the person.
    public func history(personConsented: Bool) -> String? {
        guard open, personConsented else { return nil }
        let top = screenTop
        guard top > 0 else { return "" }
        return core.text(from: 0, to: top - 1, unwrap: true)
    }
}
