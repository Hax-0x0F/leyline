import AppKit
import Foundation
import Testing
@testable import Leyline

// Two open workspaces with the same name (a clone beside its original, both
// with the same `leyline.yml` id) can be told apart in the sidebar.
@MainActor
struct SameNameWorkspacesTests {
    @Test func twoWorkspacesWithOneNameShowTheirFolders() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("leyline-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        guard case let .success(first) = await NewWorkspace.create(in: dir, newFolder: "Office", name: "Office") else {
            Issue.record("not made")
            return
        }
        let copy = dir.appendingPathComponent("Office copy")
        try FileManager.default.copyItem(at: first, to: copy)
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
        #expect(one.tree.workspace.id == two.tree.workspace.id, "both carry the same workspace id")
        let both = [one, two]
        let titles = both.map { SidebarViewController.headerTitle($0, among: both) }
        #expect(Set(titles).count == 2)
        #expect(titles[0].contains("Office") && titles[0].contains("Office"))
        #expect(titles[1].contains("Office copy"))
        // A name that is alone stays as it is.
        #expect(SidebarViewController.headerTitle(one, among: [one]) == "Office")
        let help = SidebarViewController.headerHelp(two)
        #expect(help.hasPrefix("Office copy\n"))
        #expect(help.contains(copy.path))
    }
}
