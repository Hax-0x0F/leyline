import AppKit
import LeylineFFI

/// A workspace that is open in the window: the core's handle, and the tree and
/// report read once when it was opened. Nothing here changes it.
@MainActor
final class LoadedWorkspace {
    let id = UUID()
    let url: URL
    let core: OpenWorkspace
    let tree: WorkspaceTree
    let report: CheckReport

    init(url: URL, core: OpenWorkspace, tree: WorkspaceTree, report: CheckReport) {
        self.url = url
        self.core = core
        self.tree = tree
        self.report = report
    }

    /// The name from `leyline.yml`, or the folder's name.
    var name: String { D(tree.workspace.name ?? url.lastPathComponent) }

    func space(_ folder: String) -> SpaceNode? { tree.spaces.first { $0.folder == folder } }

    func spaceName(_ folder: String) -> String { space(folder).map { D($0.name) } ?? D(folder) }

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

/// Why a workspace did not open.
struct OpenFailure: Error {
    let url: URL
    let message: String
}

/// The open workspaces, and the local list of recent ones. Recent and open
/// workspaces are local state, never workspace data (ADR 0003).
@MainActor
final class WorkspaceStore {
    static let shared = WorkspaceStore()

    private(set) var workspaces: [LoadedWorkspace] = []
    /// Called after a workspace opens or closes.
    var onChange: (() -> Void)?

    private let defaults = UserDefaults.standard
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

    /// Reads and checks the folder off the main thread. A workspace with
    /// problems still opens; only a folder that cannot be read fails.
    func open(_ url: URL) async -> Result<LoadedWorkspace, OpenFailure> {
        if let existing = workspace(at: url) { return .success(existing) }
        let path = url.standardizedFileURL.path
        let loaded = await Task.detached(priority: .userInitiated) { () -> Result<(OpenWorkspace, WorkspaceTree, CheckReport), OpenFailure> in
            do {
                let core = try openWorkspace(path: path, limits: defaultLimits())
                return .success((core, core.tree(), core.report()))
            } catch let error as OpenError {
                return .failure(OpenFailure(url: url, message: Self.describe(error)))
            } catch {
                return .failure(OpenFailure(url: url, message: error.localizedDescription))
            }
        }.value
        switch loaded {
        case let .success((core, tree, report)):
            // Another open of the same folder may have finished meanwhile.
            if let existing = workspace(at: url) { return .success(existing) }
            let workspace = LoadedWorkspace(url: url.standardizedFileURL, core: core, tree: tree, report: report)
            workspaces.append(workspace)
            remember(url)
            saveOpen()
            onChange?()
            return .success(workspace)
        case let .failure(failure):
            return .failure(failure)
        }
    }

    func close(_ id: UUID) {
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

    /// The synthetic example workspace inside the app bundle.
    static var exampleURL: URL? {
        Bundle.main.resourceURL.map { $0.appendingPathComponent("Example Workspace", isDirectory: true) }
            .flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
    }
}
