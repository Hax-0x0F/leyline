import AppKit
import LeylineFFI
import LeylineKit
import UniformTypeIdentifiers

// Saving in a `.leyline` file (ADR 0015, Saving and Conflicts). A change is
// checked as in a folder, then saved through the file: in place, or as a
// copy where the volume cannot exchange the file. A conflict with the file
// on disk is never overwritten: the person sees what differs, by object,
// field and note section, and chooses.

// MARK: - Writing off the main thread

/// A save of a `.leyline` file that failed after the change passed its
/// checks: what the file said, the change, which a copy can still save, and
/// the file.
struct FileFailure: Sendable {
    let error: FileSaveError
    let change: PendingChange
    let file: OpenFile
}

/// What a checked change gave when it was saved in a file.
enum FileStep: Sendable {
    case saved(SavedFile, PendingChange)
    case failed(FileFailure)
}

extension NoteWrites {
    /// Checks a change with `check` and saves it in the file, in the same
    /// queue as every other write. A change that the file finds based on
    /// another version of its file (`Edit`) is checked again once.
    func saveInFile<E: Error>(_ file: OpenFile, check: () throws -> PendingChange, failure: (Error) -> E) -> Result<FileStep, E> {
        for attempt in 0..<2 {
            let change: PendingChange
            do {
                change = try check()
            } catch {
                return .failure(failure(error))
            }
            do {
                return .success(.saved(try file.save(change: change), change))
            } catch let error as FileSaveError {
                if case .Edit = error, attempt == 0 { continue }
                return .success(.failed(FileFailure(error: error, change: change, file: file)))
            } catch {
                return .success(.failed(FileFailure(error: .Other(message: error.localizedDescription), change: change, file: file)))
            }
        }
        // The loop returns on its second pass at the latest.
        return .failure(failure(FileSaveError.Other(message: "")))
    }

    /// Saves a note in a `.leyline` file.
    func saveNote(in file: OpenFile, path: String, text: String, base: String?, accept: Bool) -> NoteSaveResult {
        let step = saveInFile(file, check: {
            try file.noteChange(path: path, text: text, baseVersion: base, acceptSuspectedSecrets: accept)
        }, failure: { ($0 as? NoteWriteError) ?? .Other(message: $0.localizedDescription) })
        switch step {
        case let .success(.saved(saved, change)):
            return .saved(path: change.path(), version: saved.version ?? "", read: ReadWorkspace(saved.workspace))
        case let .success(.failed(failure)):
            return .fileFailed(failure)
        case let .failure(error):
            return .failed(error)
        }
    }

    /// Removes a note from a `.leyline` file for good: a file has no Trash.
    func removeNote(in file: OpenFile, path: String, version: String) -> NoteTrashResult {
        let step = saveInFile(file, check: {
            try file.noteRemoval(path: path, baseVersion: version)
        }, failure: { ($0 as? NoteWriteError) ?? .Other(message: $0.localizedDescription) })
        switch step {
        case let .success(.saved(saved, _)): return .removed(read: ReadWorkspace(saved.workspace))
        case let .success(.failed(failure)): return .fileFailed(failure)
        case let .failure(error): return .failed(error, moved: false)
        }
    }

    /// Saves a change that the file could not save in place as a new file
    /// at `to`, which must not exist. The opened file does not change.
    func saveCopy(_ failure: FileFailure, to: URL) -> FileSaveError? {
        do {
            _ = try failure.file.saveCopy(change: failure.change, to: to.path)
            return nil
        } catch let error as FileSaveError {
            return error
        } catch {
            return .Other(message: error.localizedDescription)
        }
    }
}

// MARK: - Words

extension FileText {
    /// The file's name, for titles.
    static func name(_ failure: FileFailure) -> String {
        D(URL(fileURLWithPath: failure.file.path()).lastPathComponent)
    }

    /// A place that differs, in plain words. `names` gives an object's
    /// name by its id, as the open workspace has it.
    static func place(_ place: DifferencePlace, names: (String) -> String?) -> String {
        func object(_ id: String) -> String { "“" + D(names(id) ?? id) + "”" }
        switch place {
        case let .object(id):
            return LFf("%@ as a whole", object(id))
        case let .field(id, field) where field == "(file)":
            return LFf("%@, the path of its file", object(id))
        case let .field(id, field):
            return LFf("%@, field %@", object(id), ObjectText.field(field))
        case let .note(path):
            return LFf("Note %@", SafeText.line(path))
        case let .section(path, heading) where heading.isEmpty:
            return LFf("Note %@, the text before the first heading", SafeText.line(path))
        case let .section(path, heading):
            return LFf("Note %@, section “%@”", SafeText.line(path), SafeText.line(heading))
        case let .file(path):
            return LFf("File %@", SafeText.line(path))
        }
    }

