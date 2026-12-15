import AppKit
import Foundation
import LeylineFFI
import LeylineKit
import Testing
@testable import Leyline

// Connecting from the sidebar (issue #99): a resource row's access buttons
// on hover and on the selected row, a double click that opens the entry
// opened last, and Connect With in the context menu. The pointer is not
// moved here: `debugHover` sets the row under it, as the tracking area
// does. scripts/ui-sidebar.sh drives the same in the app. In the serialized
// suite of the note editing tests: each main window takes over the
// workspace store's callbacks, and `Alerts.answer` is shared.
extension NoteEditingTests {
    static let screensID = "eeeeeeee-0000-4000-8000-0000000000e2"
    static let screensFile = "spaces/lab/resources/screens.yml"

    /// Two VNC entries, which ask before anything opens: nothing connects
    /// anywhere, and the question names the port of the entry that opened.
    private static let twoScreens = """
    schema: leyline/v0
    kind: resource
    id: \(screensID)
    name: screens
    type: device
    address: 192.0.2.70
    access:
      - id: first
        protocol: vnc
        port: 5901
      - id: second
        protocol: vnc
        port: 5902

    """

    static let shellsID = "eeeeeeee-0000-4000-8000-0000000000e3"
    static let shellsFile = "spaces/lab/resources/shells.yml"

    /// Two SSH entries: the context menu groups their Log In As… items.
    private static let twoShells = """
    schema: leyline/v0
    kind: resource
    id: \(shellsID)
    name: shells
    type: device
    address: 192.0.2.71
    access:
      - id: admin
        protocol: ssh
      - id: files
        protocol: sftp

    """

    static let manyID = "eeeeeeee-0000-4000-8000-0000000000e4"
    static let manyFile = "spaces/lab/resources/many.yml"

    /// Five entries that all open: a row of five buttons does not fit beside
    /// the name in a narrow sidebar.
    private static let manyEntries = """
    schema: leyline/v0
    kind: resource
    id: \(manyID)
    name: serwer01
    type: device
    address: 192.0.2.72
    access:
      - id: a
        protocol: ssh
      - id: b
        protocol: sftp
      - id: c
        protocol: telnet
      - id: d
        protocol: vnc
        port: 5901
      - id: e
        protocol: rdp

    """

