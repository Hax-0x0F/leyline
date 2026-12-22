import AppKit
import Foundation
import LeylineFFI
import LeylineKit
import Testing
@testable import Leyline

// Creating, editing, moving and deleting procedures (issue #98), on copies
// of the example workspace. The Trash is a folder of the test, never the
// real one. In the serialized suite of the note editing tests, which share
// `Alerts.answer` and the workspace store's callbacks.
extension NoteEditingTests {
    static let updateFile = "spaces/lab/procedures/update-routeros.md"
    static let sharedFile = "procedures/check-vpn-tunnel.md"
    static let rotateFile = "spaces/office/procedures/rotate-backup-disk.md"
    static let router01ID = "eeeeeeee-0000-4000-8000-000000000020"

    /// A copy of the example workspace, a Trash folder and a window.
    private func procedureFixture(prepare: (URL) throws -> Void = { _ in })
        async throws -> (dir: URL, trash: URL, workspace: LoadedWorkspace, main: MainWindowController) {
        Self.useTestDrafts()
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
        main.deletionTrash = { place in
            let landed = trash.appendingPathComponent(UUID().uuidString + "-" + URL(fileURLWithPath: place).lastPathComponent)
            try FileManager.default.moveItem(at: URL(fileURLWithPath: place), to: landed)
            return landed.path
        }
        return (dir, trash, workspace, main)
    }

    private func finishProcedures(_ dir: URL, _ workspace: LoadedWorkspace, _ main: MainWindowController) {
        Alerts.answer = nil
        ProcedureSheet.current?.close()
        WorkspaceStore.shared.close(workspace.id)
        try? FileManager.default.removeItem(at: dir.deletingLastPathComponent())
        main.close()
    }

    private func file(_ dir: URL, _ path: String) -> String? {
        try? String(contentsOf: dir.appendingPathComponent(path), encoding: .utf8)
    }