    /// Which side changed a place, or why it needs a choice. When an older
    /// version was put back, what differs on disk is a saved change that
    /// the older version lacks.
    static func outcome(_ outcome: DifferenceOutcome, restoredOlder: Bool = false) -> String {
        switch outcome {
        case .mine: LF("changed by you")
        case .theirs: restoredOlder ? LF("older on disk: a saved change is missing there") : LF("changed on disk")
        case .both: LF("changed the same way in both")
        case .changedOnBoth: LF("changed differently in both, so it needs your choice")
        case .deletedAndChanged: LF("deleted in one and changed in the other, so it needs your choice")
        case .noBase: LF("differs, and needs your choice")
        }
    }

    /// The comparison of the version you opened, yours and the one on
    /// disk, at most `limit` places.
    static func comparison(_ comparison: FileComparison?, names: (String) -> String?, restoredOlder: Bool = false, limit: Int = 12) -> String {
        guard let comparison else { return LF("The file on disk could not be read, so Leyline could not compare the two versions.") }
        guard !comparison.differences.isEmpty else { return LF("No object or note differs. The change is in the bytes of the file only.") }
        var lines = [comparison.withBase
            ? LF("What differs:")
            : LF("Leyline does not know the version you opened, so every difference needs your choice:")]
        for difference in comparison.differences.prefix(limit) {
            lines.append(place(difference.place, names: names) + ": " + outcome(difference.outcome, restoredOlder: restoredOlder))
        }
        if comparison.differences.count > limit {
            lines.append(LFf("and %lld more", Int64(comparison.differences.count - limit)))
        }
        return lines.joined(separator: "\n")
    }

    /// The notice after Reapply in a form: the fields that changed
    /// differently on disk, with the value there. The form shows the
    /// person's own value.
    static func reappliedFields(_ conflicts: [FileDifference], id: String?, onDisk: (String) -> String?) -> String? {
        guard let id else { return nil }
        let fields: [String] = conflicts.compactMap { difference in
            guard case let .field(other, field) = difference.place, other == id, field != "(file)" else { return nil }
            let label = ObjectText.field(field)
            guard let value = onDisk(field) else { return label }
            return LFf("%@ (on disk: “%@”)", label, SafeText.line(value.isEmpty ? "—" : value))
        }
        guard !fields.isEmpty else { return nil }
        return LFf("Changed differently on disk too: %@. The form shows your value. Check it before you save.", fields.joined(separator: "; "))
    }

    /// The line after Reapply in a note's editor: its sections that changed
    /// differently on disk.
    static func reappliedSections(_ conflicts: [FileDifference], path: String) -> String? {
        let sections: [String] = conflicts.compactMap { difference in
            guard case let .section(other, heading) = difference.place, other == path else { return nil }
            return heading.isEmpty ? LF("the text before the first heading") : "“" + SafeText.line(heading) + "”"
        }
        guard !sections.isEmpty else { return nil }
        return LFf("These sections changed differently on disk too: %@. The editor shows your text; the next Save compares it with the note on disk.", sections.joined(separator: ", "))
    }

