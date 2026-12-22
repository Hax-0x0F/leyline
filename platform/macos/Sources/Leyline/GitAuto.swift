import AppKit
import LeylineFFI
import LeylineKit

// What a git workspace does by itself (ADR 0029): the commit of each save,
// and a fetch that moves forward only when that cannot surprise anyone.
// Push is never here. Neither shows a dialog of its own, except the one
// question of the first save without an author, which the person's own
// save started.

/// The one line that a save's commit gets, in the interface language
/// (ADR 0029, section 1): the action and the object's name, no body. The
/// name is other people's data, so it passes `SafeText.line`, and it is cut
/// so a long name never makes the message too long for the core.
enum GitSaveMessage {
    static let longestName = 120

    static func line(_ change: SavedChangeInfo) -> String {
        let name = Self.name(change)
        switch change.action {
        case .add:
            switch change.kind {
            case .note: return LGf("Add note %@", name)
            case .space: return LGf("Add space %@", name)
            case .location: return LGf("Add location %@", name)
            case .resource: return LGf("Add resource %@", name)
            case .procedure: return LGf("Add procedure %@", name)
            case .workspace: return WorkspaceCreation.addMessage(name)
            default: return LGf("Add object %@", name)
            }
        case .change:
            switch change.kind {
            case .note: return LGf("Change note %@", name)
            case .space: return LGf("Change space %@", name)
            case .location: return LGf("Change location %@", name)
            case .resource: return LGf("Change resource %@", name)
            case .procedure: return LGf("Change procedure %@", name)
            case .workspace: return WorkspaceCreation.renameMessage(name)
            default: return LGf("Change object %@", name)
            }
        case .delete:
            switch change.kind {
            case .note: return LGf("Delete note %@", name)
            case .space: return LGf("Delete space %@", name)
            case .location: return LGf("Delete location %@", name)
            case .resource: return LGf("Delete resource %@", name)
            case .procedure: return LGf("Delete procedure %@", name)
            default: return LGf("Delete object %@", name)
            }
        case .restore:
            switch change.kind {
            case .note: return LGf("Restore note %@", name)
            case .space: return LGf("Restore space %@", name)
            case .location: return LGf("Restore location %@", name)
            case .resource: return LGf("Restore resource %@", name)
            case .procedure: return LGf("Restore procedure %@", name)
            default: return LGf("Restore object %@", name)
            }
        case .move: return change.kind == .procedure ? LGf("Move procedure %@", name) : LGf("Move note %@", name)
        case .rename: return change.kind == .procedure ? LGf("Rename procedure %@", name) : LGf("Rename note %@", name)
        case .fixLinks:
            return change.names.count > 1 ? LGf("Fix links in %lld notes", Int64(change.names.count)) : LGf("Fix links in note %@", name)
        }
    }

    /// The main object's name, or its file's name if the save gave none.
    private static func name(_ change: SavedChangeInfo) -> String {
        var text = change.names.first ?? ""
        if text.trimmingCharacters(in: .whitespaces).isEmpty {
            text = ((change.paths.first ?? "") as NSString).lastPathComponent
        }
        let line = SafeText.line(text).trimmingCharacters(in: .whitespaces)
        return line.count > longestName ? String(line.prefix(longestName)) + "…" : line
    }
}

/// What a fetch by itself did, without the workspace that a fast-forward
/// read again (the live work has put that in place already).
enum GitSyncResult: Equatable {
    case nothingNew
    case fastForward
    /// Both sides have commits: a person merges.
    case diverged
    /// New commits wait for files with uncommitted changes.
    case waiting([String])
}

