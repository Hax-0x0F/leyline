import AppKit
import LeylineFFI
import LeylineKit
import Testing

@testable import Leyline

@MainActor @Suite struct AccessValueTests {
    let source = ValueSource(level: .location, objectId: "eeeeeeee-0000-4000-8000-000000000042",
                             file: "spaces/office/locations/hosting.yml", pointer: "/defaults/ssh/route",
                             field: "defaults.ssh.route", line: 9)

    /// A route that does not resolve still says where it is written, which
    /// is the file to fix, and says in words that it does not resolve.
    @Test func anUnresolvedRouteKeepsItsSource() {
        let route = ResolvedRoute.set(
            value: ReferenceInfo(id: "eeeeeeee-0000-4000-8000-000000000099", name: nil, file: nil, problem: .notFound),
            from: source
        )
        let shown = AccessEntryView.route(route, names: { _ in "Hosting provider" })
        #expect(shown.warning != nil)
        #expect(shown.about?.contains("spaces/office/locations/hosting.yml:9") == true)
        #expect(shown.about?.contains("defaults.ssh.route") == true)
        #expect(shown.value == "eeeeeeee-0000-4000-8000-000000000099")
    }

    @Test func aResolvedRouteHasNoWarning() {
        let route = ResolvedRoute.set(
            value: ReferenceInfo(id: "r", name: "Through the bastion", file: "spaces/office/routes/via-bastion.yml", problem: nil),
            from: source
        )
        let shown = AccessEntryView.route(route, names: { _ in nil })
        #expect(shown.warning == nil)
        #expect(shown.value == "Through the bastion")
        #expect(shown.about != nil)
    }

    @Test func anUnknownRouteIsAWarning() {
        let shown = AccessEntryView.route(.unknown(level: .location), names: { _ in nil })
        #expect(shown.warning != nil)
    }

    /// A refused route says what the person can change; one that cannot be
    /// read says so instead (issue #78).
    @Test func aRefusedRouteSaysWhatToChange() {
        let jump = ReferenceInfo(id: "r", name: "Through the bastion", file: "spaces/office/routes/via-bastion.yml", problem: nil)
        let text = SessionOpening.refusalText(SshRefusal.routeNeeded(route: jump))
        #expect(text == LSf("This access entry uses the route “%@”. Leyline does not check routes yet, so it connects only through a route of type direct or without a route. Choose one of these for the entry, its location or its space.", D("Through the bastion")))
        let broken = ReferenceInfo(id: "eeeeeeee-0000-4000-8000-000000000099", name: nil, file: nil, problem: .notFound)
        let unread = SessionOpening.refusalText(SshRefusal.routeNeeded(route: broken))
        #expect(unread == LSf("This access entry uses the route “%@”, which cannot be read (%@). Leyline does not connect.", D(broken.id), Format.unresolved(.notFound)))
        #expect(SessionOpening.refusalText(WebRefusal.routeNeeded(route: jump)) == text)
    }
}

@MainActor @Suite struct ReadingTextTests {
    /// The reading tab's text never contains a reordering character, even
    /// one written as a character reference.
    @Test func referencesCannotReorderTheText() throws {
        let markdown = "# Head &#x202E;ing\n\nSafe &#x202E;txt.exe and &#8238;x\n\n| a&#x2066; | b |\n|---|---|\n| c&#x202E; | d |\n"
        let document = ReadingDocument(
            reference: DocumentRef(path: "spaces/a/notes/x.md", space: "a", kind: .note, title: "x"),
            markdown: markdown, firstLine: 1, procedure: nil, problems: [],
            version: "sha256:0", editable: false, conflictCopies: []
        )
        let text = MarkdownText.document(document, maxBlocks: 100).text.string
        for bad in ["\u{202E}", "\u{2066}"] { #expect(!text.contains(bad)) }
        #expect(text.contains("Safe \u{FFFD}txt.exe"))
    }

    /// Only web and mail links are links; others are plain text with a help tag.
    @Test func blockedLinksAreNotLinks() {
        let s = MarkdownText.inline("<file:///etc/hosts> and [x](ssh://h.example.com) and [ok](https://example.com/)",
                                    font: MarkdownText.body, paragraph: .default)
        var links: [URL] = []
        s.enumerateAttribute(.link, in: NSRange(location: 0, length: s.length)) { value, _, _ in
            if let url = value as? URL { links.append(url) }
        }
        #expect(links == [URL(string: "https://example.com/")!])
    }

    /// A link whose text looks like another address shows where it goes.
    @Test func aSpoofedLinkShowsItsDestination() {
        let s = MarkdownText.inline("[https://example.com/docs](https://attacker.example.net/)", font: MarkdownText.body, paragraph: .default)
        #expect(s.string == "https://example.com/docs (https://attacker.example.net/)")
    }

    /// A table with 100,000 columns is built quickly, says that it was cut,
    /// and gives TextKit no paragraph with more tab stops than columns shown.
    @Test func aVeryWideTableIsCut() {
        let n = 100_000
        let markdown = "# Wide\n\n|" + (0..<n).map { "c\($0)" }.joined(separator: "|") + "|\n|"
            + String(repeating: "-|", count: n) + "\n|" + String(repeating: "x|", count: n) + "\n"
        let document = ReadingDocument(
            reference: DocumentRef(path: "spaces/a/notes/wide.md", space: "a", kind: .note, title: "wide"),
            markdown: markdown, firstLine: 1, procedure: nil, problems: [],
            version: "sha256:0", editable: false, conflictCopies: []
        )
        let start = Date()
        let built = MarkdownText.document(document, maxBlocks: ReadingViewController.maxBlocks)
        #expect(Date().timeIntervalSince(start) < 5)
        let text = built.text
        var most = 0
        text.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: text.length)) { value, _, _ in
            most = max(most, (value as? NSParagraphStyle)?.tabStops.count ?? 0)
        }
        #expect(most < Markdown.maxColumns)
        #expect(text.string.contains("32"))
    }

    @Test func boldAndItalicFontsComeFromDescriptors() {
        let bold = MarkdownText.styled(MarkdownText.body, bold: true)
        let italic = MarkdownText.styled(MarkdownText.body, italic: true)
        #expect(bold.fontDescriptor.symbolicTraits.contains(.bold))
        #expect(italic.fontDescriptor.symbolicTraits.contains(.italic))
    }

    /// A note at the core's size limit is cut, and building it stays fast.
    @Test func aLargeNoteIsLimited() {
        let markdown = String(repeating: "A short paragraph of text.\n\n", count: 38_000)
        #expect(markdown.utf8.count > 1_000_000)
        let document = ReadingDocument(
            reference: DocumentRef(path: "spaces/a/notes/big.md", space: "a", kind: .note, title: "big"),
            markdown: markdown, firstLine: 1, procedure: nil, problems: [],
            version: "sha256:0", editable: false, conflictCopies: []
        )
        let start = Date()
        let built = MarkdownText.document(document, maxBlocks: ReadingViewController.maxBlocks)
        #expect(built.truncated)
        #expect(Date().timeIntervalSince(start) < 5)
    }
}

#if DEBUG
@MainActor @Suite struct DebugBridgeTests {
    @Test func snapshotNamesArePlainFileNames() {
        for good in ["overview", "reading-light", "a.b_c-1"] { #expect(DebugBridge.isSafeName(good)) }
        for bad in ["", ".", "..", "../x", "a/b", "/tmp/x", "x y", "név", String(repeating: "a", count: 65)] {
            #expect(!DebugBridge.isSafeName(bad))
        }
    }

    /// `ui.sh alert` must report the accessory view's facts (account,
    /// fingerprint) in the order shown, and leave out typed fields (F-BR1).
    @Test func alertFactsFollowTheAccessoryViewInOrder() {
        let alert = NSAlert()
        alert.informativeText = "first sentence"
        alert.accessoryView = AlertFacts.view([.text("Account: ops"), .exact("SHA256:abc", label: "Fingerprint"), .text("last")])
        #expect(DebugBridge.accessoryFacts(of: alert) == ["Account: ops", "SHA256:abc", "last"])
        let field = NSTextField(string: "typed")
        alert.accessoryView = field
        #expect(DebugBridge.accessoryFacts(of: alert).isEmpty)
        // A vault password filled into the HTTP login sheet: read-only, but secure.
        let secret = NSSecureTextField(string: "fake-password-router")
        secret.isEditable = false
        let bezeled = NSTextField(string: "bezeled value")
        bezeled.isEditable = false
        bezeled.isBezeled = true
        let label = NSTextField(labelWithString: "Account: ops")
        let box = NSStackView(views: [label, secret, bezeled])
        alert.accessoryView = box
        #expect(DebugBridge.accessoryFacts(of: alert) == ["Account: ops"])
        alert.accessoryView = nil
        #expect(DebugBridge.accessoryFacts(of: alert).isEmpty)
    }

    /// A request's name comes from the app's bundle id, so an app built
    /// with another id listens on its own name.
    @Test func requestNamesFollowTheBundleID() {
        #expect(DebugBridge.requestName(bundleID: "com.example.leyline.debug", channel: "0123456789ab").rawValue
            == "com.example.leyline.debug.0123456789ab.request")
        #expect(DebugBridge.requestName(bundleID: "org.example.other.debug", channel: "0123456789ab").rawValue
            == "org.example.other.debug.0123456789ab.request")
    }
}
#endif

