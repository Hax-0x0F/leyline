import Foundation
import LeylineFFI
import LeylineKit
import Testing
@testable import Leyline

/// Commits by themselves and the fetch by itself (ADR 0029): the queue of
/// saves, the author question, the pauses, and the sidebar line's states,
/// with stand-ins for git. The end-to-end test on a real repository is in
/// GitTests.swift.
@MainActor
final class FakeGitWork {
    var commits: [(paths: [String], message: String)] = []
    var commitResults: [Result<Bool, GitFailure>] = []
    var syncResults: [Result<GitSyncResult, GitFailure>] = []
    var syncCalls = 0
    var refreshes = 0
    var authorQuestions = 0
    var authorAnswer = true
    var mayFetch = true
    /// What the stand-in does when the question is answered: the author is
    /// there from now on.
    var authorGiven = false
    weak var auto: GitAutoWorkspace?

    var work: GitAutoWork {
        GitAutoWork(
            commit: { [self] paths, message in
                if !authorGiven, commitResults.isEmpty || authorRequired { return .failure(.NoAuthor) }
                commits.append((paths, message))
                return commitResults.isEmpty ? .success(true) : commitResults.removeFirst()
            },
            sync: { [self] in
                syncCalls += 1
                return syncResults.isEmpty ? .success(.nothingNew) : syncResults.removeFirst()
            },
            askAuthor: { [self] in
                authorQuestions += 1
                if authorAnswer { authorGiven = true }
                return authorAnswer
            },
            refresh: { [self] in refreshes += 1 },
            mayFetch: { [self] in mayFetch },
            keep: { [self] in kept = $0 },
            kept: { [self] in kept })
    }

    /// What outlives the workspace's queue, as the app's preferences do.
    var kept: [GitAutoWorkspace.Save] = []

    /// Whether commits need an author the stand-in does not have yet.
    var authorRequired = false

    func make() -> GitAutoWorkspace {
        let made = GitAutoWorkspace(id: UUID(), work: work, changed: {})
        auto = made
        return made
    }
}

@MainActor @Suite struct GitAutoQueueTests {
    /// The commit of a new workspace waits for an author. A quit must not
    /// leave its files out of the history: a later push would miss them.
    @Test func aCommitThatWaitsForAnAuthorSurvivesAQuit() async {
        let fake = FakeGitWork()
        let first = fake.make()
        first.saved(paths: ["leyline.yml", "spaces/main/space.yml"], message: "Add workspace", askLater: true)
        await first.settled()
        #expect(first.waitingForAuthor && fake.authorQuestions == 0)

        // The app starts again, and the person's next save asks.
        let second = fake.make()
        #expect(second.queue == first.queue)
        second.saved(paths: ["spaces/main/resources/a.yml"], message: "Add resource A")
        await second.settled()
        #expect(fake.authorQuestions == 1)
        #expect(fake.commits.map(\.message) == ["Add workspace", "Add resource A"])
        #expect(fake.kept.isEmpty)
    }

    /// A refused commit is not tried again after a quit; one that could not
    /// be tried is.
    @Test func onlyACommitThatCouldNotBeTriedSurvivesItsFailure() async {
        for (message, left) in [("index.lock exists", 0), (GitAutoWorkspace.unavailable, 1)] {
            let fake = FakeGitWork()
            fake.authorGiven = true
            fake.commitResults = [.failure(.Failed(message: message))]
            let auto = fake.make()
            auto.saved(paths: ["a.md"], message: "Change note A")
            await auto.settled()
            #expect(fake.kept.count == left, "\(message)")
        }
    }

    @Test func eachSaveIsOneCommitInTheOrderOfTheSaves() async {
        let fake = FakeGitWork()
        fake.authorGiven = true
        let auto = fake.make()
        auto.saved(paths: ["a.md"], message: "Change note A")
        auto.saved(paths: ["b.md", "c.md"], message: "Add resource B")
        auto.saved(paths: ["d.md"], message: "Delete note D")
        await auto.settled()
        #expect(fake.commits.map(\.message) == ["Change note A", "Add resource B", "Delete note D"])
        #expect(fake.commits.map(\.paths) == [["a.md"], ["b.md", "c.md"], ["d.md"]])
        #expect(auto.queue.isEmpty)
        #expect(fake.refreshes >= 1)
    }