/// What `GitAutoWorkspace` needs from outside, so that tests can stand in
/// for git, the author question and the clock.
struct GitAutoWork {
    /// Commits `paths` with `message`. `true` if a commit was made.
    var commit: @MainActor (_ paths: [String], _ message: String) async -> Result<Bool, GitFailure>
    /// A fetch by itself, then a fast-forward if that cannot surprise
    /// anyone.
    var sync: @MainActor () async -> Result<GitSyncResult, GitFailure>
    /// Ends the fetch by itself that runs now, if any.
    var cancelFetch: @MainActor () -> Void = {}
    /// The question for the author. `true` if the person gave one.
    var askAuthor: @MainActor () async -> Bool
    /// Reads the status again, for the sidebar's line.
    var refresh: @MainActor () async -> Void
    /// Whether a fetch may run now: nothing runs by hand, the repository
    /// opens, has an upstream and its git has the security fix.
    var mayFetch: @MainActor () -> Bool
    /// Keeps the saves that no commit took yet, and reads them back, so
    /// that a quit does not leave their files out of the history for good.
    var keep: @MainActor ([GitAutoWorkspace.Save]) -> Void = { _ in }
    var kept: @MainActor () -> [GitAutoWorkspace.Save] = { [] }
}

/// The saves that wait to be committed, and the fetch by itself, of one git
/// workspace.
@MainActor
final class GitAutoWorkspace {
    /// A fetch by itself every 5 minutes while the workspace is open
    /// (ADR 0029, section 2). Not a setting.
    nonisolated static let fetchInterval = Duration.seconds(300)
    /// The limit of each git call of a fetch by itself. A key that waits
    /// for a confirmation in an agent cannot be told apart from a slow
    /// server, so the wait ends here.
    nonisolated static let fetchSeconds: UInt32 = 60

    /// The words of a commit that could not be tried: the repository or
    /// its settings did not open.
    nonisolated static let unavailable = "unavailable"

    struct Save: Equatable, Codable {
        let paths: [String]
        let message: String
    }

    let id: UUID
    private let work: GitAutoWork
    /// Saves written but not committed yet, oldest first.
    private(set) var queue: [Save] = []
    /// The person did not give an author; commits wait for one.
    private(set) var waitingForAuthor = false
    /// Why the last commit did not happen. The files stay written.
    private(set) var commitStop: GitFailure?
    /// A fetch stopped on something that needs the person: no fetch by
    /// itself until a fetch, pull or push by hand succeeds.
    private(set) var paused = false
    private(set) var lastStop: GitFailure?
    private(set) var offline = false
    private(set) var lastFetch: Date?
    /// Files with uncommitted changes that new commits wait for.
    private(set) var waitingPaths: [String] = []
    private(set) var syncing = false
    var now: () -> Date = Date.init
    /// Called when something the line shows changed.
    var changed: () -> Void

    private var authorAsked = false
    /// A commit that Leyline made by itself, such as the one of a new
    /// workspace, waits for an author without a question; the person's next
    /// save asks.
    private var askLater = false
    private var draining: Task<Void, Never>?
    private var loop: Task<Void, Never>?

    init(id: UUID, work: GitAutoWork, changed: (() -> Void)? = nil) {
        self.id = id
        self.work = work
        self.changed = changed ?? { NotificationCenter.default.post(name: .gitStatusChanged, object: id) }
        // What waited at the last quit is committed first, without a
        // question until the person's next save.
        queue = work.kept()
        askLater = !queue.isEmpty
    }

    // MARK: Commits

    /// A save wrote `paths`: commit exactly them, in the order of the saves.
    /// `askLater`: not the person's save, so no question for an author now.
    func saved(paths: [String], message: String, askLater: Bool = false) {
        guard !paths.isEmpty else { return }
        self.askLater = askLater
        if !askLater, !authorAsked { waitingForAuthor = false }
        let save = Save(paths: paths, message: message)
        queue.append(save)
        work.keep(work.kept() + [save])
        changed()
        drain()
    }

    /// One drain loop per workspace, so the commits come in the order of
    /// the saves, however many are queued.
    private func drain() {
        guard draining == nil, !waitingForAuthor else { return }
        draining = Task { [weak self] in
            guard let self else { return }
            repeat {
                await commitQueued()
                // At once: the line must not keep the old state while the
                // status is read again (seen in a snapshot taken between).
                changed()
                await work.refresh()
                changed()
            } while !queue.isEmpty && !waitingForAuthor
            draining = nil
        }
    }

