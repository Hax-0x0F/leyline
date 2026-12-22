import AppKit
import Testing
@testable import Leyline

// Settings panes fit their content (issue #125; HIG, Settings).
extension NoteEditingTests {
    /// On a screen of the test's own, and on one with no room: never the
    /// machine's. The window is never ordered on screen: AppKit then holds
    /// its frame to the machine's screen, and one with no room leaves it
    /// 0 pt high (docs/testing.md).
    @Test(arguments: [NSRect(x: 0, y: 0, width: 1440, height: 900), .zero])
    func theSettingsWindowTakesEachPanesHeight(screen: NSRect) async throws {
        _ = NSApplication.shared
        let settings = SettingsWindowController.shared
        let window = try #require(settings.window)
        // An earlier test may have shown it.
        window.orderOut(nil)
        let machines = settings.visibleScreen
        settings.visibleScreen = { _ in screen }
        defer { settings.visibleScreen = machines }
        // A frame saved by an earlier run must not decide the outcome.
        window.setFrameAutosaveName("")
        settings.select(.vaults)
        window.setContentSize(NSSize(width: 620, height: 640))
        func height(of pane: SettingsPane, until: (CGFloat) -> Bool) async throws -> CGFloat {
            settings.select(pane)
            for _ in 0 ..< 100 where !until(window.contentLayoutRect.height) {
                window.layoutIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
            }
            return window.contentLayoutRect.height
        }
        /// What a failure on another machine needs to show its cause.
        func facts(_ pane: SettingsPane, _ height: CGFloat) -> Comment {
            let content = settings.contentHeights[pane].map { "\($0)" } ?? "none"
            return """
            \(pane) is \(height) pt high; window.frame \(window.frame), \
            contentLayoutRect \(window.contentLayoutRect), content height \(content), \
            \(NSScreen.screens.count) screens, visibleFrame \(NSScreen.screens.map(\.visibleFrame))
            """
        }
        // Files holds one stepper and its note; Git has two groups.
        let files = try await height(of: .files) { $0 < 300 }
        #expect(files > 50 && files < 300, facts(.files, files))
        let git = try await height(of: .git) { $0 > files + 100 }
        #expect(git > files + 100, facts(.git, git))
        // Back to a pane that was laid out before.
        let again = try await height(of: .files) { $0 == files }
        #expect(again == files, facts(.files, again))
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
        // No room at all: the content decides, and the top edge stays.
        for none in [NSRect.zero, NSRect(x: 0, y: 0, width: 1440, height: 80)] {
            #expect(SettingsWindowSize.frame(window, content: 200, chrome: 80, screen: none)
                == NSRect(x: 100, y: 520, width: 620, height: 280))
        }
    }
}
