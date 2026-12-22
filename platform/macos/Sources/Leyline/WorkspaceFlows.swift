import AppKit
import LeylineFFI
import LeylineKit
import UniformTypeIdentifiers

// New Workspace…, a clone, a `.leyline` file, Keep History… and
// the one git server of a workspace (ADR 0030, sections 1 to 4). Every git
// call runs in the core, off the main thread, after a person's click; the
// first commit is a save's (ADR 0029), and the first push goes through the
// push sheet (ADR 0025, section 5).

extension AppDelegate {
    // MARK: New Workspace…

    /// File › New Workspace…: its name and kind, then its own steps.
    func chooseNewWorkspaceKind() async {
        guard let answer = await NewWorkspaceSheet.ask(in: main.window) else { return }
        switch answer.kind {
        case .repository: await newRepository(named: answer.name, choosePlace: false)
        case .place: await newRepository(named: answer.name, choosePlace: true)
        case .file: await newFileWorkspace(named: answer.name)
        }
    }

    /// A git repository new on this computer (section 2): the folder and
    /// `leyline.yml`, `git init` with the branch `main`, the workspace
    /// file as the first commit, then an optional git server.
    func newRepository(named typed: String, choosePlace: Bool) async {
        let window = main.window
        guard let paths = await WorkspaceCreation.gitPaths(in: window) else { return }
        let url: URL
        if choosePlace {
            guard let chosen = await NewWorkspace.choose(in: window, kind: .place, name: typed) else { return }
            url = chosen
        } else {
            do { try LeylineFolder.make(LeylineFolder.url) } catch {
                await WorkspaceCreation.tell(L("The workspace was not created"), error.localizedDescription, in: window)
                return
            }
            url = LeylineFolder.url.appendingPathComponent(typed)
        }
        let folderName = url.lastPathComponent
        let name = NewWorkspace.name(folderName, fallback: L("Untitled Workspace"))
        let folder: URL
        switch await NewWorkspace.create(in: url.deletingLastPathComponent(), newFolder: folderName, name: name) {
        case let .success(made): folder = made
        case let .failure(failure):
            DebugBridge.log("workspace not created error=\(String(describing: failure.error).debugDescription)")
            await WorkspaceCreation.tell(L("The workspace was not created"), failure.message, in: window)
            return
        }
        DebugBridge.log("workspace created path=\(folder.path.debugDescription)")
        let path = folder.path
        let initialised = await offMain { () -> NewRepoFailure? in
            do { try gitInitWorkspace(paths: paths, path: path); return nil } catch let f as NewRepoFailure { return f } catch {
                return .Git(failure: .Failed(message: error.localizedDescription))
            }
        }
        if let initialised {
            // The folder is a workspace without git: opening it offers to
            // make it a repository again.
            DebugBridge.log("git init failed")
            await WorkspaceCreation.tell(LWS("The workspace has no history yet"), WorkspaceCreation.text(initialised), in: window)
            await open(folder)
            return
        }
        DebugBridge.log("git init done path=\(path.debugDescription)")
        guard let workspace = await open(folder) else { return }
        guard await firstCommit(of: workspace, paths: ["leyline.yml"]) else { return }
        await addServer(to: workspace)
    }

    /// Commits Leyline's own files of a workspace that just became a
    /// repository, as a save; asks for the author the first time.
    private func firstCommit(of workspace: LoadedWorkspace, paths: [String]) async -> Bool {
        let model = GitModels.shared.model(workspace.id)
        let message = WorkspaceCreation.addMessage(workspace.name)
        var result: Result<SaveCommitDone?, GitFailure>?
        await model.run(from: main.window) { m in
            result = await m.perform(.commit, warn: false) { repo, logins in
                try repo.commitSave(paths: paths, message: message, logins: logins)
            }
        }
        switch result {
        case let .success(done):
            DebugBridge.log("workspace first commit \(done?.commit ?? "nothing") paths=\(done?.paths ?? [])")
            await model.refresh()
            return true
        case let .failure(failure):
            DebugBridge.log("workspace first commit failed \(GitWorkspaceModel.code(failure))")
            await WorkspaceCreation.tell(LWS("The history was not started"), GitText.failure(failure) + "\n\n" + LWS("The files are saved. Leyline adds them to the history with the next save."), in: main.window)
            return false
        case .none:
            DebugBridge.log("workspace first commit stopped")
            return false
        }
    }

