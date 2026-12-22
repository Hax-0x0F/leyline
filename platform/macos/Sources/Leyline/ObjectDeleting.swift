import AppKit
import LeylineFFI
import LeylineKit

// Deleting a space, a location or a resource (issues #92 and #93, ADR 0023,
// "Deleting"). The core plans the deletion and the shell asks once, in an
// alert that lists everything the plan changes besides the object. In a
// folder the files go to the Trash between the core's two steps, as a note
// does (`NoteWrites.trash`); in a `.leyline` file the core saves one change,
// and the files are gone for good. Undo and Redo follow `ResourceMoves`.
//
// Local state stays: bindings and login choices in the keychain that name a
// deleted resource are not touched (the user decided so on 2026-12-14).
// Page tabs of the object close when the workspace is read again; a session
// tab (SSH, RDP, web) keeps running until the person closes it.

// MARK: - Writing off the main thread

/// Moves one place of the workspace to the Trash and says where it landed.
/// Tests give another one, so that they never fill the real Trash.
typealias TrashMove = @Sendable (_ place: String) throws -> String

/// A place that went to the Trash, and where it is now.
struct LandedFile: Sendable, Equatable {
    let place: String
    let landed: String
}

/// What planning a deletion gave.
enum DeletionPlanResult: Sendable {
    case planned(Deletion)
    case failed(ObjectWriteError)
}

/// What running a planned deletion gave.
enum DeletionRunResult: Sendable {
    /// The files are gone; `landed` is where each went in the Trash (none in
    /// a `.leyline` file).
    case deleted(read: ReadWorkspace, landed: [LandedFile])
    /// The core refused before anything moved.
    case failed(ObjectWriteError)
    /// The files moved, and the core found a problem after (a file changed
    /// in the Trash, or was renamed there). The references stay cleared and
    /// the files stay where they landed, so Undo has work to do.
    case leftInTrash(ObjectWriteError, landed: [LandedFile])
    /// The system could not move a place to the Trash. What moved was put
    /// back; `read` is the workspace after the references were put back, or
    /// `nil` if that failed too.
    case notMoved(String, read: ReadWorkspace?)
    /// A `.leyline` file could not be saved in place.
    case fileFailed(FileFailure)
}

/// What Undo of a deletion gave.
enum DeletionUndoResult: Sendable {
    case restored(ReadWorkspace)
    /// Nothing changed: the Trash or the workspace is not as it was.
    case refused(String)
    /// The files are back, but a reference could not be put back.
    case partial(String, read: ReadWorkspace?)
    case fileFailed(FileFailure)
}

extension NoteWrites {
    /// The system's Trash.
    static let systemTrash: TrashMove = { place in
        var landed: NSURL?
        try FileManager.default.trashItem(at: URL(fileURLWithPath: place), resultingItemURL: &landed)
        return (landed as URL?)?.path ?? ""
    }

    /// Plans a deletion. Reads files and changes nothing.
    func plan(_ core: OpenWorkspace, target: DeletionTarget) -> DeletionPlanResult {
        do {
            return .planned(try core.planDeletion(target: target))
        } catch let error as ObjectWriteError {
            return .failed(error)
        } catch {
            return .failed(.Other(message: error.localizedDescription))
        }
    }

    /// The titles of the notes that stay and link to something that goes,
    /// found by the ids that object links carry. Nothing is read from disk.
    func notesLinking(_ core: OpenWorkspace, _ summary: DeletionSummary) -> [String] {
        let going = Set(summary.removed.map(\.path))
        var ids = Set(summary.removed.compactMap(\.id))
        if let id = summary.id { ids.insert(id) }
        var seen = Set<String>()
        var titles: [String] = []
        for id in ids.sorted() {
            for note in NoteMention.naming(id: id, in: core) where !going.contains(note.path) && seen.insert(note.path).inserted {
                titles.append(note.title)
            }
        }
        return titles
    }