    /// Why a save of a file failed, for an error that is not a conflict or
    /// a volume that cannot exchange the file.
    static func saveFailure(_ error: FileSaveError) -> String {
        switch error {
        case let .ReadOnly(reasons), let .WouldBeReadOnly(reasons):
            return LF("The file would open read-only, so Leyline does not save it.") + " " + readOnly(reasons)
        case let .Edit(path, _):
            return LFf("%@ changed in Leyline while this change was checked. Save again.", SafeText.line(path))
        case let .Invalid(problems):
            return LF("The file would not pass its checks after this change, so it was not saved.")
                + (problems.first.map { " " + $0.displayText } ?? "")
        case .Locked:
            return LF("Another copy of Leyline is saving this file now. Save again in a moment.")
        case let .Unsafe(kind):
            return switch kind {
            case .link: LF("The file is a symbolic link. Leyline never saves through links.")
            case .hardLink: LF("The file has more than one hard link, so saving could change another file too.")
            case .readOnlyFile: LF("The file is read-only. If it should be changed, allow writing in its Get Info window in the Finder.")
            case .locked: LF("The file is locked. If it should be changed, unlock it in its Get Info window in the Finder.")
            case .specialFile, .notAFolder: LF("Something other than a file is at its path.")
            }
        case .NoSpace:
            return LF("The disk is full. Free some space and save again.")
        case .ReadBack:
            return LF("The new file did not read back as it was written, so the file was not replaced.")
        case let .Backup(message):
            return LF("Leyline could not keep a backup of the file on this computer, so it did not replace it.") + " " + SafeText.line(message)
        case .StoreInside:
            return LF("The file and Leyline’s folder for backups are one inside the other. A sync tool could copy the backups, or Leyline could remove a change saved among them, so nothing was saved.")
        case .ReadOnlyFolder:
            return LF("The volume or folder that the file is on is read-only, so Leyline cannot replace the file there.")
        case let .TooLarge(size, limit):
            return LFf("The file would be %@ after this change, over the limit of %@ for a .leyline file. Leyline stores the files in it without compression.",
                       ByteCountFormatter.string(fromByteCount: Int64(clamping: size), countStyle: .file),
                       ByteCountFormatter.string(fromByteCount: Int64(clamping: limit), countStyle: .file))
        case let .Other(message):
            return SafeText.line(message)
        case .Conflict, .NoExchange:
            return ""
        }
    }
}

// MARK: - Asking

/// The person's choice after a file could not be saved in place.
enum FileChoice: Equatable {
    /// The change is in a new file; the opened file did not change.
    case copied
    /// Open the file as it is on disk, and put the change back for the
    /// person to check and save. `conflicts` are the places that changed
    /// differently on both sides, which the form or editor names.
    case reapply(conflicts: [FileDifference])
    /// Open the file as it is on disk and drop the change.
    case reload
    /// Nothing changed; the change is still there.
    case keepEditing
    /// The change was saved after all, in a rare race; another version was
    /// kept in a file.
    case written
}

/// The alerts after a save of a `.leyline` file failed, and Save a Copy.
@MainActor
enum FileSaveFlow {
    #if DEBUG
    /// The Debug bridge and the tests choose where a copy goes instead of
    /// the save panel.
    static var nextCopy: URL?
    #endif

    /// Says what happened and asks what to do with the change.
    static func resolve(_ failure: FileFailure, in workspace: LoadedWorkspace, window: NSWindow?) async -> FileChoice {
        DebugBridge.log("file not saved error=\(failure.error)")
        switch failure.error {
        case .NoExchange:
            return await noExchange(failure, in: workspace, window: window)
        case let .Conflict(conflict):
            return await self.conflict(conflict, failure, in: workspace, window: window)
        case .ReadOnlyFolder, .Unsafe(.readOnlyFile), .Unsafe(.locked), .Unsafe(.link), .Unsafe(.hardLink):
            return await cannotReplace(failure, in: workspace, window: window)
        default:
            await tell(LFf("“%@” was not saved", FileText.name(failure)),
                       FileText.saveFailure(failure.error) + "\n\n" + LF("Your change is still here."), window: window)
            return .keepEditing
        }
    }

    /// The volume cannot replace the file in one step (ADR 0015, Saving).
    private static func noExchange(_ failure: FileFailure, in workspace: LoadedWorkspace, window: NSWindow?) async -> FileChoice {
        let alert = NSAlert()
        alert.messageText = LFf("“%@” cannot be replaced on this volume", FileText.name(failure))
        alert.informativeText = LFf("The volume it is on (%@) cannot replace a file in one step, so Leyline does not overwrite the file. Nothing was changed. Save your change as a copy in a new file; the file you opened stays as it is.", SafeText.line(workspace.volume?.fileSystem ?? "?"))
        alert.addButton(withTitle: LF("Save a Copy…"))
        let keep = alert.addButton(withTitle: LF("Keep Editing"))
        keep.keyEquivalent = "\u{1b}"
        guard Alerts.index(await Alerts.run(alert, in: window)) == 0 else { return .keepEditing }
        return await saveCopy(failure, in: workspace, window: window) ? .copied : .keepEditing
    }

