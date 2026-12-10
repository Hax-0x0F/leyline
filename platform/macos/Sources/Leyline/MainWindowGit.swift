import AppKit
import LeylineFFI

extension Notification.Name {
    /// A workspace's git status was read; `object` is its id.
    static let gitStatusChanged = Notification.Name("LeylineGitStatusChanged")
}

/// Git in the main window: a toolbar item with the current workspace's
/// status, which opens its git window, and the Git menu's commands. Every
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

    func gitToolbarItem(_ item: NSToolbarItem) -> NSToolbarItem {
        gitButton.bezelStyle = .toolbar
        gitButton.imagePosition = .imageLeading
        gitButton.image = NSImage(systemSymbolName: "arrow.triangle.branch", accessibilityDescription: nil)
        gitButton.target = self
        gitButton.action = #selector(showGit(_:))
        gitButton.setAccessibilityIdentifier("toolbar.git")
        item.view = gitButton
        gitItem = item
        item.label = LG("Git")
        item.paletteLabel = LG("Git")
        NotificationCenter.default.addObserver(forName: .gitStatusChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateGitButton() }
        }
        updateGitButton()
        return item
    }

    /// Shows the last status of the current workspace that its git window
    /// read. Hidden for a workspace that is not a git working tree.
    func updateGitButton() {
        // The item, not only its view: an item with a hidden view still
        // draws an empty round button (issue #59).
        guard let workspace = currentGitWorkspace else {
            gitItem?.isHidden = true
            gitButton.title = ""
            return
        }
        gitItem?.isHidden = false
        // The last status the git window read: nothing runs git for the
        // toolbar alone.
        let model = GitModels.shared.model(workspace.id)
        let words: String
        if let status = model.status {
            words = GitText.summary(status)
        } else if model.refusal != nil {
            words = LG("No git operations")
        } else {
            words = LG("Git")
        }
        gitButton.title = words
        gitButton.toolTip = LGf("Git in %@", workspace.name)
        gitButton.setAccessibilityLabel(LGf("Git in %@: %@", workspace.name, words))
    }
}