    /// Waits until the procedure sheet is open, for up to 5 s.
    private func openSheet() async throws -> ProcedureSheet {
        for _ in 0..<500 {
            if let sheet = ProcedureSheet.current { return sheet }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw CocoaError(.userCancelled)
    }

    // MARK: Text

    @Test func aProceduresTextIsEditedInTheNoteEditorAndItsFrontMatterKept() async throws {
        let (dir, _, workspace, main) = try await procedureFixture()
        defer { finishProcedures(dir, workspace, main) }
        let before = try #require(file(dir, Self.updateFile))
        let document = try #require(workspace.core.document(path: Self.updateFile))
        #expect(document.editable)
        let tab = DocumentTabController(document: document, workspaceID: workspace.id, actions: ViewActions())
        _ = tab.view
        #expect(tab.isProcedure)
        #expect(tab.canEditDetails)
        tab.beginEditing()
        #expect(tab.editing)
        // The editor holds the text after the front matter.
        #expect(tab.editor?.string == document.markdown)
        // A hint, not a warning: it has its own row with the info symbol.
        #expect(tab.debugHint == ProcedureText.headingsHint)
        #expect(!tab.debugWarning.contains(ProcedureText.headingsHint))
        tab.debugSetText("Checked by a test.\n", append: true)
        #expect(await tab.save() == .saved)
        #expect(!tab.editing)
        let after = try #require(file(dir, Self.updateFile))
        #expect(after == before + "Checked by a test.\n")
    }

    @Test func aSecretInAProceduresTextWaitsForAChoice() async throws {
        let (dir, _, workspace, main) = try await procedureFixture()
        defer { finishProcedures(dir, workspace, main) }
        let before = try #require(file(dir, Self.updateFile))
        let document = try #require(workspace.core.document(path: Self.updateFile))
        let tab = DocumentTabController(document: document, workspaceID: workspace.id, actions: ViewActions())
        _ = tab.view
        tab.beginEditing()
        tab.debugSetText("admin password: Tr0ub4dor-3\n", append: true)
        var titles: [String] = []
        Alerts.answer = { alert in
            titles.append(alert.messageText)
            return 0
        }
        #expect(await tab.save() == .notSaved)
        #expect(titles == [ProcedureText.secretTitle])
        #expect(file(dir, Self.updateFile) == before)
        #expect(tab.editing)
    }

    // MARK: New

    @Test func aNewProcedureForAResourceIsSavedAtOnceAndOpensForEditing() async throws {
        let (dir, _, workspace, main) = try await procedureFixture()
        defer { finishProcedures(dir, workspace, main) }
        let creating = Task { await main.createProcedure(space: nil, resourceFile: Self.routerFile, in: workspace) }
        let sheet = try await openSheet()
        // From the resource's page it applies to the resource, in its space.
        #expect(sheet.model.space == "lab")
        #expect(sheet.model.resources == [Self.router01ID])
        #expect(!sheet.model.canSave)
        sheet.model.title = "Reboot router01"
        sheet.model.owner = "Lab"
        // A title and an owner are not enough: no effect is assumed.
        #expect(sheet.model.effect == nil)
        #expect(!sheet.model.canSave)
        #expect(sheet.model.effectReason == LP("Choose an effect to create it. Leyline does not assume one."))
        await sheet.save()
        #expect(ProcedureSheet.current === sheet)
        sheet.model.effect = .change
        #expect(sheet.model.effectReason == nil)
        #expect(sheet.model.canSave)
        await sheet.save()
        await creating.value
        let path = "spaces/lab/procedures/Reboot router01.md"
        let text = try #require(file(dir, path))
        #expect(text.hasPrefix("---\nschema: leyline/v0\nkind: procedure\nid: "))
        #expect(text.contains("title: Reboot router01\neffect: change\nowner: Lab\napplies_to:\n  resources:\n    - \(Self.router01ID)\n---\n"))
        #expect(text.hasSuffix(newProcedureText(title: "Reboot router01")))
        let current = try #require(WorkspaceStore.shared.workspace(workspace.id))
        let document = try #require(current.core.document(path: path))
        // No problem, not even a missing section.
        #expect(document.problems.isEmpty)
        #expect(current.core.resource(file: Self.routerFile)?.procedures.contains { $0.path == path } == true)
        // Its text is open in the editor, after the first section's heading.
        let tab = try #require(main.selectedDocument)
        #expect(tab.path == path)
        #expect(tab.editing)
        let cursor = try #require(tab.editor?.selectedRange().location)
        #expect((tab.editor!.string as NSString).substring(to: cursor).hasSuffix("## When to use\n"))
    }

    @Test func aNewProcedureThatNamesAResourceOfAnotherSpaceShowsTheCheck() async throws {
        let (dir, _, workspace, main) = try await procedureFixture()
        defer { finishProcedures(dir, workspace, main) }
        let creating = Task { await main.createProcedure(space: "office", resourceFile: nil, in: workspace) }
        let sheet = try await openSheet()
        #expect(sheet.model.resourceChoices.allSatisfy { $0.space == "office" })
        sheet.model.title = "Wrong"
        sheet.model.owner = "Lab"
        sheet.model.effect = .read
        // A resource of another space, as a hand-made form would have.
        sheet.model.resources = [Self.router01ID]
        await sheet.save()
        #expect(!sheet.model.problems.isEmpty)
        #expect(ProcedureSheet.current === sheet)
        #expect(file(dir, "spaces/office/procedures/Wrong.md") == nil)
        sheet.close()
        await creating.value
    }

    // MARK: Details

    @Test func theDetailsChangeOnlyTheFieldsOfTheForm() async throws {
        let (dir, _, workspace, main) = try await procedureFixture()
        defer { finishProcedures(dir, workspace, main) }
        let before = try #require(file(dir, Self.updateFile))
        let editing = Task { await main.editProcedureDetails(Self.updateFile, in: workspace) }
        let sheet = try await openSheet()
        #expect(sheet.model.title == "Update RouterOS on router01")
        #expect(sheet.model.resources == [Self.router01ID])
        sheet.model.owner = "Network team"
        sheet.model.platforms.insert("routeros")
        await sheet.save()
        await editing.value
        let after = try #require(file(dir, Self.updateFile))
        // A minimal edit: the line of `owner` changed, and the new list was
        // added in `applies_to`; the rest is as it was.
        #expect(after.contains("owner: Network team\n"))
        #expect(after.contains("  platforms:\n    - routeros\n"))
        #expect(after
            .replacingOccurrences(of: "owner: Network team\n", with: "owner: Lab\n")
            .replacingOccurrences(of: "  platforms:\n    - routeros\n", with: "") == before)
    }

    // MARK: Moving

    @Test func aProcedureIsRenamedAndItsTabFollows() async throws {
        let (dir, _, workspace, main) = try await procedureFixture()
        defer { finishProcedures(dir, workspace, main) }
        let before = try #require(file(dir, Self.updateFile))
        _ = main.show(.document(workspace: workspace.id, path: Self.updateFile))
        Alerts.answer = { alert in
            if let grid = alert.accessoryView as? NSGridView,
               let field = (0..<grid.numberOfRows).compactMap({ grid.cell(atColumnIndex: 1, rowIndex: $0).contentView as? NSTextField }).first {
                field.stringValue = "Update RouterOS"
            }
            return 0
        }
        await main.moveProcedure(Self.updateFile, in: workspace)
        let moved = "spaces/lab/procedures/Update RouterOS.md"
        #expect(file(dir, Self.updateFile) == nil)
        #expect(file(dir, moved) == before)
        #expect(main.tabs.contains { $0.content == .document(workspace: workspace.id, path: moved) })
    }

    // MARK: Deleting

