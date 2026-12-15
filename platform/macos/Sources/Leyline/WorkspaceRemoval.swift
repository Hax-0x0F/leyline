import AppKit
import LeylineFFI
import LeylineKit

// Rename and Remove of a workspace (ADR 0030, section 5). A rename changes
// `name` in `leyline.yml` as a write like any other, so in a git workspace
// it is committed as a save; the folder or file keeps its name. Remove
// forgets the workspace on this computer, and Move to Trash also moves the
// folder or file to the system Trash, after one alert that names what goes
// (HIG, Alerts).

extension NoteWrites {
    /// Renames the workspace in its folder or `.leyline` file, in the same
    /// queue as every other write.
    func renameWorkspace(_ core: OpenWorkspace, name: String, base: String) -> ObjectSaveResult {
        if let file = core.file() {
            let step = saveInFile(file, check: { try file.workspaceRenameChange(name: name, baseVersion: base) },
                                  failure: { ($0 as? ObjectWriteError) ?? .Other(message: $0.localizedDescription) })
            switch step {
            case let .success(.saved(saved, change)):
                return .saved(path: change.path(), version: saved.version ?? "", id: "", read: ReadWorkspace(saved.workspace))
            case let .success(.failed(failure)):
                return .fileFailed(failure)
            case let .failure(error):
                return .failed(error)
            }
        }
        do {
            let read = try core.renameWorkspace(name: name, baseVersion: base)
            return .saved(path: "leyline.yml", version: read.workspaceFileVersion() ?? "", id: "", read: ReadWorkspace(read))
        } catch let error as ObjectWriteError {
            return .failed(error)
        } catch {
            return .failed(.Other(message: error.localizedDescription))
        }
    }
}

/// The keychain store that can also remove items: Forget on This Computer
/// removes this location's local state.
extension KeychainLocalState: KeychainEraser {
    func delete(service: String, account: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.Failed(message: Self.describe(status))
        }
    }
}

#if DEBUG
extension MemoryLocalState: KeychainEraser {
    func delete(service: String, account: String) throws { remove(account) }
}
#endif

extension AppDelegate {
    // MARK: Rename

    /// File › Rename Workspace…: the name in `leyline.yml`. The folder or
    /// file on disk keeps its name.
    func renameWorkspace(_ workspace: LoadedWorkspace) async {
        let window = main.window
        guard let base = workspace.core.workspaceFileVersion() else {
            await WorkspaceCreation.tell(LWS("The workspace was not renamed"), LWS("Its leyline.yml could not be read."), in: window)
            return
        }
        let field = NSTextField(string: workspace.name)
        field.placeholderString = L("Name")
        field.setAccessibilityLabel(L("Name"))
        field.setAccessibilityIdentifier("renameWorkspace.name")
        field.widthAnchor.constraint(greaterThanOrEqualToConstant: 260).isActive = true
        field.setFrameSize(NSSize(width: 260, height: 22))
        let alert = NSAlert()
        alert.messageText = LWSf("Rename “%@”", workspace.name)
        alert.informativeText = workspace.isFile
            ? LWSf("The new name is saved in the workspace. The file “%@” keeps its name.", D(workspace.url.lastPathComponent))
            : LWSf("The new name is saved in the workspace. The folder “%@” keeps its name.", D(workspace.url.lastPathComponent))
        alert.accessoryView = field
        alert.addButton(withTitle: LWS("Rename"))
        alert.addButton(withTitle: LWS("Cancel")).keyEquivalent = "\u{1b}"
        alert.window.initialFirstResponder = field
        guard Alerts.index(await Alerts.run(alert, in: window)) == 0 else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != workspace.name else { return }
        let core = workspace.core
        switch await NoteWrites.shared.renameWorkspace(core, name: name, base: base) {
        case let .saved(_, _, _, read):
            WorkspaceStore.shared.replace(workspace.id, with: read)
            DebugBridge.log("workspace renamed name=\(name.debugDescription)")
        case let .failed(error):
            DebugBridge.log("workspace not renamed")
            await WorkspaceCreation.tell(LWS("The workspace was not renamed"), ObjectText.reason(error), in: window)
        case let .fileFailed(failure):
            _ = await FileSaveFlow.resolve(failure, in: workspace, window: window)
            _ = await WorkspaceStore.shared.reload(workspace.id)
        }
    }

