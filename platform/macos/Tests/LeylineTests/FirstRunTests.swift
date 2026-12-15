import AppKit
import Foundation
import LeylineKit
import Testing
@testable import Leyline

// What a new user meets first: the main window's toolbar and the sidebar's
// menu. In the serialized suite of the note editing tests: each main window
// takes over the workspace store's callbacks.
extension NoteEditingTests {
    /// A copy of the example workspace, opened.
    private func openCopy() async throws -> (URL, LoadedWorkspace) {
        let example = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("fixtures/example-workspace")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("leyline-test-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: example, to: dir)
        guard case let .success(workspace) = await WorkspaceStore.shared.open(dir) else { throw CocoaError(.fileReadUnknown) }
        return (dir, workspace)
    }

    private func discard(_ dir: URL, _ workspace: LoadedWorkspace) {
        WorkspaceStore.shared.close(workspace.id)
        try? FileManager.default.removeItem(at: dir)
    }

    /// ADR 0029: no Git button in the toolbar; each git workspace's status
    /// is a line in the sidebar. (A hidden item's empty round button was
    /// issue #59.)
    @Test func theToolbarHasNoGitItem() async throws {
        _ = NSApplication.shared
        let main = MainWindowController()
        main.window?.setFrameAutosaveName("")
        let (dir, workspace) = try await openCopy()
        defer {
            discard(dir, workspace)
            main.close()
        }
        main.window?.layoutIfNeeded()
        let identifiers = main.window?.toolbar?.items.map(\.itemIdentifier.rawValue) ?? []
        #expect(!identifiers.isEmpty)
        #expect(!identifiers.contains("git"))
        #expect(main.currentGitWorkspace == nil)
    }

    /// The workspace row's menu closes that workspace, also when another one
    /// is the current workspace (issue #69).
    @Test func theWorkspaceRowsMenuClosesThatWorkspace() async throws {
        _ = NSApplication.shared
        let main = MainWindowController()
        main.window?.setFrameAutosaveName("")
        let (firstDir, first) = try await openCopy()
        let (secondDir, second) = try await openCopy()
        defer {
            discard(firstDir, first)
            discard(secondDir, second)
            main.close()
        }
        let space = try #require(second.tree.spaces.first)
        main.show(.overview(workspace: second.id, space: space.folder, locationFile: nil))
        #expect(main.currentWorkspace?.id == second.id)

        let close = try #require(main.objectMenuItems(for: .workspace(first)).first { $0.accessibilityIdentifier() == "sidebar.closeWorkspace" })
        #expect(close.title == L("Close Workspace"))
        let action = try #require(close.action)
        #expect(NSApplication.shared.sendAction(action, to: close.target, from: close))
        for _ in 0..<200 where WorkspaceStore.shared.workspace(first.id) != nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(WorkspaceStore.shared.workspace(first.id) == nil)
        #expect(WorkspaceStore.shared.workspace(second.id) != nil)
    }
}

extension NoteEditingTests {
    /// A folder that was open at the last quit and has lost its
    /// `leyline.yml` is not skipped without a word (issue #75): the person
    /// is told it is no longer a workspace, and the file is added only when
    /// they choose Create.
    @Test func aRestoredFolderWithoutItsWorkspaceFileIsOffered() async throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("leyline-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer {
            Alerts.answer = nil
            if let opened = WorkspaceStore.shared.workspace(at: dir) { WorkspaceStore.shared.close(opened.id) }
            try? FileManager.default.removeItem(at: dir)
        }
        let delegate = AppDelegate()
        var asked: [String] = []
        Alerts.answer = { alert in
            asked.append(alert.messageText)
            return 1
        }
        await delegate.restore([dir])
        #expect(asked == [Lf("“%@” is no longer a workspace", dir.lastPathComponent)])
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("leyline.yml").path))
        #expect(WorkspaceStore.shared.workspace(at: dir) == nil)

        Alerts.answer = { _ in 0 }
        await delegate.restore([dir])
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("leyline.yml").path))
        #expect(WorkspaceStore.shared.workspace(at: dir) != nil)
    }
}

/// Which stops offer no choice of login (issue #68).
@Suite struct SSHNetworkFailureTests {
    @Test func onlyNetworkFailuresAreNetworkFailures() {
        #expect(SSHState.unreachable("no answer").isNetworkFailure)
        #expect(SSHState.ended(.unreachable(SSHOutcome.unresolvedName)).isNetworkFailure)
        #expect(!SSHState.ended(.rejected).isNetworkFailure)
        #expect(!SSHState.stopped("no key in the agent", hard: false).isNetworkFailure)
        #expect(!SSHState.idle.isNetworkFailure)
    }
}