    /// Runs a planned deletion. In a folder: the core checks the files and
    /// clears the references, this moves each place to the Trash, and the
    /// core checks what is left. A place that cannot be moved puts back
    /// what moved and the references.
    func run(_ core: OpenWorkspace, _ deletion: Deletion, trash: TrashMove) -> DeletionRunResult {
        if let file = core.file() {
            let step = saveInFile(file, check: { try file.deletionChange(deletion: deletion) },
                                  failure: { ($0 as? ObjectWriteError) ?? .Other(message: $0.localizedDescription) })
            switch step {
            case let .success(.saved(saved, _)): return .deleted(read: ReadWorkspace(saved.workspace), landed: [])
            case let .success(.failed(failure)): return .fileFailed(failure)
            case let .failure(error): return .failed(error)
            }
        }
        let places: [String]
        do {
            places = try core.startDeletion(deletion: deletion)
        } catch let error as ObjectWriteError {
            return .failed(error)
        } catch {
            return .failed(.Other(message: error.localizedDescription))
        }
        var landed: [LandedFile] = []
        for place in places {
            do {
                landed.append(LandedFile(place: place, landed: try trash(place)))
            } catch {
                let stuck = Self.moveBack(landed)
                let after = try? core.restoreReferences(deletion: deletion)
                var text = error.localizedDescription
                if !stuck.isEmpty {
                    text += "\n\n" + LOf("These are still in the Trash: %@.", stuck.map { D(URL(fileURLWithPath: $0.place).lastPathComponent) }.joined(separator: ", "))
                }
                return .notMoved(text, read: after.map(ReadWorkspace.init))
            }
        }
        do {
            return .deleted(read: ReadWorkspace(try core.finishDeletion(deletion: deletion)), landed: landed)
        } catch let error as ObjectWriteError {
            return .leftInTrash(error, landed: landed)
        } catch {
            return .leftInTrash(.Other(message: error.localizedDescription), landed: landed)
        }
    }

    /// Undo: the places come back from the Trash, then the references. A
    /// place that cannot come back leaves everything as it was.
    func undo(_ core: OpenWorkspace, _ deletion: Deletion, landed: [LandedFile]) -> DeletionUndoResult {
        if let file = core.file() {
            let step = saveInFile(file, check: { try file.restoreChange(deletion: deletion) },
                                  failure: { ($0 as? ObjectWriteError) ?? .Other(message: $0.localizedDescription) })
            switch step {
            case let .success(.saved(saved, _)): return .restored(ReadWorkspace(saved.workspace))
            case let .success(.failed(failure)): return .fileFailed(failure)
            case let .failure(error): return .refused(ObjectText.reason(error))
            }
        }
        let manager = FileManager.default
        for item in landed {
            if item.landed.isEmpty || !manager.fileExists(atPath: item.landed) {
                return .refused(LOf("“%@” is no longer in the Trash, so it cannot be put back. Nothing was changed.", D(URL(fileURLWithPath: item.place).lastPathComponent)))
            }
            if manager.fileExists(atPath: item.place) {
                return .refused(LOf("Something is at “%@” now, so what was deleted cannot be put back there. Nothing was changed.", D(item.place)))
            }
        }
        var moved: [LandedFile] = []
        for item in landed.reversed() {
            do {
                try manager.moveItem(at: URL(fileURLWithPath: item.landed), to: URL(fileURLWithPath: item.place))
                moved.append(item)
            } catch {
                _ = Self.moveBack(moved, reverse: true)
                return .refused(error.localizedDescription + "\n\n" + LO("Nothing was changed."))
            }
        }
        do {
            return .restored(ReadWorkspace(try core.restoreReferences(deletion: deletion)))
        } catch let error as ObjectWriteError {
            return .partial(DeletionText.undoFailure(error), read: nil)
        } catch {
            return .partial(error.localizedDescription, read: nil)
        }
    }

    /// Puts places back from where they landed, or (`reverse`) sends them
    /// to where they landed again. Returns those that did not move.
    private static func moveBack(_ items: [LandedFile], reverse: Bool = false) -> [LandedFile] {
        var stuck: [LandedFile] = []
        for item in items.reversed() {
            let from = reverse ? item.place : item.landed
            let to = reverse ? item.landed : item.place
            do {
                try FileManager.default.moveItem(at: URL(fileURLWithPath: from), to: URL(fileURLWithPath: to))
            } catch {
                stuck.append(item)
            }
        }
        return stuck
    }
}

// MARK: - Words

