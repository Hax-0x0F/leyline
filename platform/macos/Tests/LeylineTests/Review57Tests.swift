import AppKit
import Foundation
import LeylineFFI
import LeylineKit
import Testing
@testable import Leyline

// Proofs of concept from the independent review of issue 57. Each test fails
// on the reviewed code and shows one finding; the expected behaviour is what
// the expectations say. In the serialized suite of the note editing tests,
// as they answer alerts through `Alerts.answer`.
extension NoteEditingTests {
    private func openReviewFileObject(_ object: ObjectFormModel.Kind) async throws -> (URL, URL, LoadedWorkspace, ObjectTabController) {
        let (root, url) = try Self.makeFile()
        guard case let .success(workspace) = await WorkspaceStore.shared.open(url) else { throw CocoaError(.fileReadUnknown) }
        let tab = ObjectTabController(object: object, workspaceID: workspace.id, reading: NSViewController(nibName: nil, bundle: nil))
        tab.reading.view = NSView()
        _ = tab.view
        return (root, url, workspace, tab)
    }

    /// Finding: a resource removed from the file on disk while its form has
    /// changes. The file conflict offers Reapply My Changes as the default;
    /// reapplying finds no resource, says it cannot be edited and ends
    /// editing, so the changes in the form are lost. In a folder the same
    /// case offers no reapply and keeps the form.
    @Test func reapplyAfterTheResourceWasRemovedOnDiskKeepsTheForm() async throws {
        let (root, url, workspace, tab) = try await openReviewFileObject(.resource(file: Self.switchFile))
        defer { Self.closeFile(root, workspace) }
        #expect(await tab.beginEditing())
        tab.model?.address = "192.0.2.13"
        // Another program removes the resource from the file.
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.arguments = ["-q", "-d", url.path, Self.switchFile]
        try zip.run()
        zip.waitUntilExit()
        #expect(zip.terminationStatus == 0)
        var titles: [String] = []
        Alerts.answer = { alert in
            titles.append(alert.messageText)
            return 0 // Reapply My Changes, then OK
        }
        _ = await tab.save()
        #expect(titles.first == LFf("“%@” changed on disk", "lab.leyline"))
        // The person's change must still be somewhere: in the form.
        #expect(tab.editing)
        #expect(tab.model?.address == "192.0.2.13")
    }

    /// Finding: a `.leyline` file that cannot be written (read-only bits,
    /// a Finder lock, a read-only volume) opens as editable. Save then ends
    /// with an alert that has only OK, so the change can go nowhere: Save a
    /// Copy is offered only for a volume without an exchange and after a
    /// conflict.
    @Test func aReadOnlyFileOffersSaveACopy() async throws {
        let (root, url) = try Self.makeFile()
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: url.path)
        guard case let .success(workspace) = await WorkspaceStore.shared.open(url),
              let document = workspace.core.document(path: Self.fileNote)
        else { throw CocoaError(.fileReadUnknown) }
        defer { Self.closeFile(root, workspace) }
        let tab = DocumentTabController(document: document, workspaceID: workspace.id, actions: ViewActions())
        _ = tab.view
        tab.beginEditing()
        tab.debugSetText("# Backups\n\nIn a read-only file.\n", append: false)
        var buttons: [[String]] = []
        Alerts.answer = { alert in
            buttons.append(alert.buttons.map(\.title))
            return alert.buttons.count - 1
        }
        #expect(await tab.save() == .notSaved)
        #expect(buttons.contains { $0.contains(LF("Save a Copy…")) }, "offered: \(buttons)")
    }
}
