import AppKit
import Foundation
import LeylineFFI
import LeylineKit
import Testing
@testable import Leyline

// Redo of a space's deletion in a git workspace whose author is not set yet
// (the v0.5.0 walk, row 7: Redo said the space was not in the workspace any
// more). In the serialized suite of the note editing tests, which share
// `Alerts.answer` and the git test hooks.
extension NoteEditingTests {
    private final class Said: @unchecked Sendable {
        var titles: [String] = []
        var infos: [String] = []
        var authorAsked = 0
    }

    /// Each step waits for the commits of the one before.
    @Test func redoOfASpaceDeletionWorksInAGitWorkspaceWithNoAuthor() async throws {
        try await redoOfASpaceDeletion(waiting: true)
    }

    /// Undo and Redo come while the commits of the steps before are still
    /// queued or running, as when the person does not wait.
    @Test func redoOfASpaceDeletionWorksWhileTheCommitsAreStillQueued() async throws {
        try await redoOfASpaceDeletion(waiting: false)
    }

    /// The walk's space was made in the session, with a Polish name, and no
    /// author meant it was never committed: its folder is untracked.
    @Test func redoOfAnUncommittedSpaceWithAPolishNameWorks() async throws {
        try await redoOfASpaceDeletion(waiting: false, folder: "biuro-krakow") { workspace in
            let folder = workspace.appendingPathComponent("spaces/biuro-krakow")
            try FileManager.default.createDirectory(at: folder.appendingPathComponent("notes"), withIntermediateDirectories: true)
            try """
            schema: leyline/v0
            kind: space
            id: eeeeeeee-0000-4000-8000-0000000000f1
            name: Biuro Kraków

            """.write(to: folder.appendingPathComponent("space.yml"), atomically: true, encoding: .utf8)
            try "# Plan biura\n".write(to: folder.appendingPathComponent("notes/plan.md"), atomically: true, encoding: .utf8)
        }
    }

    private func redoOfASpaceDeletion(waiting: Bool, folder: String = "lab", prepare: (URL) throws -> Void = { _ in }) async throws {
        let lab = try GitLab()
        try prepare(lab.workspace)
        GitPlace.testGit = lab.wrapper.path
        GitPlace.testSSH = lab.ssh.path
        GitPlace.testStateFolder = lab.base.appendingPathComponent("state")
        let trash = lab.base.appendingPathComponent("Trash")
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        guard case let .success(workspace) = await WorkspaceStore.shared.open(lab.workspace) else { throw CocoaError(.fileReadUnknown) }
        _ = NSApplication.shared
        let main = MainWindowController()
        main.window?.setFrameAutosaveName("")
        main.didOpen(workspace)
        main.deletionTrash = { place in
            let landed = trash.appendingPathComponent(UUID().uuidString + "-" + URL(fileURLWithPath: place).lastPathComponent)
            try FileManager.default.moveItem(at: URL(fileURLWithPath: place), to: landed)
            return landed.path
        }
        defer {
            Alerts.answer = nil
            GitAutos.shared.stop(workspace.id)
            GitWindows.shared.close(workspace.id)
            WorkspaceStore.shared.close(workspace.id)
            GitPlace.testGit = nil
            GitPlace.testSSH = nil
            GitPlace.testStateFolder = nil
            lab.remove()
            main.close()
        }
        let said = Said()
        // Delete is chosen; the question for the author is cancelled, as a
        // person who does not answer it; the rest takes the first button.
        Alerts.answer = { alert in
            said.titles.append(alert.messageText)
            said.infos.append(alert.informativeText)
            if alert.messageText == LG("Who is the author of your changes?") {
                said.authorAsked += 1
                return 1
            }
            return alert.buttons.firstIndex { $0.title == LO("Delete") } ?? 0
        }
        let gone = lab.workspace.appendingPathComponent("spaces/\(folder)")
        await main.delete(.space(folder: folder), in: workspace)
        #expect(!FileManager.default.fileExists(atPath: gone.path))
        if waiting { await GitAutos.shared.existing(workspace.id)?.settled() }
        // The scenario is the one of the walk: the save asked for the author
        // and the person did not give one.
        if waiting {
            #expect(said.authorAsked == 1)
            #expect(GitAutos.shared.existing(workspace.id)?.waitingForAuthor == true)
        }

        main.window?.undoManager?.undo()
        #expect(await main.deleteUndoTarget.running?.value == true)
        if waiting { await GitAutos.shared.existing(workspace.id)?.settled() }
        #expect(FileManager.default.fileExists(atPath: gone.path))

        main.window?.undoManager?.redo()
        let redone = await main.deleteUndoTarget.running?.value
        #expect(redone == true, "Redo said: \(said.titles.last ?? "") \(said.infos.last ?? "")")
        #expect(!FileManager.default.fileExists(atPath: gone.path))
        main.window?.undoManager?.undo()
        #expect(await main.deleteUndoTarget.running?.value == true, "Undo said: \(said.titles.last ?? "") \(said.infos.last ?? "")")
        #expect(FileManager.default.fileExists(atPath: gone.path))
        // And again: the walk's Redo that was refused came after a cycle.
        for _ in 0 ..< 2 {
            main.window?.undoManager?.redo()
            #expect(await main.deleteUndoTarget.running?.value == true, "Redo said: \(said.titles.last ?? "") \(said.infos.last ?? "")")
            #expect(!FileManager.default.fileExists(atPath: gone.path))
            main.window?.undoManager?.undo()
            #expect(await main.deleteUndoTarget.running?.value == true, "Undo said: \(said.titles.last ?? "") \(said.infos.last ?? "")")
            #expect(FileManager.default.fileExists(atPath: gone.path))
        }
        await GitAutos.shared.existing(workspace.id)?.settled()
    }
}
