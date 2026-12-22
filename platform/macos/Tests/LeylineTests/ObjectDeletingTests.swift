import AppKit
import Foundation
import LeylineFFI
import LeylineKit
import Testing
@testable import Leyline

// Deleting spaces, locations and resources (issues #92 and #93, ADR 0023,
// "Deleting"), on copies of the example workspace. The Trash is a folder of
// the test, never the real one. In the serialized suite of the note editing
// tests, which share `Alerts.answer` and the workspace store's callbacks.
extension NoteEditingTests {
    static let rackFile = "spaces/lab/locations/rack.yml"
    static let rackID = "eeeeeeee-0000-4000-8000-000000000011"
    static let nasFile = "spaces/lab/resources/nas01.yml"
    static let routerFile = "spaces/lab/resources/router01.yml"
    static let anyRoute = "spaces/lab/routes/local-or-vpn.yml"

    /// A copy of the example workspace, a Trash folder and a window.
    private func deletionFixture(prepare: (URL) throws -> Void = { _ in })
        async throws -> (dir: URL, trash: URL, workspace: LoadedWorkspace, main: MainWindowController) {
        let example = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("fixtures/example-workspace")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("leyline-test-\(UUID().uuidString)")
        let dir = root.appendingPathComponent("workspace")
        let trash = root.appendingPathComponent("Trash")
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: example, to: dir)
        try prepare(dir)
        guard case let .success(workspace) = await WorkspaceStore.shared.open(dir) else { throw CocoaError(.fileReadUnknown) }
        _ = NSApplication.shared
        let main = MainWindowController()
        main.window?.setFrameAutosaveName("")
        main.didOpen(workspace)
        main.deletionTrash = Self.fakeTrash(trash)
        return (dir, trash, workspace, main)
    }

    private static func fakeTrash(_ trash: URL) -> TrashMove {
        { place in
            let landed = trash.appendingPathComponent(UUID().uuidString + "-" + URL(fileURLWithPath: place).lastPathComponent)
            try FileManager.default.moveItem(at: URL(fileURLWithPath: place), to: landed)
            return landed.path
        }
    }

    private func finish(_ dir: URL, _ workspace: LoadedWorkspace, _ main: MainWindowController) {
        Alerts.answer = nil
        WorkspaceStore.shared.close(workspace.id)
        try? FileManager.default.removeItem(at: dir.deletingLastPathComponent())
        main.close()
    }

    /// Answers every alert with a choice and keeps what it said.
    private final class Said: @unchecked Sendable {
        var titles: [String] = []
        var infos: [String] = []
    }

    private func answer(_ choice: String?) -> Said {
        let said = Said()
        Alerts.answer = { alert in
            said.titles.append(alert.messageText)
            said.infos.append(alert.informativeText)
            return alert.buttons.firstIndex { $0.title == choice } ?? 0
        }
        return said
    }

    private func read(_ dir: URL, _ file: String) -> String? {
        try? String(contentsOf: dir.appendingPathComponent(file), encoding: .utf8)
    }

    // MARK: Folder

    @Test func aResourceIsMovedToTheTrashItsPageClosesAndUndoPutsItBack() async throws {
        let (dir, trash, workspace, main) = try await deletionFixture()
        defer { finish(dir, workspace, main) }
        let said = answer(LO("Delete"))
        let nas = try #require(read(dir, Self.nasFile))
        let readme = try #require(read(dir, "spaces/lab/notes/README.md"))
        _ = main.show(.resource(workspace: workspace.id, file: Self.nasFile))
        #expect(main.tabs.contains { $0.content == .resource(workspace: workspace.id, file: Self.nasFile) })

        await main.delete(.object(path: Self.nasFile), in: workspace)

        #expect(said.titles == [LOf("Delete the resource “%@”?", "nas01")])
        #expect(said.infos.first?.contains(LO("The files go to the Trash, and Undo puts them back.")) == true)
        // What goes and what changes are told apart, one line each.
        #expect(said.infos.first?.contains(LO("Also deleted:") + "\n• " + LOf("Its access entries: %lld", 2)) == true,
                "\(said.infos.first ?? "")")
        #expect(said.infos.first?.contains(LO("What changes:") + "\n• ") == true)
        // The notes whose links break are named, and their text is not changed.
        let linking = NoteMention.naming(id: "eeeeeeee-0000-4000-8000-000000000024", in: workspace.core).map(\.title)
        #expect(linking.count == 2)
        #expect(said.infos.first?.contains(LOf("Notes with a link to it, which will need fixing: %@", DeletionText.named(linking))) == true)
        #expect(read(dir, Self.nasFile) == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path).count == 1)
        // The tab of the deleted resource closed, and the sidebar lost its row.
        #expect(!main.tabs.contains { $0.content == .resource(workspace: workspace.id, file: Self.nasFile) })
        #expect(WorkspaceStore.shared.workspace(workspace.id)?.resourceNode(Self.nasFile) == nil)
        // Note text is never changed.
        #expect(read(dir, "spaces/lab/notes/README.md") == readme)
        #expect(main.window?.undoManager?.undoMenuItemTitle.contains("nas01") == true)

        main.window?.undoManager?.undo()
        #expect(await main.deleteUndoTarget.running?.value == true)
        #expect(read(dir, Self.nasFile) == nas)
        #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path).isEmpty)
        #expect(WorkspaceStore.shared.workspace(workspace.id)?.resourceNode(Self.nasFile) != nil)
        #expect(main.window?.undoManager?.canRedo == true)

        // Redo deletes again without asking a second time.
        main.window?.undoManager?.redo()
        #expect(await main.deleteUndoTarget.running?.value == true)
        #expect(read(dir, Self.nasFile) == nil)
        #expect(said.titles.count == 1)
    }

    /// A file that the plan changes is counted once: an object that the list
    /// names is not an "other file" too (walk of v0.5.0). Each change names
    /// its objects, so that no separate list of "objects" is needed.
    @Test func aChangedFileIsCountedOnceInTheConfirmation() async throws {
        let (dir, _, workspace, main) = try await deletionFixture()
        defer { finish(dir, workspace, main) }
        guard case let .planned(deletion) = await NoteWrites.shared.plan(workspace.core, target: .object(path: Self.rackFile)) else {
            Issue.record("the plan failed")
            return
        }
        let summary = deletion.summary()
        #expect(!summary.changedFiles.isEmpty)
        // Every changed file here is one of the cleared references' files.
        #expect(Set(summary.changedFiles).isSubset(of: Set(summary.cleared.map(\.path))))
        let lines = DeletionText.lines(summary, sessions: 0)
        let located = summary.cleared.filter { $0.field == .location }
        #expect(!located.isEmpty)
        let line = try #require(lines.first { $0.hasPrefix(LOf("Resources and networks that lose their location: %@", "")) })
        for name in located.prefix(DeletionText.listed).map({ $0.name ?? $0.path }) {
            #expect(line.contains(name), "\(line)")
        }
        #expect(!lines.contains { $0.hasPrefix(LOf("Other files that change: %lld", 0).dropLast()) })
        // A file that no object of the list stands for is still counted.
        var other = summary
        other.changedFiles.append("spaces/lab/notes/README.md")
        #expect(DeletionText.lines(other, sessions: 0).contains(LOf("Other files that change: %lld", 1)))
    }

    @Test func aLocationIsDeletedAndTheReferencesToItAreClearedAndPutBack() async throws {
        let (dir, _, workspace, main) = try await deletionFixture()
        defer { finish(dir, workspace, main) }
        let said = answer(LO("Delete"))
        let router = try #require(read(dir, Self.routerFile))
        #expect(router.contains(Self.rackID))
        await main.delete(.object(path: Self.rackFile), in: workspace)
        #expect(read(dir, Self.rackFile) == nil)
        #expect(read(dir, Self.routerFile)?.contains(Self.rackID) == false)
        #expect(said.infos.first?.contains(LOf("Resources and networks that lose their location: %@", "")) == true)
        main.window?.undoManager?.undo()
        #expect(await main.deleteUndoTarget.running?.value == true)
        #expect(read(dir, Self.routerFile) == router)
        #expect(read(dir, Self.rackFile) != nil)
    }

    @Test func aSpaceGoesWithItsFolderAndUndoBringsTheFolderBack() async throws {
        let (dir, trash, workspace, main) = try await deletionFixture()
        defer { finish(dir, workspace, main) }
        let said = answer(LO("Delete"))
        await main.delete(.space(folder: "office"), in: workspace)
        #expect(said.titles == [LOf("Delete the space “%@”?", "Example office")])
        #expect(said.infos.first?.contains(LO("It goes with everything in it:")) == true)
        #expect(said.infos.first?.contains(LOf("Resources: %lld", 0).replacingOccurrences(of: "0", with: "")) == true)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("spaces/office").path))
        #expect(WorkspaceStore.shared.workspace(workspace.id)?.space("office") == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path).count == 1)
        main.window?.undoManager?.undo()
        #expect(await main.deleteUndoTarget.running?.value == true)
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("spaces/office/space.yml").path))
        #expect(WorkspaceStore.shared.workspace(workspace.id)?.space("office") != nil)
    }

    @Test func cancelDeletesNothing() async throws {
        let (dir, trash, workspace, main) = try await deletionFixture()
        defer { finish(dir, workspace, main) }
        _ = answer(LO("Cancel"))
        await main.delete(.object(path: Self.nasFile), in: workspace)
        #expect(read(dir, Self.nasFile) != nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path).isEmpty)
        #expect(main.window?.undoManager?.canUndo != true)
    }

    /// A deletion is never the default button, and Escape cancels it.
    @Test func theConfirmationHasNoDefaultAndEscapeCancels() async throws {
        let (dir, _, workspace, main) = try await deletionFixture()
        defer { finish(dir, workspace, main) }
        var buttons: [(String, String, Bool)] = []
        Alerts.answer = { alert in
            buttons = alert.buttons.map { ($0.title, $0.keyEquivalent, $0.hasDestructiveAction) }
            return 0
        }
        await main.delete(.object(path: Self.nasFile), in: workspace)
        #expect(buttons.map(\.0) == [LO("Cancel"), LO("Delete")])
        #expect(buttons[0].1 == "\u{1b}")
        #expect(buttons[1].1 == "" && buttons[1].2)
    }

    /// A session tab of a deleted resource keeps running; the alert says how
    /// many are open.
    @Test func aSessionTabKeepsRunningAndTheAlertCountsIt() async throws {
        let (dir, _, workspace, main) = try await deletionFixture()
        defer { finish(dir, workspace, main) }
        let said = answer(LO("Delete"))
        let session = Tab(content: .session(workspace: workspace.id, file: Self.nasFile, access: "panel"),
                          title: "nas01", subtitle: "", symbol: "terminal", controller: NSViewController())
        main.addTab(session)
        await main.delete(.object(path: Self.nasFile), in: workspace)
        #expect(said.infos.first?.contains(LOf("Open sessions: %lld. They keep running until you close them.", 1)) == true)
        #expect(main.tabs.contains { $0 === session })
        #expect(read(dir, Self.nasFile) == nil)
    }

    @Test func aFormOfTheObjectBlocksTheDeletion() async throws {
        let (dir, _, workspace, main) = try await deletionFixture()
        defer { finish(dir, workspace, main) }
        let said = answer(LO("OK"))
        _ = main.show(.resource(workspace: workspace.id, file: Self.nasFile))
        let object = try #require(main.selectedObject)
        #expect(await object.beginEditing())
        await main.delete(.object(path: Self.nasFile), in: workspace)
        #expect(said.infos == [LOf("“%@” is open in a form. Save or cancel the form first.", "nas01")])
        #expect(read(dir, Self.nasFile) != nil)
    }

    /// An `any` route that would be left with one option is not deleted
    /// around: the deletion is refused and names the route.
    @Test func anAnyRouteLeftWithOneOptionRefusesTheDeletion() async throws {
        let (dir, trash, workspace, main) = try await deletionFixture { dir in
            let url = dir.appendingPathComponent(Self.anyRoute)
            let text = try String(contentsOf: url, encoding: .utf8)
                .replacingOccurrences(of: "eeeeeeee-0000-4000-8000-000000000015", with: "eeeeeeee-0000-4000-8000-000000000016")
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        defer { finish(dir, workspace, main) }
        let before = read(dir, Self.routerFile)
        let said = answer(LO("OK"))
        await main.delete(.object(path: Self.routerFile), in: workspace)
        #expect(said.titles == [LOf("“%@” was not deleted", "router01")])
        #expect(said.infos.first?.contains("local-or-vpn.yml") == true)
        #expect(said.infos.first?.contains(LO("Nothing was changed.")) == true)
        #expect(read(dir, Self.routerFile) == before)
        #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path).isEmpty)
    }

    /// The Trash refuses: the references that were cleared are put back, and
    /// nothing is deleted. web01 in the other space links to a resource of
    /// the space that goes.
    @Test func aMoveThatFailsPutsBackTheReferencesAndDeletesNothing() async throws {
        let (dir, _, workspace, main) = try await deletionFixture()
        defer { finish(dir, workspace, main) }
        let said = answer(LO("Delete"))
        let web = "spaces/office/resources/web01.yml"
        let before = try #require(read(dir, web))
        main.deletionTrash = { _ in throw CocoaError(.fileWriteNoPermission) }
        await main.delete(.space(folder: "lab"), in: workspace)
        #expect(said.titles.last == LOf("“%@” was not deleted", "Home lab"))
        #expect(read(dir, web) == before)
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("spaces/lab").path))
        #expect(WorkspaceStore.shared.workspace(workspace.id)?.space("lab") != nil)
        #expect(main.window?.undoManager?.canUndo != true)
    }

    /// The files moved, then the core found that one changed in the Trash. The
    /// references stay cleared, so Undo must be there to put both back.
    @Test func aFailureAfterTheMoveStillRegistersUndo() async throws {
        let (dir, trash, workspace, main) = try await deletionFixture()
        defer { finish(dir, workspace, main) }
        let said = answer(LO("Delete"))
        let router = try #require(read(dir, Self.routerFile))
        let fake = Self.fakeTrash(trash)
        main.deletionTrash = { place in
            let landed = try fake(place)
            // Another program changes the file after it moved.
            let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: landed))
            try handle.seekToEnd()
            try handle.write(contentsOf: Data("# edited in the Trash\n".utf8))
            try handle.close()
            return landed
        }
        await main.delete(.object(path: Self.rackFile), in: workspace)
        #expect(said.titles.last == LOf("“%@” was not deleted", "Rack"))
        #expect(said.infos.last?.contains(LO("Undo puts the files and the references back.")) == true)
        // The references are still cleared, and Undo is there.
        #expect(read(dir, Self.routerFile)?.contains(Self.rackID) == false)
        #expect(main.window?.undoManager?.canUndo == true)

        main.window?.undoManager?.undo()
        #expect(await main.deleteUndoTarget.running?.value == true)
        #expect(read(dir, Self.routerFile) == router)
        #expect(read(dir, Self.rackFile)?.contains("# edited in the Trash") == true)
        #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path).isEmpty)
    }

    /// The plan the person confirmed is the one Redo runs. After Undo, a pull
    /// or another person can add a resource that names the location; Redo
    /// then asks again, and Cancel leaves everything as it is.
    @Test func redoAsksAgainWhenThePlanHasGrownSinceTheConfirmation() async throws {
        let (dir, _, workspace, main) = try await deletionFixture()
        defer { finish(dir, workspace, main) }
        final class Count: @unchecked Sendable { var asked = 0 }
        let count = Count()
        let said = Said()
        Alerts.answer = { alert in
            said.titles.append(alert.messageText)
            said.infos.append(alert.informativeText)
            count.asked += 1
            // Delete the first time, Cancel the second.
            return count.asked == 1 ? 1 : 0
        }
        await main.delete(.object(path: Self.rackFile), in: workspace)
        #expect(read(dir, Self.rackFile) == nil)
        main.window?.undoManager?.undo()
        #expect(await main.deleteUndoTarget.running?.value == true)
        #expect(read(dir, Self.rackFile) != nil)

        // Something arrives from outside: a new resource in the location.
        let late = "spaces/lab/resources/late01.yml"
        try """
        schema: leyline/v0
        kind: resource
        id: eeeeeeee-0000-4000-8000-0000000000e2
        name: late01
        type: device
        location: \(Self.rackID)

        """.write(to: dir.appendingPathComponent(late), atomically: true, encoding: .utf8)
        _ = await WorkspaceStore.shared.reload(workspace.id)

        main.window?.undoManager?.redo()
        #expect(await main.deleteUndoTarget.running?.value == false)
        // It asked a second time, named the new count, and Cancel deleted nothing.
        #expect(said.titles.count == 2)
        #expect(said.infos.last?.contains(LOf("Resources and networks that lose their location: %@", "")) == true)
        #expect(read(dir, Self.rackFile) != nil)
        #expect(read(dir, late)?.contains(Self.rackID) == true)
    }

    @Test func redoOfAGrownPlanDeletesWhenTheSecondConfirmationIsAccepted() async throws {
        let (dir, _, workspace, main) = try await deletionFixture()
        defer { finish(dir, workspace, main) }
        let said = answer(LO("Delete"))
        await main.delete(.object(path: Self.rackFile), in: workspace)
        main.window?.undoManager?.undo()
        #expect(await main.deleteUndoTarget.running?.value == true)
        let late = "spaces/lab/resources/late01.yml"
        try """
        schema: leyline/v0
        kind: resource
        id: eeeeeeee-0000-4000-8000-0000000000e2
        name: late01
        type: device
        location: \(Self.rackID)

        """.write(to: dir.appendingPathComponent(late), atomically: true, encoding: .utf8)
        _ = await WorkspaceStore.shared.reload(workspace.id)
        main.window?.undoManager?.redo()
        #expect(await main.deleteUndoTarget.running?.value == true)
        #expect(said.titles.count == 2)
        #expect(read(dir, Self.rackFile) == nil)
        #expect(read(dir, late)?.contains(Self.rackID) == false)
        // And a Redo of what was confirmed twice does not ask a third time.
        main.window?.undoManager?.undo()
        #expect(await main.deleteUndoTarget.running?.value == true)
        main.window?.undoManager?.redo()
        #expect(await main.deleteUndoTarget.running?.value == true)
        #expect(said.titles.count == 2)
    }

    // MARK: A space that moves several places

    static let viaLab = "spaces/office/routes/via-lab.yml"
    static let dbFile = "spaces/office/resources/db.yml"

    /// A jump route of the office space through the lab's server, and an
    /// office resource that is reached through it.
    private static func addCrossSpaceRoute(_ dir: URL) throws {
        let route = """
            schema: leyline/v0
            kind: route
            id: eeeeeeee-0000-4000-8000-000000000090
            name: Through the lab server
            type: jump
            jump: {space: eeeeeeee-0000-4000-8000-000000000010, resource: eeeeeeee-0000-4000-8000-000000000022, access: ssh}

            """
        let resource = """
            schema: leyline/v0
            kind: resource
            id: eeeeeeee-0000-4000-8000-000000000091
            name: db01
            type: device
            address: 192.0.2.70
            access:
              - id: ssh
                protocol: ssh
                route: eeeeeeee-0000-4000-8000-000000000090

            """
        try route.write(to: dir.appendingPathComponent(viaLab), atomically: true, encoding: .utf8)
        try resource.write(to: dir.appendingPathComponent(dbFile), atomically: true, encoding: .utf8)
    }

    /// A jump route of another space is not in the space: the alert names it
    /// and its space, and does not count it under the space's routes.
    @Test func theConfirmationShowsAJumpRouteOfAnotherSpaceApart() async throws {
        let (dir, _, workspace, main) = try await deletionFixture(prepare: Self.addCrossSpaceRoute)
        defer { finish(dir, workspace, main) }
        guard case let .planned(deletion) = await NoteWrites.shared.plan(workspace.core, target: .space(folder: "lab")) else {
            Issue.record("the plan failed")
            return
        }
        let summary = deletion.summary()
        #expect(summary.removed.contains { $0.path == Self.viaLab && $0.reason == .jumpRoute })
        let own = summary.removed.filter { $0.kind == .route && $0.path.hasPrefix("spaces/lab/") }.count
        #expect(own > 0)
        let lines = DeletionText.lines(summary, sessions: 0, spaceName: { workspace.spaceName($0) })
        #expect(lines.contains(LOf("Routes: %lld", own)))
        let named = LOf("%1$@ in the space %2$@", "Through the lab server", "Example office")
        #expect(lines.contains(LOf("Jump routes of other spaces that go with it: %@", named)))
        // The same plan without a name for the space still lists the route.
        #expect(DeletionText.lines(summary, sessions: 0).contains { $0.contains("Through the lab server") && $0.contains("office") })
    }

    /// The space's folder and the route of the other space both go to the
    /// Trash; the other space's resource loses its route; Undo puts all back.
    @Test func aSpaceAndAJumpRouteOfAnotherSpaceAreMovedAndUndoPutsAllBack() async throws {
        let (dir, trash, workspace, main) = try await deletionFixture(prepare: Self.addCrossSpaceRoute)
        defer { finish(dir, workspace, main) }
        let said = answer(LO("Delete"))
        let route = try #require(read(dir, Self.viaLab))
        let db = try #require(read(dir, Self.dbFile))
        let space = try #require(read(dir, "spaces/lab/space.yml"))
        await main.delete(.space(folder: "lab"), in: workspace)
        #expect(said.infos.first?.contains(LO("Jump routes of other spaces that go with it: %@").replacingOccurrences(of: "%@", with: "")) == true)
        #expect(read(dir, Self.viaLab) == nil)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("spaces/lab").path))
        #expect(read(dir, Self.dbFile)?.contains("route") == false)
        #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path).count == 2)
        #expect(WorkspaceStore.shared.workspace(workspace.id)?.space("lab") == nil)

        main.window?.undoManager?.undo()
        #expect(await main.deleteUndoTarget.running?.value == true)
        #expect(read(dir, Self.viaLab) == route)
        #expect(read(dir, Self.dbFile) == db)
        #expect(read(dir, "spaces/lab/space.yml") == space)
        #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path).isEmpty)
        #expect(WorkspaceStore.shared.workspace(workspace.id)?.space("lab") != nil)
    }

    /// The Trash takes the folder and refuses the route's file: the folder is
    /// put back, the references too, and nothing is deleted.
    @Test func aTrashFailureOnTheSecondPlacePutsTheFirstBack() async throws {
        let (dir, trash, workspace, main) = try await deletionFixture(prepare: Self.addCrossSpaceRoute)
        defer { finish(dir, workspace, main) }
        let said = answer(LO("Delete"))
        let route = try #require(read(dir, Self.viaLab))
        let db = try #require(read(dir, Self.dbFile))
        let space = try #require(read(dir, "spaces/lab/space.yml"))
        let fake = Self.fakeTrash(trash)
        final class Count: @unchecked Sendable { var moved = 0 }
        let count = Count()
        main.deletionTrash = { place in
            count.moved += 1
            if count.moved == 2 { throw CocoaError(.fileWriteNoPermission) }
            return try fake(place)
        }
        await main.delete(.space(folder: "lab"), in: workspace)
        #expect(count.moved == 2)
        #expect(said.titles.last == LOf("“%@” was not deleted", "Home lab"))
        #expect(read(dir, "spaces/lab/space.yml") == space)
        #expect(read(dir, Self.viaLab) == route)
        #expect(read(dir, Self.dbFile) == db)
        #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path).isEmpty)
        #expect(WorkspaceStore.shared.workspace(workspace.id)?.space("lab") != nil)
        #expect(main.window?.undoManager?.canUndo != true)
    }

    // MARK: `.leyline` file

    @Test func aSpaceIsDeletedFromAFileForGoodAndUndoBringsItBack() async throws {
        let (root, url) = try Self.makeFile()
        guard case let .success(workspace) = await WorkspaceStore.shared.open(url) else { throw CocoaError(.fileReadUnknown) }
        _ = NSApplication.shared
        let main = MainWindowController()
        main.window?.setFrameAutosaveName("")
        main.didOpen(workspace)
        defer {
            Self.closeFile(root, workspace)
            main.close()
        }
        let said = answer(LO("Delete"))
        let before = try #require(Self.entry(url, "spaces/office/space.yml"))
        await main.delete(.space(folder: "office"), in: workspace)
        #expect(said.infos.first?.contains(LO("A .leyline file has no Trash: only Undo brings this back, and only while Leyline stays open.")) == true)
        #expect(said.infos.first?.contains(LO("The files go to the Trash, and Undo puts them back.")) == false)
        #expect(Self.entry(url, "spaces/office/space.yml") == nil)
        main.window?.undoManager?.undo()
        #expect(await main.deleteUndoTarget.running?.value == true)
        #expect(Self.entry(url, "spaces/office/space.yml") == before)
    }

    @Test func aResourceInAFileIsDeletedThroughTheFile() async throws {
        let (root, url) = try Self.makeFile()
        guard case let .success(workspace) = await WorkspaceStore.shared.open(url) else { throw CocoaError(.fileReadUnknown) }
        _ = NSApplication.shared
        let main = MainWindowController()
        main.window?.setFrameAutosaveName("")
        main.didOpen(workspace)
        defer {
            Self.closeFile(root, workspace)
            main.close()
        }
        _ = answer(LO("Delete"))
        let before = try #require(Self.entry(url, Self.nasFile))
        await main.delete(.object(path: Self.nasFile), in: workspace)
        #expect(Self.entry(url, Self.nasFile) == nil)
        main.window?.undoManager?.undo()
        #expect(await main.deleteUndoTarget.running?.value == true)
        #expect(Self.entry(url, Self.nasFile) == before)
    }

    // MARK: Links to Fix

    /// A note's link to a resource that was deleted is a link to fix, and the
    /// note's text is not changed.
    @Test func aNoteLinkToADeletedResourceIsListedAsALinkToFix() async throws {
        let (dir, _, workspace, main) = try await deletionFixture()
        defer { finish(dir, workspace, main) }
        _ = answer(LO("Delete"))
        #expect(WorkspaceStore.shared.workspace(workspace.id)?.core.linksToFix().isEmpty == true)
        await main.delete(.object(path: Self.nasFile), in: workspace)
        let fixes = WorkspaceStore.shared.workspace(workspace.id)?.core.linksToFix() ?? []
        let notes = Set(fixes.map(\.note))
        #expect(notes.contains("spaces/lab/notes/README.md"))
        #expect(notes.contains("spaces/lab/notes/backups.md"))
    }

    // MARK: Words

    /// The plan does not say which resources inherit a route, login or port from
    /// a default that goes or loses its route, so the alert says that some may.
    @Test func theConfirmationSaysThatInheritedDefaultsChange() async throws {
        let (dir, _, workspace, main) = try await deletionFixture()
        defer { finish(dir, workspace, main) }
        let line = LO("Resources that inherit defaults from this location or route use their own settings or the space’s after it.")
        func lines(_ target: DeletionTarget) async throws -> [String] {
            guard case let .planned(deletion) = await NoteWrites.shared.plan(workspace.core, target: target) else {
                throw CocoaError(.fileReadUnknown)
            }
            return DeletionText.lines(deletion.summary(), sessions: 0)
        }
        // A location's defaults go with it.
        #expect(try await lines(.object(path: Self.rackFile)).contains(line))
        // A resource with no route behind it changes no defaults.
        #expect(try await lines(.object(path: Self.nasFile)).contains(line) == false)
    }

    @Test func theConfirmationListsAResourcesChildrenAndLinks() async throws {
        let (dir, _, workspace, main) = try await deletionFixture()
        defer { finish(dir, workspace, main) }
        guard case let .planned(deletion) = await NoteWrites.shared.plan(workspace.core, target: .object(path: Self.routerFile)) else {
            Issue.record("the plan failed")
            return
        }
        let summary = deletion.summary()
        let lines = DeletionText.lines(summary, sessions: 0)
        #expect(lines.contains { $0.hasPrefix(LOf("Resources that move to the top level: %@", "")) })
        #expect(lines.contains { $0.hasPrefix(LOf("Routes through it that go with it: %@", "").trimmingCharacters(in: .whitespaces)) })
        #expect(DeletionText.title(summary) == LOf("Delete the resource “%@”?", "router01"))
        #expect(DeletionText.named((1 ... 8).map { "r\($0)" }) == LOf("%1$@ and %2$lld more", "r1, r2, r3, r4, r5", 3))
    }
}
