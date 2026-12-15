import AppKit
import LeylineFFI

/// A workspace that is open in the window: the core's handle, and the tree and
/// report read with it. A note's save returns the workspace read again, which
/// replaces all three at once (`WorkspaceStore.replace`); the id stays.
@MainActor
final class LoadedWorkspace {
    let id = UUID()
    let url: URL
    private(set) var core: OpenWorkspace
    private(set) var tree: WorkspaceTree
    private(set) var report: CheckReport
    /// Whether notes can be written, and who gets a new note.
    private(set) var writing: NoteWriting
    /// The drafts of this workspace's notes, on this computer only, or `nil`
    /// if they cannot be kept. It stays the same object when the workspace
    /// is read again.
    private(set) var drafts: NoteDrafts?
    /// For a `.leyline` file: its volume, read when it was opened.
    private(set) var volume: FileVolume?
    /// For a `.leyline` file: what a save that did not finish left next to
    /// it, found when it was opened.
    private(set) var leftovers: [FileLeftover] = []

    init(url: URL, read: ReadWorkspace, file: ReadFile? = nil) {
        self.url = url
        self.volume = file?.volume
        self.leftovers = file?.leftovers ?? []
        self.core = read.core
        self.tree = read.tree
        self.report = read.report
        self.writing = read.writing
        self.drafts = read.drafts
    }

    fileprivate func replace(with read: ReadWorkspace) {
        core = read.core
        tree = read.tree
        report = read.report
        writing = read.writing
        if drafts == nil { drafts = read.drafts }
    }

    /// The `.leyline` file that changes go through, or `nil` for a folder.
    var file: OpenFile? { core.file() }

    /// Whether this workspace is a `.leyline` file rather than a folder.
    var isFile: Bool { core.file() != nil }

    /// Whether only a copy of this file can be saved: its volume cannot
    /// replace a file in one step.
    var copyOnly: Bool { volume?.exchange == .no }

    /// The id that local state on this computer is kept under: the
    /// workspace's id from `leyline.yml`, or its folder's path.
    var dataID: String { tree.workspace.id ?? url.path }

    /// The name from `leyline.yml`, or the folder's name.
    var name: String { D(tree.workspace.name ?? url.lastPathComponent) }

    func space(_ folder: String) -> SpaceNode? { tree.spaces.first { $0.folder == folder } }

    func spaceName(_ folder: String) -> String { space(folder).map { D($0.name) } ?? D(folder) }

    /// The location in this file, with its space.
    func locationNode(_ file: String) -> (space: SpaceNode, location: LocationNode)? {
        for space in tree.spaces {
            if let location = space.locations.first(where: { $0.file == file }) { return (space, location) }
        }
        return nil
    }

    func resourceNode(_ file: String) -> ResourceNode? {
        for space in tree.spaces {
            if let r = space.resources.first(where: { $0.file == file }) { return r }
            for location in space.locations {
                if let r = location.resources.first(where: { $0.file == file }) { return r }
            }
        }
        return nil
    }
}

/// A workspace with its tree, report and writing state, read off the main
/// thread, ready to replace an open one.
struct ReadWorkspace: Sendable {
    let core: OpenWorkspace
    let tree: WorkspaceTree
    let report: CheckReport
    let writing: NoteWriting
    let drafts: NoteDrafts?

    nonisolated init(_ core: OpenWorkspace) {
        self.core = core
        tree = core.tree()
        report = core.report()
        writing = core.noteWriting()
        drafts = DraftPlace.drafts(for: core)
    }
}

/// Why a workspace did not open.
struct OpenFailure: Error {
    let url: URL
    let message: String
    /// The folder has no `leyline.yml`: the person may make it a workspace
    /// (issue #70) instead of only reading why it did not open.
    var noWorkspaceFile = false
    /// The workspace has the id of one that is open now from another place
    /// (`WorkspaceStore.open(_:refusingSecondCopy:)`): Show selects that one.
    var openElsewhere: UUID?
}

