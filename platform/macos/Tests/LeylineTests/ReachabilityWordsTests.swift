import AppKit
import LeylineFFI
import Testing
@testable import Leyline

/// "Not checked" says why (issue #125, D12).
@MainActor
@Suite struct ReachabilityWordsTests {
    @Test func notCheckedSaysWhy() {
        let center = ReachabilityCenter()
        let workspace = UUID()
        let text = { (id: String) in ReachabilityText.text(center.state(workspace, resource: id)) }
        #expect(text("lone") == L("Not checked yet"))
        // The core answers only for resources it can read that have an
        // access entry.
        center.record([], due: ["lone", "broken"], in: workspace) { $0 == "lone" }
        #expect(text("lone") == L("Not checked: no access entries"))
        #expect(text("broken") == L("Not checked"))
        let found = ReachabilityResult(mark: .unknown, why: .behindJumpHost, text: "")
        center.record([ResourceReachability(resource: "lone", summary: found, entries: [])], due: ["lone"], in: workspace) { _ in false }
        #expect(text("lone") == L("Not checked: behind a jump host"))
    }
}
