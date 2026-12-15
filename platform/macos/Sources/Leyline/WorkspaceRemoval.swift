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

    /// File › Remove Workspace…: one alert that names what goes, with
    /// Forget on This Computer and Move to Trash. Cancel is the default.
    func removeWorkspace(_ workspace: LoadedWorkspace) async {
        let window = main.window
        let git = GitWorkspaceModel.isGitWorkspace(workspace)
        let notSent = git ? GitModels.shared.existing(workspace.id)?.status?.notPushedCount ?? 0 : 0
        let drafts = workspace.drafts?.list().count ?? 0
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = LWSf("Remove “%@”?", workspace.name)
        alert.informativeText = Self.removalText(workspace, git: git, notSent: Int(notSent), drafts: drafts)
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
    /// both; the folder or file for Move to Trash; and for git, that the
    /// server's copy stays and what was not sent.
    static func removalText(_ workspace: LoadedWorkspace, git: Bool, notSent: Int, drafts: Int) -> String {
        var lines: [String] = []
        lines.append(LWS("Forget on This Computer closes the workspace and removes what Leyline keeps about it on this computer: its logins and settings, the git author and key, and its place in Open Recent."))
        if drafts > 0 { lines.append(LWSf("Its %lld unsaved drafts are removed too.", Int64(drafts))) }
        lines.append(workspace.isFile
            ? LWSf("Move to Trash also moves the file “%@” to the Trash.", D(workspace.url.path))
            : LWSf("Move to Trash also moves the folder “%@”, with every file in it, to the Trash.", D(workspace.url.path)))
        if git {
            lines.append(LWS("The copy on the remote stays."))
            if notSent > 0 { lines.append(LWSf("%lld commits were not pushed to the remote; they are only in this folder.", Int64(notSent))) }
        }
        return lines.joined(separator: "\n\n")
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
        Task { await addServer(to: w) }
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