    private func commitQueued() async {
        while let first = queue.first {
            switch await work.commit(first.paths, first.message) {
            case .success:
                queue.removeFirst()
                var left = work.kept()
                if let done = left.firstIndex(of: first) { left.remove(at: done) }
                work.keep(left)
                commitStop = nil
            case .failure(.NoAuthor):
                // Ask once: the first save was the person's own action.
                // After Cancel, later saves wait without another question.
                guard !authorAsked, !askLater else {
                    waitingForAuthor = true
                    return
                }
                authorAsked = true
                if await work.askAuthor() { continue }
                waitingForAuthor = true
                return
            case let .failure(failure):
                // The files stay written; Add to History… in the Sync menu
                // still records them by hand.
                // A refused commit is dropped: the line shows the files. One
                // that could not be tried stays for the next launch.
                if case .Failed(GitAutoWorkspace.unavailable) = failure {} else { work.keep([]) }
                queue.removeAll()
                commitStop = failure
                return
            }
        }
    }

    /// The person gave an author, in any place: the saves that waited are
    /// committed.
    func authorSet() {
        guard waitingForAuthor || !queue.isEmpty else { return }
        waitingForAuthor = false
        authorAsked = true
        changed()
        drain()
    }

    /// Resolves when the commits that are queued now are done, for tests.
    func settled() async { await draining?.value }

    // MARK: Fetch

    /// Starts the fetch by itself: now, then every `fetchInterval`.
    func start() {
        guard loop == nil else { return }
        if !queue.isEmpty { drain() }
        loop = Task { [weak self] in
            await self?.work.refresh()
            while !Task.isCancelled {
                await self?.syncOnce()
                try? await Task.sleep(for: Self.fetchInterval)
            }
        }
    }

    func stop() {
        loop?.cancel()
        loop = nil
    }

    /// One fetch by itself, unless one runs, a stop waits for the person,
    /// or something runs by hand.
    func syncOnce() async {
        guard !syncing else { return }
        guard !paused, work.mayFetch() else {
            // No fetch now, but the status is local and cheap to read, so
            // the line stays right (a repository fixed with another tool,
            // commits made by hand).
            await work.refresh()
            changed()
            return
        }
        syncing = true
        changed()
        defer {
            syncing = false
            changed()
        }
        switch await work.sync() {
        case let .success(result):
            lastFetch = now()
            offline = false
            lastStop = nil
            switch result {
            case let .waiting(paths): waitingPaths = paths
            default: waitingPaths = []
            }
        case let .failure(failure):
            switch failure {
            case .Unreachable:
                // Silent apart from the line, and tried again next time.
                offline = true
            case .Cancelled, .Merging, .NoUpstream, .AutoPullOff:
                break
            default:
                // A host key to trust, a key that needs a touch, a
                // passphrase or a confirmation, a key not chosen yet, a
                // wait that ran out: a fetch by hand is the answer.
                paused = true
                lastStop = failure
            }
        }
        await work.refresh()
    }

    /// A commit by hand worked: it took the files of a commit that failed
    /// by itself, or the line lists what is still not committed.
    func manualCommitted() {
        commitStop = nil
        changed()
    }