    /// The file cannot be written where it is: read-only, locked, a link,
    /// or on a read-only volume. The change is already checked, so it can
    /// go into a copy.
    private static func cannotReplace(_ failure: FileFailure, in workspace: LoadedWorkspace, window: NSWindow?) async -> FileChoice {
        let alert = NSAlert()
        alert.messageText = LFf("“%@” was not saved", FileText.name(failure))
        alert.informativeText = FileText.saveFailure(failure.error) + "\n\n"
            + LF("Nothing was changed. Save your change as a copy in a new file; the file you opened stays as it is.")
        alert.addButton(withTitle: LF("Save a Copy…"))
        let keep = alert.addButton(withTitle: LF("Keep Editing"))
        keep.keyEquivalent = "\u{1b}"
        guard Alerts.index(await Alerts.run(alert, in: window)) == 0 else { return .keepEditing }
        return await saveCopy(failure, in: workspace, window: window) ? .copied : .keepEditing
    }

    /// The file on disk is not the version that was opened. Nothing was
    /// overwritten, unless `written`.
    private static func conflict(_ conflict: FileConflict, _ failure: FileFailure, in workspace: LoadedWorkspace, window: NSWindow?) async -> FileChoice {
        let name = FileText.name(failure)
        DebugBridge.log("file conflict kind=\(conflict.kind) restoredOlder=\(conflict.restoredOlder) written=\(conflict.written) differences=\(conflict.comparison?.differences.count ?? -1)")
        let kept = conflict.keptFile.map { "\n\n" + LFf("The other version was kept in %@.", SafeText.line($0)) } ?? ""
        if conflict.written {
            await tell(LFf("“%@” was saved, but changed on disk at the same time", name),
                       LF("Your change was saved. Another program changed the file at the same moment, and Leyline could not put its version back.") + kept,
                       window: window)
            return .written
        }
        if failure.change.removes() {
            return await removalConflict(conflict, failure, window: window)
        }
        let comparison = FileText.comparison(conflict.comparison, names: names(in: workspace), restoredOlder: conflict.restoredOlder)
        let alert = NSAlert()
        if conflict.restoredOlder || conflict.kind == .removed {
            if conflict.restoredOlder {
                alert.messageText = LFf("An older version of “%@” is on disk", name)
                alert.informativeText = LF("The file on disk is a version that Leyline had open before a later save. A sync tool or a person probably put it back. Nothing was overwritten. Reloading it or reapplying your change would undo work that was already saved, so save your version as a copy and compare the two files.")
                    + "\n\n" + comparison + kept
            } else {
                alert.messageText = LFf("“%@” is no longer on disk", name)
                alert.informativeText = LF("No file is at its path now: it was moved, renamed or removed. Nothing was saved. Save your version as a copy.") + kept
            }
            alert.addButton(withTitle: LF("Save a Copy…"))
            let keep = alert.addButton(withTitle: LF("Keep Editing"))
            keep.keyEquivalent = "\u{1b}"
            guard Alerts.index(await Alerts.run(alert, in: window)) == 0 else { return .keepEditing }
            return await saveCopy(failure, in: workspace, window: window) ? .copied : .keepEditing
        }
        alert.messageText = LFf("“%@” changed on disk", name)
        alert.informativeText = LF("Another program, a sync tool or another computer changed the file after you opened it. Nothing was saved and nothing was overwritten.")
            + "\n\n" + comparison + kept
        // Return must not choose for the person when a difference needs
        // their choice: no default button (HIG, Alerts: "to make people
        // read rather than press Return, avoid any default").
        let needsChoice = conflict.comparison?.needsChoice ?? false
        if Self.goneOnDisk(failure.change, in: conflict.comparison) {
            // What is being edited is no longer in the file on disk: there
            // is nothing to put the change back on, so no Reapply. The
            // change stays, as in a folder.
            alert.informativeText += "\n\n" + (failure.change.id() != nil
                ? LF("What you are editing was removed from the file on disk, so your changes cannot be put back on it. Your changes are still in the form.")
                : LF("This note was removed from the file on disk, so your text cannot be put back on it. Your text is still in the editor."))
            let copy = alert.addButton(withTitle: LF("Save a Copy…"))
            if needsChoice { copy.keyEquivalent = "" }
            let reload = alert.addButton(withTitle: LF("Reload and Discard My Changes"))
            reload.hasDestructiveAction = true
            let keep = alert.addButton(withTitle: LF("Keep Editing"))
            keep.keyEquivalent = "\u{1b}"
            DebugBridge.log("file conflict gone on disk path=\(failure.change.path().debugDescription)")
            switch Alerts.index(await Alerts.run(alert, in: window)) {
            case 0: return await saveCopy(failure, in: workspace, window: window) ? .copied : .keepEditing
            case 1: return .reload
            default: return .keepEditing
            }
        }
        // Four buttons, one more than the HIG's three: the brief asks for
        // reapplying, a copy and reloading, and the destructive Reload needs
        // a cancel (Keep Editing, Escape) next to it (HIG, Alerts).
        let reapply = alert.addButton(withTitle: LF("Reapply My Changes"))
        if needsChoice { reapply.keyEquivalent = "" }
        alert.addButton(withTitle: LF("Save a Copy…"))
        let reload = alert.addButton(withTitle: LF("Reload and Discard My Changes"))
        reload.hasDestructiveAction = true
        let keep = alert.addButton(withTitle: LF("Keep Editing"))
        keep.keyEquivalent = "\u{1b}"
        switch Alerts.index(await Alerts.run(alert, in: window)) {
        case 0: return .reapply(conflicts: (conflict.comparison?.differences ?? []).filter { $0.outcome == .changedOnBoth })
        case 1: return await saveCopy(failure, in: workspace, window: window) ? .copied : .keepEditing
        case 2: return .reload
        default: return .keepEditing
        }
    }

