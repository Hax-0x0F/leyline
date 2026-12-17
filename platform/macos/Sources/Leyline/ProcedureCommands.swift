import AppKit
import LeylineFFI
import LeylineKit

// Creating, editing, moving and deleting procedures (issue #98). New
// Procedure… asks for the front matter in a sheet, saves the file at once
// with the sections that the check expects, and opens its text in the note
// editor, as New Note… does. Edit Details… changes the front matter in the
// same sheet; Edit changes the text. A deletion goes through the deletion
// of objects (ObjectDeleting.swift): the Trash in a folder, for good in a
// `.leyline` file, Undo, and what names the procedure cleared with it.

// MARK: - Writing off the main thread

extension NoteWrites {
    /// Saves a procedure's front matter, its text or both, in the same queue
    /// as notes, so the workspaces that come back replace each other in the
    /// order they were written.
    func saveProcedure(_ core: OpenWorkspace, path: String, form: ProcedureForm?, text: String?, base: String?, accept: Bool) -> ObjectSaveResult {
        if let file = core.file() {
            let step = saveInFile(file, check: {
                try file.procedureChange(path: path, form: form, text: text, baseVersion: base, acceptSuspectedSecrets: accept)
            }, failure: { ($0 as? ObjectWriteError) ?? .Other(message: $0.localizedDescription) })
            switch step {
            case let .success(.saved(saved, change)):
                return .saved(path: change.path(), version: saved.version ?? "", id: change.id() ?? "", read: ReadWorkspace(saved.workspace))
            case let .success(.failed(failure)):
                return .fileFailed(failure)
            case let .failure(error):
                return .failed(error)
            }
        }
        do {
            let saved = try core.saveProcedure(path: path, form: form, text: text, baseVersion: base, acceptSuspectedSecrets: accept)
            return .saved(path: saved.path, version: saved.version, id: saved.id, read: ReadWorkspace(saved.workspace))
        } catch let error as ObjectWriteError {
            return .failed(error)
        } catch {
            return .failed(.Other(message: error.localizedDescription))
        }
    }

    /// The text of a procedure from the note editor, as a note's save gives
    /// it, so the editor handles both alike.
    func saveProcedureText(_ core: OpenWorkspace, path: String, text: String, base: String?, accept: Bool) -> NoteSaveResult {
        switch saveProcedure(core, path: path, form: nil, text: text, base: base, accept: accept) {
        case let .saved(path, version, _, read): .saved(path: path, version: version, read: read)
        case let .failed(error): .failed(ProcedureText.noteError(error))
        case let .fileFailed(failure): .fileFailed(failure)
        }
    }

    /// Renames or moves a procedure; only in a folder, as for notes.
    func moveProcedure(_ core: OpenWorkspace, from: String, to: String, base: String) -> Result<ReadWorkspace, ObjectWriteError> {
        do {
            return .success(ReadWorkspace(try core.moveProcedure(from: from, to: to, baseVersion: base)))
        } catch let error as ObjectWriteError {
            return .failure(error)
        } catch {
            return .failure(.Other(message: error.localizedDescription))
        }
    }
}

// MARK: - Commands

extension MainWindowController {
    @objc func newProcedure(_ sender: Any?) {
        guard let workspace = currentWorkspace else { return }
        Task { await createProcedure(space: procedureSpace(workspace), resourceFile: nil, in: workspace) }
    }

    @objc func editProcedureDetails(_ sender: Any?) {
        guard let document = selectedDocument, document.canEditDetails,
              let workspace = WorkspaceStore.shared.workspace(document.workspaceID) else { return }
        Task { await editProcedureDetails(document.path, in: workspace) }
    }

    /// The space of the active tab, for a new procedure.
    private func procedureSpace(_ workspace: LoadedWorkspace) -> String? {
        switch selected?.content {
        case let .overview(_, space, _)?: space
        case let .resource(_, file)?, let .session(_, file, _)?: workspace.core.resource(file: file)?.spaceFolder
        case .document?: selectedDocument?.document.reference.space ?? workspace.tree.spaces.first?.folder
        default: workspace.tree.spaces.first?.folder
        }
    }

