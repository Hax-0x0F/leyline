import AppKit
import LeylineFFI
import LeylineKit
import UniformTypeIdentifiers

// `.leyline` files (ADR 0015): opening a file, what Leyline says about it,
// and the notices shown once it is open. The core reads, checks and saves
// the file; the shell asks and reports
// ([core: saving `.leyline` files](../../../../core/docs/single-file.md)).

/// Text about `.leyline` files. These strings live in their own catalogue,
/// Resources/SingleFile.xcstrings (table "SingleFile").
func LF(_ key: String) -> String {
    L10n.bundle.localizedString(forKey: key, value: nil, table: "SingleFile")
}

/// A formatted string from the SingleFile catalogue.
func LFf(_ key: String, _ args: CVarArg...) -> String {
    String(format: LF(key), locale: L10n.locale, arguments: args)
}

// MARK: - Where things are

/// Where a `.leyline` file's bases and backups are kept on this computer,
/// and how many backups. Local state, never workspace data (ADR 0013).
enum FilePlace {
    static let fileExtension = "leyline"

    /// The type of a `.leyline` file, for the open and save panels. The
    /// app's Info.plist exports it; without that, the extension alone.
    static var contentType: UTType {
        UTType(filenameExtension: fileExtension, conformingTo: .data) ?? .data
    }

    /// Whether a path names a `.leyline` file rather than a workspace
    /// folder: anything that is not a folder, or a path that is gone and
    /// ends in `.leyline`.
    nonisolated static func isFile(_ url: URL) -> Bool {
        var folder: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &folder) { return !folder.boolValue }
        return url.pathExtension.lowercased() == fileExtension
    }

    /// The store of bases and backups. The core refuses a store in the
    /// file's folder or above it, and makes it readable only by the user.
    nonisolated static var store: URL? {
        #if DEBUG
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--file-store"), i + 1 < args.count {
            return URL(fileURLWithPath: args[i + 1], isDirectory: true)
        }
        // The Swift tests keep their store in a folder of their own.
        if let folder = ProcessInfo.processInfo.environment["LEYLINE_TEST_FILE_STORE"] {
            return URL(fileURLWithPath: folder, isDirectory: true)
        }
        #endif
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let name = Bundle.main.bundleIdentifier ?? "Leyline"
        return support.appendingPathComponent(name, isDirectory: true).appendingPathComponent("Files", isDirectory: true)
    }

    static let backupsKey = "FileBackups"
    /// The core's default (`DEFAULT_BACKUPS`).
    static let defaultBackups = 5
    static let backupRange = 1...50

    /// How many backups of each file are kept, a local setting.
    nonisolated static var backups: Int {
        get {
            let stored = LocalDefaults.store.object(forKey: backupsKey) as? Int ?? defaultBackups
            return min(max(stored, backupRange.lowerBound), backupRange.upperBound)
        }
        set { LocalDefaults.store.set(min(max(newValue, backupRange.lowerBound), backupRange.upperBound), forKey: backupsKey) }
    }

    /// Whether a recent path names a `.leyline` file, by its extension
    /// alone: menus ask while they open, on the main thread, where a path on
    /// a network share that cannot be reached would block (`isFile` reads
    /// the disk).
    nonisolated static func looksLikeFile(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == fileExtension
    }

    /// The paths whose volume notice was shown, with the volume it named.
    private static let noticesKey = "FileVolumeNotices"

    /// Whether the volume notice for this path and volume is still to be
    /// shown, and marks it as shown.
    static func takeVolumeNotice(path: String, volume: FileVolume) -> Bool {
        let entry = "\(volume.kind)-\(volume.exchange):\(path)"
        var shown = LocalDefaults.store.stringArray(forKey: noticesKey) ?? []
        guard !shown.contains(entry) else { return false }
        shown.append(entry)
        LocalDefaults.store.set(Array(shown.suffix(200)), forKey: noticesKey)
        return true
    }
}

// MARK: - Opening

/// A `.leyline` file read off the main thread: its workspace, its volume
/// and what a save that did not finish left next to it.
struct ReadFile: Sendable {
    let read: ReadWorkspace
    let volume: FileVolume
    let leftovers: [FileLeftover]

    /// Opens the file at `path` with the core, which keeps its base in the
    /// store and cleans up after a save that did not finish. Reads files:
    /// off the main thread only.
    nonisolated static func open(_ url: URL) -> Result<ReadFile, OpenFailure> {
        guard let store = FilePlace.store else {
            return .failure(OpenFailure(url: url, message: LF("Leyline has no folder on this computer for the backups of .leyline files, so it cannot open one.")))
        }
        do {
            let file = try openFile(path: url.path, storePath: store.path, backups: UInt32(FilePlace.backups), limits: defaultLimits())
            return .success(ReadFile(read: ReadWorkspace(file.workspace()), volume: file.volume(), leftovers: file.leftovers()))
        } catch let error as FileOpenError {
            return .failure(OpenFailure(url: url, message: FileText.openFailure(error)))
        } catch {
            return .failure(OpenFailure(url: url, message: error.localizedDescription))
        }
    }
}

