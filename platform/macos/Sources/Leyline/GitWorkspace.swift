import AppKit
import LeylineFFI
import LeylineKit
import UniformTypeIdentifiers

/// Git calls go through the queue of saves: one at a time, off the main
/// thread, so the workspaces that a commit, pull or merge returns replace
/// each other in the order they were written, as saves do
/// ([Editing spaces and resources](../../docs/editing-objects.md)).
/// `GitRepo.cancel()` never goes through it.
extension NoteWrites {
    func git<T: Sendable>(_ work: @Sendable () throws -> T) -> Result<T, GitFailure> {
        do { return .success(try withSignalsUnblocked(work)) } catch let failure as GitFailure { return .failure(failure) } catch {
            return .failure(.Failed(message: String(describing: error)))
        }
    }
}

/// What runs now, for the git window's progress line.
enum GitBusy: Equatable {
    case reading, fetch, pull, push, commit, merge

    /// Fetch, pull and push reach the remote and can be cancelled.
    var cancellable: Bool { self == .fetch || self == .pull || self == .push }

    var words: String {
        switch self {
        case .reading: LG("Reading the workspace…")
        case .fetch: LG("Checking for changes…")
        case .pull: LG("Getting changes…")
        case .push: LG("Sending changes…")
        case .commit: LG("Adding to the history…")
        case .merge: LG("Combining changes…")
        }
    }
}

/// What the git window knows about the remote: from the push sheet's
/// facts, or from a refusal. `url` is as `.git/config` has it and is never
/// shown; `shown` has no credentials.
struct GitRemoteFacts: Equatable {
    var name: String
    var url: String?
    var shown: String?
    var host: String?
    var keyFingerprint: String?
    var keyFile: String?
    var audience: String?
    /// Why the remote cannot be reached, such as HTTPS for now.
    var refusal: String?
}

/// The git state of one open workspace, and every operation on it
/// (ADR 0025). Fetch, pull, push, a commit by hand and the merge's steps
/// each follow a person's click. Two things run by themselves, in
/// `GitAuto` (ADR 0029): the commit of each save and a fetch that moves
/// forward only when that cannot surprise anyone. Reading the status is
/// local and changes nothing.
@MainActor
@Observable
final class GitWorkspaceModel {
    enum Availability: Equatable {
        /// Not read yet.
        case unknown
        /// The person has not chosen a git program.
        case noProgram
        /// The workspace is not a git working tree.
        case plainFolder
        /// A `.leyline` file.
        case file
        /// The repository's `.git` is in a folder above the workspace.
        case above
        /// The core refused the repository, with the reason.
        case refused(GitFailure)
        case ready
    }

    let workspaceID: UUID
    private(set) var availability: Availability = .unknown
    private(set) var version: GitProgramInfo?
    private(set) var status: GitStatusInfo?
    /// What is not sent and what waits, for the words of the interface
    /// (ADR 0033, section 10). As of the last fetch, like `status`.
    private(set) var counts: SyncCountsInfo?
    private(set) var remote: GitRemoteFacts?
    private(set) var local: GitLocalInfo?
    /// The operation that runs now, after a person's click.
    private(set) var busy: GitBusy?
    /// Whether the status is being read: local, never shown as progress,
    /// and kept apart from `busy` so a read that ends never hides an
    /// operation's progress.
    private(set) var reading = false
    private(set) var cancelling = false
    /// What the last operation did, in words.
    private(set) var notice: String?
    /// The window that alerts and sheets attach to: the git window.
    weak var window: NSWindow?

    private var repo: GitRepo?
    private var repoCore: OpenWorkspace?
    /// The repository of the operation that runs now, for `cancel`.
    private var running: GitRepo?
    /// The window that the running operation's alerts attach to, when it
    /// is not the git window (the merge window).
    private var alertHost: NSWindow?
    /// The main window, while an action from the sidebar's git line runs:
    /// its sheets and alerts belong there, not to a git window that may be
    /// closed or behind it.
    private var actionHost: NSWindow?
    var sheetWindow: NSWindow? { alertHost ?? actionHost ?? window }
    private var observers: [NSObjectProtocol] = []