    /// The commit of Add Your First Device waits without a question
    /// (ADR 0033, section 9); the person's next save asks, once.
    @Test func aCommitThatMayAskLaterWaitsAndTheNextSaveAsks() async {
        let fake = FakeGitWork()
        let auto = fake.make()
        auto.saved(paths: ["leyline.yml"], message: "Add workspace My Devices", askLater: true)
        await auto.settled()
        #expect(fake.authorQuestions == 0)
        #expect(fake.commits.isEmpty)
        #expect(auto.waitingForAuthor)

        auto.saved(paths: ["b.md"], message: "Add note B")
        await auto.settled()
        #expect(fake.authorQuestions == 1)
        #expect(fake.commits.map(\.message) == ["Add workspace My Devices", "Add note B"])
        #expect(!auto.waitingForAuthor)
    }

    @Test func aSaveWithoutPathsIsNotCommitted() async {
        let fake = FakeGitWork()
        fake.authorGiven = true
        let auto = fake.make()
        auto.saved(paths: [], message: "Nothing")
        await auto.settled()
        #expect(fake.commits.isEmpty)
    }

    @Test func theFirstSaveWithoutAnAuthorAsksOnceAndTheQueueIsCommittedAfterwards() async {
        let fake = FakeGitWork()
        fake.authorRequired = true
        let auto = fake.make()
        auto.saved(paths: ["a.md"], message: "First")
        auto.saved(paths: ["b.md"], message: "Second")
        await auto.settled()
        #expect(fake.authorQuestions == 1)
        #expect(fake.commits.map(\.message) == ["First", "Second"])
        #expect(!auto.waitingForAuthor)
    }

    @Test func cancellingTheAuthorQuestionKeepsTheSavesAndAsksNoSecondTime() async {
        let fake = FakeGitWork()
        fake.authorRequired = true
        fake.authorAnswer = false
        let auto = fake.make()
        auto.saved(paths: ["a.md"], message: "First")
        await auto.settled()
        #expect(fake.authorQuestions == 1)
        #expect(auto.waitingForAuthor)
        #expect(auto.queue.count == 1)
        // A later save waits quietly: the question is not asked again.
        auto.saved(paths: ["b.md"], message: "Second")
        await auto.settled()
        #expect(fake.authorQuestions == 1)
        #expect(auto.queue.map(\.message) == ["First", "Second"])
        #expect(fake.commits.isEmpty)
        // The line says commits wait, and offers Set Author….
        var facts = GitLineFacts(availability: .ready, status: GitLineTests.status(), queued: auto.queue.count,
                                 waitingForAuthor: auto.waitingForAuthor)
        #expect(facts.state == .needsAuthor)
        #expect(GitLine.of(facts).action == .setAuthor)
        // The author given anywhere (the Git window, the commit sheet, the
        // line's own button) commits both, in order.
        fake.authorGiven = true
        auto.authorSet()
        await auto.settled()
        #expect(fake.commits.map(\.message) == ["First", "Second"])
        #expect(!auto.waitingForAuthor && auto.queue.isEmpty)
        facts.queued = 0
        facts.waitingForAuthor = false
        #expect(facts.state != .needsAuthor)
    }