/// The open workspaces, and the local list of recent ones. Recent and open
/// workspaces are local state, never workspace data (ADR 0003).
@MainActor
final class WorkspaceStore {
    static let shared = WorkspaceStore()

    private(set) var workspaces: [LoadedWorkspace] = []
    /// Called after a workspace opens or closes.
    var onChange: (() -> Void)?

    private let defaults = LocalDefaults.store
    private let recentKey = "RecentWorkspaces"
    private let openKey = "OpenWorkspaces"
    static let maxRecent = 10

    func workspace(_ id: UUID) -> LoadedWorkspace? { workspaces.first { $0.id == id } }

    func workspace(at url: URL) -> LoadedWorkspace? {
        let path = url.standardizedFileURL.path
        return workspaces.first { $0.url.standardizedFileURL.path == path }
    }

    var recent: [URL] {
        (defaults.stringArray(forKey: recentKey) ?? []).map { URL(fileURLWithPath: $0) }
    }

    func clearRecent() { defaults.removeObject(forKey: recentKey) }

    /// Removes one workspace from Open Recent: Forget on This Computer
    /// (ADR 0030, section 5).
    func forget(_ url: URL) {
        let path = url.standardizedFileURL.path
        let list = (defaults.stringArray(forKey: recentKey) ?? []).filter { $0 != path }
        defaults.set(list, forKey: recentKey)
    }

    /// The folders that were open when the app last quit.
    var previouslyOpen: [URL] {
        (defaults.stringArray(forKey: openKey) ?? []).map { URL(fileURLWithPath: $0) }
    }

    private func remember(_ url: URL) {
        let path = url.standardizedFileURL.path
        var list = (defaults.stringArray(forKey: recentKey) ?? []).filter { $0 != path }
        list.insert(path, at: 0)
        defaults.set(Array(list.prefix(Self.maxRecent)), forKey: recentKey)
    }

    private func saveOpen() {
        defaults.set(workspaces.map { $0.url.standardizedFileURL.path }, forKey: openKey)
    }

    /// Reads and checks the folder or `.leyline` file off the main thread.
    /// A workspace with problems still opens; only a folder or file that
    /// cannot be read, or a file that the core refuses as a whole (such as
    /// one encrypted with age), fails.
    ///
    /// `refusingSecondCopy`: a workspace whose id is the id of one that is
    /// open now from another place does not open beside it. The failure
    /// names that one in `openElsewhere`; nothing is moved or deleted. The
    /// same place twice is not a second copy: it returns the open one. The
    /// callers that a person's choice leads to (Open Workspace, Open Recent,
    /// a clone, a restore) ask for it. It is off by default only because
    /// many tests open copies of one fixture, which share its id.
    func open(_ url: URL, refusingSecondCopy: Bool = false) async -> Result<LoadedWorkspace, OpenFailure> {
        if let existing = workspace(at: url) { return .success(existing) }
        // The example inside the app bundle is never opened, so nothing is
        // ever written there (issue #72): Open Example opens its copy.
        if ExampleCopy.inBundle(url) {
            return .failure(OpenFailure(url: url, message: L("This is the example inside the app, which Leyline does not open. Use Open Example Workspace, which opens its copy in Documents.")))
        }
        let loaded = await Task.detached(priority: .userInitiated) { Self.read(url) }.value
        switch loaded {
        case let .success((read, file)):
            // A folder that is not a workspace is not opened: the caller
            // may offer to make it one.
            if file == nil, read.report.problems.contains(where: { $0.code == Self.noWorkspaceFileCode }) {
                return .failure(OpenFailure(url: url, message: L("The folder has no leyline.yml, so it is not a Leyline workspace."), noWorkspaceFile: true))
            }
            // Another open of the same folder may have finished meanwhile.
            if let existing = workspace(at: url) { return .success(existing) }
            if refusingSecondCopy, let id = read.tree.workspace.id, let other = workspaces.first(where: { $0.tree.workspace.id == id }) {
                return .failure(OpenFailure(url: url, message: Self.alreadyOpenText(url: url, open: other), openElsewhere: other.id))
            }
            let workspace = LoadedWorkspace(url: url.standardizedFileURL, read: read, file: file)
            workspaces.append(workspace)
            // The core remembers its emergency marks before any login.
            LoginsHub.shared.prepare(workspace)
            remember(url)
            saveOpen()
            onChange?()
            return .success(workspace)
        case let .failure(failure):
            return .failure(failure)
        }
    }