    init(workspaceID: UUID) {
        self.workspaceID = workspaceID
        observers.append(NotificationCenter.default.addObserver(forName: .workspaceReplaced, object: nil, queue: .main) { [weak self] note in
            guard let id = note.object as? UUID else { return }
            MainActor.assumeIsolated {
                // Only while the git window is open: nothing runs git for a
                // window that nobody looks at.
                guard let self, id == self.workspaceID, self.busy == nil, self.window?.isVisible == true else { return }
                Task { await self.refresh() }
            }
        })
        observers.append(NotificationCenter.default.addObserver(forName: .gitProgramChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.repo = nil
                self.repoCore = nil
                Task { await self.refresh() }
            }
        })
    }

    var workspace: LoadedWorkspace? { WorkspaceStore.shared.workspace(workspaceID) }
    var workspaceName: String { workspace?.name ?? "" }

    /// Whether the workspace is a git working tree with its `.git` at the
    /// top, read from the core without running git.
    static func isGitWorkspace(_ workspace: LoadedWorkspace) -> Bool {
        !workspace.isFile && workspace.writing.gitWorkingTree && !workspace.writing.gitRepositoryAbove
    }

    /// Why no git operation runs, in words, or `nil` when they can.
    var refusal: String? {
        switch availability {
        case .unknown, .ready: nil
        case .noProgram: LG("Choose the git program in Settings › Git first.")
        case .plainFolder: LG("This workspace keeps no history, so it cannot sync.")
        case .file: LG("Sync works only for a workspace folder, not a .leyline file.")
        case .above: LG("The repository’s .git folder is in a folder above this workspace, so Leyline runs no git operations here.")
        case let .refused(failure): GitText.failure(failure)
        }
    }

    // MARK: The repository

    /// The repository, opened again when the workspace was read again (a
    /// note suggestion reads the workspace the repository was opened with).
    /// `nil` with the reason in `availability`.
    private func openRepo() async -> GitRepo? {
        guard let workspace else { return nil }
        if workspace.isFile { availability = .file; return nil }
        if workspace.writing.gitRepositoryAbove { availability = .above; return nil }
        guard workspace.writing.gitWorkingTree else { availability = .plainFolder; return nil }
        guard let paths = GitPlace.paths() else { availability = .noProgram; DebugBridge.log("git no program"); return nil }
        let core = workspace.core
        if let repo, repoCore === core { return repo }
        let opened = await GitHTTPS.open(core, paths: paths)
        switch opened {
        case let .success(repo):
            self.repo = repo
            repoCore = core
            version = repo.version()
            availability = .ready
            return repo
        case let .failure(failure):
            repo = nil
            repoCore = nil
            availability = .refused(failure)
            DebugBridge.log("git refused \(Self.code(failure))")
            return nil
        }
    }

    /// The repository for a read that shows nothing on failure, such as
    /// a broken link's suggestions.
    func openRepoQuietly() async -> GitRepo? { await openRepo() }

    /// The workspace's logins. `quiet`: for what runs by itself, which never
    /// shows an alert (`LoginsHub` keeps a failure for automatic callers, so
    /// no Keychain prompt comes back by itself).
    private func logins(quiet: Bool = false) async -> Logins? {
        guard let workspace else { return nil }
        switch await LoginsHub.shared.logins(for: workspace) {
        case let .success(logins): return logins
        case let .failure(error):
            if !quiet { await tell(LG("Sync settings of this workspace cannot be read"), String(describing: error)) }
            return nil
        }
    }

    /// The logins for a commit or fetch by itself: `nil`, with no alert,
    /// when they cannot be read.
    func quietLogins() async -> Logins? { await logins(quiet: true) }

    /// Reads the status, the remote's facts and local state again. Local:
    /// it never reaches the remote. `quiet`: no alert, for what runs by
    /// itself.
    func refresh(quiet: Bool = false) async {
        guard busy == nil, !reading else { return }
        defer { NotificationCenter.default.post(name: .gitStatusChanged, object: workspaceID) }
        guard let repo = await openRepo() else {
            status = nil
            counts = nil
            remote = nil
            return
        }
        guard let logins = await logins(quiet: quiet) else { return }
        reading = true
        defer { reading = false }
        let read = await NoteWrites.shared.git { () -> (GitStatusInfo, SyncCountsInfo?, Result<PushSheet, GitFailure>, GitLocalInfo) in
            let status = try repo.status()
            let sheet: Result<PushSheet, GitFailure>
            do { sheet = .success(try repo.pushInfo(logins: logins)) } catch let f as GitFailure { sheet = .failure(f) }
            return (status, try? repo.syncCounts(), sheet, logins.gitSettings())
        }
        switch read {
        case let .success((status, counts, sheet, local)):
            self.status = status
            self.counts = counts
            self.local = local
            remote = facts(status: status, sheet: sheet, local: local)
            DebugBridge.log("git status \(debugStatus)")
        case let .failure(failure):
            status = nil
            counts = nil
            if !refuse(failure) { notice = GitText.failure(failure) }
        }
    }

    /// A failure that means git operations stop for this workspace, such
    /// as a config key added while the app runs: the repository is opened
    /// again next time, and until then the reason is shown.
    @discardableResult
    private func refuse(_ failure: GitFailure) -> Bool {
        switch failure {
        case .ConfigKey, .ConfigRepeated, .ConfigValue, .Submodules, .NotAtTop, .NotSafe, .Detached, .NoUpstream, .BadSetting, .NotGit, .TooOld, .Program:
            repo = nil
            repoCore = nil
            status = nil
            counts = nil
            remote = nil
            availability = .refused(failure)
            DebugBridge.log("git refused \(Self.code(failure))")
            return true
        default:
            return false
        }
    }

    private func facts(status: GitStatusInfo, sheet: Result<PushSheet, GitFailure>, local: GitLocalInfo) -> GitRemoteFacts {
        var facts = GitRemoteFacts(name: status.remote)
        switch sheet {
        case let .success(sheet):
            facts.url = sheet.url
            facts.shown = sheet.shownUrl
            facts.host = sheet.host
            facts.keyFingerprint = sheet.keyFingerprint
            facts.audience = sheet.audience
        case let .failure(.HttpsNotYet(url)), let .failure(.UnsupportedRemote(url)):
            facts.url = url
            facts.shown = GitRules.shownURL(url)
            if case let .failure(failure) = sheet { facts.refusal = GitText.failure(failure) }
        case let .failure(failure):
            // A merge or a branch without commits: the URL comes from what
            // was read before, if anything.
            facts.url = remote?.url
            facts.shown = remote?.shown
            facts.host = remote?.host
            facts.keyFingerprint = remote?.keyFingerprint
            facts.audience = remote?.audience
            if case .Merging = failure {} else if case .NotChanged = failure {} else { facts.refusal = GitText.failure(failure) }
        }
        if let url = facts.url, let kept = local.remotes.first(where: { $0.url == url }) {
            facts.keyFile = kept.keyFile
            facts.audience = kept.audience
        }
        return facts
    }

    // MARK: Running an operation

    /// Runs `work` on the repository after a person's click: first the
    /// warning about an old git (`warn`, once per click), then the call in
    /// the queue. A host key, a missing key binding or a missing author ask
    /// the person and run the call again on the same repository, so a host
    /// key's token stays valid. Returns `nil` when the person stopped at one
    /// of those questions; any other failure is for the caller.
    func perform<T: Sendable>(_ kind: GitBusy, warn: Bool, in host: NSWindow? = nil,
                              _ work: @escaping @Sendable (GitRepo, Logins) throws -> T) async -> Result<T, GitFailure>? {
        guard busy == nil else { return nil }
        let previousHost = alertHost
        alertHost = host
        defer { alertHost = previousHost }
        guard let repo = await openRepo() else {
            await tell(LG("Sync is off for this workspace"), refusal ?? "")
            return nil
        }
        guard let logins = await logins() else { return nil }
        if warn, !(await acceptOldGit(repo.version())) { return nil }
        busy = kind
        notice = nil
        NotificationCenter.default.post(name: .gitStatusChanged, object: workspaceID)
        defer {
            busy = nil
            running = nil
            cancelling = false
            NotificationCenter.default.post(name: .gitStatusChanged, object: workspaceID)
        }
        // The fetch by itself runs outside the queue: end it first.
        await GitAutos.shared.existing(workspaceID)?.handTakesOver()
        running = repo
        cancelling = false
        DebugBridge.log("git run \(kind)")
        var tokenTried = false
        while true {
            let result = await NoteWrites.shared.git { try work(repo, logins) }
            guard case let .failure(failure) = result else { return result }
            switch failure {
            case let .HostKey(prompt):
                guard await trustHostKey(prompt) else { return nil }
                let kept = await NoteWrites.shared.git { try repo.confirmHostKey(token: prompt.token) }
                if case let .failure(f) = kept { return .failure(f) }
                DebugBridge.log("git host key confirmed \(prompt.fingerprint)")
            case let .NotBound(url):
                guard await chooseKey(for: url, logins: logins, asked: true) else { return nil }
            case .NoAuthor:
                guard await askAuthor(logins: logins) else { return nil }
            default:
                if let again = await replaceRefusedToken(failure, repo: repo, logins: logins, tried: &tokenTried) { if again { continue } else { return nil } }
                DebugBridge.log("git failed \(Self.code(failure))")
                if refuse(failure) {
                    await tell(LG("Sync is off for this workspace"), GitText.failure(failure))
                    return nil
                }
                return result
            }
        }
    }

    /// Stops the fetch, pull or push that runs now. Never waits: the
    /// operation ends with `Cancelled`, and a merge that started finishes.
    func cancel() {
        guard let busy, busy.cancellable, let repo = running else { return }
        cancelling = true
        DebugBridge.log("git cancel asked")
        Task.detached { repo.cancel() }
    }

    /// The warning before each operation with a git that lacks the fix
    /// (ADR 0025, section 1). The person can go on. No button is the
    /// default, so Return does not skip it.
    private func acceptOldGit(_ info: GitProgramInfo) async -> Bool {
        guard info.lacksSecurityFix else { return true }
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = LG("This git lacks a security fix")
        alert.informativeText = GitText.securityWarning(info) + "\n\n" + GitText.securityFixText
        let cancel = alert.addButton(withTitle: LG("Cancel"))
        cancel.keyEquivalent = "\u{1b}"
        let go = alert.addButton(withTitle: LG("Continue Anyway"))
        go.keyEquivalent = ""
        return Alerts.index(await Alerts.run(alert, in: sheetWindow)) == 1
    }

    /// A remote's host key that Leyline does not know: the fingerprint,
    /// and a choice (ADR 0025, section 3). Cancel is the default. A changed
    /// key is a hard stop with only OK, as in the SSH tab (decided by the
    /// coordinator on 2026-12-08): the new key is never kept.
    private func trustHostKey(_ prompt: HostKeyPrompt) async -> Bool {
        let alert = Self.hostKeyAlert(prompt)
        let answer = Alerts.index(await Alerts.run(alert, in: sheetWindow))
        if !prompt.previous.isEmpty {
            DebugBridge.log("git host key changed: stopped")
            return false
        }
        return answer == 1
    }

    static func hostKeyAlert(_ prompt: HostKeyPrompt) -> NSAlert {
        let alert = NSAlert()
        let host = prompt.port == 22 ? D(prompt.host) : "\(D(prompt.host)):\(prompt.port)"
        var facts: [AlertFacts.Line] = [.text(LGf("Key: %@", D(prompt.keyType))), .exact(D(prompt.fingerprint), label: LG("Fingerprint"))]
        if !prompt.previous.isEmpty {
            alert.alertStyle = .critical
            alert.messageText = LGf("The host key of %@ changed", host)
            alert.informativeText = LGf("Leyline stopped: %@ shows another key than the one you trusted for sync. Another server may be answering at this address. Nothing was sent, and this version offers no way to accept the new key.", host)
            facts.append(.text(LG("Fingerprints Leyline knew for this host:")))
            facts += prompt.previous.map { .exact(D($0), label: LG("Earlier fingerprint")) }
            alert.accessoryView = AlertFacts.view(facts)
            alert.addButton(withTitle: LG("OK"))
            return alert
        }
        alert.alertStyle = .warning
        alert.messageText = LGf("Trust the host key of %@?", host)
        alert.informativeText = LGf("This is the first time this computer reaches %@ for sync. Compare the fingerprint with the server’s owner before you trust it.", host)
        facts.append(.text(LG("Leyline keeps the key in its own list for sync on this computer, never in your ~/.ssh/known_hosts.")))
        alert.accessoryView = AlertFacts.view(facts)
        alert.addButton(withTitle: LG("Cancel"))
        alert.addButton(withTitle: LG("Trust and Continue"))
        return alert
    }

    // MARK: Local state

    /// The next key file the Debug bridge chose in place of the open panel.
    static var debugKeyFile: String?

    /// Asks for the public key file of the remote at `url` and binds it.
    /// `asked`: an operation needed it, so first say why.
    @discardableResult
    func chooseKey(for url: String, logins: Logins? = nil, asked: Bool = false) async -> Bool {
        // An HTTPS remote has a token and no key.
        if GitHTTPS.isHTTPS(url) { return await GitHTTPS.tokenStep(for: url, in: sheetWindow) }
        if asked {
            let alert = NSAlert()
            alert.messageText = LGf("Choose the key for %@", D(GitRules.shownURL(url)))
            alert.informativeText = LG("Leyline offers the server only the key you choose here. Choose its public key file (.pub): the SSH agent or ssh signs with the private key, which Leyline never reads.")
            alert.addButton(withTitle: LG("Choose Key…"))
            alert.addButton(withTitle: LG("Cancel")).keyEquivalent = "\u{1b}"
            guard Alerts.index(await Alerts.run(alert, in: sheetWindow)) == 0 else { return false }
        }
        var chosen = Self.debugKeyFile
        Self.debugKeyFile = nil
        if chosen == nil { chosen = await choosePublicKey() }
        guard let file = chosen else { return false }
        var who = logins
        if who == nil { who = await self.logins() }
        guard let who else { return false }
        let bound = await offMain { () -> GitFailure? in
            do { try who.bindGitKey(url: url, keyFile: file); return nil } catch let f as GitFailure { return f } catch {
                return .LocalState(message: error.localizedDescription)
            }
        }
        if let bound {
            await tell(LG("This key was not bound"), GitText.failure(bound))
            return false
        }
        DebugBridge.log("git key bound file=\((file as NSString).lastPathComponent)")
        if busy == nil { await refresh() }
        return true
    }

    private func choosePublicKey() async -> String? {
        let panel = PublicKeyPanel.make()
        panel.message = LG("Choose the public key file (.pub) for this server.")
        panel.prompt = LG("Choose")
        let response: NSApplication.ModalResponse
        if let window = sheetWindow {
            response = await panel.beginSheetModal(for: window)
        } else {
            response = panel.runModal()
        }
        guard response == .OK, let url = panel.url else { return nil }
        return url.path
    }

    func unbindKey() async {
        guard let url = remote?.url, let logins = await logins() else { return }
        _ = await offMain { try? logins.unbindGitKey(url: url) }
        DebugBridge.log("git key unbound")
        await refresh()
    }

    func setAudience(_ text: String) async {
        guard let url = remote?.url, let logins = await logins() else { return }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let failure = await offMain { () -> GitFailure? in
            do { try logins.setGitAudience(url: url, text: value.isEmpty ? nil : value); return nil } catch let f as GitFailure { return f } catch {
                return .LocalState(message: error.localizedDescription)
            }
        }
        if let failure { await tell(LG("This text was not kept"), GitText.failure(failure)) }
        DebugBridge.log("git audience set=\(!value.isEmpty)")
        await refresh()
    }

    /// Keeps the author in local state. `false` with an alert when the core
    /// refused it.
    func setAuthor(name: String, email: String, logins: Logins? = nil) async -> Bool {
        var who = logins
        if who == nil { who = await self.logins() }
        guard let who else { return false }
        // The core takes no space at the ends.
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let email = email.trimmingCharacters(in: .whitespacesAndNewlines)
        let failure = await offMain { () -> GitFailure? in
            do { try who.setGitAuthor(name: name, email: email); return nil } catch let f as GitFailure { return f } catch {
                return .LocalState(message: error.localizedDescription)
            }
        }
        if let failure {
            await tell(LG("This author was not kept"), GitText.failure(failure))
            return false
        }
        DebugBridge.log("git author set")
        local = await offMain { who.gitSettings() }
        // Commits of saves that waited for the author go on (ADR 0029).
        GitAutos.shared.existing(workspaceID)?.authorSet()
        NotificationCenter.default.post(name: .gitStatusChanged, object: workspaceID)
        return true
    }

    /// The author's fields while the alert that asks for them is open, for
    /// the Debug bridge.
    static var debugAuthorFields: AuthorFields?

    /// The alert that asks for the author: name and e-mail address. Save
    /// is dimmed until both can be an author (HIG, Alerts and Text fields).
    /// `afterSave`: a save asks, which is written already and only waits for
    /// its place in the history (`GitAuto`), also after Cancel.
    static func authorAlert(_ local: GitLocalInfo?, afterSave: Bool = false) -> (NSAlert, AuthorFields) {
        let alert = NSAlert()
        alert.messageText = LG("Who is the author of your changes?")
        alert.informativeText = afterSave
            ? LG("Your change is saved; it goes into the history once you set an author, so Cancel only leaves it waiting. Everyone who gets your changes sees the name and address, which Leyline keeps for this workspace on this computer.")
            : LG("Each change in the history carries a name and an e-mail address, and everyone who gets your changes sees them. Leyline keeps them for this workspace on this computer only.")
        let save = alert.addButton(withTitle: LG("Save"))
        alert.addButton(withTitle: LG("Cancel")).keyEquivalent = "\u{1b}"
        let fields = AuthorFields(name: local?.authorName ?? "", email: local?.authorEmail ?? "", save: save)
        alert.accessoryView = fields
        alert.window.initialFirstResponder = fields.name
        return (alert, fields)
    }

    /// Asks for the author on behalf of a save that waits for one: the
    /// alert belongs to `host`, the window the save was made in. `false`
    /// when the person cancelled or the logins cannot be read.
    func askForAuthor(in host: NSWindow?, afterSave: Bool = false) async -> Bool {
        guard let logins = await logins(quiet: true) else { return false }
        let previous = alertHost
        alertHost = host
        defer { alertHost = previous }
        return await askAuthor(logins: logins, afterSave: afterSave)
    }

    /// Runs `operation` for a click on the sidebar's git line: its sheets
    /// and alerts attach to `host`, the main window.
    func run(from host: NSWindow?, _ operation: @MainActor (GitWorkspaceModel) async -> Void) async {
        actionHost = host
        defer { actionHost = nil }
        await operation(self)
    }

    /// Asks for the author the first time an operation needs one.
    private func askAuthor(logins: Logins, afterSave: Bool = false) async -> Bool {
        while true {
            let (alert, fields) = Self.authorAlert(local, afterSave: afterSave)
            Self.debugAuthorFields = fields
            let answer = Alerts.index(await Alerts.run(alert, in: sheetWindow))
            Self.debugAuthorFields = nil
            guard answer == 0 else { return false }
            if await setAuthor(name: fields.name.stringValue, email: fields.email.stringValue, logins: logins) { return true }
        }
    }

    // MARK: Helpers

    func tell(_ title: String, _ text: String, in host: NSWindow? = nil) async {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: LG("OK"))
        _ = await Alerts.run(alert, in: host ?? sheetWindow)
    }

    func setNotice(_ text: String?) { notice = text }

    /// Uses the workspace that a commit, pull or merge read again.
    func replace(with read: ReadWorkspace) {
        WorkspaceStore.shared.replace(workspaceID, with: read)
    }

    /// The case of a failure, without its text, for the Debug log.
    static func code(_ failure: GitFailure) -> String {
        String(describing: failure).split(separator: "(").first.map(String.init) ?? "-"
    }

    /// The state for the Debug bridge: counts and paths, never messages.
    var debugStatus: String {
        guard let status else { return "availability=\(availability)" }
        let changes = status.changes.map { "\($0.path):\($0.kind):\($0.leyline ? "leyline" : "other")" }
        return "branch=\(status.branch) remote=\(status.remote)/\(status.remoteBranch) changes=\(changes) "
            + "notPulled=\(status.notPulledCount) notPushed=\(status.notPushedCount) merging=\(status.merging) "
            + "notSent=\(counts.map { "\($0.notSent)" } ?? "-") waiting=\(counts.map { "\($0.changesWaiting)" } ?? "-") "
            + "host=\(remote?.host ?? "-") key=\(remote?.keyFingerprint ?? "-") audience=\(remote?.audience != nil) "
            + "refusal=\(remote?.refusal != nil) lacksFix=\(version?.lacksSecurityFix ?? false)"
    }
}