    @Test func aRefusedCommitDropsTheQueueKeepsTheReasonAndTheNextSaveClearsIt() async {
        let fake = FakeGitWork()
        fake.authorGiven = true
        fake.commitResults = [.failure(.BadMessage)]
        let auto = fake.make()
        auto.saved(paths: ["a.md"], message: "First")
        await auto.settled()
        #expect(auto.queue.isEmpty)
        #expect(auto.commitStop != nil)
        let facts = GitLineFacts(availability: .ready, status: GitLineTests.status(), commitStop: auto.commitStop)
        #expect(facts.state == .notCommitted(.BadMessage))
        #expect(GitLine.of(facts).action == .details)
        auto.saved(paths: ["b.md"], message: "Second")
        await auto.settled()
        #expect(auto.commitStop == nil)
        #expect(fake.commits.map(\.message) == ["First", "Second"])
        // The first save's file is still not committed: the status has it,
        // so the line never says "Up to date" while it waits.
        let left = GitLineFacts(availability: .ready, status: GitLineTests.status(changes: ["a.md"]), commitStop: auto.commitStop)
        #expect(left.state == .uncommitted(1))
        #expect(GitLine.of(left).action == .commit)
        // A commit by hand clears the reason.
        fake.commitResults = [.failure(.BadMessage)]
        auto.saved(paths: ["c.md"], message: "Third")
        await auto.settled()
        #expect(auto.commitStop != nil)
        auto.manualCommitted()
        #expect(auto.commitStop == nil)
    }
}

@MainActor @Suite struct GitAutoFetchTests {
    private static let prompt = HostKeyPrompt(token: 1, host: "example.com", port: 22, keyType: "ssh-ed25519",
                                              fingerprint: "SHA256:abc", previous: [])

    @Test func aFetchThatNeedsThePersonPausesTheFetchByItselfUntilAFetchByHandWorks() async {
        let stops: [GitFailure] = [
            .HostKey(prompt: Self.prompt), .KeyRefused(message: "denied"), .NeedsTouch,
            .TimedOut(seconds: 60), .NotBound(url: "ssh://example.com/x.git"),
        ]
        for stop in stops {
            let fake = FakeGitWork()
            fake.syncResults = [.failure(stop)]
            let auto = fake.make()
            await auto.syncOnce()
            #expect(auto.paused, "\(stop)")
            #expect(auto.lastStop == stop)
            #expect(fake.syncCalls == 1)
            // Paused: the timer and the Debug bridge's git-sync run nothing.
            await auto.syncOnce()
            await auto.syncOnce()
            #expect(fake.syncCalls == 1, "\(stop)")
            let facts = GitLineFacts(availability: .ready, status: GitLineTests.status(), pausedBy: auto.lastStop)
            #expect(facts.state == .stopped(stop))
            #expect(GitLine.of(facts).action == .check)
            // A fetch by hand worked.
            auto.manualSucceeded(fetched: true)
            #expect(!auto.paused && auto.lastStop == nil)
            await auto.syncOnce()
            #expect(fake.syncCalls == 2, "\(stop)")
        }
    }

    @Test func anUnreachableRemoteIsOfflineAndTriedAgain() async {
        let fake = FakeGitWork()
        fake.syncResults = [.failure(.Unreachable(message: "no route")), .success(.nothingNew)]
        let auto = fake.make()
        await auto.syncOnce()
        #expect(!auto.paused && auto.offline)
        #expect(GitLineFacts(availability: .ready, status: GitLineTests.status(), offline: true).state == .offline(nil))
        await auto.syncOnce()
        #expect(fake.syncCalls == 2)
        #expect(!auto.offline && auto.lastFetch != nil)
    }

    @Test func aCancelledFetchAndAMergeAreNotStops() async {
        let fake = FakeGitWork()
        fake.syncResults = [.failure(.Cancelled), .failure(.Merging)]
        let auto = fake.make()
        await auto.syncOnce()
        await auto.syncOnce()
        #expect(!auto.paused && !auto.offline && auto.lastStop == nil)
    }

    @Test func nothingIsFetchedWhileSomethingRunsByHand() async {
        let fake = FakeGitWork()
        fake.mayFetch = false
        let auto = fake.make()
        await auto.syncOnce()
        #expect(fake.syncCalls == 0)
    }

    @Test func aFetchRecordsFilesThatNewCommitsWaitFor() async {
        let fake = FakeGitWork()
        fake.syncResults = [.success(.waiting(["spaces/lab/notes/a.md"])), .success(.fastForward)]
        let auto = fake.make()
        await auto.syncOnce()
        #expect(auto.waitingPaths == ["spaces/lab/notes/a.md"])
        await auto.syncOnce()
        #expect(auto.waitingPaths.isEmpty)
    }

