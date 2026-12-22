import AppKit
import LeylineFFI
import LeylineKit

// MARK: - Where drafts are kept

/// The folder of drafts: local state on this computer, outside every
/// workspace (ADR 0013, ADR 0018). It is the app's folder in
/// `~/Library/Application Support`, which neither git nor a sync tool of a
/// workspace picks up, and it is left out of backups. The core refuses it
/// if it is inside the workspace. A Debug build takes `--drafts <folder>`,
/// so a test keeps its drafts apart.
enum DraftPlace {
    static let folder: DraftFolder? = {
        guard let url = location else { return nil }
        do {
            let folder = try openDrafts(path: url.path)
            var excluded = url
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? excluded.setResourceValues(values)
            return folder
        } catch {
            return nil
        }
    }()

    static var location: URL? {
        #if DEBUG
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--drafts"), i + 1 < args.count {
            return URL(fileURLWithPath: args[i + 1], isDirectory: true)
        }
        // The Swift tests keep their drafts in a folder of their own.
        if let folder = ProcessInfo.processInfo.environment["LEYLINE_TEST_DRAFTS"] {
            return URL(fileURLWithPath: folder, isDirectory: true)
        }
        #endif
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let name = Bundle.main.bundleIdentifier ?? "Leyline"
        return support.appendingPathComponent(name, isDirectory: true).appendingPathComponent("Drafts", isDirectory: true)
    }

    /// The drafts of a workspace, or `nil` if drafts cannot be kept for it.
    nonisolated static func drafts(for core: OpenWorkspace) -> NoteDrafts? {
        guard let folder else { return nil }
        return try? core.drafts(drafts: folder)
    }
}

// MARK: - Writing drafts off the main thread

/// The generation of draft removals in this session. It only grows, so a
/// removal never blocks the drafts that are asked for after it: a request
/// carries the generation at the time it was made, plus one, and a removal
/// takes the next generation.
@MainActor
enum DraftGeneration {
    private(set) static var current = 0

    /// A generation for a removal: every request made before it is older,
    /// every request made after it is newer.
    static func nextRemoval() -> Int {
        current += 2
        return current
    }
}

/// Keeps and removes drafts one at a time, off the main thread. A draft that
/// was removed (after Save, Cancel or Don't Save) is never written again by
/// a save that was asked for earlier: each request carries a generation
/// from `DraftGeneration`.
actor DraftWrites {
    static let shared = DraftWrites()

    /// The generation of the last removal, by drafts object and note. The
    /// object's identity is only a key: a drafts object that is gone, whose
    /// address is used again, finds an older generation here, which blocks
    /// nothing newer.
    private var removed: [String: Int] = [:]

    private func key(_ drafts: NoteDrafts, _ note: String) -> String {
        "\(ObjectIdentifier(drafts).hashValue)\u{0}\(note)"
    }

    /// Keeps `text` as the draft of `note`, unless a removal with a newer
    /// generation came first. Returns whether it was kept.
    func save(_ drafts: NoteDrafts, note: String, base: String?, text: String, generation: Int) -> Bool {
        if let last = removed[key(drafts, note)], last >= generation { return false }
        do {
            try drafts.save(note: note, baseVersion: base, text: text)
            return true
        } catch {
            return false
        }
    }

    func remove(_ drafts: NoteDrafts, note: String, generation: Int) {
        removed[key(drafts, note)] = max(removed[key(drafts, note)] ?? 0, generation)
        try? drafts.remove(note: note)
    }

    func list(_ drafts: NoteDrafts) -> [NoteDraft] { drafts.list() }
}

// MARK: - Moving a note to the Trash

/// What a move to the Trash gave.
enum NoteTrashResult: Sendable {
    /// The note is in the Trash, at `landed`.
    case trashed(read: ReadWorkspace, landed: String)
    /// The core refused before the move (`moved` is false), or found a
    /// problem after it (`moved` is true).
    case failed(NoteWriteError, moved: Bool)
    /// The system could not move the file to the Trash; nothing changed.
    case notMoved(String)
    /// The note was removed from a `.leyline` file for good.
    case removed(read: ReadWorkspace)
    /// A `.leyline` file could not be saved in place.
    case fileFailed(FileFailure)
}