@MainActor @Suite struct NoteTextTests {
    /// The editor always says who gets a saved note (ADR 0018).
    @Test func audienceFollowsTheKindOfFolder() {
        let git = NoteText.audience(NoteWriting(refusal: nil, gitWorkingTree: true, gitRepositoryAbove: false, gitOperation: nil))
        let folder = NoteText.audience(NoteWriting(refusal: nil, gitWorkingTree: false, gitRepositoryAbove: false, gitOperation: nil))
        #expect(git != folder)
        let place = NoteText.place(path: "spaces/lab/notes/a.md", writing: NoteWriting(refusal: nil, gitWorkingTree: false, gitRepositoryAbove: false, gitOperation: nil))
        // One short line with the path; who gets the note is its help.
        #expect(place.line.contains("spaces/lab/notes/a.md"))
        #expect(!place.line.contains("\n"))
        #expect(place.help == folder)
    }

    /// With the repository above the workspace, git may ignore the folder:
    /// the editor never says that only a commit and push reach others.
    @Test func aRepositoryAboveSaysBoth() {
        let above = NoteText.audience(NoteWriting(refusal: nil, gitWorkingTree: true, gitRepositoryAbove: true, gitOperation: nil))
        let git = NoteText.audience(NoteWriting(refusal: nil, gitWorkingTree: true, gitRepositoryAbove: false, gitOperation: nil))
        let folder = NoteText.audience(NoteWriting(refusal: nil, gitWorkingTree: false, gitRepositoryAbove: false, gitOperation: nil))
        #expect(above != git)
        #expect(above != folder)
        #expect(above.count > git.count && above.count > folder.count)
    }

    @Test func secretsListLinesWithoutTheirText() {
        let found = (1...10).map { SuspectedSecret(line: UInt32($0), kind: .assignment) }
        let text = NoteText.secrets(found, limit: 3)
        #expect(text.split(separator: "\n").count == 4)
        #expect(text.contains("3"))
    }

    @Test func everyRefusalAndFailureHasText() {
        for refusal in [WriteRefusal.archive, .readOnly(reasons: [.newerSchema]), .readOnly(reasons: [.refused]), .notFromFolder, .otherFolder] {
            #expect(!NoteText.refusal(refusal).isEmpty)
        }
        for error in [NoteWriteError.NoSpace, .NotText, .BadVersion, .TooLarge(limit: 2048), .Unsafe(kind: .link), .NotANote(reason: .badName)] {
            #expect(!NoteText.failure(error).info.isEmpty)
        }
    }

    @Test func aCopyGoesNextToTheNote() {
        #expect(NoteText.folder(of: "spaces/lab/notes/sub/a.md") == "spaces/lab/notes/sub")
        #expect(NoteText.copyTitle("Backups") != "Backups")
    }
}

@MainActor @Suite struct NoteConflictTextTests {
    /// Each kind of conflict says what happened; none says that a file
    /// changed when a new file or a similar name appeared.
    @Test func eachKindHasItsOwnText() {
        let kinds: [ConflictKind] = [.changed, .removed, .exists, .similarName]
        let texts = kinds.map { NoteText.conflict(kind: $0, title: "Backups", name: "backups.md", other: "backups", otherIsFolder: false, kept: nil, written: false) }
        #expect(Set(texts.map(\.title)).count == kinds.count)
        #expect(Set(texts.map(\.info)).count == kinds.count)
        for text in texts {
            #expect(!text.primary.isEmpty)
            #expect(!text.destructive.isEmpty)
        }
    }

    /// When a race left the person's text in place, the alert says that it
    /// was saved and where the other version is, never that nothing was.
    @Test func aWrittenConflictSaysTheTextWasSaved() {
        let kept = "spaces/lab/notes/.leyline-1-0-0.tmp"
        let written = NoteText.conflict(kind: .changed, title: "Backups", name: "backups.md", other: nil, otherIsFolder: false, kept: kept, written: true)
        let ordinary = NoteText.conflict(kind: .changed, title: "Backups", name: "backups.md", other: nil, otherIsFolder: false, kept: nil, written: false)
        #expect(written.info.contains(kept))
        #expect(written.title != ordinary.title)
        #expect(!written.info.contains(ordinary.info))
        #expect(written.primary.isEmpty)
    }

    /// A file that appeared is named by its file name, which can differ
    /// from the note's title; a similar folder is called a folder.
    @Test func conflictsNameWhatIsOnDisk() {
        let exists = NoteText.conflict(kind: .exists, title: "Router setup", name: "router.md", other: nil, otherIsFolder: false, kept: nil, written: false)
        #expect(exists.title.contains("router.md"))
        #expect(!exists.title.contains("Router setup"))
        let file = NoteText.conflict(kind: .similarName, title: "Notes", name: "x.md", other: "Notes", otherIsFolder: false, kept: nil, written: false)
        let folder = NoteText.conflict(kind: .similarName, title: "Notes", name: "x.md", other: "Notes", otherIsFolder: true, kept: nil, written: false)
        #expect(file.title != folder.title)
        #expect(file.info != folder.info)
        #expect(folder.title.contains("Notes"))
    }

    @Test func protectedNotesHaveTheirOwnMessages() {
        let readOnly = NoteText.failure(.Unsafe(kind: .readOnlyFile)).info
        let locked = NoteText.failure(.Unsafe(kind: .locked)).info
        let link = NoteText.failure(.Unsafe(kind: .link)).info
        #expect(readOnly != locked && readOnly != link && locked != link)
        #expect(!NoteText.secret(.passwordHash).isEmpty)
        #expect(NoteText.secret(.passwordHash) != NoteText.secret(.token))
    }
}

/// The note's tab on a copy of the example workspace, with saves and alert
/// answers that the tests control.
@MainActor @Suite(.serialized) struct NoteEditingTests {
    static let note = "spaces/lab/notes/backups.md"

    private func open() async throws -> (URL, LoadedWorkspace, DocumentTabController) {
        NoteEditingTests.useTestDrafts()
        let example = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("fixtures/example-workspace")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("leyline-test-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: example, to: dir)
        guard case let .success(workspace) = await WorkspaceStore.shared.open(dir),
              let document = workspace.core.document(path: Self.note)
        else { throw CocoaError(.fileReadUnknown) }
        let tab = DocumentTabController(document: document, workspaceID: workspace.id, actions: ViewActions())
        _ = tab.view
        tab.beginEditing()
        tab.debugSetText("# Backups\n\nEdited.\n", append: false)
        return (dir, workspace, tab)
    }

    private func close(_ dir: URL, _ workspace: LoadedWorkspace) {
        Alerts.answer = nil
        WorkspaceStore.shared.close(workspace.id)
        try? FileManager.default.removeItem(at: dir)
    }

    /// The editor takes no typing while a save runs. Text that changed
    /// anyway stays in the editor, based on the version that was written.
    @Test func textTypedDuringASaveIsKept() async throws {
        let (dir, workspace, tab) = try await open()
        defer { close(dir, workspace) }
        var editableDuringSave: Bool?
        tab.writer = { core, path, text, base, accept in
            editableDuringSave = tab.editor?.isEditable
            tab.editor?.string += "Typed meanwhile.\n"
            return await NoteWrites.shared.save(core, path: path, text: text, base: base, accept: accept)
        }
        let outcome = await tab.save()
        #expect(outcome == .saved)
        #expect(editableDuringSave == false)
        #expect(tab.editing)
        #expect(tab.isDirty)
        #expect(tab.editor?.isEditable == true)
        #expect(tab.baseVersion == workspace.core.document(path: Self.note)?.version)
        let onDisk = try String(contentsOf: dir.appendingPathComponent(Self.note), encoding: .utf8)
        #expect(onDisk == "# Backups\n\nEdited.\n")
    }

    /// Closing while a save runs waits for it, and does not ask when the
    /// save wrote the text.
    @Test func closingWaitsForARunningSave() async throws {
        let (dir, workspace, tab) = try await open()
        defer { close(dir, workspace) }
        var resume: CheckedContinuation<Void, Never>?
        tab.writer = { core, path, text, base, accept in
            await withCheckedContinuation { resume = $0 }
            return await NoteWrites.shared.save(core, path: path, text: text, base: base, accept: accept)
        }
        var asked = 0
        Alerts.answer = { _ in
            asked += 1
            return 1
        }
        let saving = Task { await tab.save() }
        while resume == nil { await Task.yield() }
        let closing = Task { await tab.mayClose() }
        for _ in 0..<10 { await Task.yield() }
        resume?.resume()
        #expect(await closing.value)
        #expect(await saving.value == .saved)
        #expect(asked == 0)
    }

    /// Choosing to discard the changes after a conflict lets the tab close.
    @Test func discardingAfterAConflictLetsTheTabClose() async throws {
        let (dir, workspace, tab) = try await open()
        defer { close(dir, workspace) }
        tab.writer = { _, _, _, _, _ in
            .failed(.Conflict(kind: .changed, currentVersion: nil, otherName: nil, otherIsFolder: false, keptFile: nil, written: false))
        }
        var answers = [0, 2] // Save, then Reload and Discard My Changes.
        Alerts.answer = { _ in answers.removeFirst() }
        #expect(await tab.mayClose())
        #expect(!tab.editing)
    }

    /// A conflict whose text was written counts as saved, and says so.
    @Test func aWrittenConflictEndsEditing() async throws {
        let (dir, workspace, tab) = try await open()
        defer { close(dir, workspace) }
        let kept = "spaces/lab/notes/.leyline-1-0-0.tmp"
        tab.writer = { _, _, _, _, _ in
            .failed(.Conflict(kind: .changed, currentVersion: "sha256:0", otherName: nil, otherIsFolder: false, keptFile: kept, written: true))
        }
        var shown: [String] = []
        Alerts.answer = { alert in
            shown.append(alert.informativeText)
            return 0
        }
        #expect(await tab.save() == .saved)
        #expect(!tab.editing)
        #expect(shown.count == 1)
        #expect(shown.first?.contains(kept) == true)
    }
}

/// Polish text of the editor, read from its catalogue.
@Suite struct NotesPolishTests {
    private func polish() throws -> [String] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/Leyline/Resources/Notes.xcstrings")
        let catalogue = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        let strings = catalogue?["strings"] as? [String: [String: Any]] ?? [:]
        return strings.values.compactMap { entry in
            let localizations = entry["localizations"] as? [String: Any]
            let pl = localizations?["pl"] as? [String: Any]
            let unit = pl?["stringUnit"] as? [String: Any]
            return unit?["value"] as? String
        }
    }