    /// Asks for the front matter of a new procedure in a sheet, saves it
    /// with the five sections, and opens its text for editing. From a
    /// resource's page it applies to that resource.
    func createProcedure(space preset: String?, resourceFile: String?, in workspace: LoadedWorkspace) async {
        guard workspace.writing.refusal == nil else { return }
        // From a resource: it applies to the resource, or to its platform
        // if the resource has no id to name.
        var resources: [String] = []
        var platforms: [String] = []
        var space = preset
        if let file = resourceFile {
            space = workspace.core.resource(file: file)?.spaceFolder ?? preset
            let node = workspace.resourceNode(file)
            if let id = node?.id {
                resources = [id]
            } else if let platform = node?.platform, !platform.isEmpty {
                platforms = [platform]
            }
        }
        let form = ProcedureForm(title: "", effect: .read, owner: "", platforms: platforms, resources: resources)
        let model = ProcedureFormModel(workspace: workspace, path: nil, version: nil, form: form, space: space)
        let title = resourceFile.flatMap { workspace.resourceNode($0) }.map { LPf("New Procedure for “%@”", D($0.name)) } ?? LP("New Procedure")
        let sheet = ProcedureSheet(model: model, title: title)
        var created: String?
        sheet.onSave = { [weak self] sheet in
            guard let self else { return true }
            created = await self.saveNew(sheet, in: workspace)
            return created != nil
        }
        await sheet.run(on: window)
        guard let created else { return }
        show(.document(workspace: workspace.id, path: created), keep: true)
        selectedDocument?.beginEditing(cursorAfterFirstSection: true)
        DebugBridge.log("procedure created path=\(created.debugDescription)")
    }

    /// Saves a new procedure from the sheet, and gives its path.
    private func saveNew(_ sheet: ProcedureSheet, in given: LoadedWorkspace) async -> String? {
        let model = sheet.model
        guard let workspace = WorkspaceStore.shared.workspace(given.id) else { return nil }
        let form = model.form
        guard let path = workspace.core.suggestProcedurePath(space: model.space, title: form.title) else {
            await sheet.tell(ProcedureText.notSaved(form.title), LP("No free name for its file was found. Choose another title."))
            return nil
        }
        return await save(sheet, workspace: workspace, path: path, form: form, base: nil)
    }

    /// Opens the front matter of the procedure at `path` in the sheet.
    func editProcedureDetails(_ path: String, in workspace: LoadedWorkspace) async {
        let edit: ProcedureEdit
        do {
            edit = try workspace.core.editProcedure(path: path)
        } catch let error as ObjectWriteError {
            let alert = NSAlert()
            alert.messageText = LP("This procedure cannot be edited")
            alert.informativeText = ProcedureText.reason(error)
            alert.addButton(withTitle: LP("OK"))
            _ = await Alerts.run(alert, in: window)
            return
        } catch {
            return
        }
        let space = workspace.core.document(path: path)?.reference.space
        let model = ProcedureFormModel(workspace: workspace, path: path, version: edit.version, form: edit.form, space: space)
        let sheet = ProcedureSheet(model: model, title: LPf("Details of “%@”", D(edit.form.title)))
        sheet.onSave = { [weak self] sheet in
            guard let self, let current = WorkspaceStore.shared.workspace(workspace.id) else { return true }
            return await self.save(sheet, workspace: current, path: path, form: sheet.model.form, base: sheet.model.version) != nil
        }
        await sheet.run(on: window)
    }

    /// Saves the sheet's form, and asks or tells where the core refuses.
    /// Gives the path saved, or `nil` while the sheet stays open.
    private func save(_ sheet: ProcedureSheet, workspace: LoadedWorkspace, path: String, form: ProcedureForm, base: String?) async -> String? {
        let model = sheet.model
        model.saving = true
        defer { model.saving = false }
        model.problems = []
        var accept = false
        while true {
            switch await NoteWrites.shared.saveProcedure(workspace.core, path: path, form: form, text: nil, base: base, accept: accept) {
            case let .saved(saved, version, _, read):
                WorkspaceStore.shared.replace(workspace.id, with: read)
                DebugBridge.log("procedure saved path=\(saved.debugDescription) version=\(version)")
                return saved
            case let .failed(.SuspectedSecrets(found)):
                DebugBridge.log("procedure suspected secrets path=\(path.debugDescription) fields=\(found.map(\.field))")
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = ProcedureText.secretTitle
                alert.informativeText = ProcedureText.secretFields(found) + "\n\n" + ProcedureText.secretInfo
                alert.addButton(withTitle: LP("Keep Editing"))
                let anyway = alert.addButton(withTitle: LP("Save Anyway"))
                anyway.hasDestructiveAction = true
                anyway.keyEquivalent = ""
                guard Alerts.index(await Alerts.run(alert, in: sheet.window)) == 1 else { return nil }
                accept = true
            case let .failed(.Invalid(problems)):
                model.problems = problems
                DebugBridge.log("procedure invalid path=\(path.debugDescription) codes=\(problems.map(\.code))")
                return nil
            case let .failed(.Conflict(kind, _, other, otherIsFolder, _, _)) where base == nil:
                await sheet.tell(ProcedureText.notSaved(form.title), ObjectText.createConflict(kind: kind, other: other, otherIsFolder: otherIsFolder))
                return nil
            case .failed(.Conflict):
                DebugBridge.log("procedure conflict path=\(path.debugDescription)")
                await sheet.tell(ProcedureText.notSaved(form.title),
                                 LP("Another person or program changed this procedure after you opened the form. Nothing was saved. Leyline read it again: open the details again to see it as it is now."))
                _ = await WorkspaceStore.shared.reload(workspace.id)
                sheet.close()
                return nil
            case let .fileFailed(failure):
                switch await FileSaveFlow.resolve(failure, in: workspace, window: sheet.window) {
                case .copied, .written:
                    _ = await WorkspaceStore.shared.reload(workspace.id)
                    return path
                case .reload:
                    _ = await WorkspaceStore.shared.reload(workspace.id)
                    sheet.close()
                    return nil
                case .reapply:
                    // The file was opened again; the form keeps the person's
                    // values, based on the procedure as it is now.
                    _ = await WorkspaceStore.shared.reload(workspace.id)
                    if base != nil, let now = WorkspaceStore.shared.workspace(workspace.id)?.core.document(path: path)?.version {
                        model.version = now
                    }
                    model.notice = LP("The file was read again. Your values are still in the form: check them, then save.")
                    return nil
                case .keepEditing:
                    return nil
                }
            case let .failed(error):
                DebugBridge.log("procedure not saved path=\(path.debugDescription) error=\(error)")
                await sheet.tell(ProcedureText.notSaved(form.title), ProcedureText.reason(error) + "\n\n" + LP("Your changes are still in the form."))
                return nil
            }
        }
    }