    // MARK: Remove

    enum RemoveChoice: Equatable { case forget, trash }

    /// What Leyline knows about the workspace's remote when it asks to
    /// remove it. Only a remote that was seen allows saying that its copy
    /// stays: a status that could not be read is never taken for one.
    enum RemoteState: Equatable { case set, none, unknown }

    /// The remote, from what the git model read: a status exists only for a
    /// branch with an upstream (the remote, by the glossary), and the core
    /// refuses a repository without one with `NoUpstream`.
    static func remoteState(_ model: GitWorkspaceModel?) -> RemoteState {
        guard let model else { return .unknown }
        if case .refused(.NoUpstream) = model.availability { return .none }
        if model.availability == .ready, model.status != nil { return .set }
        return .unknown
    }

    /// File › Remove Workspace…: one alert that names what goes, with
    /// Forget on This Computer and Move to Trash. Cancel is the default.
    func removeWorkspace(_ workspace: LoadedWorkspace) async {
        let window = main.window
        let git = GitWorkspaceModel.isGitWorkspace(workspace)
        var remote = RemoteState.unknown
        var notSent = 0
        if git {
            // Local reads only: the remote is never reached. The model may
            // not have read the repository yet (nothing selected, no line).
            let model = GitModels.shared.model(workspace.id)
            await model.refresh(quiet: true)
            remote = Self.remoteState(model)
            notSent = Int(model.status?.notPushedCount ?? 0)
        }
        let drafts = workspace.drafts?.list().count ?? 0
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = LWSf("Remove “%@”?", workspace.name)
        alert.informativeText = Self.removalText(workspace, git: git, remote: remote, notSent: notSent, drafts: drafts)
        alert.addButton(withTitle: LWS("Cancel")).keyEquivalent = "\r"
        alert.addButton(withTitle: LWS("Forget on This Computer")).keyEquivalent = ""
        let trash = alert.addButton(withTitle: LWS("Move to Trash"))
        trash.keyEquivalent = ""
        trash.hasDestructiveAction = true
        let choice: RemoveChoice
        switch Alerts.index(await Alerts.run(alert, in: window)) {
        case 1: choice = .forget
        case 2: choice = .trash
        default:
            DebugBridge.log("workspace remove cancelled")
            return
        }
        await remove(workspace, choice: choice)
    }

    /// What goes, in words: local state, drafts and the recent entry for
    /// both; the folder or file for Move to Trash; and for git, whether the
    /// remote keeps a copy (only if one was seen) or this is the only one,
    /// and what was not sent.
    static func removalText(_ workspace: LoadedWorkspace, git: Bool, remote: RemoteState, notSent: Int, drafts: Int) -> String {
        var lines: [String] = []
        lines.append(LWS("Forget on This Computer closes the workspace and removes what Leyline keeps about it on this computer: its logins and settings, the git author and key, and its place in Open Recent."))
        if drafts > 0 { lines.append(LWSf("Its %lld unsaved drafts are removed too.", Int64(drafts))) }
        let shown = D(shortPath(workspace.url.path))
        lines.append(workspace.isFile
            ? LWSf("Move to Trash also moves the file “%@” to the Trash.", shown)
            : LWSf("Move to Trash also moves the folder “%@”, with every file in it, to the Trash.", shown))
        if git {
            switch remote {
            case .set: lines.append(LWS("The copy on the remote stays."))
            case .none: lines.append(LWS("This workspace has no remote, so this folder holds the only copy. Move to Trash removes it."))
            case .unknown: lines.append(LWS("Leyline could not tell whether this workspace has a remote. If it has none, this folder holds the only copy, and Move to Trash removes it."))
            }
            if notSent > 0 { lines.append(LWSf("Commits not pushed to the remote: %lld. They are only in this folder.", Int64(notSent))) }
        }
        return lines.joined(separator: "\n\n")
    }

