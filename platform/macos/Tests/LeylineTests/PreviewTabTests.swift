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

// Tabs come back at launch, and none of them connects (ADR 0033, section 2).
extension NoteEditingTests {
    @Test func restoredTabsComeBackWithoutConnecting() async throws {
        _ = NSApplication.shared
        let main = MainWindowController()
        main.window?.setFrameAutosaveName("")
        let example = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("fixtures/example-workspace")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("leyline-test-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: example, to: dir)
        // The web entry goes through the local network route, so it opens.
        let router = dir.appendingPathComponent("spaces/lab/resources/router01.yml")
        let text = try String(contentsOf: router, encoding: .utf8)
            .replacingOccurrences(of: "    url: https://router01.lab.example.com/\n",
                                  with: "    url: https://router01.lab.example.com/\n    route: eeeeeeee-0000-4000-8000-000000000013\n    emergency: true\n")
        try text.write(to: router, atomically: true, encoding: .utf8)
        guard case let .success(workspace) = await WorkspaceStore.shared.open(dir) else { throw CocoaError(.fileReadUnknown) }
        defer {
            WorkspaceStore.shared.close(workspace.id)
            try? FileManager.default.removeItem(at: dir)
            main.close()
        }
        let saved = [
            SavedTab(workspace: workspace.dataID, kind: .document, a: "spaces/lab/notes/backups.md"),
            SavedTab(workspace: workspace.dataID, kind: .session, a: "spaces/lab/resources/router01.yml", b: "panel"),
            SavedTab(workspace: workspace.dataID, kind: .resource, a: "spaces/lab/resources/nas01.yml", selected: true, preview: true),
            SavedTab(workspace: "someone-elses", kind: .resource, a: "spaces/lab/resources/router01.yml"),
        ]
        let data = try JSONEncoder().encode(saved)
        #expect(try JSONDecoder().decode([SavedTab].self, from: data) == saved)

        #expect(main.restoreTabs(saved))
        #expect(main.tabs.map(\.content.kindName) == ["document", "session", "resource"])
        #expect(main.selected?.content == .resource(workspace: workspace.id, file: "spaces/lab/resources/nas01.yml"))
        let session = try #require(main.tabs.first { $0.content.kindName == "session" }?.controller as? WebTabController)
        // Nothing was loaded, and the tab says so.
        #expect(session.overlay.model.phase == .notConnected)
        #expect(session.state == .preparing)
        #expect(main.savedTabs().count == 3)

        // Connect for the same entry, from the sidebar or the details, is
        // the person asking: the restored tab starts (here with the warning
        // of an emergency entry, so nothing is loaded).
        main.openAccess(workspace, file: "spaces/lab/resources/router01.yml", accessID: "panel")
        #expect(session.state == .waitingForConsent)
        #expect(session.overlay.model.phase == .hidden)
    }
}

// A form is a sheet over the window: whatever closes its tab or its
// workspace takes the sheet with it, or its buttons would act on nothing.
extension NoteEditingTests {
    private func openForSheet(_ main: MainWindowController) async throws -> (URL, LoadedWorkspace) {
        let example = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("fixtures/example-workspace")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("leyline-test-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: example, to: dir)
        guard case let .success(workspace) = await WorkspaceStore.shared.open(dir) else { throw CocoaError(.fileReadUnknown) }
        return (dir, workspace)
    }

    @Test func closingATabWithAFormRemovesItsSheet() async throws {
        _ = NSApplication.shared
        let main = MainWindowController()
        main.window?.setFrameAutosaveName("")
        let (dir, workspace) = try await openForSheet(main)
        defer {
            WorkspaceStore.shared.close(workspace.id)
            try? FileManager.default.removeItem(at: dir)
            main.close()
        }
        // Don't Save.
        Alerts.answer = { _ in 2 }
        defer { Alerts.answer = nil }
        let file = "spaces/lab/resources/switch01.yml"
        for changed in [false, true] {
            #expect(main.show(.resource(workspace: workspace.id, file: file)))
            let tab = try #require(main.selected)
            let form = try #require(main.selectedObject)
            #expect(await form.beginEditing())
            if changed { form.model?.address = "192.0.2.12" }
            // The sheet's own state, not the window's `attachedSheet`: a
            // window that nothing showed may not report one.
            let sheet = try #require(form.sheet)
            #expect(sheet.isShown)
            // Command-W in two steps that can be awaited: the question about
            // unsaved changes, which leaves the sheet, then the close.
            #expect(await form.mayClose())
            #expect(sheet.isShown)
            main.close(tab)
            #expect(main.tabs.isEmpty)
            #expect(!sheet.isShown, "changed=\(changed)")
        }
    }

    @Test func closingAWorkspaceRemovesANewObjectsSheet() async throws {
        _ = NSApplication.shared
        let main = MainWindowController()
        main.window?.setFrameAutosaveName("")
        let (dir, workspace) = try await openForSheet(main)
        defer {
            WorkspaceStore.shared.close(workspace.id)
            try? FileManager.default.removeItem(at: dir)
            main.close()
        }
        Alerts.answer = { _ in 2 }
        defer { Alerts.answer = nil }
        await main.createLocation(space: "lab", in: workspace)
        let sheet = try #require(main.newForms.first?.sheet)
        #expect(sheet.isShown)
        #expect(await main.closeNow(workspace: workspace))
        #expect(!sheet.isShown)
        #expect(main.newForms.isEmpty)
    }
}