    /// A person's git operation starts: the fetch by itself that runs now,
    /// outside the queue of saves, is cancelled, and the operation waits
    /// for it to end, so two fetches never update the remote's branches at
    /// once. No other one starts while the operation runs (`mayFetch`).
    func handTakesOver() async {
        // The flag of the fetch is made when the call starts on another
        // thread, so a cancel can come before it: cancel again until the
        // fetch ended.
        while syncing {
            work.cancelFetch()
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    /// A fetch, pull or push by hand worked: the fetch by itself may run
    /// again.
    func manualSucceeded(fetched: Bool) {
        paused = false
        lastStop = nil
        offline = false
        if fetched { lastFetch = now() }
        waitingPaths = []
        changed()
    }

    /// For the Debug bridge: counts and codes, never a message.
    var debugState: String {
        "queued=\(queue.count) waitingForAuthor=\(waitingForAuthor) paused=\(paused) offline=\(offline) syncing=\(syncing) "
            + "lastStop=\(lastStop.map(GitWorkspaceModel.code) ?? "-") commitStop=\(commitStop.map(GitWorkspaceModel.code) ?? "-") "
            + "lastFetch=\(lastFetch != nil) waiting=\(waitingPaths.count)"
    }
}

/// One `GitAutoWorkspace` per open git workspace.
@MainActor
final class GitAutos {
    static let shared = GitAutos()
    private var all: [UUID: GitAutoWorkspace] = [:]

    func existing(_ id: UUID) -> GitAutoWorkspace? { all[id] }

    func auto(_ id: UUID) -> GitAutoWorkspace {
        if let auto = all[id] { return auto }
        let auto = GitAutoWorkspace(id: id, work: .live(id))
        all[id] = auto
        return auto
    }

    /// A write returned this workspace read again, with what it changed
    /// (`WorkspaceStore.replace`): in a git workspace, the save is a commit.
    func saved(_ change: SavedChangeInfo, in id: UUID) {
        guard let workspace = WorkspaceStore.shared.workspace(id), GitWorkspaceModel.isGitWorkspace(workspace) else { return }
        let message = GitSaveMessage.line(change)
        DebugBridge.log("git auto queued paths=\(change.paths)")
        let auto = auto(id)
        auto.start()
        auto.saved(paths: change.paths, message: message)
    }

    /// The sidebar shows the workspace's git line: read its status and
    /// start the fetch by itself. Does nothing a second time.
    func begin(_ workspace: LoadedWorkspace) {
        guard GitWorkspaceModel.isGitWorkspace(workspace) else { return }
        auto(workspace.id).start()
    }

    func stop(_ id: UUID) {
        all[id]?.stop()
        all[id] = nil
    }
}

extension GitAutoWork {
    /// Git, through the model of workspace `id` and the queue of saves.
    /// Nothing here goes through `perform`, which asks questions.
    @MainActor
    static func live(_ id: UUID) -> GitAutoWork {
        // The repository the fetch by itself runs on: the model may open
        // another one meanwhile, after a save read the workspace again.
        let fetching = FetchingRepo()
        // By folder, since the paths are this copy's, and by the workspace's
        // id, so another workspace made at the same path gets none of them.
        let folder = WorkspaceStore.shared.workspace(id).map { "\($0.dataID)\n\($0.url.path)" }
        return GitAutoWork(
            commit: { paths, message in
                let model = GitModels.shared.model(id)
                guard let repo = await model.openRepoQuietly(), let logins = await model.quietLogins() else {
                    return .failure(.Failed(message: GitAutoWorkspace.unavailable))
                }
                let result = await NoteWrites.shared.git { try repo.commitSave(paths: paths, message: message, logins: logins) }
                switch result {
                case let .success(done):
                    DebugBridge.log("git auto commit \(done?.commit ?? "nothing") paths=\(paths)")
                    return .success(done != nil)
                case let .failure(failure):
                    DebugBridge.log("git auto commit failed \(GitWorkspaceModel.code(failure)) paths=\(paths)")
                    return .failure(failure)
                }
            },
            sync: {
                let model = GitModels.shared.model(id)
                guard let repo = await model.openRepoQuietly(), let logins = await model.quietLogins() else {
                    return .failure(.Failed(message: "unavailable"))
                }
                // A person's operation started while the repository opened.
                guard model.busy == nil else { return .failure(.Cancelled) }
                // The fetch changes no file, the index or the branch, so it
                // runs outside the queue of saves: a slow or silent server
                // never holds a save (ADR 0029, section 2).
                fetching.repo = repo
                defer { fetching.repo = nil }
                let fetched = await Task.detached(priority: .utility) { () -> Result<Void, GitFailure> in
                    do {
                        try withSignalsUnblocked { try repo.fetchByItself(logins: logins, seconds: GitAutoWorkspace.fetchSeconds) }
                        return .success(())
                    } catch let failure as GitFailure {
                        return .failure(failure)
                    } catch {
                        return .failure(.Failed(message: String(describing: error)))
                    }
                }.value
                if case let .failure(failure) = fetched {
                    DebugBridge.log("git auto sync failed \(GitWorkspaceModel.code(failure))")
                    return .failure(failure)
                }
                // The check of the files and the merge run in the queue, so
                // no save lands between them.
                let result = await NoteWrites.shared.git { () throws -> (SyncOutcome, ReadWorkspace?) in
                    let done = try repo.fastForwardIfClean()
                    return (done.outcome, done.workspace.map { ReadWorkspace($0) })
                }
                switch result {
                case let .failure(failure):
                    DebugBridge.log("git auto sync failed \(GitWorkspaceModel.code(failure))")
                    return .failure(failure)
                case let .success((outcome, read)):
                    if let read { WorkspaceStore.shared.replace(id, with: read) }
                    switch outcome {
                    case .nothingNew:
                        DebugBridge.log("git auto sync nothingNew")
                        return .success(.nothingNew)
                    case .fastForward:
                        DebugBridge.log("git auto sync fastForward")
                        return .success(.fastForward)
                    case .diverged:
                        DebugBridge.log("git auto sync diverged")
                        return .success(.diverged)
                    case let .waiting(paths):
                        DebugBridge.log("git auto sync waiting paths=\(paths)")
                        return .success(.waiting(paths))
                    }
                }
            },
            cancelFetch: { fetching.repo?.cancel() },
            askAuthor: {
                // A sheet of the main window, never an alert of the whole app
                // (`runModal` blocks the app's other work, and the Debug
                // bridge): `NSApp.mainWindow` is nil while the app is not
                // active, which a save can outlive.
                let main = NSApp.windows.first { $0.identifier?.rawValue == "main.window" }
                return await GitModels.shared.model(id).askForAuthor(in: NSApp.mainWindow ?? main ?? NSApp.keyWindow, afterSave: true)
            },
            refresh: { await GitModels.shared.model(id).refresh(quiet: true) },
            mayFetch: {
                let model = GitModels.shared.model(id)
                guard model.busy == nil, GitPlace.git != nil, case .ready = model.availability else { return false }
                if model.version?.lacksSecurityFix == true { return false }
                return model.status?.merging != true
            },
            keep: { if let folder { GitWaitingSaves.keep($0, for: folder) } },
            kept: { folder.map { GitWaitingSaves.kept(for: $0) } ?? [] }
        )
    }
}

/// The saves of each workspace folder that no commit took yet, in this
/// app's preferences: paths and one-line messages, never a file's text.
@MainActor
enum GitWaitingSaves {
    static let key = "LeylineSavesNotCommitted"

    static func kept(for folder: String, _ defaults: UserDefaults = LocalDefaults.store) -> [GitAutoWorkspace.Save] {
        all(defaults)[folder] ?? []
    }

    static func keep(_ saves: [GitAutoWorkspace.Save], for folder: String, _ defaults: UserDefaults = LocalDefaults.store) {
        var all = all(defaults)
        all[folder] = saves.isEmpty ? nil : saves
        if all.isEmpty { defaults.removeObject(forKey: key) } else { defaults.set(try? JSONEncoder().encode(all), forKey: key) }
    }

    private static func all(_ defaults: UserDefaults) -> [String: [GitAutoWorkspace.Save]] {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([String: [GitAutoWorkspace.Save]].self, from: $0) } ?? [:]
    }
}

/// The repository of the fetch by itself that runs now, for its cancel.
@MainActor
private final class FetchingRepo {
    var repo: GitRepo?
}
