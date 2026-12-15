import AppKit
import Foundation
import Testing
@testable import Leyline

// Two open workspaces with the same name can be told apart in the sidebar.
// They are two different workspaces (two ids) that happen to share a name; a
// second copy of one workspace is refused instead (SecondCopyTests).
@MainActor
struct SameNameWorkspacesTests {
    @Test func twoWorkspacesWithOneNameShowTheirFolders() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("leyline-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        guard case let .success(first) = await NewWorkspace.create(in: dir, newFolder: "Office", name: "Office"),
              case let .success(copy) = await NewWorkspace.create(in: dir, newFolder: "Office two", name: "Office") else {
            Issue.record("not made")
            return
        }
        guard case let .success(one) = await WorkspaceStore.shared.open(first),
              case let .success(two) = await WorkspaceStore.shared.open(copy) else {
            Issue.record("not opened")
            return
        }
        defer {
            WorkspaceStore.shared.close(one.id)
            WorkspaceStore.shared.close(two.id)
        }
        #expect(one.id != two.id, "each copy is its own load")
        #expect(one.tree.workspace.id != two.tree.workspace.id, "two different workspaces")
        let both = [one, two]
        let titles = both.map { SidebarViewController.headerTitle($0, among: both) }
        #expect(Set(titles).count == 2)
        #expect(titles[0] == "Office · Office")
        #expect(titles[1] == "Office · Office two")
        // A name that is alone stays as it is.
        #expect(SidebarViewController.headerTitle(one, among: [one]) == "Office")
        let help = SidebarViewController.headerHelp(two)
        #expect(help.hasPrefix("Office two\n"))
        #expect(help.contains(copy.path))
    }
}