/// The confirmation and the refusals, as pure text. A list is a label and a
/// count, never a sentence with a plural, so that Polish needs no forms.
enum DeletionText {
    /// How many names are listed before "and N more".
    static let listed = 5

    static func title(_ summary: DeletionSummary) -> String {
        switch summary.kind {
        case .space: LOf("Delete the space “%@”?", D(summary.name))
        case .location: LOf("Delete the location “%@”?", D(summary.name))
        case .procedure: LPf("Delete the procedure “%@”?", D(summary.name))
        default: LOf("Delete the resource “%@”?", D(summary.name))
        }
    }

    /// What the plan does besides removing the object, one line each:
    /// what goes with it, then what changes elsewhere. `sessions` is how
    /// many session tabs of the removed resources are open. `spaceName`
    /// gives the name of a space by its folder.
    static func sections(_ s: DeletionSummary, sessions: Int, linkedNotes: [String] = [],
                         spaceName: (String) -> String = { $0 }) -> (goes: [String], changes: [String]) {
        var goes: [String] = []
        if s.kind == .space {
            // A jump route of another space goes with the space it goes
            // through. It is not in the space, so it is listed apart.
            let inside = "spaces/\(s.space)/"
            let elsewhere = s.removed.filter { $0.reason == .jumpRoute && !$0.path.hasPrefix(inside) }
            let own = s.removed.filter { !elsewhere.contains($0) }
            // Everything of the space goes, so each kind is counted.
            func all(_ kind: FoundKind) -> Int { own.filter { $0.kind == kind }.count }
            if all(.location) > 0 { goes.append(LOf("Locations: %lld", all(.location))) }
            let resources = own.filter { $0.kind == .resource }
            if !resources.isEmpty {
                goes.append(LOf("Resources: %lld", resources.count))
                let entries = resources.reduce(0) { $0 + Int($1.accessEntries) }
                if entries > 0 { goes.append(LOf("Access entries: %lld", entries)) }
            }
            if all(.note) > 0 { goes.append(LOf("Notes: %lld", all(.note))) }
            if all(.procedure) > 0 { goes.append(LOf("Procedures: %lld", all(.procedure))) }
            if all(.event) > 0 { goes.append(LOf("Events: %lld", all(.event))) }
            if all(.network) > 0 { goes.append(LOf("Networks: %lld", all(.network))) }
            if all(.route) > 0 { goes.append(LOf("Routes: %lld", all(.route))) }
            if !s.otherFiles.isEmpty { goes.append(LOf("Other files in its folder: %lld", s.otherFiles.count)) }
            if !elsewhere.isEmpty {
                let names = elsewhere.map { route in
                    let folder = route.path.split(separator: "/").dropFirst().first.map(String.init) ?? ""
                    return LOf("%1$@ in the space %2$@", D(route.name ?? route.path), spaceName(folder))
                }
                goes.append(LOf("Jump routes of other spaces that go with it: %@", named(names)))
            }
        } else {
            if s.kind == .resource, let target = s.removed.first, target.accessEntries > 0 {
                goes.append(LOf("Its access entries: %lld", Int(target.accessEntries)))
            }
            let events = s.removed.filter { $0.reason == .eventOfResource }.count
            if events > 0 { goes.append(LOf("Events of this resource that go with it: %lld", events)) }
            let undos = s.removed.filter { $0.reason == .undoOfEvent }.count
            if undos > 0 { goes.append(LOf("Events that undo them: %lld", undos)) }
            let jumps = s.removed.filter { $0.reason == .jumpRoute }
            if !jumps.isEmpty {
                goes.append(LOf("Routes through it that go with it: %@", named(jumps.map { $0.name ?? $0.path })))
            }
        }
        var changes: [String] = []
        // Each object that changes is named where its change is said, once
        // for each file, so that two objects of one name stay two.
        func cleared(_ fields: ClearedFieldKind...) -> [String] {
            var seen = Set<String>()
            return s.cleared.filter { fields.contains($0.field) && seen.insert($0.path).inserted }.map { $0.name ?? $0.path }
        }
        let parents = cleared(.parent)
        if !parents.isEmpty { changes.append(LOf("Resources that move to the top level: %@", named(parents))) }
        let locations = cleared(.location)
        if !locations.isEmpty { changes.append(LOf("Resources and networks that lose their location: %@", named(locations))) }
        let links = cleared(.link)
        if !links.isEmpty { changes.append(LOf("Links to it that are removed, in: %@", named(links))) }
        // Links in notes are text: the deletion does not change them, so
        // they break, and the person fixes them (the links to fix list).
        if !linkedNotes.isEmpty { changes.append(LOf("Notes with a link to it, which will need fixing: %@", named(linkedNotes))) }
        let evidence = cleared(.evidence)
        if !evidence.isEmpty { changes.append(LOf("Evidence that loses its resource, in: %@", named(evidence))) }
        let applies = cleared(.appliesTo)
        if !applies.isEmpty { changes.append(LOf("Procedures that no longer apply to it: %@", named(applies))) }
        let extends = cleared(.extends)
        if !extends.isEmpty { changes.append(LPf("Procedures that no longer extend it: %@", named(extends))) }
        let routes = cleared(.route, .routeOption)
        if !routes.isEmpty { changes.append(LOf("Routes and defaults that lose a route: %@", named(routes))) }
        // The core's plan does not say which resources inherit a route, login or
        // port from a default that goes or loses its route, so the alert says
        // that they exist. A location's defaults are not readable either.
        if s.kind == .location || !routes.isEmpty || (s.kind != .space && s.removed.contains { $0.kind == .route }) {
            changes.append(LO("Resources that inherit defaults from this location or route use their own settings or the space’s after it."))
        }
        // Each file that changes is counted once: a file of an object named
        // above is not "other" (walk of v0.5.0, row 7).
        let namedFiles = Set(s.cleared.map(\.path))
        let other = s.changedFiles.filter { !namedFiles.contains($0) }.count
        if other > 0 { changes.append(LOf("Other files that change: %lld", other)) }
        if sessions > 0 {
            changes.append(LOf("Open sessions: %lld. They keep running until you close them.", sessions))
        }
        return (goes, changes)
    }