    /// What a refused second copy says: that the workspace is open, from
    /// where, and that the copy that was asked for stays where it is.
    static func alreadyOpenText(url: URL, open: LoadedWorkspace) -> String {
        LWSf("This workspace is already open from “%1$@”. Leyline opens a workspace once, so it did not open the copy at “%2$@”. Nothing was deleted or moved: that copy stays where it is.",
             D(open.url.path), D(url.standardizedFileURL.path))
    }

    /// Called after a workspace was read again, with its id.
    var onReplace: ((UUID) -> Void)?

    /// Uses a workspace that the core read again after a write in place of
    /// the one that was open.
    func replace(_ id: UUID, with read: ReadWorkspace) {
        guard let workspace = workspace(id) else { return }
        workspace.replace(with: read)
        LoginsHub.shared.reload(workspace)
        onReplace?(id)
        NotificationCenter.default.post(name: .workspaceReplaced, object: id)
        // Every write ends here, so this is the one place where a save in a
        // git workspace becomes a commit (ADR 0029, section 1).
        if let change = read.core.takeSavedChange() { GitAutos.shared.saved(change, in: id) }
    }

    /// Reads a workspace again from its folder, off the main thread, for
    /// example after a conflict, to show what is on disk now. A `.leyline`
    /// file is opened again, which records the version on disk as the base
    /// that later saves are compared with.
    func reload(_ id: UUID) async -> Bool {
        guard let workspace = workspace(id) else { return false }
        let url = workspace.url
        let loaded = await Task.detached(priority: .userInitiated) { Self.read(url) }.value
        guard case let .success((read, _)) = loaded else { return false }
        replace(id, with: read)
        return true
    }

    /// Reads a folder, or opens a `.leyline` file. Off the main thread only.
    nonisolated static func read(_ url: URL) -> Result<(ReadWorkspace, ReadFile?), OpenFailure> {
        if FilePlace.isFile(url) {
            return ReadFile.open(url.standardizedFileURL).map { ($0.read, $0) }
        }
        do {
            let core = try openWorkspace(path: url.standardizedFileURL.path, limits: defaultLimits())
            return .success((ReadWorkspace(core), nil))
        } catch let error as OpenError {
            return .failure(OpenFailure(url: url, message: describe(error)))
        } catch {
            return .failure(OpenFailure(url: url, message: error.localizedDescription))
        }
    }

    func close(_ id: UUID) {
        if let workspace = workspace(id) { LoginsHub.shared.close(workspace) }
        GitAutos.shared.stop(id)
        workspaces.removeAll { $0.id == id }
        saveOpen()
        onChange?()
    }

    nonisolated static func describe(_ error: OpenError) -> String {
        switch error {
        case let .NotFound(message): Lf("Nothing exists at this path (%@).", message)
        case let .PermissionDenied(message): Lf("macOS does not allow Leyline to read this folder (%@).", message)
        case let .NotAFolder(message): Lf("This is not a folder (%@).", message)
        case let .Other(message): message
        }
    }

    /// The core's problem code for a folder without `leyline.yml`.
    nonisolated static let noWorkspaceFileCode = "workspace-file-missing"

    /// The synthetic example workspace inside the app bundle. It is only
    /// read and copied (`ExampleCopy`), never opened.
    static var exampleURL: URL? {
        Bundle.main.resourceURL.map { $0.appendingPathComponent("Example Workspace", isDirectory: true) }
            .flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
    }
}
