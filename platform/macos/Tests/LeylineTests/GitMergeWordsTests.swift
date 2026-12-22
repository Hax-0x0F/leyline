import Foundation
import LeylineFFI
import Testing
@testable import Leyline

// The send sheet's line for a merge with the server's branch (issue #125).
@MainActor struct GitMergeWordsTests {
    private func line(_ message: String) -> String {
        GitText.commitLine(GitCommitSummary(id: "1", author: "Ann", email: "ann@example.com", date: "2026-12-22T12:00:00+01:00", message: message))
    }

    @Test(arguments: [
        "Merge remote-tracking branch 'refs/remotes/origin/main'",
        "Merge remote-tracking branch 'refs/remotes/origin/trunk' into trunk",
    ])
    func aMergeWithTheServerIsSaidInWords(_ message: String) {
        #expect(line(message).hasPrefix(LG("Combined with changes from the server") + " — "))
        #expect(!line(message).contains("refs/remotes"))
    }

    /// A message with anything more than git's words is shown as written.
    @Test(arguments: [
        "Merge remote-tracking branch 'refs/remotes/origin/main' and add the key",
        "Merge remote-tracking branch 'refs/remotes/origin/main' into main, with more",
        "Merge remote-tracking branch 'refs/remotes/a b'",
        "Merge branch 'side'",
    ])
    func anyOtherMessageStaysAsWritten(_ message: String) {
        #expect(line(message).contains(message))
    }
}