    /// Every line of `sections`, in order.
    static func lines(_ s: DeletionSummary, sessions: Int, linkedNotes: [String] = [], spaceName: (String) -> String = { $0 }) -> [String] {
        let all = sections(s, sessions: sessions, linkedNotes: linkedNotes, spaceName: spaceName)
        return all.goes + all.changes
    }

    /// Whether two plans change the same things: the files that go, the
    /// references that are cleared and the other files of a space's folder.
    /// Redo asks again when the plan is not the one the person confirmed.
    static func sameChanges(_ a: DeletionSummary, _ b: DeletionSummary) -> Bool {
        func cleared(_ s: DeletionSummary) -> [String] {
            s.cleared.map { "\($0.path)\u{0}\($0.field)\u{0}\($0.targetId)" }.sorted()
        }
        return a.removed.map(\.path).sorted() == b.removed.map(\.path).sorted()
            && cleared(a) == cleared(b)
            && a.otherFiles.sorted() == b.otherFiles.sorted()
    }

    /// The first few names, then how many more.
    static func named(_ names: [String]) -> String {
        let shown = names.prefix(listed).map { D($0) }.joined(separator: ", ")
        return names.count > listed ? LOf("%1$@ and %2$lld more", shown, names.count - listed) : shown
    }

    /// The alert's text under its title: what goes, what changes, and one
    /// sentence about what can be undone. A bullet starts each line, so
    /// that a wrapped line is not read as a new one.
    static func info(_ s: DeletionSummary, sessions: Int, linkedNotes: [String] = [], spaceName: (String) -> String = { $0 }) -> String {
        var parts: [String] = []
        let all = sections(s, sessions: sessions, linkedNotes: linkedNotes, spaceName: spaceName)
        func part(_ heading: String, _ lines: [String]) {
            if !lines.isEmpty { parts.append(([heading] + lines.map { "• " + $0 }).joined(separator: "\n")) }
        }
        part(s.kind == .space ? LO("It goes with everything in it:") : LO("Also deleted:"), all.goes)
        part(LO("What changes:"), all.changes)
        parts.append(s.goneForGood
            ? LO("A .leyline file has no Trash: only Undo brings this back, and only while Leyline stays open.")
            : LO("The files go to the Trash, and Undo puts them back."))
        return parts.joined(separator: "\n\n")
    }