    @Test func theIntervalIsFiveMinutes() {
        // ADR 0029, section 2: not a setting.
        #expect(GitAutoWorkspace.fetchInterval == .seconds(300))
        #expect(GitAutoWorkspace.fetchSeconds == 60)
    }
}

@MainActor @Suite struct GitLineTests {
    /// A status with Leyline's files in `changes` and other files in
    /// `others`, all changed.
    static func status(pulled: UInt32 = 0, pushed: UInt32 = 0, merging: Bool = false,
                       changes: [String] = [], others: [String] = []) -> GitStatusInfo {
        let changed = changes.map { GitChangeInfo(path: $0, kind: .modified, leyline: true, tracked: true) }
            + others.map { GitChangeInfo(path: $0, kind: .added, leyline: false, tracked: false) }
        return GitStatusInfo(branch: "main", remote: "origin", remoteBranch: "main", head: "abc", changes: changed, notPulled: [],
                             notPulledCount: pulled, notPushed: [], notPushedCount: pushed, merging: merging)
    }

    private func facts(_ status: GitStatusInfo? = GitLineTests.status(), _ edit: (inout GitLineFacts) -> Void = { _ in }) -> GitLineFacts {
        var facts = GitLineFacts(availability: .ready, status: status)
        edit(&facts)
        return facts
    }

    @Test func theStatesComeInTheOrderThatTheADRNeeds() {
        #expect(GitLineFacts().state == .reading)
        #expect(GitLineFacts(availability: .ready).state == .reading)
        #expect(GitLineFacts(availability: .noProgram).state == .noProgram)
        #expect(GitLineFacts(availability: .refused(.NotAtTop)).state == .refused(.NotAtTop))
        // Running by hand shows what runs.
        #expect(facts { $0.busy = .push }.state == .busy(.push))
        // A merge is first among the repository's own states.
        #expect(facts(Self.status(pulled: 1, pushed: 1, merging: true)) { $0.commitStop = .BadMessage }.state == .merging)
        #expect(facts { $0.queued = 1; $0.waitingForAuthor = true; $0.commitStop = .BadMessage }.state == .needsAuthor)
        #expect(facts { $0.commitStop = .BadMessage }.state == .notCommitted(.BadMessage))
        #expect(facts(Self.status(changes: ["a.md"])) { $0.commitStop = .BadMessage }.state == .notCommitted(.BadMessage))
        // Saved files that no commit took, read from the status: after the
        // server's commits, before the unsent ones, and not while their
        // commits are queued. Other files do not count.
        #expect(facts(Self.status(pulled: 2, pushed: 1, changes: ["a.md"])).state == .diverged)
        #expect(facts(Self.status(pulled: 2, changes: ["a.md"])) { $0.waitingPaths = ["a.md"] }.state == .waitingForFiles)
        #expect(facts(Self.status(pushed: 1, changes: ["a.md", "b.md"])) { $0.pausedBy = .NeedsTouch }.state == .uncommitted(2))
        #expect(facts(Self.status(pushed: 1, changes: ["a.md"])) { $0.queued = 1 }.state == .notSent(1))
        #expect(facts(Self.status(others: ["notes.txt"])).state == .synced(nil))
        #expect(facts(Self.status(pulled: 2, pushed: 1)).state == .diverged)
        #expect(facts(Self.status(pulled: 2)) { $0.waitingPaths = ["a.md"] }.state == .waitingForFiles)
        #expect(facts(Self.status(pulled: 2)) { $0.lacksFix = true }.state == .oldGit)
        #expect(facts(Self.status(pulled: 2)) { $0.pausedBy = .NeedsTouch }.state == .stopped(.NeedsTouch))
        #expect(facts(Self.status(pulled: 2)).state == .serverChanges)
        #expect(facts(Self.status(pushed: 3)).state == .notSent(3))
        #expect(facts { $0.pausedBy = .NeedsTouch }.state == .stopped(.NeedsTouch))
        #expect(facts { $0.lacksFix = true }.state == .oldGit)
        #expect(facts { $0.offline = true }.state == .offline(nil))
        #expect(facts { $0.syncing = true }.state == .fetching)
        #expect(facts().state == .synced(nil))
    }

