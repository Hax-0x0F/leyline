import AppKit
import LeylineFFI
import LeylineKit

// Moving a resource in the sidebar (issue #97): a drop on another resource
// of its space makes that one its parent, a drop on a location moves it
// there without a parent, and a drop on the space clears its parent. The
// context menu offers the same moves without a mouse (HIG, Drag and drop:
// offer alternatives). Each move saves the resource's form with only these
// fields changed, through the same checks, minimal edit and conflicts as
// the form (ADR 0023), and can be undone (HIG, Undo and redo).

/// Where a resource goes.
enum ResourceMoveTarget: Equatable, CustomStringConvertible {
    /// Under another resource of its space.
    case parent(id: String, name: String)
    /// Without a parent, at the location it has.
    case topLevel
    /// At a location of its space, without a parent.
    case location(id: String, name: String)
    /// Back to a parent and location it had, for Undo.
    case restore(parent: String?, location: String?)

    var description: String {
        switch self {
        case let .parent(id, _): "parent:\(id)"
        case .topLevel: "top"
        case let .location(id, _): "location:\(id)"
        case let .restore(parent, location): "restore:\(parent ?? "-"):\(location ?? "-")"
        }
    }

    /// The form with this move made.
    func apply(to form: ResourceForm) -> ResourceForm {
        var form = form
        switch self {
        case let .parent(id, _): form.parent = id
        case .topLevel: form.parent = nil
        case let .location(id, _):
            form.location = id
            form.parent = nil
        case let .restore(parent, location):
            form.parent = parent
            form.location = location
        }
        return form
    }
}

/// Why a resource was not moved, found before anything is saved.
enum ResourceMoveRefusal: Equatable, CustomStringConvertible {
    /// Onto a row of another space or workspace.
    case otherSpace
    /// The resource it was dropped on has no id unique in its space.
    case targetWithoutID(String)
    /// A refusal of the tree, with the name of the resource it was dropped on.
    case refusal(MoveRefusal, String)

    var description: String {
        switch self {
        case .otherSpace: "other-space"
        case .targetWithoutID: "target-without-id"
        case let .refusal(reason, _): "\(reason)"
        }
    }

    /// What the alert says, for a resource called `name`.
    func text(moving name: String) -> String {
        switch self {
        case .otherSpace:
            LO("A resource can be placed only under a resource of its own space. To relate it to a resource in another space, add a link in its form.")
        case let .targetWithoutID(target):
            LOf("“%@” has no id that is unique in its space, so it cannot be a parent. Fix its file first.", D(target))
        case let .refusal(.loop, target):
            LOf("“%1$@” is under “%2$@”, so their parents would form a loop.", D(target), D(name))
        case .refusal(.itself, _):
            LO("A resource cannot be its own parent.")
        case let .refusal(_, target):
            LOf("“%1$@” is already under “%2$@”.", D(name), D(target))
        }
    }
}

/// What Undo and Redo of moves are registered with, and the last move or
/// refusal that a drop, Undo or Redo started, which tests wait for.
@MainActor
final class ResourceMoveUndo: NSObject {
    var running: Task<Bool, Never>?
}

extension MainWindowController {
    // MARK: Commands

    /// Moves a resource, then selects it where it is now. Called by a drop
    /// and by the context menu.
    func moveResource(_ resource: ResourceNode, to target: ResourceMoveTarget, in workspace: LoadedWorkspace) {
        moveUndoTarget.running = Task { await move(file: resource.file, name: resource.name, to: target, in: workspace.id, undoable: true) }
    }

    /// A drop that the sidebar refused: says why.
    func refuseMove(_ resource: ResourceNode, _ reason: ResourceMoveRefusal) {
        moveUndoTarget.running = Task {
            await tellMove(LOf("“%@” was not moved", D(resource.name)), reason.text(moving: resource.name))
            return false
        }
    }

    /// Move Under…: the resources of its space that it can be under, in a
    /// pop-up. Those under it are left out, as are those without an id.
    func moveUnder(_ resource: ResourceNode, in workspace: LoadedWorkspace) async {
        guard let folder = workspace.core.resource(file: resource.file)?.spaceFolder,
              let space = workspace.space(folder) else { return }
        let targets = ResourceTree.targets(for: resource, in: space)
        guard !targets.isEmpty else {
            await tellMove(LOf("“%@” cannot be moved under another resource", D(resource.name)),
                           LO("Its space has no other resource that it can be under. A resource cannot be under one of its own child resources."))
            return
        }
        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        for target in targets { popup.addItem(withTitle: D(target.name)) }
        popup.setAccessibilityLabel(LO("Parent"))
        popup.setAccessibilityIdentifier("moveUnder.parent")
        let grid = NSGridView(views: [[NSTextField(labelWithString: LO("Parent:")), popup]])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.frame = NSRect(x: 0, y: 0, width: 340, height: 28)
        let alert = NSAlert()
        alert.messageText = LOf("Move “%@” Under", D(resource.name))
        alert.informativeText = LO("The resource’s file is saved with the new parent. Its own child resources are not listed, because a resource cannot be under one of them.")
        alert.accessoryView = grid
        alert.addButton(withTitle: LO("Move"))
        alert.addButton(withTitle: LO("Cancel"))
        alert.window.initialFirstResponder = popup
        guard Alerts.index(await Alerts.run(alert, in: window)) == 0 else { return }
        let target = targets[max(0, popup.indexOfSelectedItem)]
        guard let id = target.id else { return }
        await move(file: resource.file, name: resource.name, to: .parent(id: id, name: target.name), in: workspace.id, undoable: true)
    }