    /// Asks for a new name and place, and renames or moves the procedure.
    /// Only in a folder, as for notes; not while its text is edited.
    func moveProcedure(_ path: String, in workspace: LoadedWorkspace) async {
        let content = TabContent.document(workspace: workspace.id, path: path)
        guard workspace.writing.refusal == nil, !workspace.isFile,
              let tab = tabs.first(where: { $0.content == content }),
              let controller = tab.controller as? DocumentTabController,
              controller.canMove
        else { return }
        let version = controller.document.version
        let spaces = workspace.tree.spaces.map(\.folder) + [nil] as [String?]
        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        for space in spaces { popup.addItem(withTitle: ProcedureText.spaceName(space, in: workspace)) }
        popup.selectItem(at: spaces.firstIndex(of: controller.document.reference.space) ?? 0)
        popup.setAccessibilityIdentifier("moveProcedure.space")
        popup.setAccessibilityLabel(LP("Space"))
        let name = path.split(separator: "/").last.map(String.init) ?? path
        let field = NSTextField(string: name)
        field.setAccessibilityIdentifier("moveProcedure.name")
        field.setAccessibilityLabel(LP("Name"))
        field.widthAnchor.constraint(greaterThanOrEqualToConstant: 300).isActive = true
        let grid = NSGridView(views: [[NSTextField(labelWithString: LP("Name:")), field], [NSTextField(labelWithString: LP("Space:")), popup]])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.frame = NSRect(x: 0, y: 0, width: 400, height: 56)
        let alert = NSAlert()
        alert.messageText = LPf("Rename or move “%@”", controller.noteTitle)
        alert.informativeText = LP("The procedure keeps its id. Links in notes to its old file are listed among the links to fix.")
        alert.accessoryView = grid
        alert.addButton(withTitle: LP("Move"))
        alert.addButton(withTitle: LP("Cancel"))
        alert.window.initialFirstResponder = field
        guard Alerts.index(await Alerts.run(alert, in: window)) == 0 else { return }
        var typed = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else { return }
        if !typed.lowercased().hasSuffix(".md") { typed += ".md" }
        let space = spaces[max(0, popup.indexOfSelectedItem)]
        let target = (space.map { "spaces/\($0)/procedures" } ?? "procedures") + "/" + typed
        guard target != path else { return }
        switch await NoteWrites.shared.moveProcedure(workspace.core, from: path, to: target, base: version) {
        case let .success(read):
            DebugBridge.log("procedure moved from=\(path.debugDescription) to=\(target.debugDescription)")
            if let drafts = workspace.drafts { await DraftWrites.shared.move(drafts, from: path, to: target) }
            // The tab follows the procedure before the workspace read again
            // replaces the old one, so it is not closed as gone.
            tab.content = .document(workspace: workspace.id, path: target)
            controller.moved(to: target, in: read)
            WorkspaceStore.shared.replace(workspace.id, with: read)
        case let .failure(error):
            DebugBridge.log("procedure not moved from=\(path.debugDescription) error=\(error)")
            let refused = NSAlert()
            refused.messageText = LPf("“%@” cannot be moved there", controller.noteTitle)
            refused.informativeText = if case .Conflict = error {
                LP("A file with this name, or one that differs only in case or accents, is already there, or the procedure changed since you opened it. Nothing was moved.")
            } else {
                ProcedureText.reason(error) + "\n\n" + LP("Nothing was moved.")
            }
            refused.addButton(withTitle: LP("OK"))
            _ = await Alerts.run(refused, in: window)
            if case .Conflict = error { _ = await WorkspaceStore.shared.reload(workspace.id) }
        }
    }

    /// Deletes a procedure as an object, with one confirmation that lists
    /// what names it (ObjectDeleting.swift).
    func deleteProcedure(_ path: String, in workspace: LoadedWorkspace) async {
        await delete(.object(path: path), in: workspace)
    }
}