    // MARK: The git server

    /// File › Add Server…, and the step after a new repository: the
    /// address, its confirmation with the host in large type, the remote
    /// and upstream written by the core, the key, then the push sheet.
    ///
    /// `fromMenu`: the person chose File › Add Server…, so the question
    /// goes straight to the address, with no word about skipping it or
    /// about finding the command later; after a new repository it is
    /// an offer that can wait.
    func addServer(to workspace: LoadedWorkspace, fromMenu: Bool = false) async {
        let window = main.window
        guard let picked = await WorkspaceCreation.askURL(
            title: LWSf("Add a server for “%@”?", workspace.name),
            text: fromMenu
                ? LWS("People who can read the server get the workspace from it, and you send your changes there.")
                : LWS("People who can read the server get the workspace from it, and you send your changes there. You can skip this and add it later from the File menu (Add Server…)."),
            skip: fromMenu ? LWS("Cancel") : LWS("Not Now"), in: window)
        else {
            DebugBridge.log("remote skipped")
            return
        }
        guard await WorkspaceCreation.confirmServer(
            picked.view,
            title: LWS("Use this server for the workspace?"),
            text: LWS("Leyline keeps this address as the workspace’s one server. Nothing is sent now: each send asks you first, and everyone who can read this server may get what you send."),
            confirm: LWS("Use This Server"), in: window)
        else {
            DebugBridge.log("remote not confirmed")
            return
        }
        let model = GitModels.shared.model(workspace.id)
        guard let repo = await model.openRepoQuietly() else {
            await WorkspaceCreation.tell(LWS("The server was not added"), model.refusal ?? "", in: window)
            return
        }
        let url = picked.url
        let set = await offMain { () -> NewRepoFailure? in
            do { try repo.setRemote(url: url); return nil } catch let f as NewRepoFailure { return f } catch {
                return .Git(failure: .Failed(message: error.localizedDescription))
            }
        }
        if let set {
            DebugBridge.log("remote not set")
            await WorkspaceCreation.tell(LWS("The server was not added"), WorkspaceCreation.text(set), in: window)
            return
        }
        DebugBridge.log("remote set host=\(picked.view.host)")
        await model.run(from: window) { m in
            guard await m.chooseKey(for: url, asked: true) else { return }
            await m.refresh()
            await m.push()
        }
    }

    /// Whether File › Add Server… can be used for `workspace`: a git
    /// repository at its top. One that has a server already is refused by
    /// the core, with the reason.
    func mayAddServer(_ workspace: LoadedWorkspace) -> Bool {
        GitWorkspaceModel.isGitWorkspace(workspace)
    }

    // MARK: A clone