    /// Why a deletion could not be planned.
    static func planFailure(_ error: ObjectWriteError, name: String, path: String, generatedBy: String?) -> (title: String, info: String) {
        let title = LOf("“%@” was not deleted", D(name))
        switch error {
        case let .Invalid(problems):
            let first = problems.first
            let place = first?.file.map { LOf("In %@: ", SafeText.line($0)) } ?? ""
            let what = first.map { "\($0.displayText) \($0.displayFix)" } ?? ""
            return (title, place + what + "\n\n" + LO("Fix this first, then delete again. Nothing was changed."))
        case let .NotEditable(reason, _, _) where reason == .generated:
            return (title, ObjectText.notEditable(name: name, path: path, reason: reason, generatedBy: generatedBy).info)
        case let .NotCleared(file, reason, field, _):
            return (title, LOf("The file %@ names it, and Leyline cannot change that file.", SafeText.line(file)) + " "
                + ObjectText.notEditableOnSave(reason: reason, field: field, path: file, access: [])
                + "\n\n" + LO("Nothing was changed."))
        case .Conflict:
            return (title, LO("Another person or program changed a file that the deletion needs. Nothing was changed. The workspace was read again; delete it again if it is still needed."))
        default:
            let info = ObjectText.reason(error)
            return (title, info + (info.isEmpty ? "" : "\n\n") + LO("Nothing was changed."))
        }
    }

    /// Why a deletion failed after the files had moved.
    static func movedFailure(_ error: ObjectWriteError) -> String {
        switch error {
        case .LeftInTrash:
            LO("Another person or program changed a file while it was moved to the Trash. It stays in the Trash with their change; nothing was deleted for good. Look at the workspace as it is now.")
        case .NotTrashed:
            LO("Another program renamed a file while it was moved to the Trash. Nothing was deleted for good. Look at the workspace as it is now.")
        default:
            ObjectText.reason(error) + "\n\n" + LO("Look at the workspace as it is now.")
        }
    }

    static func undoFailure(_ error: ObjectWriteError) -> String {
        switch error {
        case .Conflict:
            LO("The files are back, but another file changed since the deletion, so some references were not put back. They keep their change. Check the links of the resource, and the check report.")
        default:
            ObjectText.reason(error) + "\n\n" + LO("The files are back, but some references were not put back. Check the check report.")
        }
    }
}

// MARK: - The command

/// One deletion, kept for Undo and Redo while the app runs.
@MainActor
final class DeletionRecord {
    let workspace: UUID
    let target: DeletionTarget
    let name: String
    let kind: FoundKind
    var deletion: Deletion
    /// What the person confirmed. Redo runs without asking only for a plan
    /// that changes the same things.
    var confirmed: DeletionSummary
    var landed: [LandedFile] = []
    /// The page of what was deleted, to show it again after Undo.
    let content: TabContent?

    init(workspace: UUID, target: DeletionTarget, name: String, kind: FoundKind, deletion: Deletion, content: TabContent?) {
        self.workspace = workspace
        self.target = target
        self.name = name
        self.kind = kind
        self.deletion = deletion
        self.confirmed = deletion.summary()
        self.content = content
    }
}

/// What Undo and Redo of deletions are registered with, and the deletion
/// or Undo that started last, which tests wait for.
@MainActor
final class ObjectDeleteUndo: NSObject {
    var running: Task<Bool, Never>?
}

extension ObjectTabController {
    /// Whether Delete… is possible: a saved object that is not being edited.
    var canDelete: Bool {
        guard !isNew, !editing, !saving, let workspace = WorkspaceStore.shared.workspace(workspaceID) else { return false }
        return workspace.writing.refusal == nil
    }

    /// What Delete… deletes.
    var deletionTarget: DeletionTarget {
        switch object {
        case let .resource(file), let .location(file): .object(path: file)
        case let .space(folder): .space(folder: folder)
        }
    }
}

extension MainWindowController {
    /// The Edit menu's title for the tab that is selected.
    static func deleteTitle(_ object: ObjectTabController?) -> String {
        guard let object else { return LO("Delete…") }
        switch object.object {
        case .resource: return LO("Delete Resource…")
        case .location: return LO("Delete Location…")
        case .space: return LO("Delete Space…")
        }
    }