    /// A long path for the alert: the home folder as `~`, and when it is
    /// still longer than `limit`, the first folder, an ellipsis and the last
    /// two names. The folder's own name is never cut.
    nonisolated static func shortPath(_ path: String, limit: Int = 44, home: String = NSHomeDirectory()) -> String {
        var text = path
        if !home.isEmpty, home != "/", text == home || text.hasPrefix(home + "/") { text = "~" + text.dropFirst(home.count) }
        guard text.count > limit else { return text }
        let parts = text.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard parts.count > 3 else { return text }
        let lead = text.hasPrefix("/") ? "/" : ""
        for kept in [2, 1] {
            let tail = parts.suffix(kept).joined(separator: "/")
            let short = lead + parts[0] + "/…/" + tail
            if short.count <= limit || kept == 1 { return short }
        }
        return text
    }

    /// Closes the workspace, removes its drafts, local state and recent
    /// entry, and for `.trash` moves the folder or file to the Trash.
    func remove(_ workspace: LoadedWorkspace, choice: RemoveChoice) async {
        let window = main.window
        let url = workspace.url
        let id = workspace.tree.workspace.id
        let drafts = workspace.drafts
        guard await main.closeNow(workspace: workspace) else { return }
        GitModels.shared.close(workspace.id)
        let keychain = LoginsHub.keychain
        let forgot = await offMain { () -> Bool in
            if let drafts { for draft in drafts.list() { try? drafts.remove(note: draft.note) } }
            guard let eraser = keychain as? KeychainEraser else { return false }
            return (try? forgetLocalState(location: url.path, workspaceId: id, keychain: keychain, eraser: eraser)) != nil
        }
        WorkspaceStore.shared.forget(url)
        DebugBridge.log("workspace forgotten localState=\(forgot)")
        guard choice == .trash else { return }
        let trashed = await offMain { (try? FileManager.default.trashItem(at: url, resultingItemURL: nil)) != nil }
        DebugBridge.log("workspace trashed=\(trashed) path=\(url.path.debugDescription)")
        if !trashed {
            await WorkspaceCreation.tell(LWS("The workspace was not moved to the Trash"), LWSf("Leyline forgot it on this computer, but could not move “%@” to the Trash. Move it in the Finder.", D(url.path)), in: window)
        }
    }

    // MARK: Commands

    @objc func renameWorkspaceCommand(_ sender: Any?) {
        guard let w = main.currentWorkspace else { return }
        Task { await renameWorkspace(w) }
    }

    @objc func removeWorkspaceCommand(_ sender: Any?) {
        guard let w = main.currentWorkspace else { return }
        Task { await removeWorkspace(w) }
    }

    @objc func makeGitRepositoryCommand(_ sender: Any?) {
        guard let w = main.currentWorkspace else { return }
        Task { await makeGitRepository(w) }
    }

    @objc func addGitServerCommand(_ sender: Any?) {
        guard let w = main.currentWorkspace else { return }
        Task { await addServer(to: w, fromMenu: true) }
    }

    /// Whether a workspace command of this file can run now.
    func validateWorkspaceCommand(_ action: Selector?) -> Bool? {
        let w = main?.currentWorkspace
        switch action {
        case #selector(renameWorkspaceCommand(_:)): return w.map { $0.writing.refusal == nil || $0.isFile } ?? false
        case #selector(removeWorkspaceCommand(_:)): return w != nil
        case #selector(makeGitRepositoryCommand(_:)): return w.map(Self.mayMakeRepository) ?? false
        case #selector(addGitServerCommand(_:)): return w.map(mayAddServer) ?? false
        default: return nil
        }
    }
}