    /// A git repository from a remote (section 3): the address,
    /// confirmed; the key; a new folder; then the core fetches, checks and
    /// checks out. A refusal names what it found, and the folder goes to
    /// the Trash.
    func cloneWorkspace() async {
        let window = main.window
        guard let paths = await WorkspaceCreation.gitPaths(in: window) else { return }
        guard let picked = await WorkspaceCreation.askURL(
            title: LWS("Get a workspace from a server"),
            text: LWS("Type the server’s address, as the team gave it to you: an SSH or HTTPS address."),
            skip: LWS("Cancel"), in: window)
        else { return }
        guard await WorkspaceCreation.confirmServer(
            picked.view,
            title: LWS("Get the workspace from this server?"),
            text: LWS("Leyline gets the workspace from this address and checks every file before it writes any to this computer. A workspace with links, submodules or files that are too large is refused."),
            confirm: LWS("Continue"), in: window)
        else {
            DebugBridge.log("clone not confirmed")
            return
        }
        guard await acceptOldGit(paths, in: window) else { return }
        // An HTTPS remote takes a token, an SSH one a key.
        let https = GitHTTPS.isHTTPS(picked.url)
        var keyFile: String?
        if https {
            guard await GitHTTPS.tokenStep(for: picked.url, in: window) else { return }
        } else {
            guard let chosen = await choosePublicKey(host: picked.view.host, in: window) else { return }
            keyFile = chosen
        }
        // Into the Leyline folder, under the remote's name: joining asks
        // for nothing more (ADR 0033, section 9).
        let leyline = LeylineFolder.url
        do { try LeylineFolder.make(leyline) } catch {
            await WorkspaceCreation.tell(LWS("The workspace was not downloaded"), error.localizedDescription, in: window)
            return
        }
        let parent = leyline.path
        let name = LeylineFolder.freeName(Self.suggestedName(picked.view.shown), in: leyline)
        let askpass = GitHTTPS.askpass
        let sockets = GitHTTPS.socketFolder
        let keychain = LoginsHub.keychain
        let started = await offMain { () -> Result<GitClone, NewRepoFailure> in
            do {
                return .success(https
                    ? try gitCloneStartHttps(paths: paths, parent: parent, name: name, askpass: askpass, socketFolder: sockets, keychain: keychain)
                    : try gitCloneStart(paths: paths, parent: parent, name: name))
            } catch let f as NewRepoFailure { return .failure(f) } catch {
                return .failure(.Git(failure: .Failed(message: error.localizedDescription)))
            }
        }
        let clone: GitClone
        switch started {
        case let .success(made): clone = made
        case let .failure(failure):
            await WorkspaceCreation.tell(LWS("The workspace was not downloaded"), WorkspaceCreation.text(failure), in: window)
            return
        }
        DebugBridge.log("clone started path=\(clone.path().debugDescription)")
        let url = picked.url
        let progress = CloneProgressSheet(host: picked.view.host) { Task.detached { clone.cancel() } }
        progress.show(in: window)
        var tokenReplaced = false
        while true {
            let key = keyFile
            let result = await offMain { () -> Result<ClonedInfo, NewRepoFailure> in
                do { return .success(try clone.run(url: url, keyFile: key, limits: defaultLimits())) } catch let f as NewRepoFailure { return .failure(f) } catch {
                    return .failure(.Git(failure: .Failed(message: error.localizedDescription)))
                }
            }
            switch result {
            case let .success(info):
                progress.close()
                DebugBridge.log("clone done branch=\(info.branch) path=\(info.path.debugDescription)")
                await openClone(URL(fileURLWithPath: info.path, isDirectory: true), url: url, keyFile: keyFile)
                return
            case let .failure(.Git(.HostKey(prompt))):
                progress.close()
                let answer = Alerts.index(await Alerts.run(GitWorkspaceModel.hostKeyAlert(prompt), in: window))
                guard prompt.previous.isEmpty, answer == 1 else {
                    await discard(clone, reason: nil, in: window)
                    return
                }
                let kept = await offMain { () -> NewRepoFailure? in
                    do { try clone.confirmHostKey(token: prompt.token); return nil } catch let f as NewRepoFailure { return f } catch {
                        return .Git(failure: .Failed(message: error.localizedDescription))
                    }
                }
                if let kept {
                    await discard(clone, reason: kept, in: window)
                    return
                }
                DebugBridge.log("clone host key confirmed \(prompt.fingerprint)")
                progress.show(in: window)
            // A refused token: offer a new one, then clone once more.
            case let .failure(.Git(.Failed(message))) where https && !tokenReplaced && GitHTTPS.refusedHost(message) != nil:
                progress.close()
                tokenReplaced = true
                guard await GitHTTPS.offerNewToken(for: url, host: GitHTTPS.refusedHost(message) ?? picked.view.host, in: window) else {
                    await discard(clone, reason: nil, in: window)
                    return
                }
                progress.show(in: window)
            case let .failure(failure):
                progress.close()
                await discard(clone, reason: failure, in: window)
                return
            }
        }
    }

