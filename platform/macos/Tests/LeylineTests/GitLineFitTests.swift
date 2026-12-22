import AppKit
import Foundation
import Testing
@testable import Leyline

// The sidebar's sync line at the sidebar's default width (issue #125): no
// text of a state is cut, in English or Polish.
extension NoteEditingTests {
    /// The catalogue's text for `key`; a plural in the form for 14.
    private static func word(_ key: String, _ language: String) throws -> String {
        let catalogue = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/Leyline/Resources/Git.xcstrings")
        let strings = try #require((JSONSerialization.jsonObject(with: Data(contentsOf: catalogue)) as? [String: Any])?["strings"] as? [String: Any])
        let entry = try #require((strings[key] as? [String: Any])?["localizations"] as? [String: Any], "\(key)")
        let localized = try #require(entry[language] as? [String: Any], "\(key) \(language)")
        let unit: [String: Any]
        if let plural = (localized["variations"] as? [String: Any])?["plural"] as? [String: Any] {
            let form = try #require((plural["many"] ?? plural["other"]) as? [String: Any])
            unit = try #require(form["stringUnit"] as? [String: Any])
        } else {
            unit = try #require(localized["stringUnit"] as? [String: Any])
        }
        return try #require(unit["value"] as? String)
            .replacingOccurrences(of: "%lld", with: "14")
            .replacingOccurrences(of: "%@", with: language == "pl" ? "59 min temu" : "59 min. ago")
    }

    private static func views(in view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { views(in: $0) }
    }

    @Test func theSidebarLineShowsItsWholeTextAtTheDefaultWidth() async throws {
        _ = NSApplication.shared
        let example = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("fixtures/example-workspace")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("leyline-test-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: example, to: dir)
        let git = Process()
        git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        git.arguments = ["init", "-q", dir.path]
        try git.run()
        git.waitUntilExit()
        // The window and its split view are restored from what an earlier
        // test saved: both start from the defaults here.
        let frameKey = "NSWindow Frame LeylineMainWindow"
        let splitKey = "NSSplitView Subview Frames LeylineMainSplit"
        UserDefaults.standard.removeObject(forKey: frameKey)
        UserDefaults.standard.removeObject(forKey: splitKey)
        let main = MainWindowController()
        let window = try #require(main.window)
        window.setFrameAutosaveName("")
        guard case let .success(workspace) = await WorkspaceStore.shared.open(dir) else { throw CocoaError(.fileReadUnknown) }
        defer {
            WorkspaceStore.shared.close(workspace.id)
            main.close()
            UserDefaults.standard.removeObject(forKey: frameKey)
            UserDefaults.standard.removeObject(forKey: splitKey)
            try? FileManager.default.removeItem(at: dir)
        }
        window.orderFront(nil)
        var found: GitStatusCell?
        for _ in 0 ..< 100 where found == nil {
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
            found = window.contentView.map { Self.views(in: $0).compactMap { $0 as? GitStatusCell }.first } ?? nil
        }
        let cell = try #require(found)
        let content = try #require(window.contentView)
        let outline = try #require(Self.views(in: content).compactMap { $0 as? NSOutlineView }.first)
        // The default: the sidebar at its least width.
        #expect(outline.enclosingScrollView?.frame.width == 200)

        let states: [(String, GitLineAction?)] = [
            ("Reading the workspace…", nil), ("Choose git in Settings › Git", nil), ("Sync is off for this workspace", nil),
            ("No server yet", nil), ("Checking for changes…", nil), ("Getting changes…", nil), ("Sending changes…", nil),
            ("Adding to the history…", nil), ("Combining changes…", nil), ("Changes to combine", .combine),
            ("No author yet", .setAuthor), ("Saved, not in history", .details), ("%lld files not in history", .commit),
            ("Changes are waiting", .get), ("Update git to get changes", .get), ("Key needs a touch", .check),
            ("Key not accepted", .check), ("Host key unknown", .check), ("Server not answering", .check),
            ("No access token", .check), ("No key chosen", .check), ("Token not accepted", .check), ("Check by hand", .check),
            ("%lld changes not sent", .send), ("Offline, checked %@", nil), ("Offline", nil), ("Up to date, checked %@", nil),
            ("Up to date", nil),
        ]
        for language in ["en", "pl"] {
            for (key, action) in states {
                let text = try Self.word(key, language)
                cell.show(GitLine(text: text, action: action))
                cell.layoutSubtreeIfNeeded()
                let label = try #require(Self.views(in: cell).compactMap { $0 as? NSTextField }.first)
                let font = try #require(label.font)
                // A label draws its text 2 pt inside each side.
                let room = label.frame.width - 4
                let needed = (text as NSString).boundingRect(
                    with: NSSize(width: room, height: 1000), options: .usesLineFragmentOrigin, attributes: [.font: font])
                let lines = Int((needed.height / NSLayoutManager().defaultLineHeight(for: font)).rounded())
                #expect(lines <= (action == nil ? 2 : 1), "\(language) “\(text)” takes \(lines) lines of \(room) pt")
                #expect(cell.bounds.contains(label.convert(label.bounds, to: cell)), "\(language) “\(text)” leaves the row")
                for button in Self.views(in: cell).compactMap({ $0 as? NSButton }) where action != nil {
                    #expect(button.frame.width >= button.intrinsicContentSize.width - 1, "\(language) the step of “\(text)” is cut")
                    #expect(cell.bounds.contains(button.convert(button.bounds, to: cell)), "\(language) the step of “\(text)” leaves the row")
                }
            }
        }
    }
}
