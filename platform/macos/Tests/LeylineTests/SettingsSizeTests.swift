import AppKit
import Testing
@testable import Leyline

// Settings panes fit their content (issue #125; HIG, Settings).
extension NoteEditingTests {
    @Test func theSettingsWindowTakesEachPanesHeight() async throws {
        _ = NSApplication.shared
        let settings = SettingsWindowController.shared
        let window = try #require(settings.window)
        // A frame saved by an earlier run must not decide the outcome.
        window.setFrameAutosaveName("")
        settings.select(.vaults)
        window.setContentSize(NSSize(width: 620, height: 640))
        window.orderFront(nil)
        defer { window.close() }
        func height(of pane: SettingsPane, until: (CGFloat) -> Bool) async throws -> CGFloat {
            settings.select(pane)
            for _ in 0 ..< 100 where !until(window.contentLayoutRect.height) {
                window.layoutIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
            }
            return window.contentLayoutRect.height
        }
        // Files holds one stepper and its note; Git has two groups.
        let files = try await height(of: .files) { $0 < 300 }
        #expect(files < 300, "Files is \(files) pt high")
        let git = try await height(of: .git) { $0 > files + 100 }
        #expect(git > files + 100, "Git is \(git) pt high")
        // Back to a pane that was laid out before.
        let again = try await height(of: .files) { $0 == files }
        #expect(again == files)
    }

    @Test func aLongSettingsPaneIsNoHigherThanTheScreen() {
        let screen = NSRect(x: 0, y: 40, width: 1440, height: 800)
        let window = NSRect(x: 100, y: 300, width: 620, height: 500)
        // The top edge stays.
        #expect(SettingsWindowSize.frame(window, content: 200, chrome: 80, screen: screen)
            == NSRect(x: 100, y: 520, width: 620, height: 280))
        // Longer than the room below: moved up.
        #expect(SettingsWindowSize.frame(window, content: 700, chrome: 80, screen: screen)
            == NSRect(x: 100, y: 40, width: 620, height: 780))
        // Longer than the screen: as high as the screen, and the pane scrolls.
        #expect(SettingsWindowSize.frame(window, content: 2000, chrome: 80, screen: screen)
            == NSRect(x: 100, y: 40, width: 620, height: 800))
    }
}