extension NoteWrites {
    /// Moves a note to the Trash between the core's two checks (core
    /// README, "Moving a note to the Trash"): the core checks the note, the
    /// system moves exactly the file the core named, and the core checks
    /// what landed in the Trash. A note that changed in between is put back
    /// or left in the Trash, and the result says so.
    func trash(_ core: OpenWorkspace, path: String, version: String) -> NoteTrashResult {
        // A file has no Trash: the note is removed from it for good, after
        // the person confirmed that.
        if let file = core.file() { return removeNote(in: file, path: path, version: version) }
        let target: TrashTarget
        do {
            target = try core.checkForTrash(path: path, baseVersion: version)
        } catch let error as NoteWriteError {
            return .failed(error, moved: false)
        } catch {
            return .failed(.Other(message: error.localizedDescription), moved: false)
        }
        var landed: NSURL?
        do {
            try FileManager.default.trashItem(at: URL(fileURLWithPath: target.location()), resultingItemURL: &landed)
        } catch {
            return .notMoved(error.localizedDescription)
        }
        do {
            let after = try core.afterTrash(target: target)
            // The core checked the file it kept open; where the system says
            // it went is only for the log.
            return .trashed(read: ReadWorkspace(after), landed: (landed as URL?)?.path ?? "")
        } catch let error as NoteWriteError {
            return .failed(error, moved: true)
        } catch {
            return .failed(.Other(message: error.localizedDescription), moved: true)
        }
    }
}

// MARK: - Words

extension NoteText {
    /// An unfinished operation in words. A merge is Leyline's own, so it has
    /// no git word and the banner offers to finish it. The others were
    /// started in another tool: their names are git's commands, which are
    /// not translated.
    static func gitOperation(_ operation: GitOperationKind) -> String {
        if operation == .merge { return LN("Changes are waiting to be combined. Notes are not saved until then.") }
        let name = switch operation {
        case .merge: "merge"
        case .rebase: "rebase"
        case .cherryPick: "cherry-pick"
        case .revert: "revert"
        }
        return LNf("A git %@ is in progress in this workspace’s repository. Notes are not saved until it is finished or aborted with git.", name)
    }

    /// The warning at a note with conflict copies: the copies' file names.
    static func conflictCopies(_ copies: [String]) -> String {
        let names = copies.map { (copy: String) -> String in
            let name = copy.split(separator: "/").last.map(String.init) ?? copy
            return "“" + SafeText.line(name) + "”"
        }
        return LNf("A sync tool made a conflict copy of this note: %@. Compare them, keep what you need in this note, then remove the copy. Leyline never merges or deletes it.", names.joined(separator: ", "))
    }

    /// The line above a note with recovered text. A draft without a base
    /// version was kept after its note was removed.
    static func recovered(_ saved: UInt64, withoutBase: Bool = false) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(saved))
        let formatter = DateFormatter()
        formatter.locale = L10n.locale
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        if withoutBase {
            return LNf("A draft from %@ was recovered: text that was not saved after this note was removed. A note with this name is here now, so Save asks before it replaces anything. Cancel discards the draft.", formatter.string(from: date))
        }
        return LNf("A draft from %@ was recovered: text of this note that was not saved. Save it, or Cancel to discard it.", formatter.string(from: date))
    }

    /// Why a move to the Trash did not happen, or what happened instead.
    /// `moved` says whether the system had moved a file when the core found
    /// the problem.
    static func trashFailure(_ error: NoteWriteError, title noteTitle: String, moved: Bool) -> (title: String, info: String) {
        switch error {
        case .Conflict(.changed, _, _, _, _, _) where moved:
            return (LNf("“%@” changed on disk", noteTitle),
                    LN("Another person or program changed this note while it was being moved to the Trash. It was put back in its place, with their change. Nothing was deleted."))
        case .Conflict(.changed, _, _, _, _, _):
            return (LNf("“%@” changed on disk", noteTitle),
                    LN("Another person or program changed this note after you opened it. Nothing was moved to the Trash. Look at the note as it is now before you move it again."))
        case .Conflict(.removed, _, _, _, _, _):
            return (LNf("“%@” was removed on disk", noteTitle),
                    LN("Another person or program removed or moved this note. Nothing was moved to the Trash."))
        case .Conflict:
            return (LNf("“%@” changed on disk", noteTitle), LN("Nothing was moved to the Trash."))
        case .LeftInTrash:
            return (LNf("Check the Trash for “%@”", noteTitle),
                    LN("The file that was moved to the Trash is not the version of the note you saw: another person or program changed or replaced it at the same moment, and it could not be put back. It was left in the Trash, so nothing was deleted. Compare it with the workspace and put it back from the Trash in the Finder if you need it."))
        case let .NotTrashed(now):
            let info = now.map { LNf("Another person or program renamed this note to “%@” at the same moment, so it is still in the workspace.", D($0)) }
                ?? LN("Another person or program renamed this note at the same moment, so it is still in the workspace.")
            return (LNf("“%@” was not moved to the Trash", noteTitle),
                    info + " " + LN("Another file may have been moved to the Trash in its place: look in the Trash in the Finder, and put it back if you need it."))
        default:
            return (LN("The note was not moved to the Trash"), reason(error))
        }
    }
}
