import AppKit
import Testing
@testable import Leyline

/// The author question (ADR 0029): a save that asks it is written already,
/// and the fields keep their names while the person types.
@MainActor @Suite struct AuthorQuestionTests {
    @Test func aSaveThatAsksSaysThatItIsSavedAndWhatCancelLeaves() {
        _ = NSApplication.shared
        let (after, _) = GitWorkspaceModel.authorAlert(nil, afterSave: true)
        #expect(after.informativeText == LG("Your change is saved; it goes into the history once you set an author, so Cancel only leaves it waiting. Everyone who gets your changes sees the name and address, which Leyline keeps for this workspace on this computer."))
        // Set Author… and Change… ask without a save behind them.
        let (asked, _) = GitWorkspaceModel.authorAlert(nil)
        #expect(asked.informativeText != after.informativeText)
    }

    @Test func eachFieldHasALabelThatStays() {
        _ = NSApplication.shared
        let (_, fields) = GitWorkspaceModel.authorAlert(nil)
        let labels = fields.arrangedSubviews.compactMap { $0 as? NSTextField }.filter { !$0.isEditable }.map(\.stringValue)
        #expect(labels == [LG("Name"), LG("E-mail address")])
    }
}