    /// With "lub", the verb agrees with the nearest subject, and "ich" would
    /// be unclear; the Finder's window is named as macOS names it in Polish.
    @Test func verbsAgreeAndTheFinderIsNamedAsInMacOS() throws {
        let texts = try polish()
        #expect(!texts.isEmpty)
        for wrong in ["program zmieniły", "program usunęły", "przywrócić ich wersji", "oknie Informacje w Finderze"] {
            #expect(!texts.contains { $0.contains(wrong) }, "\(wrong)")
        }
        #expect(texts.filter { $0.contains("oknie informacji Findera (Pokaż informacje, ⌘I)") }.count == 2)
        // After "Miejsce zapisu: …", the sentence about the repository
        // names its subject, the note.
        #expect(texts.contains { $0.hasPrefix("Ten plik jest w repozytorium git powyżej tego folderu:") })
        #expect(!texts.contains { $0.hasPrefix("Jest w repozytorium") })
    }
}

/// Moving notes to the Trash, drafts, conflict copies and git operations
/// (ADR 0018 and ADR 0003, decided on 2026-12-02).
/// In the same serialized suite as the editing tests: both answer alerts
/// through `Alerts.answer`, which is shared.
extension NoteEditingTests {

    /// Drafts of the tests go to a temporary folder, never to the app's
    /// folder in the Library.
    static func useTestDrafts() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("leyline-test-drafts")
        setenv("LEYLINE_TEST_DRAFTS", folder.path, 0)
    }

    private func openNote(git: Bool = false) async throws -> (URL, LoadedWorkspace, DocumentTabController) {
        Self.useTestDrafts()
        let example = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("fixtures/example-workspace")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("leyline-test-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: example, to: dir)
        if git { try FileManager.default.createDirectory(at: dir.appendingPathComponent(".git"), withIntermediateDirectories: false) }
        guard case let .success(workspace) = await WorkspaceStore.shared.open(dir),
              let document = workspace.core.document(path: Self.note)
        else { throw CocoaError(.fileReadUnknown) }
        let tab = DocumentTabController(document: document, workspaceID: workspace.id, actions: ViewActions())
        _ = tab.view
        return (dir, workspace, tab)
    }

    private func closeNote(_ dir: URL, _ workspace: LoadedWorkspace) {
        Alerts.answer = nil
        DocumentTabController.draftInterval = .seconds(2)
        if let drafts = workspace.drafts { for draft in drafts.list() { try? drafts.remove(note: draft.note) } }
        WorkspaceStore.shared.close(workspace.id)
        try? FileManager.default.removeItem(at: dir)
    }

    private func waitForDraft(_ drafts: NoteDrafts, note: String = Self.note, _ test: (NoteDraft?) -> Bool) async -> Bool {
        for _ in 0..<200 {
            if test(drafts.load(note: note)) { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    @Test func wordsForCopiesNameTheFilesSafely() {
        let text = NoteText.conflictCopies([
            "spaces/lab/notes/backups.sync-conflict-20261202-101530-ABCDEF7.md",
            "spaces/lab/notes/backups (A\u{202E}lex's conflicted copy 2026-12-02).md",
        ])
        #expect(text.contains("“backups.sync-conflict-20261202-101530-ABCDEF7.md”"))
        #expect(!text.contains("spaces/lab"))
        #expect(!text.contains("\u{202E}"))
    }

    @Test func everyNewRefusalHasText() {
        let operations: [GitOperationKind] = [.merge, .rebase, .cherryPick, .revert]
        let texts = Set(operations.map(NoteText.gitOperation))
        #expect(texts.count == 4)
        #expect(NoteText.gitOperation(.cherryPick).contains("cherry-pick"))
        for error in [NoteWriteError.GitOperation(operation: .rebase), .ConflictMarkers(line: 3, onDisk: true),
                      .ConflictMarkers(line: 3, onDisk: false), .LeftInTrash(currentVersion: nil)] {
            #expect(!NoteText.reason(error).isEmpty)
        }
        #expect(NoteText.reason(.ConflictMarkers(line: 3, onDisk: true)) != NoteText.reason(.ConflictMarkers(line: 3, onDisk: false)))
        let changed = NoteWriteError.Conflict(kind: .changed, currentVersion: nil, otherName: nil, otherIsFolder: false, keptFile: nil, written: false)
        let putBack = NoteText.trashFailure(changed, title: "Backups", moved: true)
        let notMoved = NoteText.trashFailure(changed, title: "Backups", moved: false)
        let left = NoteText.trashFailure(.LeftInTrash(currentVersion: nil), title: "Backups", moved: true)
        #expect(putBack.title.contains("Backups") && left.title.contains("Backups"))
        #expect(putBack.info != left.info)
        // A note that changed before the move was never moved, so nothing
        // was put back.
        #expect(putBack.info == LN("Another person or program changed this note while it was being moved to the Trash. It was put back in its place, with their change. Nothing was deleted."))
        #expect(notMoved.info == LN("Another person or program changed this note after you opened it. Nothing was moved to the Trash. Look at the note as it is now before you move it again."))
        let renamed = NoteText.trashFailure(.NotTrashed(now: "spaces/lab/notes/backups.sync-conflict-20261202-101500-ABCDEFG.md"), title: "Backups", moved: true)
        #expect(renamed.info.contains("backups.sync-conflict-20261202-101500-ABCDEFG.md"))
        #expect(!NoteText.trashFailure(.NotTrashed(now: nil), title: "Backups", moved: true).info.isEmpty)
        #expect(!NoteText.reason(.NotTrashed(now: nil)).isEmpty)
    }

    /// Typing keeps a draft outside the workspace; Save removes it.
    @Test func aDraftIsKeptWhileEditingAndRemovedBySave() async throws {
        let (dir, workspace, tab) = try await openNote()
        defer { closeNote(dir, workspace) }
        let drafts = try #require(workspace.drafts)
        DocumentTabController.draftInterval = .milliseconds(20)
        tab.beginEditing()
        tab.debugSetText("# Backups\n\nNot saved yet.\n", append: false)
        #expect(await waitForDraft(drafts) { $0?.text == "# Backups\n\nNot saved yet.\n" })
        #expect(drafts.load(note: Self.note)?.baseVersion == tab.document.version)
        // The workspace never has it.
        let onDisk = try String(contentsOf: dir.appendingPathComponent(Self.note), encoding: .utf8)
        #expect(!onDisk.contains("Not saved yet."))
        #expect(await tab.save() == .saved)
        #expect(await waitForDraft(drafts) { $0 == nil })
    }

    /// Cancel and Don't Save remove the draft too.
    @Test func cancelAndDontSaveRemoveTheDraft() async throws {
        let (dir, workspace, tab) = try await openNote()
        defer { closeNote(dir, workspace) }
        let drafts = try #require(workspace.drafts)
        DocumentTabController.draftInterval = .milliseconds(20)
        tab.beginEditing()
        tab.debugSetText("Draft one.\n", append: false)
        #expect(await waitForDraft(drafts) { $0 != nil })
        Alerts.answer = { _ in 1 } // Discard Changes.
        tab.cancelEditing(nil)
        #expect(await waitForDraft(drafts) { $0 == nil })
        tab.beginEditing()
        tab.debugSetText("Draft two.\n", append: false)
        #expect(await waitForDraft(drafts) { $0 != nil })
        Alerts.answer = { _ in 2 } // Don't Save.
        #expect(await tab.mayClose())
        #expect(drafts.load(note: Self.note) == nil)
    }

    /// A draft that was asked for before it was discarded is never written
    /// after the removal.
    @Test func aLateDraftSaveIsDropped() async throws {
        let (dir, workspace, _) = try await openNote()
        defer { closeNote(dir, workspace) }
        let drafts = try #require(workspace.drafts)
        // Generations from `DraftGeneration`, as the editor takes them, not
        // fixed numbers: `DraftWrites` keys its removals by the drafts
        // object's address, and an earlier test's drafts object at the same
        // address left a higher removal there, which blocked a fixed newer
        // generation (issue #53).
        let removal = DraftGeneration.nextRemoval()
        await DraftWrites.shared.remove(drafts, note: Self.note, generation: removal)
        #expect(!(await DraftWrites.shared.save(drafts, note: Self.note, base: nil, text: "late", generation: removal - 1)))
        #expect(drafts.load(note: Self.note) == nil)
        #expect(await DraftWrites.shared.save(drafts, note: Self.note, base: nil, text: "new", generation: removal + 1))
        #expect(drafts.load(note: Self.note)?.text == "new")
    }

    /// A recovered draft opens in the editor, not saved, based on the
    /// version it was kept from.
    @Test func aRecoveredDraftIsShownAndNotSaved() async throws {
        let (dir, workspace, tab) = try await openNote()
        defer { closeNote(dir, workspace) }
        let drafts = try #require(workspace.drafts)
        try drafts.save(note: Self.note, baseVersion: tab.document.version, text: "# Backups\n\nRecovered.\n")
        let draft = try #require(drafts.list().first)
        tab.recover(draft)
        #expect(tab.editing)
        #expect(tab.isDirty)
        #expect(tab.recoveredAt == draft.saved)
        #expect(tab.editor?.string == "# Backups\n\nRecovered.\n")
        #expect(tab.baseVersion == draft.baseVersion)
        let onDisk = try String(contentsOf: dir.appendingPathComponent(Self.note), encoding: .utf8)
        #expect(!onDisk.contains("Recovered."))
        #expect(await tab.save() == .saved)
        #expect(try String(contentsOf: dir.appendingPathComponent(Self.note), encoding: .utf8).contains("Recovered."))
        #expect(await waitForDraft(drafts) { $0 == nil })
    }

    /// A draft of a note that changed on disk since is a conflict at Save:
    /// nothing is overwritten.
    @Test func aRecoveredDraftOfAChangedNoteIsAConflict() async throws {
        let (dir, workspace, tab) = try await openNote()
        defer { closeNote(dir, workspace) }
        let drafts = try #require(workspace.drafts)
        try drafts.save(note: Self.note, baseVersion: "sha256:" + String(repeating: "0", count: 64), text: "Mine.\n")
        tab.recover(try #require(drafts.list().first))
        Alerts.answer = { _ in 1 } // Keep Editing.
        #expect(await tab.save() == .notSaved)
        #expect(try !String(contentsOf: dir.appendingPathComponent(Self.note), encoding: .utf8).contains("Mine."))
    }

    /// A draft without a base version was kept after its note was removed.
    /// If a note is at its path again, Save is the usual conflict: the note
    /// is never replaced without a choice.
    @Test func aRecoveredDraftWithoutABaseDoesNotReplaceTheNote() async throws {
        let (dir, workspace, tab) = try await openNote()
        defer { closeNote(dir, workspace) }
        let drafts = try #require(workspace.drafts)
        try drafts.save(note: Self.note, baseVersion: nil, text: "# Backups\n\nMine, after the note was removed.\n")
        #expect(tab.recover(try #require(drafts.list().first)))
        #expect(tab.baseVersion == nil)
        #expect(tab.debugWarning == NoteText.recovered(try #require(tab.recoveredAt), withoutBase: true))
        var shown: [String] = []
        Alerts.answer = { alert in
            shown.append(alert.messageText)
            return 1 // Keep Editing.
        }
        #expect(await tab.save() == .notSaved)
        #expect(shown.count == 1)
        let onDisk = try String(contentsOf: dir.appendingPathComponent(Self.note), encoding: .utf8)
        #expect(!onDisk.contains("Mine"))
        #expect(tab.editing)
    }

    /// A draft of a note that is gone, saved as a new note at the same
    /// path: drafts of that note are kept again afterwards.
    @Test func draftsAreKeptAfterAnOrphanDraftIsSavedAsANewNote() async throws {
        let (dir, workspace, _) = try await openNote()
        let main = MainWindowController()
        defer {
            main.close()
            closeNote(dir, workspace)
        }
        let drafts = try #require(workspace.drafts)
        let gone = "spaces/lab/notes/gone.md"
        try drafts.save(note: gone, baseVersion: "sha256:" + String(repeating: "1", count: 64), text: "# Gone\n\nRecovered.\n")
        var shown: [String] = []
        Alerts.answer = { alert in
            shown.append(alert.messageText)
            return 0 // Save as New Note.
        }
        await main.recoverDrafts(workspace)
        #expect(shown.count == 1)
        #expect(try String(contentsOf: dir.appendingPathComponent(gone), encoding: .utf8) == "# Gone\n\nRecovered.\n")
        #expect(drafts.load(note: gone) == nil)
        let tab = try #require(main.selectedDocument)
        #expect(tab.path == gone)
        DocumentTabController.draftInterval = .milliseconds(20)
        tab.beginEditing()
        tab.debugSetText("# Gone\n\nEdited after the recovery.\n", append: false)
        #expect(await waitForDraft(drafts, note: gone) { $0?.text == "# Gone\n\nEdited after the recovery.\n" })
        Alerts.answer = { _ in 1 } // Discard Changes.
        tab.cancelEditing(nil)
        // Wait for the question, so no alert is left to show after the test.
        for _ in 0..<200 where tab.editing { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(!tab.editing)
        #expect(await waitForDraft(drafts, note: gone) { $0 == nil })
    }

    /// Discarding a draft of a note that is gone does not block the drafts
    /// of a new note at the same path.
    @Test func draftsAreKeptAfterAnOrphanDraftIsDiscarded() async throws {
        let (dir, workspace, _) = try await openNote()
        let main = MainWindowController()
        defer {
            main.close()
            closeNote(dir, workspace)
        }
        let drafts = try #require(workspace.drafts)
        let gone = "spaces/lab/notes/gone.md"
        try drafts.save(note: gone, baseVersion: nil, text: "Old.\n")
        Alerts.answer = { _ in 2 } // Discard.
        await main.recoverDrafts(workspace)
        #expect(drafts.load(note: gone) == nil)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(gone).path))
        #expect(await DraftWrites.shared.save(drafts, note: gone, base: nil, text: "New.\n", generation: DraftGeneration.current + 1))
        #expect(drafts.load(note: gone)?.text == "New.\n")
    }

    /// A draft of a note in a workspace that cannot be written waits, and
    /// the person is told; it is not removed.
    @Test func draftsThatCannotOpenAreReported() async throws {
        let (dir, workspace, _) = try await openNote()
        let main = MainWindowController()
        defer {
            main.close()
            closeNote(dir, workspace)
        }
        let drafts = try #require(workspace.drafts)
        try drafts.save(note: Self.note, baseVersion: nil, text: "Waiting.\n")
        // A newer schema makes the workspace read-only.
        let file = dir.appendingPathComponent("leyline.yml")
        let yml = try String(contentsOf: file, encoding: .utf8).replacingOccurrences(of: "leyline/v0", with: "leyline/v9")
        try Data(yml.utf8).write(to: file)
        _ = await WorkspaceStore.shared.reload(workspace.id)
        try #require(workspace.writing.refusal != nil)
        var shown: [String] = []
        Alerts.answer = { alert in
            shown.append(alert.messageText + " " + alert.informativeText)
            return 0
        }
        await main.recoverDrafts(workspace)
        #expect(shown.count == 1)
        #expect(shown.first?.contains("backups.md") == true)
        #expect(drafts.load(note: Self.note)?.text == "Waiting.\n")
    }

    /// The version moved to the Trash is the one the person saw when they
    /// confirmed: a newer version read while the alert was open is not
    /// moved, and the alert says that nothing was moved.
    @Test func theTrashTakesTheVersionThePersonSaw() async throws {
        let (dir, workspace, tab) = try await openNote()
        defer { closeNote(dir, workspace) }
        var shown: [String] = []
        Alerts.answer = { alert in
            shown.append(alert.informativeText)
            if shown.count == 1 {
                // Another program changes the note while the confirmation is
                // open, and the workspace is read again.
                try? Data("# Backups\n\nTheir change.\n".utf8).write(to: dir.appendingPathComponent(Self.note))
                if let core = try? openWorkspace(path: dir.path, limits: defaultLimits()) {
                    WorkspaceStore.shared.replace(workspace.id, with: ReadWorkspace(core))
                    tab.workspaceReplaced()
                }
            }
            return 0
        }
        #expect(!(await tab.trash()))
        #expect(try String(contentsOf: dir.appendingPathComponent(Self.note), encoding: .utf8) == "# Backups\n\nTheir change.\n")
        #expect(shown.count == 2)
        #expect(shown.last == LN("Another person or program changed this note after you opened it. Nothing was moved to the Trash. Look at the note as it is now before you move it again."))
    }

    /// Keep Editing answers Escape in the alerts where it is the cancel
    /// button.
    @Test func keepEditingAnswersEscape() async throws {
        let (dir, workspace, tab) = try await openNote()
        defer { closeNote(dir, workspace) }
        tab.beginEditing()
        tab.debugSetText("Changed.\n", append: false)
        var keys: [String: String] = [:]
        Alerts.answer = { alert in
            for button in alert.buttons { keys[button.title] = button.keyEquivalent }
            return alert.buttons.firstIndex { $0.title == LN("Keep Editing") } ?? 0
        }
        tab.cancelEditing(nil)
        for _ in 0..<200 where keys.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(keys[LN("Keep Editing")] == "\u{1b}")
        keys = [:]
        tab.writer = { _, _, _, _, _ in
            .failed(.Conflict(kind: .changed, currentVersion: nil, otherName: nil, otherIsFolder: false, keptFile: nil, written: false))
        }
        #expect(await tab.save() == .notSaved)
        #expect(keys[LN("Keep Editing")] == "\u{1b}")
    }

    /// A git operation in progress refuses the move to the Trash; the note
    /// stays, and the bar warns about it.
    @Test func aMergeInProgressKeepsTheNote() async throws {
        let (dir, workspace, tab) = try await openNote(git: true)
        defer { closeNote(dir, workspace) }
        try Data("0123\n".utf8).write(to: dir.appendingPathComponent(".git/MERGE_HEAD"))
        _ = await WorkspaceStore.shared.reload(workspace.id)
        #expect(workspace.writing.gitOperation == .merge)
        var shown: [String] = []
        Alerts.answer = { alert in
            shown.append(alert.messageText + " " + alert.informativeText)
            return 0
        }
        #expect(!(await tab.trash()))
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent(Self.note).path))
        #expect(shown.count == 2)
        #expect(shown.last?.contains(NoteText.gitOperation(.merge)) == true)
    }

    /// Cancel in the confirmation moves nothing.
    @Test func cancellingTheConfirmationMovesNothing() async throws {
        let (dir, workspace, tab) = try await openNote()
        defer { closeNote(dir, workspace) }
        Alerts.answer = { _ in 1 }
        #expect(!(await tab.trash()))
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent(Self.note).path))
    }

    /// A note with a conflict copy says so at the note.
    @Test func aConflictCopyIsShownAtTheNote() async throws {
        Self.useTestDrafts()
        let example = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("fixtures/example-workspace")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("leyline-test-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: example, to: dir)
        let copy = "spaces/lab/notes/backups (Alex's conflicted copy 2026-12-02).md"
        try Data("# Theirs\n".utf8).write(to: dir.appendingPathComponent(copy))
        guard case let .success(workspace) = await WorkspaceStore.shared.open(dir) else { throw CocoaError(.fileReadUnknown) }
        defer { closeNote(dir, workspace) }
        let document = try #require(workspace.core.document(path: Self.note))
        #expect(document.conflictCopies == [copy])
        #expect(workspace.core.document(path: copy) == nil)
        let tab = DocumentTabController(document: document, workspaceID: workspace.id, actions: ViewActions())
        _ = tab.view
        #expect(tab.debugWarning.contains("conflicted copy"))
    }

    /// Closing a workspace drops its HTTP logins at once, without waiting
    /// for its tabs to close.
    @Test func closingAWorkspaceDropsItsHTTPLogins() async throws {
        let (dir, workspace, _) = try await openNote()
        let entry = HTTPLoginMemory<URLCredential>.Entry(workspace: workspace.dataID, resource: "r", access: "a")
        let tab = WebLogins.memory.open(entry)
        defer { WebLogins.memory.close(tab: tab) }
        let login = URLCredential(user: "admin", password: "synthetic", persistence: .none)
        WebLogins.memory.keep(login, source: .typed, tab: tab, space: "s")
        #expect(WebLogins.memory.login(tab: tab, space: "s") != nil)
        closeNote(dir, workspace)
        #expect(WebLogins.memory.login(tab: tab, space: "s") == nil)
    }

    /// Opening and closing a workspace keeps the lists of open and recent
    /// workspaces in the tests' own suite, never in the person's settings.
    @Test func aTestRunKeepsItsWorkspaceListsToItself() async throws {
        let (dir, workspace, _) = try await openNote()
        let path = workspace.url.standardizedFileURL.path
        let own = try #require(UserDefaults(suiteName: LocalDefaults.testSuite))
        #expect(LocalDefaults.store !== UserDefaults.standard)
        #expect(own.stringArray(forKey: "RecentWorkspaces")?.contains(path) == true)
        #expect(UserDefaults.standard.stringArray(forKey: "RecentWorkspaces")?.contains(path) != true)
        #expect(UserDefaults.standard.stringArray(forKey: "OpenWorkspaces")?.contains(path) != true)
        closeNote(dir, workspace)
    }
}

/// The outcome of an SFTP session.
@MainActor @Suite struct SFTPOutcomeTests {
    /// The tab drops sftp's output once it sees the login accepted; the end
    /// of the session must still be recorded as a working session, not as
    /// ended before the login.
    @Test func anAcceptedLoginStaysAcceptedAfterTheOutputIsDropped() throws {
        let output = SFTPOutput()
        output.append(Array("Connected to 192.0.2.10.\r\nsftp> ".utf8))
        #expect(output.outcome(exitCode: nil) == .authenticated)
        output.loginAccepted()
        output.append(Array("more output\r\n".utf8))
        #expect(output.outcome(exitCode: 0) == .authenticated)

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("leyline-sftp-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let (outcome, _) = SSHTabController.read(status: 0, log: folder.appendingPathComponent("ssh.log"), sftpOutput: output)
        SSHTabController.finish(outcome: outcome, folder: folder, sftpOutput: output, record: UUID())
        #expect(outcome == .authenticated)
        #expect(SSHTabController.resultName(outcome) == "ended")
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    /// Before the login, the outcome is still read from what sftp showed.
    @Test func withoutAnAcceptedLoginTheOutputDecides() {
        let output = SFTPOutput()
        output.append(Array("alice@192.0.2.10: Permission denied (password).\r\nConnection closed\r\n".utf8))
        #expect(output.outcome(exitCode: 255) == .rejected)
        // What sftp showed is also where a refusal is read (issue #94).
        #expect(SSHRefusal.read(log: output.text, offered: .password, nothingSent: nil) == .refused(.password))
        let empty = SFTPOutput()
        empty.stop()
        #expect(empty.outcome(exitCode: 1) == .other(code: 1))
    }
}

/// Open in New Tab for every entry that opens in a tab, and a connection id
/// of its own for every connect, so two tabs of one entry never share one.
@MainActor @Suite struct SecondTabTests {
    @Test func everyEntryThatOpensInATabCanHaveAnother() {
        for p in [AccessProtocol.ssh, .sftp, .telnet, .web, .rdp] { #expect(SessionOpening.opensInTab(p)) }
        for p in [AccessProtocol.vnc, .winbox, .mcp] { #expect(!SessionOpening.opensInTab(p)) }
    }

    @Test func eachConnectDrawsItsOwnConnection() {
        let ids = (0..<4).map { _ in LoginsHub.shared.newConnection() }
        #expect(Set(ids).count == ids.count)
    }
}

/// The HTTP login form says how long the login is kept, which depends on
/// where it comes from (`HTTPLoginMemory`), in English and Polish.
@MainActor @Suite struct WebLoginSheetTests {
    static let typedKey = "Leyline keeps the login in memory while a tab of this access entry is open, and forgets it when Leyline locks."
    static let vaultKey = "Leyline keeps a login from your vault in memory for this tab only, and forgets it when the tab closes, when the vault locks or when Leyline locks."

    @Test func aVaultLoginIsKeptForThisTabOnly() throws {
        #expect(WebLoginSheet.keeping(.typed) == LW(Self.typedKey))
        #expect(WebLoginSheet.keeping(.vault) == LW(Self.vaultKey))
        for language in ["en", "pl"] {
            let path = try #require(Bundle.module.path(forResource: language, ofType: "lproj"))
            let bundle = try #require(Bundle(path: path))
            let typed = bundle.localizedString(forKey: Self.typedKey, value: "-", table: "Web")
            let vault = bundle.localizedString(forKey: Self.vaultKey, value: "-", table: "Web")
            #expect(typed != "-" && vault != "-" && typed != vault, "\(language)")
        }
    }
}

@MainActor @Suite struct TabAccentAndSSHBarTests {
    @Test func onlyTheFocusedGroupsSelectedTabIsAccented() {
        #expect(TabItemView.symbolColor(selected: true, focused: true) == .controlAccentColor)
        #expect(TabItemView.symbolColor(selected: true, focused: false) == nil)
        #expect(TabItemView.symbolColor(selected: false, focused: true) == .secondaryLabelColor)
    }

    /// The close button shows on the selected tab and under the pointer,
    /// and as a dot for unsaved changes, so the kind's symbol stays (issue
    /// #75).
    @Test func theCloseButtonShowsTheCloseMarkOrTheEditedDot() {
        #expect(TabItemView.closeMark(selected: true, hovering: false, edited: false) == .close)
        #expect(TabItemView.closeMark(selected: false, hovering: false, edited: false) == TabItemView.CloseMark.none)
        #expect(TabItemView.closeMark(selected: false, hovering: true, edited: false) == .close)
        #expect(TabItemView.closeMark(selected: true, hovering: false, edited: true) == .edited)
        #expect(TabItemView.closeMark(selected: false, hovering: true, edited: true) == .close)
    }

    /// A bar made after the last one went still measures its target line:
    /// each pool releases the bar and what its labels held (docs/testing.md).
    /// This passed also before the bar kept its font, so it guards the case
    /// and does not show that the kept font is needed.
    @Test(arguments: ["1 min · 192.0.2.10 · SSH (ssh)", "192.0.2.10"])
    func barsMadeOneAfterAnotherMeasureTheirTargetLine(target: String) {
        var heights: Set<CGFloat> = []
        for _ in 0..<5_000 {
            autoreleasepool {
                let bar = ConnectionBar(buttons: [])
                bar.set(state: "Connected", target: target, address: "192.0.2.10")
                _ = heights.insert(bar.fittingHeight(forWidth: 700))
            }
        }
        #expect(heights.count == 1)
    }

    @Test func theTextsKeepTheRoomTheIconAndButtonsLeave() {
        // A wide bar: 900 less 24 of insets, 16 of gaps and 316 of icon and buttons.
        #expect(ConnectionBar.textWidth(bar: 900, fixed: 316, gaps: 16, insets: 24) == CGFloat(544))
        // A bar at half width never gives the texts less than the minimum.
        #expect(ConnectionBar.textWidth(bar: 300, fixed: 316, gaps: 16, insets: 24) == CGFloat(120))
    }

    // MARK: The connection bar's fitting height (F-BAR1, F-BAR2)

    private static func lineHeight(_ font: NSFont) -> CGFloat {
        ceil(font.ascender - font.descender + font.leading)
    }

    /// An accessibility value with no-break spaces read as spaces.
    private static func plain(_ value: Any?) -> String? {
        (value as? String)?.replacingOccurrences(of: "\u{00A0}", with: " ")
    }

    private static let longStates = [
        "Nie udało się odczytać klucza hosta 192.0.2.10: nic się nie połączyło, więc Leyline nie zna jego klucza ani tego, czy sieć działa. Sprawdź host i sieć, potem połącz ponownie.",
        "Connected without encryption: what you type, including any password, can be read on the network.",
        "The server rejected the login. Leyline stopped after one attempt and will not try again by itself.",
        "Nie połączono",
    ]

    private func makeBar(width: CGFloat, state: String, buttons titles: [String], target: String = "192.0.2.10 · Telnet (telnet)")
        -> (ConnectionBar, NSWindow)
    {
        let buttons = titles.map { title -> NSButton in
            let button = NSButton(title: title, target: nil, action: nil)
            button.bezelStyle = .push
            button.controlSize = .small
            return button
        }
        let bar = ConnectionBar(buttons: buttons)
        bar.icon.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)
        bar.set(state: state, target: target)
        // The bar sits in a window the way the tab puts it: pinned top,
        // leading and trailing, with its height from its contents.
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 600),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: true)
        let root = NSView()
        window.contentView = root
        bar.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(bar)
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: root.topAnchor),
            bar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
        ])
        window.setContentSize(NSSize(width: width, height: 600))
        root.layoutSubtreeIfNeeded()
        return (bar, window)
    }

    @Test func theBarGrowsToHoldTheWholeStateAndTheTargetAtEveryWidth() {
        for state in Self.longStates {
            for buttons in [[], ["Rozłącz"], ["Rozłącz", "Zaloguj jako…", "Połącz ponownie…"]] {
                for width in [420, 700, 1000, 1400, 2560] as [CGFloat] {
                    let (bar, window) = makeBar(width: width, state: state, buttons: buttons)
                    _ = window
                    let room = bar.textWidth(forBarWidth: width)
                    let needState = ceil(bar.stateLabel.cell!.cellSize(forBounds: NSRect(x: 0, y: 0, width: room, height: .greatestFiniteMagnitude)).height)
                    let needTarget = ceil(bar.targetLabel.cell!.cellSize(forBounds: NSRect(x: 0, y: 0, width: room, height: .greatestFiniteMagnitude)).height)
                    let context = "\(width) pt, \(buttons.count) buttons: \(state.prefix(20))"
                    // The bar is as high as its contents at its width.
                    #expect(abs(bar.frame.height - bar.fittingHeight(forWidth: width)) < 1, Comment(rawValue: context))
                    // The details stand beside the state where one line holds both.
                    let beside = bar.stateLabel.frame.maxX <= bar.targetLabel.frame.minX
                    #expect(bar.frame.height >= (beside ? max(needState, needTarget) : needState + needTarget) + 12, Comment(rawValue: context))
                    // Each label has the height of every line of its text, and sits inside the bar.
                    #expect(bar.stateLabel.frame.height >= needState, Comment(rawValue: context))
                    #expect(bar.targetLabel.frame.height >= needTarget, Comment(rawValue: context))
                    #expect(bar.stateLabel.frame.minY >= 0 && (bar.stateLabel.frame.maxY <= bar.targetLabel.frame.minY || bar.stateLabel.frame.maxX <= bar.targetLabel.frame.minX), Comment(rawValue: context))
                    #expect(bar.targetLabel.frame.maxY <= bar.bounds.height, Comment(rawValue: context))
                    // Nothing runs into the buttons or past the bar.
                    let shown = bar.buttons.filter { !$0.isHidden }
                    if let first = shown.first {
                        #expect(bar.stateLabel.frame.maxX <= first.frame.minX || room == 120, Comment(rawValue: context))
                        #expect(shown.map(\.frame.maxX).max()! <= width, Comment(rawValue: context))
                    }
                }
            }
        }
    }

    @Test func aLongStateWrapsToMoreLinesWhenTheBarIsNarrower() {
        let state = Self.longStates[0]
        let (wide, w1) = makeBar(width: 1400, state: state, buttons: ["Połącz ponownie…"])
        let (narrow, w2) = makeBar(width: 700, state: state, buttons: ["Połącz ponownie…"])
        _ = (w1, w2)
        #expect(narrow.frame.height > wide.frame.height)
        #expect(narrow.stateLabel.frame.height > wide.stateLabel.frame.height)
        // More than one line, so it is not cut at the first.
        #expect(narrow.stateLabel.frame.height > Self.lineHeight(.systemFont(ofSize: NSFont.systemFontSize)) * 1.5)
    }

    @Test func aShortStateKeepsAWholeTargetLineUnderIt() {
        // The idle Telnet bar of F-BAR2: one line of state, the target under it.
        let (bar, window) = makeBar(width: 700, state: "Nie połączono", buttons: ["Połącz…"])
        _ = window
        #expect(bar.targetLabel.frame.height >= Self.lineHeight(bar.targetLabel.font!) - 1)
        #expect(bar.targetLabel.frame.maxY <= bar.bounds.height)
        #expect(bar.targetLabel.frame.minY >= bar.stateLabel.frame.maxY || bar.targetLabel.frame.minX >= bar.stateLabel.frame.maxX)
    }

    @Test func theStateAndTheTargetHaveAnAccessibilityValue() {
        let (bar, window) = makeBar(width: 700, state: "Nie połączono", buttons: [])
        _ = window
        #expect(bar.stateLabel.accessibilityValue() as? String == "Nie połączono")
        #expect(Self.plain(bar.targetLabel.accessibilityValue()) == "192.0.2.10 · Telnet (telnet)")
        #expect(bar.stateLabel.accessibilityIdentifier() == "ssh.state")
    }

    /// F-BAR3: at the narrowest width the target line breaks between its
    /// parts, never inside "SSH (ssh)", and no line starts with a space.
    @Test func theTargetLineNeverBreaksInsideTheProtocolOrStartsWithASpace() {
        #expect(ConnectionBar.wrappable("192.0.2.10 · SSH (ssh)") == "192.0.2.10 · SSH\u{00A0}(ssh)")
        #expect(ConnectionBar.wrappable("192.0.2.10, port 22 · Telnet") == "192.0.2.10, port 22 · Telnet")
        #expect(ConnectionBar.wrappable("192.0.2.10") == "192.0.2.10")
        let font = NSFont.monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        for target in ["192.0.2.10 · SSH (ssh)", "192.0.2.10, port 22 · Telnet (telnet)", "router01.example.com · SSH as admin (ssh)"] {
            for width in stride(from: 120, through: 260, by: 4) as StrideThrough<Int> {
                let storage = NSTextStorage(string: ConnectionBar.wrappable(target), attributes: [.font: font])
                let layout = NSLayoutManager()
                let container = NSTextContainer(size: NSSize(width: CGFloat(width), height: .greatestFiniteMagnitude))
                container.lineFragmentPadding = 0
                layout.addTextContainer(container)
                storage.addLayoutManager(layout)
                layout.ensureLayout(for: container)
                let string = storage.string as NSString
                layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(for: container)) { _, _, _, glyphs, _ in
                    let first = string.substring(with: layout.characterRange(forGlyphRange: NSRange(location: glyphs.location, length: 1), actualGlyphRange: nil))
                    #expect(first != " " && first != "\u{00A0}", Comment(rawValue: "\(target) at \(width)"))
                }
            }
        }
        let (bar, window) = makeBar(width: 420, state: "x", buttons: [], target: "192.0.2.10 · SSH (ssh)")
        _ = window
        #expect(Self.plain(bar.targetLabel.accessibilityValue()) == "192.0.2.10 · SSH (ssh)")
    }

    /// F-AX1: a long, wrapped state keeps its whole text as the value, also
    /// after the bar was laid out at a narrow width and its state changed.
    /// (`uitool ax-tree` used to print only values shorter than 80
    /// characters, which hid it.)
    @Test func aLongWrappedStateKeepsItsAccessibilityValue() {
        for state in Self.longStates {
            let (bar, window) = makeBar(width: 420, state: state, buttons: ["Rozłącz", "Zaloguj jako…"])
            _ = window
            #expect(bar.stateLabel.accessibilityValue() as? String == state)
            bar.set(state: state + " ", target: "192.0.2.10")
            bar.layoutSubtreeIfNeeded()
            #expect(bar.stateLabel.accessibilityValue() as? String == state + " ")
        }
        #expect(Self.longStates[0].count > 80)
    }

    /// Issue #49: the key exchange is a line of its own under the target,
    /// and the bar grows to hold it at every width.
    @Test func theKeyExchangeLineFitsUnderTheTarget() {
        let first = ConnectionBar.wrappable("ops@192.0.2.10:2222 · SSH (ssh)")
        for name in ["mlkem768x25519-sha256", "diffie-hellman-group-exchange-sha256"] {
            let line = LSf("Key exchange: %@", name)
            for width in [420, 700, 1400] as [CGFloat] {
                let (plain, w1) = makeBar(width: width, state: "Connected", buttons: ["Disconnect"], target: first)
                let (withKex, w2) = makeBar(width: width, state: "Connected", buttons: ["Disconnect"], target: first + "\n" + line)
                _ = (w1, w2)
                let context = Comment(rawValue: "\(width) pt: \(line)")
                #expect(withKex.frame.height >= plain.frame.height + Self.lineHeight(withKex.targetLabel.font!) - 1, context)
                #expect(withKex.targetLabel.frame.maxY <= withKex.bounds.height, context)
                #expect(Self.plain(withKex.targetLabel.accessibilityValue())?.hasSuffix(line) == true, context)
            }
        }
    }
}