    /// Whether the object or note that `change` saves was removed in the
    /// file on disk while it was changed here.
    static func goneOnDisk(_ change: PendingChange, in comparison: FileComparison?) -> Bool {
        guard let comparison, !change.removes() else { return false }
        let id = change.id(), path = change.path()
        return comparison.differences.contains { difference in
            guard difference.outcome == .deletedAndChanged else { return false }
            switch difference.place {
            case let .object(other): return other == id
            case let .note(other): return id == nil && other == path
            default: return false
            }
        }
    }

    /// Delete Note… found the file changed on disk. Nothing was deleted.
    /// Reapplying or a copy without the note would not fit a deletion: the
    /// person reloads and chooses Delete Note… again on the note as it is.
    private static func removalConflict(_ conflict: FileConflict, _ failure: FileFailure, window: NSWindow?) async -> FileChoice {
        let name = FileText.name(failure)
        DebugBridge.log("file conflict on delete path=\(failure.change.path().debugDescription)")
        let alert = NSAlert()
        alert.messageText = LF("The note was not deleted")
        if conflict.restoredOlder || conflict.kind == .removed {
            alert.informativeText = (conflict.restoredOlder
                ? LFf("An older version of “%@” is on disk. A sync tool or a person probably put it back. Nothing was deleted or overwritten.", name)
                : LFf("“%@” is no longer on disk: it was moved, renamed or removed. Nothing was deleted.", name))
            alert.addButton(withTitle: LF("OK"))
            _ = await Alerts.run(alert, in: window)
            return .keepEditing
        }
        alert.informativeText = LFf("“%@” changed on disk after you opened it, so nothing was deleted. Reload the file to see the note as it is now, then delete it again if you still want to.", name)
        alert.addButton(withTitle: LF("Reload"))
        let cancel = alert.addButton(withTitle: LF("Cancel"))
        cancel.keyEquivalent = "\u{1b}"
        return Alerts.index(await Alerts.run(alert, in: window)) == 0 ? .reload : .keepEditing
    }

    /// Asks where the copy goes, saves it there, and offers to open it.
    /// A place where a file already is gets asked for again. Returns
    /// whether the copy was saved.
    static func saveCopy(_ failure: FileFailure, in workspace: LoadedWorkspace, window: NSWindow?) async -> Bool {
        await saveCopy(of: failure.file, whole: false, in: workspace, window: window) { target in
            await NoteWrites.shared.saveCopy(failure, to: target)
        }
    }