/// One model per open workspace.
@MainActor
final class GitModels {
    static let shared = GitModels()
    private var models: [UUID: GitWorkspaceModel] = [:]

    func model(_ id: UUID) -> GitWorkspaceModel {
        if let model = models[id] { return model }
        let model = GitWorkspaceModel(workspaceID: id)
        models[id] = model
        return model
    }

    func existing(_ id: UUID) -> GitWorkspaceModel? { models[id] }

    func close(_ id: UUID) { models[id] = nil }
}

/// The two fields of the author question; they dim its Save.
@MainActor
final class AuthorFields: NSStackView, NSTextFieldDelegate {
    let name = NSTextField(string: "")
    let email = NSTextField(string: "")
    private weak var save: NSButton?

    convenience init(name: String, email: String, save: NSButton) {
        self.init(frame: .zero)
        self.save = save
        self.name.stringValue = name
        self.email.stringValue = email
        orientation = .vertical
        alignment = .leading
        spacing = 4
        // A label above each field: a placeholder goes away as soon as the
        // person types (HIG, Text fields).
        for (field, label) in [(self.name, LG("Name")), (self.email, LG("E-mail address"))] {
            let title = NSTextField(labelWithString: label)
            field.setAccessibilityLabel(label)
            field.setAccessibilityTitleUIElement(title)
            field.delegate = self
            addArrangedSubview(title)
            addArrangedSubview(field)
            setCustomSpacing(10, after: field)
            field.widthAnchor.constraint(equalToConstant: 260).isActive = true
        }
        setFrameSize(fittingSize)
        update()
    }