// MARK: - Links in notes (ADR 0018, decided on 2026-12-04)

/// The shell's part of links: a fix is saved only after the person confirms
/// it, and a note that moves keeps its tab. In the serialized suite because
/// the alerts are answered through `Alerts.answer`, which is shared.
extension NoteEditingTests {
    private static let router = "spaces/lab/resources/router01.yml"
    private static let routerID = "eeeeeeee-0000-4000-8000-000000000020"

    /// A copy of the example workspace whose note links to the router, after
    /// the router's file was renamed on disk: an out-of-date path.
    private func openWithStaleLink() async throws -> (URL, LoadedWorkspace) {
        Self.useTestDrafts()
        let example = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("fixtures/example-workspace")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("leyline-test-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: example, to: dir)
        guard case let .success(workspace) = await WorkspaceStore.shared.open(dir),
              let destination = workspace.core.linkToObject(from: Self.note, id: Self.routerID, access: "ssh"),
              let document = workspace.core.document(path: Self.note)
        else { throw CocoaError(.fileReadUnknown) }
        let text = document.markdown + "\nSee \(markdownLink(text: "router01 over SSH", destination: destination)).\n"
        guard case let .saved(_, _, read) = await NoteWrites.shared.save(workspace.core, path: Self.note, text: text, base: document.version, accept: false) else {
            throw CocoaError(.fileWriteUnknown)
        }
        WorkspaceStore.shared.replace(workspace.id, with: read)
        try FileManager.default.moveItem(at: dir.appendingPathComponent(Self.router), to: dir.appendingPathComponent("spaces/lab/resources/router-main.yml"))
        _ = await WorkspaceStore.shared.reload(workspace.id)
        return (dir, workspace)
    }

    @Test func anOutOfDatePathIsFixedOnlyAfterTheChangeIsConfirmed() async throws {
        let (dir, workspace) = try await openWithStaleLink()
        defer { Alerts.answer = nil; WorkspaceStore.shared.close(workspace.id); try? FileManager.default.removeItem(at: dir) }
        let link = try #require(workspace.core.noteLinks(note: Self.note)?.first { LinkMark($0) == .outOfDate })
        guard case let .object(_, _, stale?, _) = link.state else { Issue.record("the path should be out of date"); return }
        #expect(LinkClick(link) == .object(.resource(file: "spaces/lab/resources/router-main.yml"), access: "ssh", notice: .outOfDate(destination: stale)))
        let before = try String(contentsOf: dir.appendingPathComponent(Self.note), encoding: .utf8)

        // Cancel: the change was shown, and nothing was written.
        var shown: [String] = []
        Alerts.answer = { alert in
            shown.append(alert.informativeText)
            #expect(alert.buttons.map(\.title) == [LN("Fix Links"), LN("Cancel")])
            #expect(((alert.accessoryView as? NSScrollView)?.documentView as? NSTextView)?.string.contains("router-main.yml") == true)
            return 1
        }
        #expect(await NoteLinkActions.fix([try #require(workspace.core.proposeStaleFixes(note: Self.note))], in: workspace, window: nil) == false)
        #expect(try String(contentsOf: dir.appendingPathComponent(Self.note), encoding: .utf8) == before)
        #expect(shown.count == 1)

        // Fix Links: saved, and the workspace read again has no link to fix.
        Alerts.answer = { _ in 0 }
        #expect(await NoteLinkActions.fix([try #require(workspace.core.proposeStaleFixes(note: Self.note))], in: workspace, window: nil))
        let after = try String(contentsOf: dir.appendingPathComponent(Self.note), encoding: .utf8)
        #expect(after.contains("router-main.yml#id=\(Self.routerID)&access=ssh"))
        #expect(!after.contains("router01.yml"))
        #expect(workspace.core.linksToFix().isEmpty)
    }

    @Test func theReadingTextTiesLinksToTheCoreAndSaysWhatIsWrongInWords() async throws {
        let (dir, workspace) = try await openWithStaleLink()
        defer { WorkspaceStore.shared.close(workspace.id); try? FileManager.default.removeItem(at: dir) }
        let document = try #require(workspace.core.document(path: Self.note))
        let links = try #require(workspace.core.noteLinks(note: Self.note))
        let built = MarkdownText.document(document, maxBlocks: 100, links: links)
        let text = built.text.string as NSString
        let at = text.range(of: "router01 over SSH")
        #expect(at.location != NSNotFound)
        // A click on it is the core's link, never a URL.
        let ref = built.text.attribute(.link, at: at.location, effectiveRange: nil) as? NoteLinkRef
        let index = try #require(ref).index
        #expect(links[index].target == .object(path: "../resources/router01.yml", id: Self.routerID, access: "ssh"))
        // The state is in words after the link, not only a colour.
        #expect(text.contains("(" + NoteLinkText.markWords(.outOfDate) + ")"))
        // The Markdown in the file is untouched: plain, readable text.
        #expect(document.markdown.contains("](../resources/router01.yml#id=\(Self.routerID)&access=ssh)"))
        // Without the core's links, nothing is a handle.
        let plain = MarkdownText.document(document, maxBlocks: 100)
        #expect(plain.text.attribute(.link, at: (plain.text.string as NSString).range(of: "router01 over SSH").location, effectiveRange: nil) == nil)
    }

    @Test func anInsertedLinkReplacesTheSelectionAndUndoTakesItBack() async throws {
        let (dir, workspace, tab) = try await open()
        defer { close(dir, workspace) }
        // In a window, where the text view has an undo manager.
        let window = NSWindow(contentViewController: tab)
        defer { window.close() }
        let editor = try #require(tab.editor)
        let before = editor.string
        let word = (before as NSString).range(of: "Edited")
        editor.setSelectedRange(word)
        tab.insert(.access(id: Self.routerID, name: "router01", access: "ssh"), replacing: word)
        #expect(editor.string.contains("[Edited](../resources/router01.yml#id=\(Self.routerID)&access=ssh)"))
        #expect(tab.isDirty)
        // The text in the editor reads back as links to the router.
        #expect(workspace.core.linksInText(note: Self.note, text: editor.string).first?.target == .object(path: "../resources/router01.yml", id: Self.routerID, access: "ssh"))
        // One undo group in a test, which does not turn the run loop: the
        // link is gone after Undo, whatever else was typed in that group.
        editor.undoManager?.undo()
        #expect(!editor.string.contains("](../resources/router01.yml"))
        _ = before
    }

    /// B1 of the v0.5.0 walk: typing stayed on the window's undo stack after
    /// the editor closed, and Undo then sent a message to a freed text view.
    /// The editor has its own undo manager; nothing it does reaches the
    /// window's. A test cannot call Undo on the old stack: it would crash.
    @Test func typingInTheEditorNeverGoesOnTheWindowsUndoStack() async throws {
        let (dir, workspace, tab) = try await open()
        defer { close(dir, workspace) }
        let window = NSWindow(contentViewController: tab)
        defer { window.close() }
        let windowUndo = try #require(window.undoManager)
        windowUndo.removeAllActions()
        window.makeFirstResponder(tab.editor)
        let editor = try #require(tab.editor)
        editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
        editor.insertText("typed", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(editor.string.hasSuffix("typed"))
        // Typing still has Undo, on the editor's own stack.
        #expect(editor.undoManager !== windowUndo)
        #expect(editor.undoManager?.canUndo == true)
        #expect(!windowUndo.canUndo)
        // Edit › Undo is a menu item with no target: the focused editor
        // answers it (a text view does not, the window does, and the window
        // has another stack), and undoes the typing there, not the window's.
        let item = NSMenuItem(title: "Undo", action: #selector(NoteTextView.undo(_:)), keyEquivalent: "z")
        #expect(editor.responds(to: #selector(NoteTextView.undo(_:))))
        #expect(editor.validateUserInterfaceItem(item))
        #expect(editor.tryToPerform(#selector(NoteTextView.undo(_:)), with: nil))
        #expect(!editor.string.hasSuffix("typed"))
        #expect(!windowUndo.canUndo)
        let redo = NSMenuItem(title: "Redo", action: #selector(NoteTextView.redo(_:)), keyEquivalent: "Z")
        #expect(editor.validateUserInterfaceItem(redo))
        #expect(editor.tryToPerform(#selector(NoteTextView.redo(_:)), with: nil))
        #expect(editor.string.hasSuffix("typed"))
        #expect(!editor.validateUserInterfaceItem(redo))
        // The editor closes: whatever it left is gone, and the window's
        // stack is as it was.
        Alerts.answer = { alert in alert.buttons.firstIndex { $0.title == LN("Discard Changes") } ?? 0 }
        tab.cancelEditing(nil)
        for _ in 0 ..< 50 where tab.editing { try await Task.sleep(for: .milliseconds(20)) }
        #expect(!tab.editing)
        #expect(!windowUndo.canUndo)
        #expect(tab.editor == nil)
    }

    /// The tab of a note closes while it is edited (or after it went to the
    /// Trash): Undo of the window has nothing of the editor to run.
    @Test func closingTheTabOfAnEditedNoteLeavesNothingToUndo() async throws {
        let (dir, workspace, tab) = try await open()
        defer { close(dir, workspace) }
        let window = NSWindow(contentViewController: tab)
        defer { window.close() }
        let windowUndo = try #require(window.undoManager)
        windowUndo.removeAllActions()
        window.makeFirstResponder(tab.editor)
        tab.debugSetText("\nMore.\n", append: true)
        window.contentViewController = nil
        #expect(!windowUndo.canUndo)
    }

    @Test func aMovedNoteKeepsItsTabAndFixesTheLinksToIt() async throws {
        let (dir, workspace, _) = try await open()
        defer { close(dir, workspace) }
        // Another note links to this one, and procedures are not written.
        let other = "spaces/lab/notes/router01.md"
        let otherDoc = try #require(workspace.core.document(path: other))
        let linkText = otherDoc.markdown + "\nBack to [backups](backups.md).\n"
        guard case let .saved(_, _, read) = await NoteWrites.shared.save(workspace.core, path: other, text: linkText, base: otherDoc.version, accept: false) else {
            Issue.record("the linking note was not saved")
            return
        }
        WorkspaceStore.shared.replace(workspace.id, with: read)
        let document = try #require(workspace.core.document(path: Self.note))
        let tab = DocumentTabController(document: document, workspaceID: workspace.id, actions: ViewActions())
        _ = tab.view
        var gone = false
        tab.onGone = { gone = true }
        let target = "spaces/lab/notes/archive/backups.md"
        let proposal = try workspace.core.proposeNoteMove(from: Self.note, to: target)
        let sheet = NoteMoveSheet(proposal)
        // The front page of the example also links to the note.
        #expect(Set(sheet.rows.map(\.path)) == [other, "spaces/lab/notes/README.md"])
        #expect(sheet.rows.first { $0.path == other }?.changes.first?.after == "archive/backups.md")
        // Move and Fix Links.
        let step = await NoteWrites.shared.moveNote(workspace.core, proposal: sheet.proposal(fixing: true), accept: false)
        guard case let .saved(report) = step, let moved = report.prepared as? ReadWorkspace else {
            Issue.record("the move did not save: \(step)")
            return
        }
        tab.moved(to: target, in: moved)
        WorkspaceStore.shared.replace(workspace.id, with: moved)
        tab.workspaceReplaced()
        #expect(!gone)
        #expect(tab.path == target)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(Self.note).path))
        #expect(try String(contentsOf: dir.appendingPathComponent(other), encoding: .utf8).contains("[backups](archive/backups.md)"))
        #expect(workspace.core.linksToFix().isEmpty)
    }

    @Test func notesThatWereNotSavedAreNamedAfterAFix() async throws {
        let (dir, workspace, _) = try await open()
        defer { close(dir, workspace) }
        var text = ""
        Alerts.answer = { alert in
            text = alert.informativeText
            return 0
        }
        let report = LinkSaveReport(saved: [], failed: [
            FailedLinkNote(path: "spaces/lab/notes/a.md", error: .Conflict(kind: .changed, currentVersion: nil, otherName: nil, otherIsFolder: false, keptFile: nil, written: false)),
            FailedLinkNote(path: "spaces/lab/notes/b.md", error: .NoSpace),
        ])
        await NoteLinkActions.finish(report, in: workspace, window: nil)
        #expect(text.contains("spaces/lab/notes/a.md") && text.contains("spaces/lab/notes/b.md"))
        #expect(text.contains(LN("It changed on disk after Leyline read it.")))
    }
}

// MARK: - Links to fix (F-LINK1)

/// The list of links to fix groups rows by note and gives each row an
/// identity of its own. The core is replaced by a closure, so the data
/// changes between readings as it does after a fix.
@MainActor @Suite struct LinksToFixModelTests {
    private func item(_ note: String, _ target: String, line: UInt32, stale: String? = nil) -> LinkToFix {
        let state: LinkState = stale == nil
            ? .broken(reason: .noFile, suggestions: [])
            : .object(path: "spaces/lab/resources/nas01.yml", kind: "resource", staleDestination: stale, accessMissing: false)
        let link = NoteLink(start: 0, end: 0, destinationStart: 0, destinationEnd: 0, utf16Start: 0, utf16End: 0, line: line,
                            form: .inline, target: .note(path: target, fragment: nil), state: state, needsFix: true)
        return LinkToFix(note: note, link: link)
    }

    @Test func eachNoteHasItsOwnRowsWithIdentitiesThatDoNotCollide() {
        var data = [
            item("README.md", "wifi/guest-network.md", line: 18),
            item("spaces/lab/notes/backups.md", "../resources/nas01.yml", line: 3, stale: "nas01.yml"),
            item("spaces/lab/notes/router01.md", "wifi/guest-network.md", line: 7),
        ]
        let model = LinksToFixModel(workspaceID: UUID(), load: { data })
        #expect(model.notes.map(\.path) == ["README.md", "spaces/lab/notes/backups.md", "spaces/lab/notes/router01.md"])
        #expect(model.notes.map { $0.rows.map(\.item.link.line) } == [[18], [3], [7]])
        // Every first row has index 0 under its note: the identities must still differ.
        let ids = model.notes.flatMap { $0.rows.map(\.id) }
        #expect(Set(ids).count == ids.count)
        let before = model.revision
        // After a fix the list is read again: the fixed note's rows go, the others keep theirs.
        data.remove(at: 1)
        model.reload()
        #expect(model.revision == before + 1)
        #expect(model.notes.map(\.path) == ["README.md", "spaces/lab/notes/router01.md"])
        #expect(model.notes[1].rows.map(\.item.link.line) == [7])
    }

    @Test func twoLinksOnOneLineOfOneNoteKeepDistinctRows() {
        let data = [item("a.md", "x.md", line: 2), item("a.md", "x.md", line: 2)]
        let model = LinksToFixModel(workspaceID: UUID(), load: { data })
        let ids = model.notes[0].rows.map(\.id)
        #expect(Set(ids).count == 2)
    }
}
