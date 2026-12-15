import AppKit
import LeylineFFI
import Testing
@testable import Leyline

// The next step stays visible when the workspace the person looks at has
// nothing open (issue #86). In the serialized suite of the note editing
// tests: each main window takes over the workspace store's callbacks.
extension NoteEditingTests {
    enum CloseCommand: CaseIterable { case menuBar, sidebar }

    private func temporaryFolder() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("leyline-test-\(UUID().uuidString)")
    }

    /// A copy of the example workspace, which has spaces.
    private func openExample() async throws -> (URL, LoadedWorkspace) {
        let example = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("fixtures/example-workspace")
        let dir = temporaryFolder()
        try FileManager.default.copyItem(at: example, to: dir)
        guard case let .success(workspace) = await WorkspaceStore.shared.open(dir) else { throw CocoaError(.fileReadUnknown) }
        return (dir, workspace)
    }

    /// A new workspace, which has no spaces.
    private func openEmpty(_ name: String) async throws -> (URL, LoadedWorkspace) {
        let dir = temporaryFolder()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let folder = try await NewWorkspace.create(in: dir, newFolder: name, name: name).get()
        guard case let .success(workspace) = await WorkspaceStore.shared.open(folder) else { throw CocoaError(.fileReadUnknown) }
        return (dir, workspace)
    }

    private func discard(_ opened: [(URL, LoadedWorkspace)], _ main: MainWindowController) {
        Alerts.answer = nil
        for (dir, workspace) in opened {
            WorkspaceStore.shared.close(workspace.id)
            try? FileManager.default.removeItem(at: dir)
        }
        main.close()
    }

    private func mainWindow() -> MainWindowController {
        _ = NSApplication.shared
        let main = MainWindowController()
        main.window?.setFrameAutosaveName("")
        return main
    }

    private func offersNewSpace(_ main: MainWindowController, in workspace: LoadedWorkspace) -> Bool {
        guard case let .noSpaces(id, _, _, canAdd) = main.placeholderContent else { return false }
        return id == workspace.id && canAdd
    }

    @Test func aNewWorkspaceIsShownAndSelectedWhileAnotherHasTabs() async throws {
        let main = mainWindow()
        let example = try await openExample()
        main.didOpen(example.1)
        let tab = try #require(main.selected)
        let new = try await openEmpty("Home network")
        defer { discard([example, new], main) }
        main.didOpen(new.1)

        #expect(offersNewSpace(main, in: new.1))
        #expect(main.currentWorkspace?.id == new.1.id)
        #expect(main.sidebar.selectedWorkspace?.id == new.1.id)
        // The other workspace's tab stays open, off screen: no command and
        // no key reaches it.
        #expect(main.tabs.map(\.id) == [tab.id])
        #expect(main.selected == nil)
        #expect(tab.controller.view.superview == nil)

        // File > New Space… targets the workspace on screen and names it.
        var said: [String] = []
        Alerts.answer = { alert in
            said.append(alert.informativeText)
            return 1
        }
        await main.createSpace()
        #expect(said == [LOf("The space will be created in the workspace “%@”. Its form opens next, and its folder is made when you save it.", "Home network")])
        #expect(offersNewSpace(main, in: new.1))

        // Selecting the tab shows it again.
        main.select(tab)
        #expect(main.placeholderContent == nil)
        #expect(main.currentWorkspace?.id == example.1.id)
        #expect(tab.controller.view.superview != nil)

        // The workspace's row in the sidebar leads back.
        #expect(main.sidebar.select(objectID: try #require(new.1.tree.workspace.id)))
        #expect(offersNewSpace(main, in: new.1))
        #expect(main.currentWorkspace?.id == new.1.id)
    }

    @Test(arguments: CloseCommand.allCases)
    func closingTheWorkspaceWithTheTabsShowsTheEmptyOne(_ command: CloseCommand) async throws {
        let main = mainWindow()
        let empty = try await openEmpty("Home network")
        let example = try await openExample()
        defer { discard([empty, example], main) }
        main.didOpen(example.1)
        #expect(main.placeholderContent == nil)

        switch command {
        case .menuBar:
            main.closeWorkspace(nil)
        case .sidebar:
            // By its identifier: Remove Workspace… follows it in the menu.
            let close = try #require(main.objectMenuItems(for: .workspace(example.1)).first { $0.accessibilityIdentifier() == "sidebar.closeWorkspace" })
            #expect(NSApplication.shared.sendAction(try #require(close.action), to: close.target, from: close))
        }
        try await waitUntilClosed(example.1)

        #expect(main.tabs.isEmpty)
        #expect(offersNewSpace(main, in: empty.1))
        #expect(main.currentWorkspace?.id == empty.1.id)
        #expect(main.sidebar.selectedWorkspace?.id == empty.1.id)
    }

    @Test func closingTheWorkspaceWithTheTabsShowsTheNextOnesFirstSpace() async throws {
        let main = mainWindow()
        let other = try await openExample()
        let shown = try await openExample()
        defer { discard([other, shown], main) }
        main.didOpen(shown.1)

        main.close(workspace: shown.1)
        try await waitUntilClosed(shown.1)

        #expect(main.selected?.content.workspace == other.1.id)
        #expect(main.placeholderContent == nil)
    }

    @Test func discardingTheFirstSpacesFormShowsTheEmptyStateAgain() async throws {
        let main = mainWindow()
        let first = try await openEmpty("Home network")
        // Not the last one opened, which commands fall back to.
        let last = try await openEmpty("Second network")
        defer { discard([first, last], main) }
        main.didOpen(first.1)

        // Continue in the name sheet, then Discard Changes in the form.
        Alerts.answer = { _ in 0 }
        await main.createSpace()
        let form = try #require(main.selectedObject)
        #expect(main.placeholderContent == nil)
        Alerts.answer = { _ in 1 }
        #expect(await form.cancel())

        #expect(main.tabs.isEmpty)
        #expect(offersNewSpace(main, in: first.1))
        #expect(main.currentWorkspace?.id == first.1.id)
    }

    private func waitUntilClosed(_ workspace: LoadedWorkspace) async throws {
        for _ in 0..<200 where WorkspaceStore.shared.workspace(workspace.id) != nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(WorkspaceStore.shared.workspace(workspace.id) == nil)
    }
}
