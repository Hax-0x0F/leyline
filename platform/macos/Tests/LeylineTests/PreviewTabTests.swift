import AppKit
import Foundation
import LeylineFFI
import LeylineKit
import Testing
@testable import Leyline

// The preview tab (ADR 0033, section 2): the tree and documents share one
// tab that the next one replaces; keeping makes a document's tab stay. In
// the serialized suite of the note editing tests, as the other main window
// tests are.
extension NoteEditingTests {
    @Test func theNextResourceOrDocumentReplacesThePreviewTab() async throws {
        _ = NSApplication.shared
        let main = MainWindowController()
        main.window?.setFrameAutosaveName("")
        let example = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("fixtures/example-workspace")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("leyline-test-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: example, to: dir)
        guard case let .success(workspace) = await WorkspaceStore.shared.open(dir) else { throw CocoaError(.fileReadUnknown) }
        defer {
            WorkspaceStore.shared.close(workspace.id)
            try? FileManager.default.removeItem(at: dir)
            main.close()
        }
        let id = workspace.id
        let nodes = workspace.tree.spaces.flatMap { ResourceTree.all($0) }
        try #require(nodes.count >= 2)
        let first = TabContent.resource(workspace: id, file: nodes[0].file)
        let second = TabContent.resource(workspace: id, file: nodes[1].file)
        let overview = TabContent.overview(workspace: id, space: workspace.tree.spaces[0].folder, locationFile: nil)

        #expect(main.show(first))
        #expect(main.show(second))
        #expect(main.show(overview))
        #expect(main.tabs.count == 1)
        #expect(main.tabs[0].isPreview)
        #expect(main.tabs[0].content == overview)

        // A resource's details never stay, also on request.
        main.keep(main.tabs[0])
        #expect(main.tabs[0].isPreview)

        let document = TabContent.document(workspace: id, path: "spaces/lab/notes/backups.md")
        #expect(main.show(document))
        #expect(main.tabs.count == 1)
        #expect(main.tabs[0].content == document)
        #expect(main.tabs[0].isPreview)

        // Keeping a document leaves it; the next one opens beside it.
        main.keep(main.tabs[0])
        #expect(!main.tabs[0].isPreview)
        #expect(main.show(first))
        #expect(main.tabs.count == 2)
        #expect(main.tabs[1].isPreview)
        #expect(main.show(second))
        #expect(main.tabs.count == 2)
    }
}

/// The line under a resource's name leaves out what is empty.
@Suite struct ResourceLineTests {
    @Test func leavesOutEmptyParts() {
        #expect(ResourceLine.text(type: "Service", category: "fileserver", platform: "truenas", version: nil, parent: "Woland")
            == "Service · fileserver · truenas · " + Lf("on %@", "Woland"))
        #expect(ResourceLine.text(type: "Device", category: nil, platform: "routeros", version: "7.16", parent: nil) == "Device · routeros 7.16")
        #expect(ResourceLine.text(type: "Device", category: nil, platform: nil, version: nil, parent: nil) == "Device")
    }
}

// New Space, Location and Resource open the form at once (ADR 0033, #110).
extension NoteEditingTests {
    @Test func aNewObjectFormOpensAtOnceAndRefusesAnEmptyName() async throws {
        _ = NSApplication.shared
        let main = MainWindowController()
        main.window?.setFrameAutosaveName("")
        let example = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("fixtures/example-workspace")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("leyline-test-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: example, to: dir)
        guard case let .success(workspace) = await WorkspaceStore.shared.open(dir) else { throw CocoaError(.fileReadUnknown) }
        defer {
            WorkspaceStore.shared.close(workspace.id)
            try? FileManager.default.removeItem(at: dir)
            main.close()
        }
        // No alert first: the answer closure would record one.
        var alerts = 0
        Alerts.answer = { _ in alerts += 1; return 0 }
        defer { Alerts.answer = nil }
        await main.createLocation(space: "lab", in: workspace)
        let form = try #require(main.selectedObject)
        #expect(alerts == 0 && form.isNew && form.editing)
        #expect(form.model?.spaceFolder == "lab")
        #expect(form.model?.workspaceName == workspace.name)
        #expect(main.tabs.isEmpty)

        #expect(await form.save() == .notSaved)
        #expect(form.model?.localProblems["/name"] == LO("Enter a name."))
        form.model?.name = "attic"
        #expect(await form.save() == .saved)
        #expect(main.selected?.title == "attic")
    }
}
