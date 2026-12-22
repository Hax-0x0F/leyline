import AppKit
import Foundation
import LeylineFFI
import LeylineKit
import Testing
@testable import Leyline

/// The merge sheet's states on a real merge that waits (ADR 0033, section
/// 10): nothing to choose, a choice, choices that do not fit, a failing
/// check, an out-of-date plan and a file that is not Leyline's. The two sides
/// are two branches of the synthetic example workspace.
extension NoteEditingTests {
    private static let router = "spaces/lab/resources/router01.yml"
    private static let other = "spaces/lab/resources/switch01.yml"

    /// A merge of `theirs` into `ours` that git cannot do by itself, then the
    /// workspace and its merge sheet. `base` changes the files first.
    private func merging(base: [String: String] = [:], ours: (GitLab) throws -> Void,
                         theirs: (GitLab) throws -> Void) async throws -> (GitLab, LoadedWorkspace, GitWorkspaceModel, MergeSheetModel) {
        let lab = try GitLab()
        Alerts.answer = { _ in 0 }
        if !base.isEmpty {
            for (path, text) in base { try lab.write(path, text) }
            try lab.run(lab.workspace, "add", "-A")
            try lab.run(lab.workspace, "commit", "-q", "-m", "Base")
        }
        try lab.run(lab.workspace, "checkout", "-q", "-b", "theirs")
        try theirs(lab)
        try lab.run(lab.workspace, "add", "-A")
        try lab.run(lab.workspace, "commit", "-q", "-m", "Theirs")
        try lab.run(lab.workspace, "checkout", "-q", "main")
        try ours(lab)
        try lab.run(lab.workspace, "add", "-A")
        try lab.run(lab.workspace, "commit", "-q", "-m", "Ours")
        #expect(throws: (any Error).self) {
            try lab.run(lab.workspace, "-c", "user.name=T", "-c", "user.email=t@example.com", "merge", "--no-edit", "--no-ff", "theirs")
        }
        GitPlace.testGit = lab.wrapper.path
        GitPlace.testSSH = lab.ssh.path
        GitPlace.testStateFolder = lab.base.appendingPathComponent("state")
        guard case let .success(workspace) = await WorkspaceStore.shared.open(lab.workspace) else { throw CocoaError(.fileReadUnknown) }
        let model = GitModels.shared.model(workspace.id)
        _ = await model.setAuthor(name: "Alice", email: "alice@example.com")
        await model.refresh()
        #expect(model.status?.merging == true)
        await GitMergeSheets.shared.show(model)
        let sheet = try #require(GitMergeSheets.shared.model(workspace.id))
        return (lab, workspace, model, sheet)
    }

    private func end(_ lab: GitLab, _ workspace: LoadedWorkspace) {
        Alerts.answer = nil
        GitWindows.shared.close(workspace.id)
        WorkspaceStore.shared.close(workspace.id)
        GitPlace.testGit = nil
        GitPlace.testSSH = nil
        GitPlace.testStateFolder = nil
        lab.remove()
    }

    private func edit(_ lab: GitLab, _ path: String, _ from: String, _ to: String) throws {
        let text = lab.text(path)
        #expect(text.contains(from), "\(path) lacks \(from)")
        try lab.write(path, text.replacingOccurrences(of: from, with: to))
    }

    @Test func nothingToChooseIsOneClickOnFinish() async throws {
        let (lab, workspace, model, sheet) = try await merging(
            ours: { try edit($0, Self.router, "version: \"7.24.7\"", "version: \"7.25.0\"") },
            theirs: { try edit($0, Self.router, "model: Example router", "model: Example router 2") })
        defer { end(lab, workspace) }
        let state = try #require(sheet.state)
        #expect(state.choices.isEmpty && state.byHand.isEmpty)
        #expect(state.canFinish)
        #expect(sheet.status == LG("Ready to finish"))
        let line = sheet.combinedLine(try #require(state.combined.first))
        #expect(line.hasPrefix("router01: "))
        #expect(line.contains(MergeSheetModel.by(.mine, ObjectText.field("version"))))
        #expect(line.contains(MergeSheetModel.by(.theirs, ObjectText.field("model"))))
        #expect(lab.text(Self.router).contains("<<<<<<<"), "reading wrote a file")
        await sheet.finish()
        #expect(model.status?.merging == false)
        #expect(lab.text(Self.router).contains("7.25.0") && lab.text(Self.router).contains("Example router 2"))
    }

    @Test func aFileThatAnotherProgramChangedIsNamedAndNotWrittenOver() async throws {
        let (lab, workspace, model, sheet) = try await merging(
            ours: { try edit($0, Self.router, "version: \"7.24.7\"", "version: \"7.25.0\"") },
            theirs: { try edit($0, Self.router, "model: Example router", "model: Example router 2") })
        defer { end(lab, workspace) }
        #expect(sheet.state?.canFinish == true)
        // Changed after the sheet read it, without `git add`.
        let left = lab.text(Self.router)
        try lab.write(Self.router, left + "# fixed by hand\n")
        var alerts: [String] = []
        Alerts.answer = { alerts.append($0.informativeText); return 0 }
        await sheet.finish()
        #expect(alerts.first?.contains(Self.router) == true)
        #expect(lab.text(Self.router) == left + "# fixed by hand\n")
        #expect(model.status?.merging == true)
        #expect(sheet.state?.edited == [Self.router])
        #expect(sheet.state?.canFinish == false)
        #expect(sheet.status == LG("The result cannot be saved yet"))

        // Stopping would drop the change too, and the question says so.
        alerts = []
        await sheet.abort()
        #expect(alerts.first?.contains(LGf("A change that another program made to %@ is lost too. Copy it first.", Self.router)) == true)

        // Undone in the other program, Check Again lets Finish run.
        try lab.write(Self.router, left)
        await sheet.load()
        #expect(sheet.state?.edited == [])
        #expect(sheet.state?.canFinish == true)
    }

    @Test func aChoiceWaitsForThePersonAndNothingIsChosenForThem() async throws {
        let (lab, workspace, model, sheet) = try await merging(
            ours: { try edit($0, Self.router, "address: 192.0.2.1\n", "address: 192.0.2.7\n") },
            theirs: { try edit($0, Self.router, "address: 192.0.2.1\n", "address: 192.0.2.9\n") })
        defer { end(lab, workspace) }
        let row = try #require(sheet.state?.choices.first)
        #expect(row.choice.base == "address: 192.0.2.1")
        #expect(row.choice.mine == "address: 192.0.2.7" && row.choice.theirs == "address: 192.0.2.9")
        #expect(sheet.state?.picks.isEmpty == true)
        #expect(sheet.state?.canFinish == false)
        let head = try lab.run(lab.workspace, "rev-parse", "HEAD")
        await sheet.finish()
        #expect(try lab.run(lab.workspace, "rev-parse", "HEAD") == head)
        sheet.pick(row.id, .theirs)
        await sheet.preview()
        #expect(sheet.state?.result(Self.router)?.text?.contains("192.0.2.9") == true)
        #expect(sheet.state?.canFinish == true)
        // Closing changes nothing and keeps the choice.
        sheet.close()
        await GitMergeSheets.shared.show(model)
        #expect(sheet.state?.picks[row.id] == .theirs)
        await sheet.finish()
        #expect(lab.text(Self.router).contains("192.0.2.9"))
        #expect(GitMergeSheets.shared.model(workspace.id) == nil)
    }

    @Test func aChangedLineIsSaidAndMarkedWithoutColour() {
        let spans = [DiffSpan("keeps "), DiffSpan("7", changed: true), DiffSpan(" copies\u{202E}")]
        let spoken = MergeVersionsView.spoken(.added, spans)
        #expect(spoken == LGf("%@. Changed words: %@", LGf("Added: %@", "keeps 7 copies\u{FFFD}"), "7"))
        #expect(MergeVersionsView.spoken(.removed, [DiffSpan("x")]) == LGf("Removed: %@", "x"))
        #expect(MergeVersionsView.spoken(.same, spans) == "keeps 7 copies\u{FFFD}")
        let added = MergeVersionsView.styled(.added, spans)
        #expect(String(added.characters) == "keeps 7 copies\u{FFFD}")
        #expect(added.runs.filter { $0.underlineStyle != nil }.map { String(added[$0.range].characters) } == ["7"])
        let removed = MergeVersionsView.styled(.removed, spans)
        #expect(removed.runs.filter { $0.strikethroughStyle != nil }.map { String(removed[$0.range].characters) } == ["7"])
        #expect(String(MergeVersionsView.styled(.same, [DiffSpan("")]).characters) == " ")
    }

    @Test func choicesThatDoNotFitAreSaidAndRefused() async throws {
        let note = "spaces/lab/notes/fit.md"
        let (lab, workspace, _, sheet) = try await merging(
            base: [note: "# T\nintro\n## B\none\n## C\ntwo\n"],
            ours: { try $0.write(note, "# T\nintro\n## B\none mine\n## C\ntwo mine\n") },
            theirs: { try $0.write(note, "# T\nintro\n## B\none theirs\n```\ncode\n## C\ntwo theirs\n") })
        defer { end(lab, workspace) }
        let rows = try #require(sheet.state?.choices)
        let b = try #require(rows.first { $0.choice.place.name.hasSuffix("## B") })
        let c = try #require(rows.first { $0.choice.place.name.hasSuffix("## C") })
        #expect(MergeSheetModel.place(b.choice.place) == LGf("Section “%@”", "B"))
        sheet.pick(b.id, .theirs)
        sheet.pick(c.id, .mine)
        await sheet.preview()
        #expect(sheet.state?.unfit == [note])
        #expect(sheet.state?.canFinish == false)
        #expect(sheet.status == LG("The result cannot be saved yet"))
        sheet.pick(c.id, .theirs)
        await sheet.preview()
        #expect(sheet.state?.unfit.isEmpty == true && sheet.state?.canFinish == true)
    }

    @Test func aFailingCheckBlocksFinish() async throws {
        let (lab, workspace, model, sheet) = try await merging(
            ours: { try edit($0, Self.router, "category: router\n", "category: switch\n") },
            theirs: { try edit($0, Self.router, "type: device\n", "type: not-a-type\n") })
        defer { end(lab, workspace) }
        #expect(sheet.state?.choices.isEmpty == true)
        #expect(sheet.state?.problems.contains { $0.path == Self.router } == true)
        #expect(sheet.state?.canFinish == false)
        let words = GitText.checkFailed(sheet.state?.problems ?? [])
        #expect(words.contains(Self.router))
        await sheet.finish()
        await model.refresh()
        #expect(model.status?.merging == true)
    }

    @Test func anOutOfDatePlanIsReadAgainAndKeepsTheChoicesThatStillHold() async throws {
        let (lab, workspace, model, sheet) = try await merging(
            ours: {
                try edit($0, Self.router, "address: 192.0.2.1\n", "address: 192.0.2.7\n")
                try edit($0, Self.other, "name: switch01", "name: switch-ours")
            },
            theirs: {
                try edit($0, Self.router, "address: 192.0.2.1\n", "address: 192.0.2.9\n")
                try edit($0, Self.other, "name: switch01", "name: switch-theirs")
            })
        defer { end(lab, workspace) }
        let rows = try #require(sheet.state?.choices)
        #expect(rows.map(\.path) == [Self.router, Self.other])
        for row in rows { sheet.pick(row.id, .mine) }
        await sheet.preview()
        // Another tool resolves one file: the plan is not this one any more.
        try lab.write(Self.other, lab.text(Self.other, in: nil).replacingOccurrences(of: "<<<<<<<", with: "#"))
        try lab.run(lab.workspace, "checkout", "-q", "--ours", Self.other)
        try lab.run(lab.workspace, "add", Self.other)
        await sheet.finish()
        #expect(model.status?.merging != false, "Finish went through with an old plan")
        #expect(sheet.state?.choices.map(\.path) == [Self.router])
        #expect(sheet.state?.picks.values.map { $0 } == [.mine], "a choice that still holds is kept")
        #expect(sheet.notice != nil)
    }

    @Test func aFileThatIsNotLeylinesIsChosenInTheOldView() async throws {
        let (lab, workspace, model, sheet) = try await merging(
            base: ["notes.txt": "one\n"],
            ours: { try $0.write("notes.txt", "ours\n") },
            theirs: { try $0.write("notes.txt", "theirs\n") })
        defer { end(lab, workspace) }
        #expect(sheet.state?.byHand == ["notes.txt"])
        #expect(sheet.state?.canFinish == false)
        #expect(sheet.status == LGf("%lld files to choose by hand", Int64(1)))
        await sheet.chooseByHand()
        let files = try #require(sheet.byHand)
        #expect(files.files.map(\.path) == ["notes.txt"])
        #expect(files.markersRemain)
        while files.conflictCount > 0 { files.choose(0, .both) }
        await files.save()
        #expect(sheet.byHand == nil, "the sheet comes back by itself")
        #expect(sheet.state?.byHand.isEmpty == true && sheet.state?.canFinish == true)
        await sheet.finish()
        #expect(model.status?.merging == false)
        #expect(lab.text("notes.txt") == "ours\ntheirs\n")
    }
}