    func deleteSelectedObject() async {
        guard let object = selectedObject, object.canDelete, let workspace = WorkspaceStore.shared.workspace(object.workspaceID) else { return }
        await delete(object.deletionTarget, in: workspace)
    }

    /// Plans, confirms, deletes and registers Undo. Called by the commands.
    func delete(_ target: DeletionTarget, in given: LoadedWorkspace) async {
        guard let workspace = WorkspaceStore.shared.workspace(given.id) else { return }
        let name = Self.deletionName(target, in: workspace)
        if let refusal = objectRefusal(workspace) {
            await tellDelete(LOf("“%@” was not deleted", name), refusal)
            return
        }
        let path = Self.deletionPath(target)
        switch await NoteWrites.shared.plan(workspace.core, target: target) {
        case let .failed(error):
            DebugBridge.log("delete refused path=\(path.debugDescription) error=\(error)")
            let source = workspace.core.resource(file: path)?.fields?.source?.system
            let text = DeletionText.planFailure(error, name: name, path: path, generatedBy: source)
            if case .Conflict = error { _ = await WorkspaceStore.shared.reload(workspace.id) }
            await tellDelete(text.title, text.info)
        case let .planned(deletion):
            let summary = deletion.summary()
            if let blocker = deletionBlocker(summary, target: target, in: workspace) {
                DebugBridge.log("delete refused path=\(path.debugDescription) reason=editing")
                await tellDelete(LOf("“%@” was not deleted", name), blocker)
                return
            }
            guard await confirmDeletion(summary, in: workspace) else { return }
            let record = DeletionRecord(workspace: workspace.id, target: target, name: name, kind: summary.kind,
                                        deletion: deletion, content: Self.content(of: summary, in: workspace.id))
            deleteUndoTarget.running = Task {
                let done = await self.runDeletion(record)
                if done { self.registerDeletionUndo(record, undoing: true) }
                return done
            }
            _ = await deleteUndoTarget.running?.value
        }
    }