    @Test func aBranchWithoutAnUpstreamHasNoServerAndNoSendButton() {
        let state = GitLineFacts(availability: .refused(.NoUpstream(branch: "main"))).state
        #expect(state == .noServer)
        let line = GitLine.of(GitLineFacts(availability: .refused(.NoUpstream(branch: "main"))))
        #expect(line.action == nil)
        #expect(line.text == LG("No server yet"))
        // Saves are still committed: the text of the refusal no longer says
        // that no git operation runs.
        #expect(!GitText.failure(.NoUpstream(branch: "main")).contains("runs no git operations"))
        #expect(GitText.failure(.NoUpstream(branch: "main")) != line.text)
    }

    @Test func unsentCommitsComeBeforeAStopAndKeepItInTheDetails() {
        let line = GitLine.of(facts(Self.status(pushed: 2)) { $0.pausedBy = .NeedsTouch })
        #expect(line.action == .send)
        #expect(line.detail == GitText.failure(.NeedsTouch))
        let old = GitLine.of(facts(Self.status(pushed: 2)) { $0.lacksFix = true })
        #expect(old.action == .send)
        #expect(old.detail == LG("Leyline does not get changes by itself because this git lacks a security fix; install a current git."))
    }

    @Test func eachStateOffersTheStepThatFitsIt() {
        #expect(GitLine.of(facts(Self.status(merging: true))).action == .combine)
        #expect(GitLine.of(facts(Self.status(pulled: 1, pushed: 1))).action == .get)
        #expect(GitLine.of(facts(Self.status(pulled: 1)) { $0.waitingPaths = ["a.md"] }).action == .get)
        #expect(GitLine.of(facts(Self.status(pulled: 1)) { $0.lacksFix = true }).action == .get)
        #expect(GitLine.of(facts { $0.lacksFix = true }).action == .get)
        #expect(GitLine.of(facts(Self.status(pushed: 1))).action == .send)
        #expect(GitLine.of(facts(Self.status(changes: ["a.md"]))).action == .commit)
        #expect(GitLine.of(facts()).action == nil)
        #expect(GitLine.of(facts { $0.busy = .fetch }).action == nil)
    }

    @Test func theOldGitLineSaysWhatToDoWithoutACommand() {
        let line = GitLine.of(facts { $0.lacksFix = true })
        #expect(line.text.contains(LG("Update git to get changes")))
        #expect(line.detail?.contains("install a current git") == true || L10n.language != "en")
        #expect(!(line.detail ?? "").contains("brew"))
    }

    @Test func theLineAgesInWords() {
        let now = Date()
        #expect(GitLine.ago(now.addingTimeInterval(-20), now: now) == LG("just now"))
        let later = GitLine.ago(now.addingTimeInterval(-130), now: now)
        #expect(!later.isEmpty && later != LG("just now"))
        let line = GitLine.of(facts { $0.lastFetch = now.addingTimeInterval(-130) }, now: now)
        #expect(line.text == LGf("Up to date, checked %@", later))
        #expect(line.spoken == line.text)
    }

    /// The counts of `sync_counts` win over the commit lists: before the
    /// first send every change counts (ADR 0033, section 10).
    @Test func theLineSaysTheCountsInChanges() {
        let notSent = GitLine.of(facts { $0.counts = SyncCountsInfo(notSent: 3, changesWaiting: false) })
        #expect(notSent.text == LGf("%lld changes not sent", Int64(3)))
        #expect(notSent.action == .send)
        let waiting = GitLine.of(facts { $0.counts = SyncCountsInfo(notSent: 0, changesWaiting: true) })
        #expect(waiting.text == LG("Changes from others are waiting"))
        #expect(waiting.action == .get)
        let both = facts { $0.counts = SyncCountsInfo(notSent: 1, changesWaiting: true) }
        #expect(both.state == .diverged)
        #expect(GitLine.of(both).action == .get)
    }

