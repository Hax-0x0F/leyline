import AppKit
import LeylineFFI
import SwiftUI
import Testing
@testable import Leyline

// The main window with a placeholder in the session area. In the serialized
// suite of the note editing tests: each main window takes over the
// workspace store's callbacks.
extension NoteEditingTests {
    enum Placeholder: CaseIterable { case welcome, noSpaces }

    @Test(arguments: Placeholder.allCases)
    func theMainWindowKeepsItsDefaultSizeWithAPlaceholder(_ placeholder: Placeholder) throws {
        _ = NSApplication.shared
        // As on a first launch: no saved frame, and none saved by this test.
        let frameKey = "NSWindow Frame LeylineMainWindow"
        UserDefaults.standard.removeObject(forKey: frameKey)
        let main = MainWindowController()
        let window = try #require(main.window)
        window.setFrameAutosaveName("")
        defer {
            main.close()
            UserDefaults.standard.removeObject(forKey: frameKey)
        }
        switch placeholder {
        case .welcome:
            main.setPlaceholder(MainWindowController.placeholderHost(WelcomeView()), welcome: true)
        case .noSpaces:
            let view = NoSpacesView(name: "Empty", problems: ProblemCounts(errors: 0, warnings: 0))
            main.setPlaceholder(MainWindowController.placeholderHost(view), welcome: false)
        }
        let content = try #require(window.contentView)
        let size = NSSize(width: 1200, height: 780)

        window.layoutIfNeeded()
        #expect(content.frame.size == size)

        window.setFrameOrigin(NSPoint(x: window.frame.minX, y: window.frame.minY - 200))
        content.needsLayout = true
        window.layoutIfNeeded()
        #expect(content.frame.size == size)

        // A placeholder must not set a minimum of its own: the window can
        // still be made as small as its own minimum.
        window.setContentSize(window.minSize)
        window.layoutIfNeeded()
        #expect(content.frame.size == window.minSize)
    }
}
