import AppKit
import Foundation
import LeylineFFI
import LeylineKit
import Testing
@testable import Leyline

// Locations in their tab (issue #92, ADR 0023): the form, a new location,
// and New Location… in a resource's Location pop-up. In the serialized suite
// of the note editing tests, which share `Alerts.answer`.
extension NoteEditingTests {
    private func openTab(_ object: ObjectFormModel.Kind, in workspace: LoadedWorkspace) -> ObjectTabController {
        let tab = ObjectTabController(object: object, workspaceID: workspace.id, reading: NSViewController(nibName: nil, bundle: nil))
        tab.reading.view = NSView()
        _ = tab.view
        return tab
    }

    private func exampleCopy() async throws -> (URL, LoadedWorkspace) {
        let example = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("fixtures/example-workspace")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("leyline-test-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: example, to: dir)
        guard case let .success(workspace) = await WorkspaceStore.shared.open(dir) else { throw CocoaError(.fileReadUnknown) }
        return (dir, workspace)
    }

    /// Answers the New Location alert with `name` and its first button.
    private func answerName(_ name: String) {
        Alerts.answer = { alert in
            if let grid = alert.accessoryView as? NSGridView {
                for row in 0 ..< grid.numberOfRows {
                    for column in 0 ..< grid.numberOfColumns {
                        (grid.cell(atColumnIndex: column, rowIndex: row).contentView as? NSTextField).map { field in
                            if field.isEditable { field.stringValue = name }
                        }
                    }
                }
            }
            return 0
        }
    }

    @Test func aLocationIsEditedRenamedAndKeepsItsId() async throws {
        let (dir, workspace) = try await exampleCopy()
        defer {
            Alerts.answer = nil
            WorkspaceStore.shared.close(workspace.id)
            try? FileManager.default.removeItem(at: dir)
        }
        let tab = openTab(.location(file: Self.rackFile), in: workspace)
        let file = dir.appendingPathComponent(Self.rackFile)
        let before = try String(contentsOf: file, encoding: .utf8)
        #expect(await tab.beginEditing())
        #expect(tab.objectName == "Rack")
        tab.model?.name = "Server rack"
        #expect(await tab.save() == .saved)
        let after = try String(contentsOf: file, encoding: .utf8)
        #expect(after == before.replacingOccurrences(of: "name: Rack", with: "name: Server rack"))
        #expect(after.contains(Self.rackID))
        #expect(WorkspaceStore.shared.workspace(workspace.id)?.locationNode(Self.rackFile)?.location.name == "Server rack")
    }

    @Test func aNewLocationIsMadeAtTheFirstSave() async throws {
        let (dir, workspace) = try await exampleCopy()
        defer {
            Alerts.answer = nil
            WorkspaceStore.shared.close(workspace.id)
            try? FileManager.default.removeItem(at: dir)
        }
        let suggested = try #require(workspace.core.suggestLocationPath(space: "lab", name: "Attic"))
        let tab = openTab(.location(file: suggested), in: workspace)
        var created: ObjectFormModel.Kind?
        tab.onCreated = { created = $0 }
        tab.beginNew(form: .space(SpaceForm(name: "Attic", description: nil, tags: [], defaults: [])), space: "lab")
        #expect(tab.isDirty)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(suggested).path))
        tab.model?.defaults.append(DefaultRow(new: .ssh))
        tab.model?.defaults[0].portText = "2200"
        #expect(await tab.save() == .saved)
        let text = try String(contentsOf: dir.appendingPathComponent(suggested), encoding: .utf8)
        #expect(text.contains("kind: location") && text.contains("name: Attic") && text.contains("port: 2200"))
        #expect(created == .location(file: suggested))
        #expect(WorkspaceStore.shared.workspace(workspace.id)?.locationNode(suggested) != nil)
    }

    @Test func newLocationInTheResourcePopUpSavesItAndChoosesIt() async throws {
        let (dir, workspace) = try await exampleCopy()
        defer {
            Alerts.answer = nil
            WorkspaceStore.shared.close(workspace.id)
            try? FileManager.default.removeItem(at: dir)
        }
        let tab = openTab(.resource(file: Self.switchFile), in: workspace)
        #expect(await tab.beginEditing())
        tab.model?.address = "192.0.2.15"
        answerName("Attic")
        await tab.newLocationFromForm()
        let model = try #require(tab.model)
        let attic = try #require(model.locations.first { $0.name == "Attic" })
        #expect(model.location == attic.id)
        // The change in the form is kept, and the form saves with the new location.
        #expect(model.address == "192.0.2.15")
        #expect(await tab.save() == .saved)
        let text = try String(contentsOf: dir.appendingPathComponent(Self.switchFile), encoding: .utf8)
        #expect(text.contains("location: \(attic.id)") && text.contains("192.0.2.15"))
    }

    /// In a `.leyline` file the location is a save of its own; the resource's
    /// own save afterwards meets no conflict.
    @Test func newLocationInTheResourcePopUpInAFileLeavesTheFormSavable() async throws {
        let (root, url) = try Self.makeFile()
        guard case let .success(workspace) = await WorkspaceStore.shared.open(url) else { throw CocoaError(.fileReadUnknown) }
        defer { Self.closeFile(root, workspace) }
        let tab = openTab(.resource(file: Self.switchFile), in: workspace)
        #expect(await tab.beginEditing())
        answerName("Attic")
        await tab.newLocationFromForm()
        let model = try #require(tab.model)
        let attic = try #require(model.locations.first { $0.name == "Attic" })
        #expect(model.location == attic.id)
        #expect(await tab.save() == .saved)
        #expect(Self.entry(url, Self.switchFile)?.contains("location: \(attic.id)") == true)
    }
}