    // MARK: Saving

    /// Saves the move and shows the resource where it is now. Returns
    /// whether it was saved. `undoable` registers Undo; Undo and Redo
    /// register their own reverse before they save.
    @discardableResult
    func move(file: String, name: String, to target: ResourceMoveTarget, in id: UUID, undoable: Bool) async -> Bool {
        let title = LOf("“%@” was not moved", D(name))
        guard let workspace = WorkspaceStore.shared.workspace(id) else { return false }
        if let refusal = objectRefusal(workspace) {
            await tellMove(title, refusal)
            return false
        }
        // An open form would hold the old parent and meet a conflict on Save.
        if tabs.contains(where: { ($0.controller as? ObjectTabController).map { $0.editing && $0.path == file && $0.workspaceID == id } ?? false }) {
            await tellMove(title, LO("Its form is open. Save or cancel the form first, or change the parent there."))
            return false
        }
        let edit: ResourceEdit
        do {
            edit = try workspace.core.editResource(file: file)
        } catch let error as ObjectWriteError {
            await tellMove(title, Self.moveFailure(error, file: file, workspace: workspace))
            return false
        } catch {
            await tellMove(title, SafeText.line(error.localizedDescription))
            return false
        }
        let form = target.apply(to: edit.form)
        guard form != edit.form else { return true }
        let before = ResourceMoveTarget.restore(parent: edit.form.parent, location: edit.form.location)
        let result = await NoteWrites.shared.save(workspace.core, path: file, form: .resource(form), base: edit.version, accept: false)
        switch result {
        case let .saved(path, version, _, read):
            WorkspaceStore.shared.replace(id, with: read)
            DebugBridge.log("resource moved path=\(path.debugDescription) target=\(target) version=\(version)")
            if undoable { registerMoveUndo(file: file, name: name, back: before, forth: target, in: id) }
            showMoved(file: path, name: name, target: target, in: id)
            return true
        case let .failed(error):
            DebugBridge.log("resource not moved path=\(file.debugDescription) error=\(error)")
            if case .Conflict = error { _ = await WorkspaceStore.shared.reload(id) }
            await tellMove(title, Self.moveFailure(error, file: file, workspace: workspace))
            return false
        case let .fileFailed(failure):
            DebugBridge.log("resource not moved path=\(file.debugDescription) file failure")
            switch await FileSaveFlow.resolve(failure, in: workspace, window: window) {
            case .copied, .keepEditing:
                break
            case .written, .reload, .reapply:
                _ = await WorkspaceStore.shared.reload(id)
            }
            return false
        }
    }

    /// Undo puts the parent and location back; the reverse is registered
    /// at once, inside Undo, so that Redo works although the save runs
    /// later. A save that fails clears both, so neither repeats it.
    private func registerMoveUndo(file: String, name: String, back: ResourceMoveTarget, forth: ResourceMoveTarget, in id: UUID) {
        guard let undo = window?.undoManager else { return }
        undo.registerUndo(withTarget: moveUndoTarget) { [weak self] _ in
            guard let self else { return }
            self.registerMoveUndo(file: file, name: name, back: forth, forth: back, in: id)
            self.moveUndoTarget.running = Task {
                let moved = await self.move(file: file, name: name, to: back, in: id, undoable: false)
                if !moved { self.window?.undoManager?.removeAllActions(withTarget: self.moveUndoTarget) }
                return moved
            }
        }
        undo.setActionName(LOf("Move “%@”", D(name)))
    }

    /// Selects the moved resource in the sidebar, under its new parent, and
    /// shows its page, which names the parent. VoiceOver hears the same.
    private func showMoved(file: String, name: String, target: ResourceMoveTarget, in id: UUID) {
        let content = TabContent.resource(workspace: id, file: file)
        _ = show(content)
        sidebar.reveal(content)
        let said: String = switch target {
        case let .parent(_, parent): LOf("“%1$@” is now under “%2$@”.", D(name), D(parent))
        case .topLevel: LOf("“%@” has no parent now.", D(name))
        case let .location(_, location): LOf("“%1$@” is now at “%2$@”, without a parent.", D(name), D(location))
        case .restore: LOf("“%@” is back where it was.", D(name))
        }
        NSAccessibility.post(element: window as Any, notification: .announcementRequested,
                             userInfo: [.announcement: said, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    /// Why a move was not saved.
    static func moveFailure(_ error: ObjectWriteError, file: String, workspace: LoadedWorkspace) -> String {
        switch error {
        case let .Invalid(problems):
            let first = problems.first.map { "\($0.displayText) \($0.displayFix)" } ?? ""
            return first + "\n\n" + LO("Nothing was saved.")
        case .Conflict:
            return LO("Another person or program changed its file. Nothing was saved and nothing was overwritten. The workspace was read again; move it again if it is still needed.")
        case .SuspectedSecrets:
            return LO("A field of its file looks like a secret. Open its form to save it, or fix the file by hand.")
        case let .NotEditable(reason, _, _):
            let source = workspace.core.resource(file: file)?.fields?.source?.system
            return ObjectText.notEditable(name: "", path: file, reason: reason, generatedBy: source).info
        default:
            return ObjectText.reason(error)
        }
    }

    private func tellMove(_ title: String, _ info: String) async {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = info
        alert.addButton(withTitle: LO("OK"))
        _ = await Alerts.run(alert, in: window)
    }
}
