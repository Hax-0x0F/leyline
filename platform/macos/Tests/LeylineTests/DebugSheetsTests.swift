import AppKit
import Testing
@testable import Leyline

/// The Debug bridge's view of open alerts (GUI round 5b, O1 and O2).
@MainActor
@Suite struct DebugSheetsTests {
    private func alert(_ title: String) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = title
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        return alert
    }

    private func sheet(_ title: String, _ state: DebugSheets.State, window: String = "main.window", tab: String? = nil) -> DebugSheets.Sheet {
        DebugSheets.Sheet(window: window, tab: tab, state: state, title: title, text: "", facts: [], buttons: ["OK"])
    }

    /// O1: when a newer alert ends, an older one that is still open stays
    /// listed. A single "current" alert was cleared, so `ui.sh alert` said
    /// `alert none` while another tab's picker was on screen.
    @Test func anOlderAlertStaysListedWhenANewerOneEnds() {
        _ = NSApplication.shared
        let picker = alert("Choose a login for O1 picker"), binding = alert("Use this login for O1?")
        Alerts.$owner.withValue("router01 / SSH") { Alerts.track(picker, in: nil) }
        Alerts.track(binding, in: nil)
        Alerts.untrack(binding)
        defer { Alerts.untrack(picker) }
        #expect(Alerts.open.contains { $0.alert === picker && $0.owner == "router01 / SSH" })
        #expect(!Alerts.open.contains { $0.alert === binding })
        let listed = DebugSheets.all().filter { $0.title.contains("O1") }
        #expect(listed.map(\.title) == ["Choose a login for O1 picker"])
        #expect(listed.first?.tab == "router01 / SSH")
        // Not on screen: it waits, and alert-press never presses it.
        #expect(listed.first?.state == .waiting)
    }

    /// One line per sheet, starting as the old one-alert line did, then a
    /// last line with the count; `alert none` when nothing is open.
    @Test func eachOpenSheetHasItsOwnLine() {
        #expect(DebugSheets.lines([]) == ["alert none"])
        let one = DebugSheets.lines([sheet("Disconnect?", .shown)])
        #expect(one == ["alert title=\"Disconnect?\" text=\"\" facts=[] buttons=[\"OK\"] sheet=0 window=\"main.window\" state=shown",
                        "alert done count=1"])
        let two = DebugSheets.lines([sheet("Log In As…", .waiting, tab: "router01 / SSH"), sheet("Remove 1 folder?", .shown, window: "settings")])
        #expect(two.count == 3)
        #expect(two[0].hasPrefix("alert title=\"Log In As…\"") && two[0].hasSuffix("sheet=0 window=\"main.window\" tab=\"router01 / SSH\" state=waiting"))
        #expect(two[1].hasSuffix("sheet=1 window=\"settings\" state=shown"))
        #expect(two[2] == "alert done count=2")
    }

    /// alert-press acts on the one shown sheet, or on the sheet named; never
    /// on one that waits or is covered, and it says why.
    @Test func onlyAShownSheetIsAnswered() throws {
        let sheets = [sheet("Old bw Folders", .covered, window: "settings"), sheet("Remove 1 folder?", .shown, window: "settings"),
                      sheet("Log In As…", .waiting)]
        #expect(try DebugSheets.target(sheets, number: nil).get().title == "Remove 1 folder?")
        #expect(try DebugSheets.target(sheets, number: 1).get().title == "Remove 1 folder?")
        guard case let .failure(refusal) = DebugSheets.target(sheets, number: 2) else { Issue.record("pressed a waiting sheet"); return }
        #expect(refusal.message.hasPrefix("error sheet 2 is waiting, not shown; open: 0 settings \"Old bw Folders\" covered;"))
        guard case .failure(.noSuchSheet) = DebugSheets.target(sheets, number: 7) else { Issue.record("no refusal"); return }
        let two = [sheet("A", .shown), sheet("B", .shown, window: "settings")]
        guard case .failure(.severalShown) = DebugSheets.target(two, number: nil) else { Issue.record("guessed between two"); return }
        guard case .failure(.noneShown) = DebugSheets.target([sheet("A", .waiting)], number: nil) else { Issue.record("no refusal"); return }
    }

    /// Quit and Close say what blocks them; numbers stay those of `alert`.
    @Test func quitAndCloseNameWhatBlocksThem() {
        #expect(DebugSheets.blockers([]) == nil)
        let main = NSWindow(), settings = NSWindow()
        var picker = sheet("Log In As…", .shown, tab: "router01 / SSH")
        picker.root = main
        var confirm = sheet("Remove 1 folder?", .shown, window: "settings")
        confirm.root = settings
        #expect(DebugSheets.blockers([confirm, picker]) == "0 settings \"Remove 1 folder?\" shown; 1 main.window tab=\"router01 / SSH\" \"Log In As…\" shown")
        #expect(DebugSheets.blockers([confirm, picker], window: main) == "1 main.window tab=\"router01 / SSH\" \"Log In As…\" shown")
        #expect(DebugSheets.blockers([confirm], window: main) == nil)
        // An app-modal alert blocks every window.
        #expect(DebugSheets.blockers([sheet("Quit?", .shown, window: "app-modal")], window: main) != nil)
    }
}