// MARK: - Words

/// What the shell says about `.leyline` files. The core decides; this only
/// puts it in words.
enum FileText {
    /// The problem code of a file encrypted with age (ADR 0024).
    static let ageEncrypted = "archive-age-encrypted"

    /// Why a file did not open.
    static func openFailure(_ error: FileOpenError) -> String {
        switch error {
        case let .Refused(problems):
            guard let problem = problems.first else { return LF("The file was refused. Nothing in it was opened.") }
            if problem.code == ageEncrypted {
                // ADR 0024's words for a format this version cannot read.
                return LF("This file uses encryption that this version of Leyline cannot read. Update Leyline.")
            }
            // What is wrong inside a refused file stays in English (the
            // core's `untranslated` text); the lead and the fix are in the
            // interface language. The code is left out: the report has it.
            let lead = LF("The file was refused, and nothing in it was opened.")
            let fix = problem.displayFix
            if problem.text.id == ProblemWords.untranslated, L10n.language != "en" {
                return lead + " " + fix + " " + Lf("Details in English: %@", problem.displayText)
            }
            return LF("The file was refused, and nothing in it was opened:") + " " + problem.displayText + " " + fix
        case let .Store(message):
            return LF("Leyline could not open its folder for the backups of .leyline files on this computer.") + " " + SafeText.line(message)
        case let .Other(message):
            return SafeText.line(message)
        }
    }

    /// Why a file opens read-only, one sentence per reason.
    static func readOnly(_ reasons: [ReadOnlyReason]) -> String {
        var parts: [String] = []
        if reasons.contains(.newerSchema) {
            parts.append(LF("Some files in it have a newer schema or fields that this version of Leyline does not know."))
        }
        if reasons.contains(.notRead) {
            parts.append(LF("It holds files that this version of Leyline does not read. Saving rewrites the whole file and would lose them."))
        }
        if reasons.contains(.refused) {
            parts.append(LF("Part of it was refused when it was checked."))
        }
        if reasons.contains(.inStore) {
            parts.append(LF("It is in Leyline’s folder of backups on this computer, where older backups are removed as new ones are made. Save a copy elsewhere, close this one and open the copy to change it."))
        }
        return parts.joined(separator: " ")
    }

    /// Who gets a change saved in a file (ADR 0018, for a file).
    static var audience: String {
        LF("Anyone with a copy of the file, or access to its folder, gets it after you save.")
    }

    /// The volume, said once for a network share or a synced folder, and
    /// whenever only a copy can be saved.
    static func volumeTitle(_ volume: FileVolume, name: String) -> String? {
        switch volume.kind {
        case .network: LFf("“%@” is on a network share", name)
        case .synced: LFf("“%@” is in a synced folder", name)
        case .local, .unknown: volume.exchange == .no ? LFf("“%@” can only be saved as a copy", name) : nil
        }
    }

    static func volumeInfo(_ volume: FileVolume) -> String {
        var parts: [String] = []
        switch volume.kind {
        case .network:
            parts.append(LF("Saving a .leyline file on a network share is not tested. Another computer may not see that the file is being saved, so a conflict is possible, and a change can be lost."))
        case .synced:
            parts.append(LF("Saving a .leyline file in a synced folder is not tested. A sync tool can put an older version back or make its own copy, so a conflict is possible, and a change can be lost."))
        case .local, .unknown:
            break
        }
        if volume.exchange == .no {
            parts.append(LFf("This volume (%@) cannot replace a file in one step, so Leyline never overwrites the file here. Each save offers to save a copy instead.", SafeText.line(volume.fileSystem)))
        }
        if volume.kind != .local, volume.kind != .unknown {
            parts.append(LF("Leyline compares every change made elsewhere and never overwrites a conflict it finds. When others use the same data, a git workspace is safer."))
        }
        return parts.joined(separator: "\n\n")
    }

    /// The line in a note's or object's bar for a file where only a copy
    /// can be saved.
    static var copyOnly: String { LF("Only a copy can be saved on this volume.") }

    /// The line in a note's or object's bar for a file that a save cannot
    /// replace, found when it opened.
    static func blocked(_ block: WriteBlock) -> String {
        switch block {
        case .readOnlyFolder: LF("Its volume or folder is read-only, so only a copy can be saved.")
        case .unsafe(.readOnlyFile): LF("The file is read-only, so only a copy can be saved.")
        case .unsafe(.locked): LF("The file is locked, so only a copy can be saved.")
        case .unsafe(.link): LF("The file is a symbolic link, so only a copy can be saved.")
        case .unsafe(.hardLink): LF("The file has more than one hard link, so only a copy can be saved.")
        case .unsafe: LF("Something other than a file is at its path, so it cannot be saved.")
        }
    }

