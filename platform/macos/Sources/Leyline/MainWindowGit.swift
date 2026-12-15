import AppKit
import LeylineFFI

extension Notification.Name {
    /// A workspace's git status was read; `object` is its id.
    static let gitStatusChanged = Notification.Name("LeylineGitStatusChanged")
}

/// Git in the main window: the Git menu's commands (ADR 0029: no toolbar
/// item; each git workspace's status is a line in the sidebar). Every
/// command opens the git window, so its alerts and sheets have one place.
extension MainWindowController {
    /// The current workspace if it is a git working tree with `.git` at its
    /// top. Read from the core, without running git.
    var currentGitWorkspace: LoadedWorkspace? {
        currentWorkspace.flatMap { GitWorkspaceModel.isGitWorkspace($0) ? $0 : nil }
    }

    @objc func showGit(_ sender: Any?) {
        if let workspace = currentGitWorkspace { GitWindows.shared.show(workspace) }
    }

    @objc func gitCommit(_ sender: Any?) { runGit { await $0.commit() } }
    @objc func gitFetch(_ sender: Any?) { runGit { await $0.fetch() } }
    @objc func gitPull(_ sender: Any?) { runGit { await $0.pull() } }
    @objc func gitPush(_ sender: Any?) { runGit { await $0.push() } }

    private func runGit(_ operation: @escaping @MainActor (GitWorkspaceModel) async -> Void) {
        guard let workspace = currentGitWorkspace else { return }
        GitWindows.shared.show(workspace)
        let model = GitModels.shared.model(workspace.id)
        Task { await operation(model) }
    }

    func validateGitItem(_ item: NSMenuItem) -> Bool {
        guard let workspace = currentGitWorkspace else {
            item.toolTip = currentWorkspace == nil ? nil : LG("This workspace is not a git repository with its .git folder at the top.")
            return false
        }
        item.toolTip = nil
        if item.action == #selector(showGit(_:)) { return true }
        let model = GitModels.shared.existing(workspace.id)
        return model?.busy == nil
    }
}