    /// Saves the file as it is, as a new file: for a backup opened from
    /// the store, which opens read-only.
    static func saveWholeCopy(_ file: OpenFile, in workspace: LoadedWorkspace, window: NSWindow?) async -> Bool {
        await saveCopy(of: file, whole: true, in: workspace, window: window) { target in
            await Task.detached(priority: .userInitiated) { () -> FileSaveError? in
                do {
                    _ = try file.saveWholeCopy(to: target.path)
                    return nil
                } catch let error as FileSaveError {
                    return error
                } catch {
                    return .Other(message: error.localizedDescription)
                }
            }.value
        }
    }

    private static func saveCopy(of file: OpenFile, whole: Bool, in workspace: LoadedWorkspace, window: NSWindow?,
                                 save: (URL) async -> FileSaveError?) async -> Bool {
        let original = URL(fileURLWithPath: file.path())
        while true {
            guard let target = await chooseCopy(of: original, whole: whole, window: window) else { return false }
            if let error = await save(target) {
                DebugBridge.log("file copy not saved error=\(error)")
                if case .Edit(_, .exists) = error {
                    await tell(LFf("“%@” is already there", D(target.lastPathComponent)),
                               LF("Leyline never replaces a file with a copy. Choose another name."), window: window)
                    continue
                }
                await tell(LF("The copy was not saved"), FileText.saveFailure(error) + (whole ? "" : "\n\n" + LF("Your change is still here.")), window: window)
                return false
            }
            DebugBridge.log("file copy saved path=\(target.path.debugDescription)")
            let alert = NSAlert()
            alert.messageText = LF("A copy was saved")
            var info = whole
                ? LFf("The file is copied to “%@”. Open the copy to change it.", D(target.lastPathComponent))
                : LFf("Your change is in “%@”. The file you opened did not change.", D(target.lastPathComponent))
            if workspace.copyOnly, target.deletingLastPathComponent().path == original.deletingLastPathComponent().path {
                info += " " + LF("The copy is on the same volume, so it too can only be saved as a copy.")
            }
            alert.informativeText = info
            alert.addButton(withTitle: LF("Open the Copy"))
            alert.addButton(withTitle: LF("OK"))
            if Alerts.index(await Alerts.run(alert, in: window)) == 0, let delegate = NSApp.delegate as? AppDelegate {
                // The copy has the id of the file that is open: the person asked
                // for it, so it is not refused as a second copy.
                await delegate.open(target, refusingSecondCopy: false)
            }
            return true
        }
    }

    /// The save panel for a copy, next to the file, with "copy" in its name.
    private static func chooseCopy(of original: URL, whole: Bool, window: NSWindow?) async -> URL? {
        #if DEBUG
        if let next = nextCopy {
            nextCopy = nil
            return next
        }
        // The GUI loop names the copy at launch, as the panel is not driven.
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--file-copy-to"), i + 1 < args.count {
            return URL(fileURLWithPath: args[i + 1])
        }
        if Alerts.answer != nil { return nil }
        #endif
        let panel = NSSavePanel()
        // A backup's folder is the store, where a copy is refused: start in
        // Documents instead.
        panel.directoryURL = whole
            ? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            : original.deletingLastPathComponent()
        panel.nameFieldStringValue = (whole ? LF("Recovered from a backup") : LFf("%@ copy", original.deletingPathExtension().lastPathComponent))
            + "." + FilePlace.fileExtension
        panel.allowedContentTypes = [FilePlace.contentType]
        panel.canCreateDirectories = true
        panel.prompt = LF("Save a Copy")
        panel.message = whole
            ? LF("The file is saved as a new file, which you can open and change.")
            : LF("Your change is saved in a new file. The file you opened stays as it is.")
        let response: NSApplication.ModalResponse = if let window { await panel.beginSheetModal(for: window) } else { panel.runModal() }
        return response == .OK ? panel.url : nil
    }

    /// The names of the objects of the open workspace, by id.
    private static func names(in workspace: LoadedWorkspace) -> (String) -> String? {
        var names: [String: String] = [:]
        for space in workspace.tree.spaces {
            if let id = space.id { names[id] = space.name }
            for location in space.locations {
                if let id = location.id { names[id] = location.name }
                for resource in location.resources { if let id = resource.id { names[id] = resource.name } }
            }
            for resource in space.resources { if let id = resource.id { names[id] = resource.name } }
        }
        return { names[$0] }
    }

    /// An alert with only OK.
    static func tell(_ title: String, _ info: String, window: NSWindow?) async {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = info
        alert.addButton(withTitle: LF("OK"))
        _ = await Alerts.run(alert, in: window)
    }
}
