import AppKit
import Foundation
import Testing
@testable import Leyline

// A first git workspace on a fresh profile: New Workspace stops at "Choose
// the git program first", Open Settings shows the Git pane, and the step
// goes on from where it was left once a program is chosen. In the serialized
// suite of the note editing tests: `Alerts.answer` and the git program are
// shared.
extension NoteEditingTests {
    private func settingsWindow() throws -> NSWindow {
        try #require(SettingsWindowController.shared.window)
    }

    @MainActor @Test func openSettingsShowsTheGitPaneAndTheStepGoesOnAfterAProgramIsChosen() async throws {
        GitPlace.testGit = nil
        defer { GitPlace.testGit = nil; Alerts.answer = nil }
        var titles: [String] = []
        // Open Settings is the first button.
        Alerts.answer = { titles.append($0.messageText); return 0 }
        let step = Task { @MainActor in await WorkspaceCreation.gitPaths(in: nil) }
        for _ in 0..<300 where !(try settingsWindow()).isVisible { try await Task.sleep(for: .milliseconds(10)) }
        #expect(titles == [LWS("Choose the git program first")])
        #expect(try settingsWindow().isVisible)
        #expect(SettingsWindowController.shared.pane == .git, "Open Settings opens the Git pane, not the Vaults pane")
        // The person chooses a program in the pane and closes Settings.
        GitPlace.testGit = "/usr/bin/git"
        try settingsWindow().close()
        let paths = await step.value
        #expect(paths?.git == "/usr/bin/git", "the step goes on with the chosen program")
    }

    @MainActor @Test func closingSettingsWithoutAProgramStopsTheStepAndCancelAsksNothingMore() async throws {
        GitPlace.testGit = nil
        defer { Alerts.answer = nil }
        Alerts.answer = { _ in 0 }
        let step = Task { @MainActor in await WorkspaceCreation.gitPaths(in: nil) }
        for _ in 0..<300 where !(try settingsWindow()).isVisible { try await Task.sleep(for: .milliseconds(10)) }
        try settingsWindow().close()
        #expect(await step.value == nil)
        // Cancel at the alert never opens Settings.
        Alerts.answer = { $0.buttons.count - 1 }
        #expect(await WorkspaceCreation.gitPaths(in: nil) == nil)
    }
}
