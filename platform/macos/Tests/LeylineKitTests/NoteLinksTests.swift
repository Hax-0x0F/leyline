import Foundation
import LeylineFFI
import Testing
@testable import LeylineKit

// Links in notes (ADR 0018, decided on 2026-12-04): what a click does, how a
// rendered link is tied to the core's, and the flows that save a fix only
// after a confirmation. The flows run with the core's save replaced.

private let routerID = "eeeeeeee-0000-4000-8000-000000000020"

private func link(
    form: LinkForm = .inline, target: LinkTarget, state: LinkState, line: UInt32 = 1,
    destination: Range<UInt64> = 0 ..< 0, needsFix: Bool = false
) -> NoteLink {
    NoteLink(
        start: 0, end: 0, destinationStart: destination.lowerBound, destinationEnd: destination.upperBound,
        utf16Start: 0, utf16End: 0, line: line, form: form, target: target, state: state, needsFix: needsFix
    )
}

private func edit(_ path: String, _ changes: [LinkChange] = [LinkChange(line: 3, before: "a.md", after: "b.md")]) -> LinkEdit {
    LinkEdit(path: path, baseVersion: "v", text: "text", changes: changes)
}

/// A copy of the example workspace in a folder of its own.
private func exampleCopy() throws -> (OpenWorkspace, URL) {
    let here = URL(fileURLWithPath: #filePath)
    let example = here.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("fixtures/example-workspace")
    let target = FileManager.default.temporaryDirectory.appendingPathComponent("leyline-links-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.copyItem(at: example, to: target)
    return (try openWorkspace(path: target.path, limits: defaultLimits()), target)
}

@Suite struct LinkClickTests {
    @Test func objectKindsOpenTheirOwnView() {
        #expect(ObjectTarget.make(kind: "resource", path: "spaces/lab/resources/router01.yml") == .resource(file: "spaces/lab/resources/router01.yml"))
        #expect(ObjectTarget.make(kind: "procedure", path: "procedures/restart-service.md") == .document(path: "procedures/restart-service.md"))
        #expect(ObjectTarget.make(kind: "space", path: "spaces/lab/space.yml") == .overview(space: "lab", locationFile: nil))
        #expect(ObjectTarget.make(kind: "location", path: "spaces/lab/locations/rack.yml") == .overview(space: "lab", locationFile: "spaces/lab/locations/rack.yml"))
        // No view yet: a route, an event, an unknown kind, or a path that does not fit its kind.
        #expect(ObjectTarget.make(kind: "event", path: "spaces/lab/events/x.yml") == .noView(kind: "event", path: "spaces/lab/events/x.yml"))
        #expect(ObjectTarget.make(kind: nil, path: "x.yml") == .noView(kind: nil, path: "x.yml"))
        #expect(ObjectTarget.make(kind: "space", path: "elsewhere/space.yml") == .noView(kind: "space", path: "elsewhere/space.yml"))
    }

    @Test func anObjectLinkWithAnAccessEntrySelectsIt() {
        let l = link(
            target: .object(path: "../resources/router01.yml", id: routerID, access: "ssh"),
            state: .object(path: "spaces/lab/resources/router01.yml", kind: "resource", staleDestination: nil, accessMissing: false)
        )
        #expect(LinkClick(l) == .object(.resource(file: "spaces/lab/resources/router01.yml"), access: "ssh", notice: nil))
        #expect(LinkMark(l) == .plain)
    }

    @Test func aGoneAccessEntryOpensTheResourceAndSaysSo() {
        let l = link(
            target: .object(path: "../resources/router01.yml", id: routerID, access: "telnet"),
            state: .object(path: "spaces/lab/resources/router01.yml", kind: "resource", staleDestination: nil, accessMissing: true)
        )
        #expect(LinkClick(l) == .object(.resource(file: "spaces/lab/resources/router01.yml"), access: nil, notice: .accessMissing(access: "telnet")))
    }

    @Test func anOutOfDatePathStillOpensTheObjectAndOffersAFix() {
        let l = link(
            target: .object(path: "../resources/old.yml", id: routerID, access: nil),
            state: .object(path: "spaces/lab/resources/router01.yml", kind: "resource", staleDestination: "../resources/router01.yml#id=\(routerID)", accessMissing: false),
            needsFix: true
        )
        #expect(LinkClick(l) == .object(.resource(file: "spaces/lab/resources/router01.yml"), access: nil, notice: .outOfDate(destination: "../resources/router01.yml#id=\(routerID)")))
        #expect(LinkMark(l) == .outOfDate)
    }

    @Test func aBrokenLinkKeepsItsSuggestions() {
        let l = link(
            target: .note(path: "gone.md", fragment: nil),
            state: .broken(reason: .noFile, suggestions: ["spaces/lab/notes/backups.md"]),
            needsFix: true
        )
        #expect(LinkClick(l) == .broken(.noFile, suggestions: ["spaces/lab/notes/backups.md"]))
        #expect(LinkMark(l) == .broken)
    }

    @Test func aNoteLinkOpensTheNote() {
        let l = link(target: .note(path: "backups.md", fragment: nil), state: .note(path: "spaces/lab/notes/backups.md"))
        #expect(LinkClick(l) == .note(path: "spaces/lab/notes/backups.md"))
    }

    @Test func webMailAndOtherLinksOpenNothingInsideLeyline() {
        #expect(LinkClick(link(target: .web(url: "https://example.com/"), state: .notResolved)) == .none)
        #expect(LinkClick(link(target: .mail(address: "ops@example.com"), state: .notResolved)) == .none)
        #expect(LinkClick(link(target: .other, state: .notResolved)) == .none)
    }

    @Test func aLinkSummaryIsOneSafeLine() {
        let l = link(target: .note(path: "a\u{202E}b\nc.md", fragment: nil), state: .note(path: "x.md"))
        #expect(!l.summary.contains("\n"))
        #expect(!l.summary.contains("\u{202E}"))
    }
}

@Suite struct LinkedMarkdownTests {
    @Test func theCoreLinksAreTiedToTheRenderedOnes() throws {
        let (core, folder) = try exampleCopy()
        defer { try? FileManager.default.removeItem(at: folder) }
        let note = "spaces/lab/notes/backups.md"
        let object = try #require(core.linkToObject(from: note, id: routerID, access: "ssh"))
        let other = noteLinkDestination(from: note, to: "spaces/lab/notes/router01.md")
        let text = """
        # Links

        See \(markdownLink(text: "router [ssh]", destination: object)), then \(markdownLink(text: "the router note", destination: other)),
        or [the docs](https://docs.example.com/) and [Zażółć](Zażółć%20gęślą.md).
        """
        let links = core.linksInText(note: note, text: text)
        #expect(links.count == 4)
        let linked = LinkedMarkdown(source: text, links: links)
        // Only object and note links have their destination replaced.
        #expect(linked.text.contains("https://docs.example.com/"))
        #expect(!linked.text.contains(object))
        let runs = Inline.runs(linked.text, linked: linked)
        let numbers = runs.compactMap(\.noteLink)
        #expect(Set(numbers) == [0, 1, 3])
        #expect(runs.first { $0.noteLink == 0 }?.text.contains("router") == true)
        // The web link stays a URL, and a marked link is never one.
        #expect(runs.contains { $0.link?.absoluteString == "https://docs.example.com/" })
        #expect(runs.allSatisfy { $0.noteLink == nil || ($0.link == nil && $0.blockedLink == nil) })
        // The broken note link is the fourth, and it names where it was written.
        if case .broken = links[3].state {} else { Issue.record("the Polish path should be broken") }
    }

    @Test func aNoteCannotForgeAMarker() throws {
        let (core, folder) = try exampleCopy()
        defer { try? FileManager.default.removeItem(at: folder) }
        let note = "spaces/lab/notes/backups.md"
        let text = "[a](https://example.com/) and [b](backups.md)"
        let linked = LinkedMarkdown(source: text, links: core.linksInText(note: note, text: text), scheme: "leylineabcdefghijkl")
        // The same words in a note's own destination, with another scheme
        // or none, are not a marker.
        let hostile = "[x](leylineabcdefghijkl:9) [y](leyline-open:0) [z](other:0)"
        let runs = Inline.runs(hostile, linked: linked)
        #expect(runs.allSatisfy { $0.noteLink == nil })
        #expect(linked.index(of: URL(string: "leylineabcdefghijkl:1")!) == 1)
        #expect(linked.index(of: URL(string: "leylineabcdefghijkl:2")!) == nil)
        #expect(LinkedMarkdown.randomScheme() != LinkedMarkdown.randomScheme())
    }

    @Test func destinationsAreReplacedByByteRangesAfterNonAsciiText() throws {
        let (core, folder) = try exampleCopy()
        defer { try? FileManager.default.removeItem(at: folder) }
        let note = "spaces/lab/notes/backups.md"
        let text = "Zażółć 🙂 [one](backups.md) i [two](router01.md)\n"
        let links = core.linksInText(note: note, text: text)
        #expect(links.count == 2)
        let linked = LinkedMarkdown(source: text, links: links, scheme: "leylinetest")
        #expect(linked.text == "Zażółć 🙂 [one](leylinetest:0) i [two](leylinetest:1)\n")
    }

    @Test func aRangeThatDoesNotFitLeavesTheLinkAlone() {
        let bad = link(target: .note(path: "a.md", fragment: nil), state: .note(path: "a.md"), destination: 100 ..< 120)
        let overlapA = link(target: .note(path: "a.md", fragment: nil), state: .note(path: "a.md"), destination: 4 ..< 8)
        let overlapB = link(target: .note(path: "b.md", fragment: nil), state: .note(path: "b.md"), destination: 6 ..< 10)
        let linked = LinkedMarkdown(source: "[x](a.md) [y](b.md)", links: [bad, overlapA, overlapB], scheme: "leylinetest")
        // `overlapB` starts later, so it is replaced; `overlapA` would overlap it and is left as written.
        #expect(linked.text.contains("leylinetest:2"))
        #expect(!linked.text.contains("leylinetest:0"))
        #expect(!linked.text.contains("leylinetest:1"))
    }
}

// MARK: - The flows

@MainActor
private final class FakePrompts: MovePrompts {
    var confirm = true
    var secrets = false
    var choice = MoveChoice.moveAndFix
    var asked: [String] = []
    var shownEdits: [LinkEdit] = []
    var shownSecrets: [NoteSuspectedSecrets] = []
    var refusals: [NoteWriteError] = []

    func confirmChanges(_ edits: [LinkEdit]) async -> Bool {
        asked.append("changes")
        shownEdits = edits
        return confirm
    }

    func confirmSecrets(_ notes: [NoteSuspectedSecrets]) async -> Bool {
        asked.append("secrets")
        shownSecrets = notes
        return secrets
    }

    func refused(_ error: NoteWriteError) async {
        asked.append("refused")
        refusals.append(error)
    }

    func choose(_ sheet: NoteMoveSheet) async -> MoveChoice {
        asked.append("choose")
        return choice
    }
}

/// Counts the saves, with what each was asked to save.
@MainActor
private final class Saves {
    var calls: [(paths: [String], accept: Bool)] = []
    var steps: [LinkSaveStep]

    init(_ steps: [LinkSaveStep]) { self.steps = steps }

    func next(paths: [String], accept: Bool) -> LinkSaveStep {
        calls.append((paths, accept))
        return steps.isEmpty ? .refused(.Other(message: "no step")) : steps.removeFirst()
    }
}

private let saved = LinkSaveStep.saved(LinkSaveReport(saved: [SavedLinkNote(path: "a.md", version: "v2")], failed: []))
private let suspected = LinkSaveStep.suspected([NoteSuspectedSecrets(path: "a.md", found: [SuspectedSecret(line: 3, kind: .token)])])

@Suite @MainActor struct LinkFlowTests {
    @Test func nothingIsSavedBeforeTheChangesAreConfirmed() async {
        let prompts = FakePrompts()
        prompts.confirm = false
        let saves = Saves([saved])
        let outcome = await LinkFlow.fix([edit("a.md")], prompts: prompts) { saves.next(paths: $0.map(\.path), accept: $1) }
        guard case .cancelled = outcome else { Issue.record("expected a cancel"); return }
        #expect(saves.calls.isEmpty)
        // Every change was shown.
        #expect(prompts.shownEdits.map(\.path) == ["a.md"])
        #expect(prompts.shownEdits[0].changes == [LinkChange(line: 3, before: "a.md", after: "b.md")])
    }

    @Test func aConfirmedFixIsSavedOnceWithoutAcceptingSecrets() async {
        let prompts = FakePrompts()
        let saves = Saves([saved])
        let outcome = await LinkFlow.fix([edit("a.md"), edit("b.md")], prompts: prompts) { saves.next(paths: $0.map(\.path), accept: $1) }
        guard case let .saved(report) = outcome else { Issue.record("expected a save"); return }
        #expect(report.saved.map(\.path) == ["a.md"])
        #expect(saves.calls.count == 1)
        #expect(saves.calls[0].paths == ["a.md", "b.md"])
        #expect(saves.calls[0].accept == false)
        #expect(prompts.asked == ["changes"])
    }

    @Test func anEditWithNoChangeIsLeftOutAndAnEmptySetAsksNothing() async {
        let prompts = FakePrompts()
        let saves = Saves([saved])
        let outcome = await LinkFlow.fix([edit("a.md", [])], prompts: prompts) { saves.next(paths: $0.map(\.path), accept: $1) }
        guard case .cancelled = outcome else { Issue.record("expected a cancel"); return }
        #expect(prompts.asked.isEmpty)
        #expect(saves.calls.isEmpty)
    }

    @Test func suspectedSecretsAreSavedOnlyAfterTheyAreAccepted() async {
        let prompts = FakePrompts()
        prompts.secrets = true
        let saves = Saves([suspected, saved])
        let outcome = await LinkFlow.fix([edit("a.md")], prompts: prompts) { saves.next(paths: $0.map(\.path), accept: $1) }
        guard case .saved = outcome else { Issue.record("expected a save"); return }
        #expect(saves.calls.map(\.accept) == [false, true])
        #expect(prompts.asked == ["changes", "secrets"])
        #expect(prompts.shownSecrets.map(\.path) == ["a.md"])
    }

    @Test func refusingSuspectedSecretsSavesNothing() async {
        let prompts = FakePrompts()
        let saves = Saves([suspected, saved])
        let outcome = await LinkFlow.fix([edit("a.md")], prompts: prompts) { saves.next(paths: $0.map(\.path), accept: $1) }
        guard case .cancelled = outcome else { Issue.record("expected a cancel"); return }
        #expect(saves.calls.map(\.accept) == [false])
    }

    @Test func aRefusalIsReportedAndEndsTheFlow() async {
        let prompts = FakePrompts()
        let saves = Saves([.refused(.NoSpace)])
        let outcome = await LinkFlow.fix([edit("a.md")], prompts: prompts) { saves.next(paths: $0.map(\.path), accept: $1) }
        guard case .refused = outcome else { Issue.record("expected a refusal"); return }
        #expect(prompts.refusals == [.NoSpace])
        #expect(saves.calls.count == 1)
    }
}

private func proposal(own: Bool = true, others: [String] = ["n.md"], unfixed: [String] = []) -> NoteMoveProposal {
    NoteMoveProposal(
        from: "spaces/lab/notes/a.md", to: "spaces/lab/notes/sub/a.md", baseVersion: "v",
        own: own ? edit("spaces/lab/notes/sub/a.md", [LinkChange(line: 1, before: "b.md", after: "../b.md")]) : nil,
        edits: others.map { edit($0) }, unfixed: unfixed
    )
}

@Suite @MainActor struct NoteMoveTests {
    @Test func theSheetListsEveryNoteWithItsChangesAndWhatCannotBeFixed() {
        let sheet = NoteMoveSheet(proposal(unfixed: ["procedures/p.md"]))
        #expect(sheet.own.count == 1)
        #expect(sheet.rows.map(\.path) == ["n.md"])
        #expect(sheet.rows[0].changes.count == 1)
        #expect(sheet.unfixed == ["procedures/p.md"])
        #expect(sheet.hasLinks)
        #expect(sheet.fixableCount == 2)
        #expect(sheet.affected(amongUnsaved: ["n.md", "other.md"]) == ["n.md"])
    }

    @Test func aMoveWithNoLinksHasNothingToFix() {
        let sheet = NoteMoveSheet(proposal(own: false, others: []))
        #expect(!sheet.hasLinks)
        #expect(sheet.fixableCount == 0)
        // A note that links nothing and is linked by nothing: edits with no change are not rows.
        let quiet = NoteMoveSheet(NoteMoveProposal(from: "a", to: "b", baseVersion: "v", own: nil, edits: [edit("n.md", [])], unfixed: []))
        #expect(quiet.rows.isEmpty)
    }

    @Test func moveOnlyClearsTheFixes() {
        let sheet = NoteMoveSheet(proposal())
        let plain = sheet.proposal(fixing: false)
        #expect(plain.own == nil)
        #expect(plain.edits.isEmpty)
        #expect(plain.from == sheet.proposal.from && plain.to == sheet.proposal.to && plain.baseVersion == "v")
        #expect(sheet.proposal(fixing: true) == sheet.proposal)
    }

    @Test func cancelMovesNothing() async {
        let prompts = FakePrompts()
        prompts.choice = .cancel
        let saves = Saves([saved])
        let outcome = await LinkFlow.move(NoteMoveSheet(proposal()), prompts: prompts) { p, accept in
            saves.next(paths: [p.to], accept: accept)
        }
        guard case .cancelled = outcome else { Issue.record("expected a cancel"); return }
        #expect(saves.calls.isEmpty)
    }

    @Test func moveAndFixSendsTheFixesAndMoveOnlySendsNone() async {
        for (choice, fixing) in [(MoveChoice.moveAndFix, true), (.moveOnly, false)] {
            let prompts = FakePrompts()
            prompts.choice = choice
            var sent: NoteMoveProposal?
            let outcome = await LinkFlow.move(NoteMoveSheet(proposal()), prompts: prompts) { p, _ in
                sent = p
                return saved
            }
            guard case let .moved(_, fixed) = outcome else { Issue.record("expected a move"); return }
            #expect(fixed == fixing)
            #expect((sent?.own != nil) == fixing)
            #expect((sent?.edits.isEmpty == false) == fixing)
        }
    }

    @Test func suspectedSecretsOfAMoveAreAskedPerNoteBeforeSavingAnyway() async {
        let prompts = FakePrompts()
        prompts.secrets = true
        let saves = Saves([suspected, saved])
        let outcome = await LinkFlow.move(NoteMoveSheet(proposal()), prompts: prompts) { p, accept in
            saves.next(paths: [p.to], accept: accept)
        }
        guard case .moved = outcome else { Issue.record("expected a move"); return }
        #expect(saves.calls.map(\.accept) == [false, true])
        #expect(prompts.asked == ["choose", "secrets"])
    }

    @Test func aRefusedMoveIsReported() async {
        let prompts = FakePrompts()
        let saves = Saves([.refused(.NotText)])
        let outcome = await LinkFlow.move(NoteMoveSheet(proposal()), prompts: prompts) { p, accept in
            saves.next(paths: [p.to], accept: accept)
        }
        guard case .refused = outcome else { Issue.record("expected a refusal"); return }
        #expect(prompts.refusals == [.NotText])
    }
}

// MARK: - Inserting a link

@Suite struct LinkInsertionTests {
    /// F-LINK2: a caret at the end of the text is still at the end.
    @Test func aRangeAtTheEndStaysAtTheEnd() {
        #expect(LinkInsertion.clamped(NSRange(location: 12, length: 0), toLength: 12) == NSRange(location: 12, length: 0))
        #expect(LinkInsertion.clamped(NSRange(location: 0, length: 0), toLength: 0) == NSRange(location: 0, length: 0))
        #expect(LinkInsertion.clamped(NSRange(location: 5, length: 3), toLength: 12) == NSRange(location: 5, length: 3))
        // Past the end, or running past it: cut to the text.
        #expect(LinkInsertion.clamped(NSRange(location: 20, length: 4), toLength: 12) == NSRange(location: 12, length: 0))
        #expect(LinkInsertion.clamped(NSRange(location: 10, length: 9), toLength: 12) == NSRange(location: 10, length: 2))
    }

    @Test func aChosenResourceBecomesAStandardMarkdownLink() throws {
        let (core, folder) = try exampleCopy()
        defer { try? FileManager.default.removeItem(at: folder) }
        let note = "spaces/lab/notes/backups.md"
        let destination: (String, String?) -> String? = { core.linkToObject(from: note, id: $0, access: $1) }

        let plain = try #require(LinkInsertion.markdown(.resource(id: routerID, name: "router01"), from: note, selection: "", destination: destination))
        #expect(plain == "[router01](../resources/router01.yml#id=\(routerID))")

        // A selection of one line is the link's text; the access entry is in the destination.
        let access = try #require(LinkInsertion.markdown(.access(id: routerID, name: "router01", access: "ssh"), from: note, selection: " the router ", destination: destination))
        #expect(access == "[the router](../resources/router01.yml#id=\(routerID)&access=ssh)")

        // The text of a link that was written reads back as the same target.
        let text = "See \(access) and \(try #require(LinkInsertion.markdown(.note(path: "spaces/lab/notes/router01.md", title: "Router [old]"), from: note, selection: "", destination: destination))).\n"
        let links = core.linksInText(note: note, text: text)
        #expect(links.count == 2)
        #expect(links[0].target == .object(path: "../resources/router01.yml", id: routerID, access: "ssh"))
        #expect(links[1].target == .note(path: "router01.md", fragment: nil))
        #expect(links.allSatisfy { !$0.needsFix })
    }

    @Test func aNoteInAnotherFolderGetsARelativePathWithEscapedSpaces() {
        let markdown = LinkInsertion.markdown(.note(path: "spaces/lab/notes/wifi/guest network.md", title: "Guest"), from: "spaces/lab/notes/backups.md", selection: "", destination: { _, _ in nil })
        #expect(markdown == "[Guest](wifi/guest%20network.md)")
    }

    @Test func aSelectionOverSeveralLinesIsKeptAndTheNameIsTheText() {
        let markdown = LinkInsertion.markdown(.resource(id: routerID, name: "router01"), from: "spaces/lab/notes/backups.md", selection: "one\ntwo", destination: { _, _ in "x.yml#id=a" })
        #expect(markdown == "[router01](x.yml#id=a)")
        #expect(LinkInsertion.replacesSelection("one line"))
        #expect(!LinkInsertion.replacesSelection("one\ntwo"))
        #expect(!LinkInsertion.replacesSelection("   "))
    }

    /// GUI round 5b: a link after "first." gets a space before it; at the
    /// start of the text, or after a space or a line break, it does not.
    @Test func aLinkAfterAWordGetsASpaceBeforeIt() {
        let link = "[router01](../resources/router01.yml#id=\(routerID))"
        let text = "See first.\nNext \tline 🙂" as NSString
        #expect(LinkInsertion.spaced(link, at: 10, in: text) == " " + link)
        #expect(LinkInsertion.spaced(link, at: 0, in: text) == link)
        #expect(LinkInsertion.spaced(link, at: 11, in: text) == link)
        #expect(LinkInsertion.spaced(link, at: 16, in: text) == link)
        #expect(LinkInsertion.spaced(link, at: 17, in: text) == link)
        #expect(LinkInsertion.spaced(link, at: text.length, in: text) == " " + link)
        #expect(LinkInsertion.spaced(link, at: 0, in: "") == link)
    }

    @Test func nothingIsInsertedWhenTheCoreHasNoDestination() {
        #expect(LinkInsertion.markdown(.access(id: routerID, name: "router01", access: "gone"), from: "spaces/lab/notes/backups.md", selection: "", destination: { _, _ in nil }) == nil)
    }
}