    func controlTextDidChange(_ notification: Notification) { update() }

    func update() {
        save?.isEnabled = GitRules.authorIsComplete(name: name.stringValue, email: email.stringValue)
    }
}

/// The open panel for a public key: it starts in `~/.ssh`, where ssh keeps
/// keys and which the Finder hides. Leyline reads only the chosen file.
@MainActor
enum PublicKeyPanel {
    static let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh", isDirectory: true)

    /// What `make()` applies to the panel. The test reads these values and
    /// makes no panel: a test run without a GUI session cannot make one
    /// (docs/testing.md, "A test run that ends early").
    @MainActor
    struct Setup {
        var directoryURL = PublicKeyPanel.folder
        var showsHiddenFiles = true
        var canChooseFiles = true
        var canChooseDirectories = false
        var allowsMultipleSelection = false
        var resolvesAliases = false
        var allowedContentTypes = [UTType(filenameExtension: "pub") ?? .data]
    }

    static func make() -> NSOpenPanel {
        let setup = Setup()
        let panel = NSOpenPanel()
        panel.canChooseFiles = setup.canChooseFiles
        panel.canChooseDirectories = setup.canChooseDirectories
        panel.allowsMultipleSelection = setup.allowsMultipleSelection
        panel.resolvesAliases = setup.resolvesAliases
        panel.showsHiddenFiles = setup.showsHiddenFiles
        panel.allowedContentTypes = setup.allowedContentTypes
        panel.directoryURL = setup.directoryURL
        return panel
    }
}
