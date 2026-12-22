import AppKit
import Foundation
import LeylineFFI
import Testing
@testable import Leyline

// A resource without an access entry says why it has no Connect, and one
// whose file cannot be read does not claim that (issue #125, D7 and D12).
extension NoteEditingTests {
    @Test func onlyAReadableResourceWithoutEntriesSaysSo() async throws {
        _ = NSApplication.shared
        let example = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("fixtures/example-workspace")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("leyline-test-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: example, to: dir)
        let lone = "eeeeeeee-0000-4000-8000-0000000000a1"
        let broken = "eeeeeeee-0000-4000-8000-0000000000a2"
        let folder = dir.appendingPathComponent("spaces/lab/resources")
        try "schema: leyline/v0\nkind: resource\nid: \(lone)\nname: lone01\ntype: device\naddress: 192.0.2.90\n"
            .write(to: folder.appendingPathComponent("lone01.yml"), atomically: true, encoding: .utf8)
        try "schema: leyline/v0\nkind: resource\nid: \(broken)\nname: broken01\ntype: device\naccess: [\n"
            .write(to: folder.appendingPathComponent("broken01.yml"), atomically: true, encoding: .utf8)
        guard case let .success(workspace) = await WorkspaceStore.shared.open(dir) else { throw CocoaError(.fileReadUnknown) }
        defer {
            WorkspaceStore.shared.close(workspace.id)
            try? FileManager.default.removeItem(at: dir)
        }

        let rows = OverviewTable.build(workspace, space: "lab", locationFile: nil)
        let row = try #require(rows.first { $0.name == "lone01" })
        #expect(row.noEntry && !row.canConnect)
        // The example has one such resource of its own.
        #expect(rows.filter(\.noEntry).map(\.name) == ["lone01", "unknown-192-0-2-50"])
        #expect(rows.contains { $0.id.hasSuffix("broken01.yml") && !$0.canConnect })

        #expect(ReachabilityCenter.hasNoEntry(workspace, lone))
        #expect(!ReachabilityCenter.hasNoEntry(workspace, broken))
        #expect(!ReachabilityCenter.hasNoEntry(workspace, "eeeeeeee-0000-4000-8000-000000000024"))
    }
}