    @Test func aProcedureIsMovedToTheTrashAndUndoPutsItBack() async throws {
        let (dir, trash, workspace, main) = try await procedureFixture()
        defer { finishProcedures(dir, workspace, main) }
        let before = try #require(file(dir, Self.updateFile))
        var titles: [String] = []
        Alerts.answer = { alert in
            titles.append(alert.messageText)
            return alert.buttons.firstIndex { $0.title == LO("Delete") } ?? 0
        }
        _ = main.show(.document(workspace: workspace.id, path: Self.updateFile))
        await main.deleteProcedure(Self.updateFile, in: workspace)
        #expect(titles == [LPf("Delete the procedure “%@”?", "Update RouterOS on router01")])
        #expect(file(dir, Self.updateFile) == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: trash.path).count == 1)
        #expect(!main.tabs.contains { $0.content == .document(workspace: workspace.id, path: Self.updateFile) })
        main.window?.undoManager?.undo()
        #expect(await main.deleteUndoTarget.running?.value == true)
        #expect(file(dir, Self.updateFile) == before)
    }

    @Test func deletingASharedProcedureListsAndClearsWhatExtendsIt() async throws {
        let (dir, _, workspace, main) = try await procedureFixture { dir in
            let url = dir.appendingPathComponent(Self.rotateFile)
            let text = try String(contentsOf: url, encoding: .utf8)
                .replacingOccurrences(of: "kind: procedure\n", with: "kind: procedure\nextends: eeeeeeee-0000-4000-8000-000000000002\n")
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        defer { finishProcedures(dir, workspace, main) }
        var infos: [String] = []
        Alerts.answer = { alert in
            infos.append(alert.informativeText)
            return alert.buttons.firstIndex { $0.title == LO("Delete") } ?? 0
        }
        await main.deleteProcedure(Self.sharedFile, in: workspace)
        #expect(infos.first?.contains(LPf("Procedures that no longer extend it: %@", "")) == true)
        #expect(file(dir, Self.sharedFile) == nil)
        #expect(file(dir, Self.rotateFile)?.contains("extends") == false)
    }

    // MARK: Words and the form

    @Test func aProceduresTextErrorIsANotesError() {
        let found = [SuspectedSecret(line: 2, kind: .assignment)]
        #expect(ProcedureText.noteError(.SuspectedSecretsInText(found: found)) == .SuspectedSecrets(found: found))
        #expect(ProcedureText.noteError(.NoSpace) == .NoSpace)
    }

    @Test func theFormKeepsTheOrderItWasReadInAndUntouchedText() async throws {
        let (dir, _, workspace, main) = try await procedureFixture()
        defer { finishProcedures(dir, workspace, main) }
        let read = ProcedureForm(title: " Hand ", effect: .read, owner: "Lab", platforms: ["swos", "routeros"], resources: [])
        let model = ProcedureFormModel(workspace: workspace, path: Self.updateFile, version: "v", form: read, space: "lab")
        #expect(model.form == read)
        // A saved procedure keeps the effect that its file has.
        #expect(model.effect == .read)
        model.platforms.insert("debian")
        model.platforms.remove("swos")
        #expect(model.form.platforms == ["routeros", "debian"])
        #expect(model.form.title == " Hand ")
        // A new procedure that changes its space drops the other's resources.
        let new = ProcedureFormModel(workspace: workspace, path: nil, version: nil,
                                     form: ProcedureForm(title: "", effect: .read, owner: "", platforms: [], resources: [Self.router01ID]), space: "lab")
        new.space = "office"
        #expect(new.resources.isEmpty)
        #expect(new.effect == nil)
    }

    /// The note under the resources names platforms only when there are some.
    @Test func thePlatformsAreMentionedOnlyWhenThereAreAny() async throws {
        let (dir, _, workspace, main) = try await procedureFixture()
        defer { finishProcedures(dir, workspace, main) }
        let form = ProcedureForm(title: "", effect: .read, owner: "", platforms: [], resources: [])
        let some = ProcedureFormModel(workspace: workspace, path: nil, version: nil, form: form, space: "lab")
        #expect(!some.allPlatforms.isEmpty)
        #expect(some.resourcesNote == LP("A procedure of a space can name only that space’s resources. It also applies to every resource of the platforms above."))
        // No resource of an empty workspace has a platform.
        let empty = FileManager.default.temporaryDirectory.appendingPathComponent("leyline-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: empty) }
        let folder = try await NewWorkspace.create(in: empty, newFolder: "Empty", name: "Empty").get()
        guard case let .success(other) = await WorkspaceStore.shared.open(folder) else { throw CocoaError(.fileReadUnknown) }
        defer { WorkspaceStore.shared.close(other.id) }
        let none = ProcedureFormModel(workspace: other, path: nil, version: nil, form: form, space: nil)
        #expect(none.allPlatforms.isEmpty)
        none.space = "lab"
        #expect(none.resourcesNote == LP("A procedure of a space can name only that space’s resources."))
    }
}