    /// The line above a note, space or resource in a file: the file and the
    /// path in it. Who gets a change is its help; a file where only a copy
    /// can be saved says so as a second line.
    @MainActor
    static func place(path: String, in workspace: LoadedWorkspace) -> PlaceLine {
        let notice: String? = if let block = workspace.volume?.blocked { blocked(block) } else if workspace.copyOnly { copyOnly } else { nil }
        return PlaceLine(line: Lf("File: %@", D(workspace.url.lastPathComponent) + " › " + SafeText.line(path)),
                         notice: notice, help: audience)
    }
}

// MARK: - Backups

/// File › Show Backups in Finder: the backups that Leyline keeps of an open
/// `.leyline` file on this computer, which hold a deleted note until newer
/// saves replace them. A backup opens read-only, with Save a Copy.
@MainActor
enum FileBackupsCommand {
    static func show(_ workspace: LoadedWorkspace, window: NSWindow?) async {
        guard let file = workspace.file else { return }
        let backups = await Task.detached(priority: .userInitiated) { file.backups() }.value
        DebugBridge.log("file backups shown count=\(backups.backups.count)")
        guard !backups.backups.isEmpty else {
            let alert = NSAlert()
            alert.messageText = LFf("No backups of “%@” yet", D(workspace.url.lastPathComponent))
            alert.informativeText = LFf("Leyline keeps a backup of the file each time it saves it, on this computer only. Settings › Files sets how many are kept (now %lld).", Int64(FilePlace.backups))
            alert.addButton(withTitle: LF("OK"))
            _ = await Alerts.run(alert, in: window)
            return
        }
        AppActivation.revealInFinder(backups.backups.map { URL(fileURLWithPath: $0) })
    }
}

// MARK: - Notices after opening

/// What Leyline says once a `.leyline` file is open: that it opens
/// read-only and why, its volume once for each path, and files that a save
/// which did not finish left with a version that is nowhere else.
@MainActor
enum FileNotices {
    /// The open workspaces that were told about already: opening a file
    /// that is open (Open Recent, a drop) only shows it.
    private static var told: Set<UUID> = []

    static func afterOpen(_ workspace: LoadedWorkspace, window: NSWindow?) async {
        guard workspace.isFile, !told.contains(workspace.id) else { return }
        told.insert(workspace.id)
        let name = workspace.url.lastPathComponent
        if case let .readOnly(reasons) = workspace.writing.refusal {
            DebugBridge.log("file read-only reasons=\(reasons)")
            let alert = NSAlert()
            alert.messageText = LFf("“%@” opens read-only", D(name))
            alert.informativeText = FileText.readOnly(reasons) + "\n\n" + LF("You can read it, but Leyline does not change or save it.")
            // A backup opened from the store: the way out is a copy.
            let inStore = reasons.contains(.inStore)
            if inStore { alert.addButton(withTitle: LF("Save a Copy…")) }
            let ok = alert.addButton(withTitle: LF("OK"))
            if inStore { ok.keyEquivalent = "\u{1b}" }
            if Alerts.index(await Alerts.run(alert, in: window)) == 0, inStore, let file = workspace.file {
                _ = await FileSaveFlow.saveWholeCopy(file, in: workspace, window: window)
            }
        }
        if let volume = workspace.volume, let title = FileText.volumeTitle(volume, name: D(name)),
           workspace.writing.refusal == nil,
           FilePlace.takeVolumeNotice(path: workspace.url.path, volume: volume) {
            DebugBridge.log("file volume kind=\(volume.kind) fs=\(volume.fileSystem) exchange=\(volume.exchange)")
            let alert = NSAlert()
            alert.messageText = title
            alert.informativeText = FileText.volumeInfo(volume)
            alert.addButton(withTitle: LF("OK"))
            _ = await Alerts.run(alert, in: window)
        }
        let kept = workspace.leftovers.filter { !$0.removed }
        for leftover in workspace.leftovers where leftover.removed {
            DebugBridge.log("file leftover removed path=\(leftover.path.debugDescription)")
        }
        guard !kept.isEmpty else { return }
        DebugBridge.log("file leftovers kept count=\(kept.count)")
        let alert = NSAlert()
        alert.messageText = LFf("A save of “%@” did not finish", D(name))
        let names = kept.prefix(8).map { "“" + D(URL(fileURLWithPath: $0.path).lastPathComponent) + "”" }
        alert.informativeText = LFf("Leyline found files next to it that a save left: %@. They hold a version that is nowhere else, so Leyline did not delete them. To see what is in one, open a copy of it with a name that ends in .leyline.", names.joined(separator: ", "))
            + " " + LF("Their names start with a dot, so the Finder hides them: press Command-Shift-Period in its window to show them.")
        alert.addButton(withTitle: LF("Show in Finder"))
        alert.addButton(withTitle: LF("OK"))
        if Alerts.index(await Alerts.run(alert, in: window)) == 0 {
            AppActivation.revealInFinder(kept.map { URL(fileURLWithPath: $0.path) })
        }
    }
}