    /// The warning before a clone with a git that lacks the security fix
    /// (ADR 0025, section 1): a clone checks out what a server sent. The
    /// person can go on; no button is the default.
    private func acceptOldGit(_ paths: GitPaths, in window: NSWindow?) async -> Bool {
        let git = paths.git
        guard let info = await offMain({ try? gitProgramVersion(git: git) }), info.lacksSecurityFix else { return true }
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = LG("This git lacks a security fix")
        alert.informativeText = GitText.securityWarning(info) + "\n\n" + GitText.securityFixText
        alert.addButton(withTitle: LWS("Cancel")).keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: LG("Continue Anyway")).keyEquivalent = ""
        return Alerts.index(await Alerts.run(alert, in: window)) == 1
    }

    /// Moves the clone's folder to the Trash and says why.
    private func discard(_ clone: GitClone, reason: NewRepoFailure?, in window: NSWindow?) async {
        let folder = URL(fileURLWithPath: clone.path(), isDirectory: true)
        let trashed = await offMain { (try? FileManager.default.trashItem(at: folder, resultingItemURL: nil)) != nil }
        DebugBridge.log("clone discarded trashed=\(trashed) reason=\(reason.map { String(describing: $0).split(separator: "(").first.map(String.init) ?? "-" } ?? "stopped")")
        if case let .Refused(problem, path, _) = reason { DebugBridge.log("clone refused problem=\(problem) path=\(path.debugDescription)") }
        let place = trashed ? LWSf("The folder “%@” went to the Trash.", D(folder.lastPathComponent)) : LWSf("Leyline could not move the folder “%@” to the Trash. Remove it in the Finder.", D(folder.path))
        guard let reason else {
            if !trashed { await WorkspaceCreation.tell(LWS("The workspace was not downloaded"), place, in: window) }
            return
        }
        await WorkspaceCreation.tell(LWS("The workspace was not downloaded"), WorkspaceCreation.text(reason) + "\n\n" + place, in: window)
    }

    /// Opens a clone. The key is bound to its address in the workspace's
    /// local state before the workspace opens, so the first fetch by
    /// itself finds it.
    private func openClone(_ folder: URL, url: String, keyFile: String?) async {
        // Nothing to bind for HTTPS: the token is kept under the host.
        if let keyFile {
            let bound = await Self.bindCloneKey(keyFile, to: url, in: folder)
            DebugBridge.log("clone key bound=\(bound)")
        }
        await open(folder)
    }

    /// Binds `keyFile` to `url` in the local state of the clone at `folder`.
    static func bindCloneKey(_ keyFile: String, to url: String, in folder: URL) async -> Bool {
        // The path that the workspace opens with (`WorkspaceStore.open`):
        // local state is kept by it. The core names the clone by where its
        // links lead, such as `/private/var`, and opening drops `/private`.
        let path = folder.standardizedFileURL.path
        let keychain = LoginsHub.keychain
        let helpers = LoginsHub.helperPaths
        let minutes = LoginsHub.autoLockMinutes
        return await offMain { () -> Bool in
            guard let core = try? LeylineFFI.openWorkspace(path: path, limits: defaultLimits()),
                  let logins = try? openLogins(workspace: core, location: path, keychain: keychain, paths: helpers, autoLockMinutes: minutes)
            else { return false }
            return (try? logins.bindGitKey(url: url, keyFile: keyFile)) != nil
        }
    }

    /// The public key file that the server knows. Leyline reads only the
    /// public key; ssh and the agent sign with the private one.
    private func choosePublicKey(host: String, in window: NSWindow?) async -> String? {
        if let chosen = GitWorkspaceModel.debugKeyFile {
            GitWorkspaceModel.debugKeyFile = nil
            return chosen
        }
        let panel = PublicKeyPanel.make()
        panel.message = LWSf("Choose the public key file (.pub) that %@ knows. The SSH agent or ssh signs with the private key, which Leyline never reads.", D(host))
        panel.prompt = LWS("Choose")
        let response: NSApplication.ModalResponse
        if let window { response = await panel.beginSheetModal(for: window) } else { response = panel.runModal() }
        guard response == .OK, let url = panel.url else { return nil }
        return url.path
    }

    /// A folder name from the address's last part, without `.git`.
    nonisolated static func suggestedName(_ shown: String) -> String {
        let last = shown.split(whereSeparator: { $0 == "/" || $0 == ":" }).last.map(String.init) ?? ""
        let name = last.hasSuffix(".git") ? String(last.dropLast(4)) : last
        let clean = name.trimmingCharacters(in: .whitespaces)
        return clean.isEmpty || clean.hasPrefix(".") ? L("Untitled Workspace") : clean
    }

    // MARK: A second copy of an open workspace

    /// A second copy of an open workspace is refused: the alert says which
    /// one is open and from where, and Show selects it. Nothing is deleted
    /// or moved, so a clone that was just made stays on disk, and the text
    /// says where (HIG, Alerts: a title that says what happened, buttons
    /// that name their actions, the default one is the safe action).
    static func showAlreadyOpen(_ failure: OpenFailure, in window: NSWindow?, show: @MainActor (LoadedWorkspace) -> Void) async {
        guard let id = failure.openElsewhere, let open = WorkspaceStore.shared.workspace(id) else { return }
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = LWSf("“%@” is already open", open.name)
        alert.informativeText = failure.message
        alert.addButton(withTitle: LWS("Show"))
        alert.addButton(withTitle: LWS("Cancel")).keyEquivalent = "\u{1b}"
        guard Alerts.index(await Alerts.run(alert, in: window)) == 0,
              let still = WorkspaceStore.shared.workspace(id) else { return }
        DebugBridge.log("workspace already open shown name=\(still.name.debugDescription)")
        show(still)
    }

    // MARK: A .leyline file

    /// A single `.leyline` file (ADR 0015): a name and a place, then the
    /// core writes the file, which opens.
    func newFileWorkspace(named typed: String) async {
        let window = main.window
        guard let url = await NewWorkspace.choose(in: window, kind: .file, name: typed + ".leyline") else { return }
        let picked = url.lastPathComponent
        let fileName = picked.hasSuffix(".leyline") ? picked : picked + ".leyline"
        let name = NewWorkspace.name(String(fileName.dropLast(".leyline".count)), fallback: L("Untitled Workspace"))
        let parent = url.deletingLastPathComponent().path
        let made = await offMain { () -> Result<CreatedWorkspace, ObjectWriteError> in
            do { return .success(try createFileWorkspace(path: parent, fileName: fileName, name: name, limits: defaultLimits())) } catch let e as ObjectWriteError {
                return .failure(e)
            } catch {
                return .failure(.Other(message: error.localizedDescription))
            }
        }
        switch made {
        case let .success(created):
            DebugBridge.log("workspace file created path=\(created.path.debugDescription)")
            await open(URL(fileURLWithPath: created.path))
        case let .failure(error):
            DebugBridge.log("workspace file not created")
            let failure = NewWorkspace.CreateFailure(error: error, folder: fileName, newFolder: true)
            await WorkspaceCreation.tell(L("The workspace was not created"), failure.message, in: window)
        }
    }

    // MARK: Keep History

    /// Opening a folder workspace without git offers to make it a
    /// repository (section 4). Not for a folder inside another repository.
    func offerGitRepository(_ workspace: LoadedWorkspace) async {
        guard Self.mayMakeRepository(workspace) else { return }
        let alert = NSAlert()
        alert.messageText = LWSf("Keep the history of “%@”?", workspace.name)
        alert.informativeText = LWS("Leyline then keeps the history of every change, and the workspace can get a server. The history takes only Leyline’s own files; other files in the folder stay as they are, outside it.")
        alert.addButton(withTitle: LWS("Keep History"))
        alert.addButton(withTitle: LWS("Not Now")).keyEquivalent = "\u{1b}"
        guard Alerts.index(await Alerts.run(alert, in: main.window)) == 0 else {
            DebugBridge.log("git repository not now")
            return
        }
        await makeGitRepository(workspace)
    }

    /// A folder workspace with no git repository at or above it.
    static func mayMakeRepository(_ workspace: LoadedWorkspace) -> Bool {
        !workspace.isFile && !workspace.writing.gitWorkingTree && !workspace.writing.gitRepositoryAbove && workspace.writing.refusal == nil
    }

    /// Runs `git init`, reads the workspace again and commits Leyline's
    /// own files; lists the others, which stay uncommitted.
    func makeGitRepository(_ workspace: LoadedWorkspace) async {
        let window = main.window
        guard let paths = await WorkspaceCreation.gitPaths(in: window) else { return }
        let path = workspace.url.path
        let made = await offMain { () -> NewRepoFailure? in
            do { try gitInitWorkspace(paths: paths, path: path); return nil } catch let f as NewRepoFailure { return f } catch {
                return .Git(failure: .Failed(message: error.localizedDescription))
            }
        }
        if let made {
            await WorkspaceCreation.tell(LWS("The workspace has no history yet"), WorkspaceCreation.text(made), in: window)
            return
        }
        DebugBridge.log("git init done path=\(path.debugDescription)")
        guard await WorkspaceStore.shared.reload(workspace.id), let now = WorkspaceStore.shared.workspace(workspace.id) else { return }
        let model = GitModels.shared.model(now.id)
        // The status of a repository without a remote is refused; its
        // changes are read on their own.
        guard let repo = await model.openRepoQuietly() else {
            await WorkspaceCreation.tell(LWS("The history was not started"), model.refusal ?? "", in: window)
            return
        }
        let read = await NoteWrites.shared.git { try repo.changes() }
        guard case let .success(changes) = read else {
            if case let .failure(failure) = read {
                await WorkspaceCreation.tell(LWS("The history was not started"), GitText.failure(failure), in: window)
            }
            return
        }
        let ours = changes.filter { $0.leyline }.map(\.path)
        let others = changes.filter { !$0.leyline }.map(\.path)
        // Git lists no Leyline file when `.gitignore` ignores them or a
        // repository inside the folder holds them: `git init` has run, so
        // say why nothing follows.
        guard !ours.isEmpty else {
            DebugBridge.log("git repository nothing to commit others=\(others)")
            await WorkspaceCreation.tell(LWS("No Leyline file is in the history"), LWS("Leyline started the history of this folder, but none of Leyline’s files can be added to it: a .gitignore file leaves them out, or they belong to another history inside this folder. Change that, then add them with another tool."), in: window)
            return
        }
        guard await firstCommit(of: now, paths: ours) else { return }
        GitAutos.shared.begin(now)
        if !others.isEmpty {
            DebugBridge.log("git repository other files=\(others)")
            let alert = NSAlert()
            alert.messageText = LWS("Other files stay out of the history")
            alert.informativeText = LWSf("These files are not Leyline’s, so the history left them out: %@. Add them with Sync › Add to History…, or with another tool.", GitText.list(others))
            alert.addButton(withTitle: LWS("OK"))
            _ = await Alerts.run(alert, in: window)
        }
        await addServer(to: now)
    }
}