    /// An HTTPS server takes a token: the line never speaks of a key then.
    @Test func aStopOverHTTPSSpeaksOfTheToken() {
        #expect(GitLine.stopText(.NotBound(url: "https://example.com/lab.git")) == LG("No access token"))
        #expect(GitLine.stopText(.NotBound(url: "ssh://example.com/lab.git")) == LG("No key chosen"))
        let refused = GitFailure.Failed(message: "fatal: Authentication failed for 'https://example.com/lab.git/'")
        #expect(GitLine.stopText(refused) == LG("Token not accepted"))
        #expect(GitLine.stopText(.Failed(message: "fatal: something else")) == LG("Check by hand"))
    }

    @Test func theSpokenLineHasTheWholeExplanationAndTheStep() {
        let line = GitLine.of(facts(Self.status(pushed: 1)) { $0.pausedBy = .NeedsTouch })
        #expect(line.spoken.contains(line.text) && line.spoken.contains(GitText.failure(.NeedsTouch)) && line.spoken.contains(LG("Send…")))
    }
}

@MainActor @Suite struct GitSaveMessageTests {
    private func change(_ action: SaveActionKind, _ kind: FoundKind, _ names: [String], _ paths: [String] = ["x.md"]) -> SavedChangeInfo {
        SavedChangeInfo(action: action, kind: kind, names: names, paths: paths)
    }

    @Test func everyActionAndKindHasItsOwnOneLineMessageWithTheName() {
        var seen: Set<String> = []
        let kinds: [FoundKind] = [.note, .space, .location, .resource, .procedure, .event]
        for action in [SaveActionKind.add, .change, .delete, .restore] {
            for kind in kinds {
                let line = GitSaveMessage.line(change(action, kind, ["Backups"]))
                #expect(line.contains("Backups"), "\(action) \(kind)")
                #expect(!line.contains("\n") && !line.contains("%@"))
                seen.insert(line)
            }
        }
        // Four actions, six object words (an event has the generic one).
        #expect(seen.count == 4 * 6)
        for action in [SaveActionKind.move, .rename, .fixLinks] {
            #expect(GitSaveMessage.line(change(action, .note, ["Backups"])).contains("Backups"))
        }
        // A procedure that moves or is renamed says so.
        #expect(GitSaveMessage.line(change(.move, .procedure, ["Reboot"])) == LGf("Move procedure %@", "Reboot"))
        #expect(GitSaveMessage.line(change(.rename, .procedure, ["Reboot"])) == LGf("Rename procedure %@", "Reboot"))
    }

    @Test func fixedLinksInSeveralNotesAreCounted() {
        let line = GitSaveMessage.line(change(.fixLinks, .note, ["A", "B", "C"], ["a.md", "b.md", "c.md"]))
        #expect(line.contains("3"))
        #expect(!line.contains("A"))
    }

    @Test func aNameFromTheWorkspaceIsOneSafeLineAndNeverTooLong() {
        let evil = "Back\nups\u{202E}" + String(repeating: "x", count: 5000)
        let line = GitSaveMessage.line(change(.change, .resource, [evil]))
        #expect(!line.contains("\n") && !line.contains("\u{202E}"))
        #expect(line.utf8.count < 1024)
        // Without a name the file's name stands in.
        let fallback = GitSaveMessage.line(change(.add, .note, [], ["spaces/lab/notes/backups.md"]))
        #expect(fallback.contains("backups.md"))
    }

    @Test func theCatalogueHasEveryMessageInPolish() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/Leyline/Resources/Git.xcstrings")
        let strings = (try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])?["strings"] as? [String: Any] ?? [:]
        for verb in ["Add", "Change", "Delete", "Restore"] {
            for kind in ["note", "space", "location", "resource", "procedure", "object"] {
                #expect(strings["\(verb) \(kind) %@"] != nil, "\(verb) \(kind)")
            }
        }
        for key in ["Move note %@", "Rename note %@", "Move procedure %@", "Rename procedure %@", "Fix links in note %@",
                    "Fix links in %lld notes", "%lld files not in history"] {
            #expect(strings[key] != nil, Comment(rawValue: key))
        }
    }
}