    /// The one confirmation: what the plan changes, Cancel and Delete.
    private func confirmDeletion(_ summary: DeletionSummary, in workspace: LoadedWorkspace) async -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = DeletionText.title(summary)
        let linked = await NoteWrites.shared.notesLinking(workspace.core, summary)
        alert.informativeText = DeletionText.info(summary, sessions: openSessions(of: summary, in: workspace), linkedNotes: linked,
                                                       spaceName: { workspace.spaceName($0) })
        // Cancel is the cancel button and Escape chooses it; Delete is
        // destructive and never the default (HIG, Alerts).
        alert.addButton(withTitle: LO("Cancel")).keyEquivalent = "\u{1b}"
        let button = alert.addButton(withTitle: LO("Delete"))
        button.keyEquivalent = ""
        button.hasDestructiveAction = true
        return Alerts.index(await Alerts.run(alert, in: window)) == 1
    }

    // MARK: Running

    /// Deletes what `record` plans. Returns whether something moved, so that
    /// Undo has work: the files are gone, or they are in the Trash with their
    /// references cleared after a late failure.
    private func runDeletion(_ record: DeletionRecord) async -> Bool {
        guard let workspace = WorkspaceStore.shared.workspace(record.workspace) else { return false }
        let title = LOf("“%@” was not deleted", record.name)
        let trash = deletionTrash
        switch await NoteWrites.shared.run(workspace.core, record.deletion, trash: trash) {
        case let .deleted(read, landed):
            record.landed = landed
            WorkspaceStore.shared.replace(record.workspace, with: read)
            DebugBridge.log("object deleted name=\(record.name.debugDescription) kind=\(record.kind) landed=\(landed.map(\.landed))")
            announce(LOf("“%@” was deleted.", D(record.name)))
            return true
        case let .failed(error):
            DebugBridge.log("object not deleted error=\(error) moved=false")
            let source = workspace.core.resource(file: Self.deletionPath(record.target))?.fields?.source?.system
            if case .Conflict = error { _ = await WorkspaceStore.shared.reload(record.workspace) }
            let text = DeletionText.planFailure(error, name: record.name, path: Self.deletionPath(record.target), generatedBy: source)
            await tellDelete(title, text.info)
            return false
        case let .leftInTrash(error, landed):
            // The references are cleared and the files are in the Trash, so
            // Undo is registered: it puts both back, and refuses safely when
            // a place is taken or a file is no longer in the Trash.
            DebugBridge.log("object not deleted error=\(error) moved=true landed=\(landed.map(\.landed))")
            record.landed = landed
            _ = await WorkspaceStore.shared.reload(record.workspace)
            await tellDelete(title, DeletionText.movedFailure(error) + "\n\n" + LO("Undo puts the files and the references back."))
            return true
        case let .notMoved(text, read):
            DebugBridge.log("object not deleted: the Trash refused")
            if let read { WorkspaceStore.shared.replace(record.workspace, with: read) } else { _ = await WorkspaceStore.shared.reload(record.workspace) }
            await tellDelete(title, text + "\n\n" + LO("Nothing was deleted."))
            return false
        case let .fileFailed(failure):
            DebugBridge.log("object not deleted: file failure")
            switch await FileSaveFlow.resolve(failure, in: workspace, window: window) {
            case .copied, .keepEditing: break
            case .written, .reload, .reapply: _ = await WorkspaceStore.shared.reload(record.workspace)
            }
            return false
        }
    }

    /// Undo: brings the files and references back.
    private func undoDeletion(_ record: DeletionRecord) async -> Bool {
        guard let workspace = WorkspaceStore.shared.workspace(record.workspace) else { return false }
        let title = LOf("“%@” was not put back", record.name)
        switch await NoteWrites.shared.undo(workspace.core, record.deletion, landed: record.landed) {
        case let .restored(read):
            WorkspaceStore.shared.replace(record.workspace, with: read)
            DebugBridge.log("object deletion undone name=\(record.name.debugDescription)")
            showRestored(record)
            return true
        case let .refused(text):
            DebugBridge.log("object deletion not undone")
            await tellDelete(title, text)
            return false
        case let .partial(text, read):
            DebugBridge.log("object deletion partly undone")
            if let read { WorkspaceStore.shared.replace(record.workspace, with: read) } else { _ = await WorkspaceStore.shared.reload(record.workspace) }
            await tellDelete(LOf("“%@” is back, with a problem", record.name), text)
            showRestored(record)
            return false
        case let .fileFailed(failure):
            switch await FileSaveFlow.resolve(failure, in: workspace, window: window) {
            case .copied, .keepEditing: break
            case .written, .reload, .reapply: _ = await WorkspaceStore.shared.reload(record.workspace)
            }
            return false
        }
    }

    /// Redo: plans the deletion again from the workspace as it is. A plan that
    /// changes what the person confirmed runs without a second question. One
    /// that changes more or other things (a pull or another person added
    /// objects or references since) is confirmed again.
    private func redoDeletion(_ record: DeletionRecord) async -> Bool {
        guard let workspace = WorkspaceStore.shared.workspace(record.workspace) else { return false }
        switch await NoteWrites.shared.plan(workspace.core, target: record.target) {
        case let .failed(error):
            let path = Self.deletionPath(record.target)
            let text = DeletionText.planFailure(error, name: record.name, path: path,
                                                generatedBy: workspace.core.resource(file: path)?.fields?.source?.system)
            await tellDelete(text.title, text.info)
            return false
        case let .planned(deletion):
            if let blocker = deletionBlocker(deletion.summary(), target: record.target, in: workspace) {
                await tellDelete(LOf("“%@” was not deleted", record.name), blocker)
                return false
            }
            let summary = deletion.summary()
            if !DeletionText.sameChanges(summary, record.confirmed) {
                DebugBridge.log("redo asks again: the plan changed")
                guard await confirmDeletion(summary, in: workspace) else { return false }
                record.confirmed = summary
            }
            record.deletion = deletion
            return await runDeletion(record)
        }
    }

    /// Registers the reverse of what runs now, inside the action that runs,
    /// so that Redo works although the work runs later. An action that
    /// fails clears both, so neither repeats it.
    private func registerDeletionUndo(_ record: DeletionRecord, undoing: Bool) {
        guard let undo = window?.undoManager else { return }
        undo.registerUndo(withTarget: deleteUndoTarget) { [weak self] _ in
            guard let self else { return }
            self.registerDeletionUndo(record, undoing: !undoing)
            let before = self.deleteUndoTarget.running
            self.deleteUndoTarget.running = Task {
                _ = await before?.value
                let done = undoing ? await self.undoDeletion(record) : await self.redoDeletion(record)
                if !done { self.window?.undoManager?.removeAllActions(withTarget: self.deleteUndoTarget) }
                return done
            }
        }
        undo.setActionName(LOf("Delete “%@”", D(record.name)))
    }

    // MARK: Checks

    /// Why the deletion cannot run now: a form or a note editor holds a
    /// file that goes or changes. Saving it would write the object back or
    /// conflict.
    func deletionBlocker(_ summary: DeletionSummary, target: DeletionTarget, in workspace: LoadedWorkspace) -> String? {
        let affected = Set(summary.removed.map(\.path) + summary.changedFiles + [summary.path])
        for form in newForms where form.workspaceID == workspace.id && form.editing {
            // A new resource or location of the space has no file yet, and
            // would be saved into a space that is gone.
            if summary.kind == .space && form.newSpaceFolder == summary.space { return LOf("“%@” is open in a form. Save or cancel the form first.", form.objectName) }
        }
        for tab in tabs where tab.content.workspace == workspace.id {
            if let object = tab.controller as? ObjectTabController, object.editing {
                // A new resource or location of the space has no file yet,
                // and would be saved into a space that is gone.
                let intoSpace = object.isNew && summary.kind == .space && object.newSpaceFolder == summary.space
                if intoSpace || affected.contains(object.path) { return LOf("“%@” is open in a form. Save or cancel the form first.", object.objectName) }
            }
            if let document = tab.controller as? DocumentTabController, document.editing, affected.contains(document.path) {
                return LOf("The note “%@” is open in the editor. Save or cancel it first.", D(document.document.reference.title))
            }
        }
        return nil
    }

    /// Open session tabs of the resources that go.
    func openSessions(of summary: DeletionSummary, in workspace: LoadedWorkspace) -> Int {
        let files = Set(summary.removed.filter { $0.kind == .resource }.map(\.path))
        return tabs.filter {
            if case let .session(w, file, _) = $0.content { return w == workspace.id && files.contains(file) }
            return false
        }.count
    }

    // MARK: Helpers

    private static func deletionName(_ target: DeletionTarget, in workspace: LoadedWorkspace) -> String {
        switch target {
        case let .space(folder): workspace.spaceName(folder)
        case let .object(path):
            workspace.resourceNode(path).map { D($0.name) } ?? workspace.locationNode(path).map { D($0.location.name) }
                ?? workspace.core.document(path: path).map { D($0.reference.title) } ?? D(path)
        }
    }

    private static func deletionPath(_ target: DeletionTarget) -> String {
        switch target {
        case let .space(folder): "spaces/\(folder)/space.yml"
        case let .object(path): path
        }
    }

    private static func content(of summary: DeletionSummary, in id: UUID) -> TabContent? {
        switch summary.kind {
        case .space: .overview(workspace: id, space: summary.space, locationFile: nil)
        case .location: .overview(workspace: id, space: summary.space, locationFile: summary.path)
        case .resource: .resource(workspace: id, file: summary.path)
        case .procedure: .document(workspace: id, path: summary.path)
        default: nil
        }
    }

    /// Shows what Undo brought back.
    private func showRestored(_ record: DeletionRecord) {
        if let content = record.content, WorkspaceStore.shared.workspace(record.workspace) != nil {
            _ = show(content)
            sidebar.reveal(content)
        }
        announce(LOf("“%@” is back.", D(record.name)))
    }

    private func announce(_ text: String) {
        NSAccessibility.post(element: window as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    private func tellDelete(_ title: String, _ info: String) async {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = info
        alert.addButton(withTitle: LO("OK"))
        // A form's sheet is over the window: an alert for the window would
        // wait under it, unseen.
        let forms = newForms + tabs.compactMap { $0.controller as? ObjectTabController }
        _ = await Alerts.run(alert, in: forms.compactMap(\.sheet).first(where: \.isShown)?.window ?? window)
    }
}
