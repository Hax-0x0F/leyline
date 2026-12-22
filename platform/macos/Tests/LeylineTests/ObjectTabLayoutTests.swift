import AppKit
import Foundation
import LeylineFFI
import Testing
@testable import Leyline

// The bar above a space's or resource's tab keeps its height whatever the
// content under it is (issue #66). In the serialized suite of the note
// editing tests: each main window takes over the workspace store's callbacks,
// and the New… commands answer through `Alerts.answer`, which is shared.
extension NoteEditingTests {
    /// Higher than the bar ever needs: a few lines of small text, as in the
    /// narrowest window, with its insets.
    private static let tallestBar: CGFloat = 100

    private func expectBarOnTop(_ tab: ObjectTabController, _ window: NSWindow, _ what: String) throws {
        window.layoutIfNeeded()
        let root = tab.view
        let bar = try #require(root.subviews.first { $0.accessibilityIdentifier() == "object.bar" })
        let label = try #require(bar.subviews.compactMap { $0 as? NSTextField }.first)
        let content = try #require(root.subviews.last)
        #expect(bar.frame.height <= Self.tallestBar, "\(what): the bar is \(bar.frame.height) pt high")
        // The content takes everything under the bar and its line.
        #expect(content.frame.height >= root.bounds.height - Self.tallestBar - 5,
                "\(what): the content is \(content.frame.height) of \(root.bounds.height) pt")
        // A sentence wraps by words and the bar holds it; the one-line
        // `File: path` is cut in the middle instead (its help has the rest).
        let oneLine = label.maximumNumberOfLines == 1
        #expect(label.lineBreakMode == (oneLine ? .byTruncatingMiddle : .byWordWrapping), "\(what)")
        let needed = try #require(label.cell).cellSize(forBounds: NSRect(x: 0, y: 0, width: label.frame.width, height: 10000))
        #expect(oneLine || label.frame.height >= needed.height - 1, "\(what): the text needs \(needed.height) pt and has \(label.frame.height)")
        #expect(bar.bounds.contains(label.frame), "\(what): the text leaves the bar")
        let child = try #require(content.subviews.first)
        #expect(child.frame.height == content.bounds.height, "\(what): the view is \(child.frame.height) of \(content.bounds.height) pt")
    }

    /// The bar names what it is about, not a note (issue #66). In any
    /// language: the three sentences differ for a space, a resource and a note.
    @Test func theBarNamesASpaceOrAResource() {
        for (git, above) in [(false, false), (true, false), (true, true)] {
            let writing = NoteWriting(refusal: nil, gitWorkingTree: git, gitRepositoryAbove: above, gitOperation: nil)
            let note = NoteText.audience(writing)
            let space = ObjectText.audience(writing, resource: false)
            let resource = ObjectText.audience(writing, resource: true)
            #expect(Set([note, space, resource]).count == 3)
        }
    }

    @Test(arguments: [NSSize(width: 1200, height: 780), NSSize(width: 720, height: 460)])
    func theBarKeepsItsHeightForNewAndSavedObjects(_ size: NSSize) async throws {
        _ = NSApplication.shared
        let example = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("fixtures/example-workspace")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("leyline-test-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: example, to: dir)
        let frameKey = "NSWindow Frame LeylineMainWindow"
        UserDefaults.standard.removeObject(forKey: frameKey)
        let main = MainWindowController()
        let window = try #require(main.window)
        window.setFrameAutosaveName("")
        guard case let .success(workspace) = await WorkspaceStore.shared.open(dir) else { throw CocoaError(.fileReadUnknown) }
        defer {
            Alerts.answer = nil
            WorkspaceStore.shared.close(workspace.id)
            main.close()
            UserDefaults.standard.removeObject(forKey: frameKey)
            try? FileManager.default.removeItem(at: dir)
        }
        window.setContentSize(size)
        // The window keeps the size that was asked for.
        window.layoutIfNeeded()
        #expect(window.contentView?.frame.size == size)

        await main.createSpace(in: workspace)
        let space = try #require(main.selectedObject)
        #expect(space.isNew)
        // A macOS sheet shows no window title: the sheet says what it is for.
        let sheetViews = try #require(space.sheet?.window?.contentView).subviews
        #expect(sheetViews.contains { ($0 as? NSTextField)?.stringValue == LO("New Space") })
        // The form is in a sheet, and has no bar of its own.
        #expect(space.sheet != nil || main.window?.sheets.isEmpty != false)
        space.model?.name = "branch"
        #expect(await space.save() == .saved)
        // The overview of a space that has nothing in it yet.
        let overview = try #require(main.selectedObject)
        #expect(!overview.editing)
        try expectBarOnTop(overview, window, "saved space")

        let saved = try #require(WorkspaceStore.shared.workspace(workspace.id))
        await main.createResource(space: nil, in: saved)
        let resource = try #require(main.selectedObject)
        #expect(resource.isNew && resource.isResource)
        resource.model?.name = "box01"
        #expect(await resource.save() == .saved)
        let details = try #require(main.selectedObject)
        try expectBarOnTop(details, window, "saved resource")
        // The text wraps again when the window gets narrower and wider.
        for other in [NSSize(width: 720, height: 460), NSSize(width: 1200, height: 780), size] {
            window.setContentSize(other)
            try expectBarOnTop(details, window, "resized to \(Int(other.width))")
        }
        #expect(await details.beginEditing())
        try expectBarOnTop(details, window, "edited resource")
        #expect(window.contentView?.frame.size == size)
    }
}
