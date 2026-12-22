import AppKit
import Foundation
import Testing
@testable import Leyline

// Rename or Move… of a note changes its file's name, not the title that the
// person reads, and the dialog says so (issue #125). In the serialized suite
// of the note editing tests, which share `Alerts.answer`.
extension NoteEditingTests {
    @Test func theRenameDialogSaysThatTheTitleStays() async throws {
        _ = NSApplication.shared
        let example = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("fixtures/example-workspace")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("leyline-test-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: example, to: dir)
        guard case let .success(workspace) = await WorkspaceStore.shared.open(dir) else { throw CocoaError(.fileReadUnknown) }
        let main = MainWindowController()
        main.window?.setFrameAutosaveName("")
        main.didOpen(workspace)
        defer {
            Alerts.answer = nil
            WorkspaceStore.shared.close(workspace.id)
            main.close()
            try? FileManager.default.removeItem(at: dir)
        }
        var said = ""
        var labels: [String] = []
        Alerts.answer = { alert in
            said = alert.informativeText
            labels = (alert.accessoryView?.subviews ?? []).compactMap { ($0 as? NSTextField)?.stringValue }
            return 1
        }
        let note = "spaces/lab/notes/backups.md"
        _ = main.show(.document(workspace: workspace.id, path: note), keep: true)
        await main.moveNote(note, in: workspace)
        #expect(said == LN("Only the file name and folder change, so a note with a heading keeps that title. The next step shows what happens to links before anything is saved."))
        #expect(labels.contains(LN("File name:")), "\(labels)")
    }
}
