import AppKit
import Foundation
import LeylineKit
import Testing
@testable import Leyline

// What a new user meets first: the main window's toolbar and the sidebar's
// menu. In the serialized suite of the note editing tests: each main window
// takes over the workspace store's callbacks.
extension NoteEditingTests {
    private func withMainWindow(_ body: (MainWindowController, LoadedWorkspace) async throws -> Void) async throws {
        _ = NSApplication.shared
        let example = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("fixtures/example-workspace")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("leyline-test-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: example, to: dir)
        let main = MainWindowController()
        main.window?.setFrameAutosaveName("")
        guard case let .success(workspace) = await WorkspaceStore.shared.open(dir) else { throw CocoaError(.fileReadUnknown) }
        defer {
            WorkspaceStore.shared.close(workspace.id)
            main.close()
            try? FileManager.default.removeItem(at: dir)
        }
        try await body(main, workspace)
    }

    /// An item whose view alone is hidden still draws an empty round button
    /// (issue #59).
    @Test func aWorkspaceWithoutGitHasNoGitToolbarItem() async throws {
        try await withMainWindow { main, _ in
            main.window?.layoutIfNeeded()
            let item = try #require(main.gitItem)
            #expect(main.currentGitWorkspace == nil)
            #expect(item.isHidden)
        }
    }

    /// The workspace row's menu closes that workspace (issue #69).
    @Test func theWorkspaceRowsMenuClosesIt() async throws {
        try await withMainWindow { main, workspace in
            let items = main.objectMenuItems(for: .workspace(workspace))
            let close = try #require(items.last)
            #expect(close.title == L("Close Workspace"))
            let action = try #require(close.action)
            #expect(NSApplication.shared.sendAction(action, to: close.target, from: close))
            for _ in 0..<200 where WorkspaceStore.shared.workspace(workspace.id) != nil {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(WorkspaceStore.shared.workspace(workspace.id) == nil)
        }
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
