import AppKit
import LeylineFFI
import Testing
@testable import Leyline

// Resources under their parents in the sidebar, moved by a drop or the
// context menu, with Undo (issue #97). In the serialized suite of the note
// editing tests: each main window takes over the workspace store's
// callbacks.
extension NoteEditingTests {
    static let treeServerID = "eeeeeeee-0000-4000-8000-000000000022"
    static let treeRouterID = "eeeeeeee-0000-4000-8000-000000000020"
    static let treeVMFile = "spaces/lab/resources/vm01.yml"
    static let treeVMID = "eeeeeeee-0000-4000-8000-000000000023"
    static let treeServerFile = "spaces/lab/resources/server01.yml"

    private func treeWindow(_ workspace: LoadedWorkspace) -> MainWindowController {
        _ = NSApplication.shared
        let main = MainWindowController()
        main.window?.setFrameAutosaveName("")
        main.didOpen(workspace)
        return main
    }

    private func exampleFolder() async throws -> (URL, LoadedWorkspace) {
        let example = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("fixtures/example-workspace")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("leyline-test-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: example, to: dir)
        guard case let .success(workspace) = await WorkspaceStore.shared.open(dir) else { throw CocoaError(.fileReadUnknown) }
        return (dir, workspace)
    }

    /// The indented row of a resource, as the sidebar shows it now.
    private func row(_ main: MainWindowController, _ name: String) -> String? {
        main.sidebar.debugRows.first { $0.replacingOccurrences(of: " *", with: "").split(separator: " ").last.map(String.init) == name }
    }

    private func level(_ main: MainWindowController, _ name: String) -> Int {
        (row(main, name)?.prefix { $0 == " " }.count ?? -2) / 2
    }

    @Test func theSidebarNestsAResourceUnderItsParent() async throws {
        let (dir, workspace) = try await exampleFolder()
        let main = treeWindow(workspace)
        defer {
            WorkspaceStore.shared.close(workspace.id)
            try? FileManager.default.removeItem(at: dir)
            main.close()
        }
        // vm01's parent is server01, and switch01's is router01.
        #expect(level(main, "vm01") == level(main, "server01") + 1)
        #expect(level(main, "switch01") == level(main, "router01") + 1)
        let index = try #require(main.sidebar.debugRows.firstIndex { $0 == row(main, "server01") })
        #expect(main.sidebar.debugRows[index + 1] == row(main, "vm01"))
    }

    @Test func aDropIsSavedAsOneLineAndUndone() async throws {
        let (dir, workspace) = try await exampleFolder()
        let main = treeWindow(workspace)
        defer {
            Alerts.answer = nil
            WorkspaceStore.shared.close(workspace.id)
            try? FileManager.default.removeItem(at: dir)
            main.close()
        }
        let file = dir.appendingPathComponent(Self.switchFile)
        let before = try String(contentsOf: file, encoding: .utf8)
        #expect(main.sidebar.debugDrop(file: Self.switchFile, onto: Self.treeServerID))
        #expect(await main.moveUndoTarget.running?.value == true)
        let after = try String(contentsOf: file, encoding: .utf8)
        #expect(after == before.replacingOccurrences(of: "parent: \(Self.treeRouterID)", with: "parent: \(Self.treeServerID)"))
        #expect(level(main, "switch01") == level(main, "server01") + 1)
        // The moved resource is selected, and its page is open.
        #expect(main.selected?.content == .resource(workspace: workspace.id, file: Self.switchFile))
        #expect(main.window?.undoManager?.undoMenuItemTitle.contains("switch01") == true)

        main.window?.undoManager?.undo()
        #expect(await main.moveUndoTarget.running?.value == true)
        #expect(try String(contentsOf: file, encoding: .utf8) == before)
        #expect(level(main, "switch01") == level(main, "router01") + 1)
        #expect(main.window?.undoManager?.canRedo == true)

        main.window?.undoManager?.redo()
        #expect(await main.moveUndoTarget.running?.value == true)
        #expect(try String(contentsOf: file, encoding: .utf8) == after)
    }

    /// Onto the space clears the parent; onto a location also sets it.
    @Test func aDropOnTheSpaceOrALocationClearsTheParent() async throws {
        let (dir, workspace) = try await exampleFolder()
        let main = treeWindow(workspace)
        defer {
            WorkspaceStore.shared.close(workspace.id)
            try? FileManager.default.removeItem(at: dir)
            main.close()
        }
        let file = dir.appendingPathComponent(Self.treeVMFile)
        #expect(await main.move(file: Self.treeVMFile, name: "vm01", to: .topLevel, in: workspace.id, undoable: true))
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(!text.contains("parent:"))
        let desk = "eeeeeeee-0000-4000-8000-000000000012"
        #expect(await main.move(file: Self.switchFile, name: "switch01", to: .location(id: desk, name: "Desk"), in: workspace.id, undoable: true))
        let moved = try String(contentsOf: dir.appendingPathComponent(Self.switchFile), encoding: .utf8)
        #expect(moved.contains("location: \(desk)"))
        #expect(!moved.contains("parent:"))
    }

    /// A loop is refused before anything is saved, by the sidebar and, for
    /// a move that does not pass it, by the core.
    @Test func aDropThatMakesALoopIsRefusedWithItsReason() async throws {
        let (dir, workspace) = try await exampleFolder()
        let main = treeWindow(workspace)
        var said: [String] = []
        Alerts.answer = { alert in
            said.append(alert.informativeText)
            return 0
        }
        defer {
            Alerts.answer = nil
            WorkspaceStore.shared.close(workspace.id)
            try? FileManager.default.removeItem(at: dir)
            main.close()
        }
        let file = dir.appendingPathComponent(Self.treeServerFile)
        let before = try String(contentsOf: file, encoding: .utf8)
        #expect(!main.sidebar.debugDrop(file: Self.treeServerFile, onto: Self.treeVMID))
        _ = await main.moveUndoTarget.running?.value
        #expect(said.first == LOf("“%1$@” is under “%2$@”, so their parents would form a loop.", "vm01", "server01"))

        said = []
        #expect(!(await main.move(file: Self.treeServerFile, name: "server01", to: .parent(id: Self.treeVMID, name: "vm01"), in: workspace.id, undoable: true)))
        #expect(said.count == 1)
        #expect(said.first?.contains(LO("Nothing was saved.")) == true)
        #expect(try String(contentsOf: file, encoding: .utf8) == before)
        #expect(main.window?.undoManager?.canUndo != true)

        // Another space is refused too: a link covers it.
        said = []
        #expect(!main.sidebar.debugDrop(file: Self.treeServerFile, onto: "eeeeeeee-0000-4000-8000-000000000048"))
        _ = await main.moveUndoTarget.running?.value
        #expect(said.first == ResourceMoveRefusal.otherSpace.text(moving: "server01"))
    }

    @Test func aDropInALeylineFileIsSavedThroughTheFileAndUndone() async throws {
        let (root, url) = try Self.makeFile()
        guard case let .success(workspace) = await WorkspaceStore.shared.open(url) else { throw CocoaError(.fileReadUnknown) }
        let main = treeWindow(workspace)
        defer {
            Self.closeFile(root, workspace)
            main.close()
        }
        let before = try #require(Self.entry(url, Self.switchFile))
        #expect(await main.move(file: Self.switchFile, name: "switch01", to: .parent(id: Self.treeServerID, name: "server01"),
                                in: workspace.id, undoable: true))
        let after = try #require(Self.entry(url, Self.switchFile))
        #expect(after == before.replacingOccurrences(of: "parent: \(Self.treeRouterID)", with: "parent: \(Self.treeServerID)"))
        main.window?.undoManager?.undo()
        #expect(await main.moveUndoTarget.running?.value == true)
        #expect(Self.entry(url, Self.switchFile) == before)
    }

    /// New Resource Under presets the space and parent; once saved, the new
    /// resource shows nested under its parent and selected.
    @Test func aNewResourceUnderAParentAppearsNestedAndSelected() async throws {
        let (dir, workspace) = try await exampleFolder()
        let main = treeWindow(workspace)
        var parentChoice: String?
        Alerts.answer = { alert in
            let grid = alert.accessoryView as? NSGridView
            let popups = grid.map { g in (0 ..< g.numberOfRows).compactMap { g.cell(atColumnIndex: 1, rowIndex: $0).contentView as? NSPopUpButton } } ?? []
            parentChoice = popups.first { $0.accessibilityIdentifier() == "newObject.parent" }?.titleOfSelectedItem
            (grid?.cell(atColumnIndex: 1, rowIndex: 2).contentView as? NSTextField)?.stringValue = "guest02"
            return 0
        }
        defer {
            Alerts.answer = nil
            WorkspaceStore.shared.close(workspace.id)
            try? FileManager.default.removeItem(at: dir)
            main.close()
        }
        await main.createResource(space: "lab", parent: Self.treeServerID, in: workspace)
        #expect(parentChoice == "server01")
        let tab = try #require(main.selectedObject)
        #expect(await tab.save() == .saved)
        let file = "spaces/lab/resources/guest02.yml"
        let text = try String(contentsOf: dir.appendingPathComponent(file), encoding: .utf8)
        #expect(text.contains("parent: \(Self.treeServerID)"))
        #expect(level(main, "guest02") == level(main, "server01") + 1)
        #expect(main.sidebar.selectedRowName == "guest02")
    }

    /// Layout stability (apple-ui-check, step 1): a move and its Undo put
    /// every row back where it was, at the same height, and leave the list
    /// where it was scrolled; a nested row is as high as any other.
    @Test func aMoveAndItsUndoLeaveTheSidebarAsItWas() async throws {
        let (dir, workspace) = try await exampleFolder()
        let main = treeWindow(workspace)
        defer {
            WorkspaceStore.shared.close(workspace.id)
            try? FileManager.default.removeItem(at: dir)
            main.close()
        }
        main.window?.setContentSize(NSSize(width: 900, height: 420))
        main.window?.layoutIfNeeded()
        let before = main.sidebar.debugLayout
        let heights = Set(before.rows.values.map { Int($0.height.rounded()) })
        #expect(heights.count <= 2, "rows have heights \(heights)")
        #expect(await main.move(file: Self.switchFile, name: "switch01", to: .parent(id: Self.treeServerID, name: "server01"),
                                in: workspace.id, undoable: true))
        main.window?.undoManager?.undo()
        #expect(await main.moveUndoTarget.running?.value == true)
        main.window?.layoutIfNeeded()
        let after = main.sidebar.debugLayout
        #expect(Set(after.rows.keys) == Set(before.rows.keys))
        for (key, frame) in before.rows {
            guard let moved = after.rows[key] else { continue }
            #expect(abs(moved.minY - frame.minY) <= 2 && abs(moved.height - frame.height) <= 2,
                    "\(key): \(frame) became \(moved)")
        }
        #expect(abs(after.scroll.y - before.scroll.y) <= 2, "scrolled from \(before.scroll.y) to \(after.scroll.y)")
    }
}
