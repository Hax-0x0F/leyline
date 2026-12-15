import AppKit
import Foundation
import Testing
@testable import Leyline

// A first git workspace on a fresh profile: with a git on this Mac, the
// first one that Settings offers is used and remembered without a question.
// With none, New Workspace stops at "Choose the git program first", Open
// Settings shows the Git pane, and the step goes on from where it was left
// once a program is chosen. In the serialized suite of the note editing
// tests: `Alerts.answer` and the git program are shared.
extension NoteEditingTests {
    private func settingsWindow() throws -> NSWindow {
        try #require(SettingsWindowController.shared.window)
    }

    /// A fresh profile: no program chosen, none from a launch argument.
    @MainActor private func freshProfile(offering offered: [String]) {
        GitPlace.testGit = nil
        GitPlace.testSuggestions = offered
        GitPlace.setGitProgram(nil)
    }

    @MainActor private func endFreshProfile() async {
        GitPlace.testGit = nil
        GitPlace.testSuggestions = nil
        Alerts.answer = nil
        await GitProgramModel.shared.choose(nil)
    }

    @MainActor @Test func theFirstGitWorkspaceUsesTheFirstGitSettingsOffersWithoutAsking() async throws {
        freshProfile(offering: ["/usr/bin/git", "/opt/example/bin/git"])
        var titles: [String] = []
        Alerts.answer = { titles.append($0.messageText); return 0 }
        let paths = await WorkspaceCreation.gitPaths(in: nil)
        #expect(paths?.git == "/usr/bin/git", "the first one offered")
        #expect(titles.isEmpty, "no stop, and no alert about the git that lacks the security fix: \(titles)")
        #expect(LocalDefaults.store.string(forKey: GitPlace.gitKey) == "/usr/bin/git", "remembered, as if Use had been clicked")
        #expect(GitProgramModel.shared.path == "/usr/bin/git", "Settings and the sidebar's git line show it")
        // The next step finds it chosen and asks nothing either.
        #expect(await WorkspaceCreation.gitPaths(in: nil)?.git == "/usr/bin/git")
        #expect(titles.isEmpty)
        await endFreshProfile()
    }

    @MainActor @Test func aProgramThatWasChosenIsNotReplacedByTheOfferedOne() async throws {
        freshProfile(offering: ["/usr/bin/git"])
        GitPlace.setGitProgram("/opt/example/bin/git")
        Alerts.answer = { _ in Issue.record("nothing is asked"); return 0 }
        #expect(await WorkspaceCreation.gitPaths(in: nil)?.git == "/opt/example/bin/git")
        #expect(LocalDefaults.store.string(forKey: GitPlace.gitKey) == "/opt/example/bin/git")
        GitPlace.setGitProgram(nil)
        await endFreshProfile()
    }

    @MainActor @Test func aMacWithNoGitKeepsTheStopAndAGitThatCannotRunKeepsItToo() async throws {
        // Nothing offered.
        freshProfile(offering: [])
        var titles: [String] = []
        // Cancel is the last button: Settings does not open.
        Alerts.answer = { titles.append($0.messageText); return $0.buttons.count - 1 }
        #expect(await WorkspaceCreation.gitPaths(in: nil) == nil)
        #expect(titles == [LWS("Choose the git program first")])
        #expect(LocalDefaults.store.string(forKey: GitPlace.gitKey) == nil)
        // Offered, but `git --version` fails (the shim of a Mac without the
        // developer tools does this): the stop stays.
        titles = []
        GitPlace.testSuggestions = ["/usr/bin/false"]
        #expect(await WorkspaceCreation.gitPaths(in: nil) == nil)
        #expect(titles == [LWS("Choose the git program first")])
        #expect(LocalDefaults.store.string(forKey: GitPlace.gitKey) == nil, "a git that cannot run is not kept as the choice")
        #expect(GitProgramModel.shared.path == nil)
        // The next step asks again; it does not go on with the broken one.
        titles = []
        #expect(await WorkspaceCreation.gitPaths(in: nil) == nil)
        #expect(titles == [LWS("Choose the git program first")])
        #expect(LocalDefaults.store.string(forKey: GitPlace.gitKey) == nil)
        await endFreshProfile()
    }

    @MainActor @Test func openSettingsShowsTheGitPaneAndTheStepGoesOnAfterAProgramIsChosen() async throws {
        freshProfile(offering: [])
        defer { GitPlace.testGit = nil; GitPlace.testSuggestions = nil; Alerts.answer = nil }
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
        freshProfile(offering: [])
        defer { GitPlace.testSuggestions = nil; Alerts.answer = nil }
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