    private func accessWindow() async throws -> (MainWindowController, LoadedWorkspace, URL) {
        _ = NSApplication.shared
        let main = MainWindowController()
        main.window?.setFrameAutosaveName("")
        let example = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("fixtures/example-workspace")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("leyline-test-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: example, to: dir)
        try Self.twoScreens.write(to: dir.appendingPathComponent(Self.screensFile), atomically: true, encoding: .utf8)
        try Self.twoShells.write(to: dir.appendingPathComponent(Self.shellsFile), atomically: true, encoding: .utf8)
        try Self.manyEntries.write(to: dir.appendingPathComponent(Self.manyFile), atomically: true, encoding: .utf8)
        guard case let .success(workspace) = await WorkspaceStore.shared.open(dir) else { throw CocoaError(.fileReadUnknown) }
        main.didOpen(workspace)
        // Rows get their views when the window lays the outline out.
        main.window?.layoutIfNeeded()
        main.window?.displayIfNeeded()
        return (main, workspace, dir)
    }

    private func closing(_ main: MainWindowController, _ workspace: LoadedWorkspace, _ dir: URL) {
        Alerts.answer = nil
        WorkspaceStore.shared.close(workspace.id)
        try? FileManager.default.removeItem(at: dir)
        main.close()
    }

    @Test func aRowShowsItsAccessButtonsOnHoverAndWhenSelected() async throws {
        let (main, workspace, dir) = try await accessWindow()
        defer { closing(main, workspace, dir) }
        main.sidebar.debugHover(objectID: nil)
        main.sidebar.reveal(nil)
        #expect(main.sidebar.debugAccessButtons.isEmpty)

        #expect(main.sidebar.debugHover(objectID: Self.treeRouterID))
        // One button for each entry that opens here: not WinBox, not MCP.
        let buttons = try #require(main.sidebar.debugAccessButtons["router01"])
        #expect(buttons.map { $0.split(separator: "|")[0] } == ["ssh", "panel"])
        #expect(buttons[0] == "ssh|\(Lf("Connect %@", "SSH"))|SSH · 192.0.2.1:22")
        #expect(buttons[1] == "panel|\(Lf("Connect %@", "WebFig"))|WebFig · https://router01.lab.example.com/")
        #expect(main.sidebar.debugAccessButtons.count == 1)

        // Off the row, and on the selected row instead.
        main.sidebar.debugHover(objectID: nil)
        #expect(main.sidebar.debugAccessButtons.isEmpty)
        #expect(main.sidebar.select(objectID: Self.treeServerID))
        #expect(Array(main.sidebar.debugAccessButtons.keys) == ["server01"])
        // The hovered row and the selected row both show theirs.
        main.sidebar.debugHover(objectID: Self.treeRouterID)
        #expect(Set(main.sidebar.debugAccessButtons.keys) == ["router01", "server01"])
    }

    /// Showing the buttons never moves a row, also after scrolling.
    @Test func theButtonsNeverMoveARow() async throws {
        let (main, workspace, dir) = try await accessWindow()
        defer { closing(main, workspace, dir) }
        main.sidebar.debugHover(objectID: nil)
        let before = main.sidebar.debugLayout
        for id in [Self.treeRouterID, Self.treeServerID, Self.treeVMID, Self.screensID] {
            #expect(main.sidebar.debugHover(objectID: id))
            main.window?.layoutIfNeeded()
            let now = main.sidebar.debugLayout
            #expect(now.rows == before.rows, "hovering \(id)")
        }
        #expect(main.sidebar.select(objectID: Self.screensID))
        main.window?.layoutIfNeeded()
        #expect(main.sidebar.debugLayout.rows == before.rows)
    }

    @Test func aDoubleClickOpensTheEntryOpenedLastAndTheFirstAtFirst() async throws {
        let (main, workspace, dir) = try await accessWindow()
        defer { closing(main, workspace, dir) }
        var asked: [String] = []
        // The first button of the VNC question opens Screen Sharing: the link
        // goes nowhere here. Leyline keeps the entry only after that yes.
        var handedOver: [URL] = []
        let before = SessionOpening.openExternal
        SessionOpening.openExternal = { handedOver.append($0) }
        defer { SessionOpening.openExternal = before }
        Alerts.answer = { asked.append($0.informativeText); return 0 }
        let node = try #require(workspace.resourceNode(Self.screensFile))
        let logins = try #require(try? await LoginsHub.shared.logins(for: workspace).get())

        func opened(count: Int) async throws -> String {
            for _ in 0..<300 where asked.count < count {
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(asked.count == count, "no question")
            return asked[count - 1]
        }
        func remembered(_ access: String) async throws {
            for _ in 0..<300 where logins.lastAccess(resource: Self.screensID) != access {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(logins.lastAccess(resource: Self.screensID) == access)
        }

        // The first time: the first entry, with no menu in between.
        main.openResource(workspace, node, access: nil)
        #expect(try await opened(count: 1).contains("192.0.2.70:5901"))
        try await remembered("first")

        // A click on the second entry's button opens it, and it is kept.
        #expect(main.sidebar.debugHover(objectID: Self.screensID))
        #expect(main.sidebar.debugPressAccess(objectID: Self.screensID, access: "second"))
        #expect(try await opened(count: 2).contains("192.0.2.70:5902"))
        try await remembered("second")

        // The double click now opens the second.
        main.openResource(workspace, node, access: nil)
        #expect(try await opened(count: 3).contains("192.0.2.70:5902"))
        #expect(handedOver.count == 3)
    }

    @Test func anEntryIsKeptAsLastUsedOnlyAfterItConnected() async throws {
        let (main, workspace, dir) = try await accessWindow()
        defer { closing(main, workspace, dir) }
        let logins = try #require(try? await LoginsHub.shared.logins(for: workspace).get())
        // The copy has the example's id, and so the local state of the
        // test before it: start from the first entry as the last one.
        SessionOpening.remember("first", workspace: workspace, resourceID: Self.screensID)
        for _ in 0..<300 where logins.lastAccess(resource: Self.screensID) != "first" { try await Task.sleep(for: .milliseconds(10)) }
        try #require(logins.lastAccess(resource: Self.screensID) == "first")
        let memory = SessionOpening.RememberOnConnect(access: "second", workspace: workspace, resourceID: Self.screensID)
        // A refused or unreachable attempt reports states that are not connected.
        memory.stateChanged(connected: false)
        memory.stateChanged(connected: false)
        try await Task.sleep(for: .milliseconds(150))
        #expect(logins.lastAccess(resource: Self.screensID) != "second")
        memory.stateChanged(connected: true)
        for _ in 0..<300 where logins.lastAccess(resource: Self.screensID) != "second" {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(logins.lastAccess(resource: Self.screensID) == "second")
        // Another entry connects, then this tab connects again: it is the last again.
        SessionOpening.remember("first", workspace: workspace, resourceID: Self.screensID)
        for _ in 0..<300 where logins.lastAccess(resource: Self.screensID) != "first" { try await Task.sleep(for: .milliseconds(10)) }
        #expect(logins.lastAccess(resource: Self.screensID) == "first")
        memory.stateChanged(connected: true)
        try await Task.sleep(for: .milliseconds(100))
        #expect(logins.lastAccess(resource: Self.screensID) == "first", "still connected: no change of state")
        memory.stateChanged(connected: false)
        memory.stateChanged(connected: true)
        for _ in 0..<300 where logins.lastAccess(resource: Self.screensID) != "second" { try await Task.sleep(for: .milliseconds(10)) }
        #expect(logins.lastAccess(resource: Self.screensID) == "second")
    }

    @Test func aNarrowRowKeepsItsNameAndShowsOneButtonThatOpensTheEntries() async throws {
        let (main, workspace, dir) = try await accessWindow()
        defer { closing(main, workspace, dir) }
        func fit() throws -> (name: String, shown: Int, needed: Int, fit: String) {
            main.window?.layoutIfNeeded()
            main.window?.displayIfNeeded()
            let parts = try #require(main.sidebar.debugRowFit(objectID: Self.manyID)).split(separator: "|").map(String.init)
            return (parts[0], Int(parts[1]) ?? 0, Int(parts[2]) ?? 0, parts[3])
        }
        // The sidebar shows buttons only on rows that are on screen, and a
        // small screen (a CI runner's) puts this row below the fold of the
        // window. Selecting the row scrolls it into view, as the bridge's
        // select does; the pointer is never involved.
        #expect(main.sidebar.select(objectID: Self.manyID))
        #expect(main.sidebar.debugHover(objectID: Self.manyID))

        // Wide enough: a button for each of the five entries, and the whole name.
        main.split.splitView.setPosition(420, ofDividerAt: 0)
        var row = try fit()
        #expect(row.fit == "expanded")
        #expect(row.shown >= row.needed, "the name is whole")
        #expect(main.sidebar.debugAccessButtons["serwer01"]?.count == 5)

        // Narrow: the name still shows whole, and one button replaces the five.
        main.split.splitView.setPosition(200, ofDividerAt: 0)
        row = try fit()
        #expect(row.shown >= row.needed, "the name is whole in a narrow sidebar: \(row)")
        #expect(row.fit == "compact")
        let buttons = try #require(main.sidebar.debugAccessButtons["serwer01"])
        #expect(buttons.count == 1)
        #expect(buttons.first?.hasPrefix("connectWith|\(LO("Connect With"))|") == true)
        #expect(main.sidebar.debugCompactMenu(objectID: Self.manyID) == ["access.a", "access.b", "access.c", "access.d", "access.e"])

        // The one button opens the same entries as its menu: pressing an
        // entry runs it (the VNC entry asks first).
        var asked: [String] = []
        Alerts.answer = { asked.append($0.informativeText); return $0.buttons.count - 1 }
        #expect(main.sidebar.debugPressAccess(objectID: Self.manyID, access: "d"))
        for _ in 0..<300 where asked.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(asked.first?.contains("192.0.2.72:5901") == true)

        // Wide again: the five buttons are back.
        main.split.splitView.setPosition(420, ofDividerAt: 0)
        row = try fit()
        #expect(row.fit == "expanded")
        #expect(main.sidebar.debugAccessButtons["serwer01"]?.count == 5)
    }

    @Test func logInAsOfSeveralEntriesIsOneSubmenu() async throws {
        let (main, workspace, dir) = try await accessWindow()
        defer { closing(main, workspace, dir) }
        let menu = try #require(main.sidebar.debugRowMenu(objectID: Self.shellsID))
        let logInAs = try #require(menu.items.first { $0.accessibilityIdentifier() == "sidebar.logInAs" })
        #expect(logInAs.title == LL("Log In As…"))
        #expect(logInAs.submenu?.items.map { $0.accessibilityIdentifier() } == ["access.admin.logInAs", "access.files.logInAs"])
        // No Log In As… item of an entry stays at the menu's top level.
        #expect(!menu.items.contains { $0.accessibilityIdentifier() == "access.admin.logInAs" })
    }

    @Test func connectWithListsEveryAccessEntry() async throws {
        let (main, workspace, dir) = try await accessWindow()
        defer { closing(main, workspace, dir) }
        let menu = try #require(main.sidebar.debugRowMenu(objectID: Self.treeRouterID))
        let connect = try #require(menu.items.first)
        #expect(connect.title == LO("Connect With"))
        #expect(connect.accessibilityIdentifier() == "sidebar.connectWith")
        let entries = try #require(connect.submenu?.items.filter { !$0.isAlternate })
        #expect(entries.map { $0.accessibilityIdentifier() } == ["access.ssh", "access.winbox", "access.panel", "access.api"])
        // Option turns an entry that opens in a tab into "… in New Tab".
        #expect(connect.submenu?.items.filter(\.isAlternate).map { $0.accessibilityIdentifier() } == ["access.ssh.newTab", "access.panel.newTab"])
        // Log In As… and the object items follow.
        #expect(menu.items.contains { $0.accessibilityIdentifier() == "access.ssh.logInAs" })
        #expect(menu.items.contains { $0.isSeparatorItem })
        // A space's row has no Connect With.
        let space = main.sidebar.debugRowMenu(objectID: "eeeeeeee-0000-4000-8000-000000000010")
        #expect(space?.items.contains { $0.accessibilityIdentifier() == "sidebar.connectWith" } != true)
    }
}
