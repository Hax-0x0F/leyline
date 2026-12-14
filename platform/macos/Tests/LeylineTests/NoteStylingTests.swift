import AppKit
import LeylineFFI
import LeylineKit
import Testing

@testable import Leyline

// The note editor shows Markdown styled as it is typed (issue #95). Styling
// sets attributes only, so the characters, and the file that is saved, stay
// byte for byte what the person typed.

@MainActor @Suite(.serialized) struct NoteStylingTests {
    /// A text view in a window, so that Undo has a manager, with the
    /// editor's settings.
    private func makeView(_ text: String) -> (NoteTextView, NSWindow) {
        let view = NoteTextView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        view.isRichText = false
        view.allowsUndo = true
        view.isEditable = true
        view.isVerticallyResizable = true
        view.textContainer?.widthTracksTextView = true
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: true)
        window.contentView = view
        view.enableMarkdownStyling()
        view.string = text
        return (view, window)
    }

    private func utf8(_ view: NSTextView) -> [UInt8] { Array(view.string.utf8) }

    private func attributes(_ view: NSTextView, of fragment: String, in text: String? = nil) -> [NSAttributedString.Key: Any] {
        let whole = view.string as NSString
        let range = whole.range(of: fragment)
        precondition(range.location != NSNotFound, "\(fragment) is not in the text")
        return view.textStorage!.attributes(at: range.location, effectiveRange: nil)
    }

    /// Texts with what Markdown makes difficult: line ends, tabs, trailing
    /// spaces, a decomposed accent (which Swift's == treats as equal to the
    /// composed one), emoji, text that is not closed, escapes, both fences,
    /// nesting and Obsidian's syntax.
    static let samples: [String] = [
        "# Heading\r\n\r\n- [ ] one\r\n- [x] two\r\n",
        "\ttabbed\t**bold**   \n  trailing spaces   \n",
        "za\u{17C}o\u{0301}\u{142}c \u{105}\u{0328} \u{1F600} **\u{1F600}** `x`\n",
        "an **unclosed, *also, `and [a](b\n\\*escaped\\* and \\[x\\](y)\n",
        "```swift\n# not a heading\n- [ ] not a box\n```\n~~~\n**x**\n~~~\nafter\n",
        "- a\n  - [ ] nested\n    1. [x] deep\n> quote\n> > two\n---\n",
        "==highlight== %% comment %% [[Note|alias]] ![[embed]] text ^block\n- [[wiki]]\n",
        "[a](../resources/nas01.yml#id=eeeeeeee-0000-4000-8000-000000000024) [b](Backups%20old.md) <https://example.com> [c](ssh://host)\n",
        "no final newline",
        "",
        "\n\n\n",
    ]

    @Test func styledTextIsByteForByteWhatWasSet() {
        for sample in Self.samples {
            let (view, _) = makeView(sample)
            #expect(utf8(view) == Array(sample.utf8), "\(sample.debugDescription)")
            view.styler?.restyleAll()
            #expect(utf8(view) == Array(sample.utf8), "restyled: \(sample.debugDescription)")
        }
    }

    @Test func typingAndEditingLeaveExactlyWhatWasTyped() {
        let (view, _) = makeView("# Title\n- [ ] item\n```\ncode\n```\n")
        var expected = view.string
        func type(_ text: String, at location: Int, replacing length: Int = 0) {
            let range = NSRange(location: location, length: length)
            if view.shouldChangeText(in: range, replacementString: text) {
                view.replaceCharacters(in: range, with: text)
                view.didChangeText()
            }
            expected = (expected as NSString).replacingCharacters(in: range, with: text)
        }
        type("**", at: 2)
        type("bold**", at: 4)
        type("\n", at: 6)
        type("```", at: 0)
        type("", at: 0, replacing: 3)
        type("é", at: (expected as NSString).length)
        #expect(utf8(view) == Array(expected.utf8))
        // The same text read from scratch has the same look.
        let fresh = makeView(expected).0
        #expect(fresh.textStorage!.isEqual(to: view.textStorage!) == true)
    }

    @Test func theEditorUsesTextKit2() {
        let (view, _) = makeView("# a\n- [ ] b\n")
        view.tickCheckbox(at: 5)
        view.styler?.restyleAll()
        #expect(view.textLayoutManager != nil)
    }

    @Test func theTextIsInTheSystemFontAndHeadingsAreLargerAndBold() {
        let (view, _) = makeView("# Big\n\nplain words\n\n###### Small\n")
        let body = MarkdownText.body
        let plain = attributes(view, of: "plain words")[.font] as? NSFont
        #expect(plain == body)
        #expect(plain?.fontDescriptor.symbolicTraits.contains(.monoSpace) == false)
        let big = attributes(view, of: "Big")[.font] as? NSFont
        #expect((big?.pointSize ?? 0) > body.pointSize)
        #expect(big?.fontDescriptor.symbolicTraits.contains(.bold) == true)
        let small = attributes(view, of: "Small")[.font] as? NSFont
        #expect(small?.fontDescriptor.symbolicTraits.contains(.bold) == true)
        #expect((big?.pointSize ?? 0) > (small?.pointSize ?? 0))
    }

    @Test func markersStayInTheTextAndAreDimmed() {
        let (view, _) = makeView("## Head\n**bold**\n")
        #expect(attributes(view, of: "##")[.foregroundColor] as? NSColor == .secondaryLabelColor)
        #expect(attributes(view, of: "Head")[.foregroundColor] as? NSColor == .labelColor)
        let marker = attributes(view, of: "**")
        #expect(marker[.foregroundColor] as? NSColor == .secondaryLabelColor)
        let bold = attributes(view, of: "bold")[.font] as? NSFont
        #expect(bold?.fontDescriptor.symbolicTraits.contains(.bold) == true)
    }

    @Test func codeIsMonospacedAndLinksLookLikeLinks() {
        let (view, _) = makeView("`code` and [text](Backups.md)\n```\nfenced\n```\n")
        let code = attributes(view, of: "code")[.font] as? NSFont
        #expect(code?.fontDescriptor.symbolicTraits.contains(.monoSpace) == true)
        #expect((attributes(view, of: "fenced")[.font] as? NSFont)?.fontDescriptor.symbolicTraits.contains(.monoSpace) == true)
        let link = attributes(view, of: "text")
        #expect(link[.foregroundColor] as? NSColor == .linkColor)
        #expect(link[.underlineStyle] != nil)
        // Styling never makes a clickable link: a plain click only places the caret.
        #expect(link[.link] == nil)
    }

    @Test func obsidianSyntaxLooksLikePlainText() {
        let text = "==highlight== %% comment %% [[Note|alias]] ![[embed]] text ^block\n"
        let (view, _) = makeView(text)
        let plain = view.textStorage!.attributes(at: 0, effectiveRange: nil)
        let whole = NSRange(location: 0, length: (text as NSString).length - 1)
        var runs = 0
        view.textStorage!.enumerateAttributes(in: whole) { attributes, _, _ in
            runs += 1
            #expect(attributes[.font] as? NSFont == plain[.font] as? NSFont)
            #expect(attributes[.foregroundColor] as? NSColor == .labelColor)
            #expect(attributes[.underlineStyle] == nil)
            #expect(attributes[.backgroundColor] == nil)
            #expect(attributes[NoteStyler.checkbox] == nil)
        }
        #expect(runs == 1)
        // `[[x]]` in a list item is no checklist box either.
        let (list, _) = makeView("- [[x]]\n")
        #expect(list.tickCheckbox(at: 2) == false)
        #expect(list.string == "- [[x]]\n")
    }

    /// A dead key or input method marks text while it composes. The styler
    /// leaves it alone, then styles the paragraph when it ends.
    @Test func aCompositionIsStyledWhenItEnds() {
        let (view, window) = makeView("# Title\n")
        window.makeFirstResponder(view)
        view.setSelectedRange(NSRange(location: 7, length: 0))
        view.setMarkedText("´", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: 7, length: 0))
        #expect(view.hasMarkedText())
        view.insertText("é", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(!view.hasMarkedText())
        #expect(view.string == "# Titleé\n")
        let font = view.textStorage?.attribute(.font, at: 7, effectiveRange: nil) as? NSFont
        #expect(font == attributes(view, of: "Title")[.font] as? NSFont)
        #expect(font?.pointSize ?? 0 > MarkdownText.body.pointSize)
    }

    // MARK: Checklist boxes

    @Test func aTickIsOneUndoableChangeToTheText() {
        let original = "- [ ] one\n- [x] two\n"
        let (view, window) = makeView(original)
        window.makeFirstResponder(view)
        guard let undo = view.undoManager else {
            Issue.record("the editor has no undo manager")
            return
        }
        undo.removeAllActions()
        #expect(view.tickCheckbox(at: 3))
        #expect(view.string == "- [x] one\n- [x] two\n")
        #expect((attributes(view, of: "[x]")[NoteStyler.checkbox] as? Bool) == true)
        undo.undo()
        #expect(Array(view.string.utf8) == Array(original.utf8))
        #expect(!undo.canUndo)
        // Unticking is one change as well.
        #expect(view.tickCheckbox(at: 14))
        #expect(view.string == "- [ ] one\n- [ ] two\n")
        undo.undo()
        #expect(Array(view.string.utf8) == Array(original.utf8))
    }

    /// A tick after typing is its own step of Undo: undoing it leaves what was typed.
    @Test func aTickAfterTypingIsNotMergedIntoTheTyping() {
        let (view, window) = makeView("- [ ] one\n")
        window.makeFirstResponder(view)
        guard let undo = view.undoManager else {
            Issue.record("the editor has no undo manager")
            return
        }
        undo.removeAllActions()
        // Each event of a person is a group of its own; a test has no run loop to make them.
        undo.groupsByEvent = false
        view.setSelectedRange(NSRange(location: (view.string as NSString).length, length: 0))
        undo.beginUndoGrouping()
        view.insertText("abc", replacementRange: NSRange(location: NSNotFound, length: 0))
        undo.endUndoGrouping()
        undo.beginUndoGrouping()
        #expect(view.tickCheckbox(at: 3))
        undo.endUndoGrouping()
        #expect(view.string == "- [x] one\nabc")
        undo.undo()
        #expect(view.string == "- [ ] one\nabc")
    }

    @Test func aNewLineAfterAHeadingIsTypedInTheBodyFont() {
        let (view, window) = makeView("# Title")
        window.makeFirstResponder(view)
        view.setSelectedRange(NSRange(location: 7, length: 0))
        view.insertText("\n", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(view.typingAttributes[.font] as? NSFont == MarkdownText.body)
        let font = view.textStorage?.attribute(.font, at: 7, effectiveRange: nil) as? NSFont
        #expect(font == MarkdownText.body)
    }

    /// Typing in a paragraph moves nothing above it, and typing markers in
    /// body text does not change the height of its line (layout stability).
    @Test func typingMarkersDoesNotMoveTheLinesAroundIt() {
        let (view, window) = makeView("# Title\n\nfirst paragraph\n\nsecond paragraph\n\nlast\n")
        window.makeFirstResponder(view)
        func top(_ fragment: String) -> CGFloat {
            let range = (view.string as NSString).range(of: fragment)
            return view.firstRect(forCharacterRange: NSRange(location: range.location, length: 1), actualRange: nil).origin.y
        }
        let titleTop = top("# Title")
        let lastTop = top("last")
        let location = (view.string as NSString).range(of: "second paragraph").upperBound
        view.setSelectedRange(NSRange(location: location, length: 0))
        for character in " **bold** and *it* and ~~x~~" {
            view.insertText(String(character), replacementRange: NSRange(location: NSNotFound, length: 0))
            #expect(abs(top("# Title") - titleTop) <= 2)
            #expect(abs(top("last") - lastTop) <= 2)
        }
    }

    @Test func aTickOnlyChangesTheBox() {
        let (view, _) = makeView("- [ ] **one** [a](b.md)\n")
        #expect(view.tickCheckbox(at: 2))
        #expect(view.string == "- [x] **one** [a](b.md)\n")
        // Not on text, and not in a note that cannot be edited.
        #expect(!view.tickCheckbox(at: 8))
        view.isEditable = false
        #expect(!view.tickCheckbox(at: 3))
        #expect(view.string == "- [x] **one** [a](b.md)\n")
    }

    // MARK: Fences and cost

    @Test func aFenceRestylesTheLinesBelowItAndTakingItAwayRestoresThem() {
        let (view, _) = makeView("intro\n\n# after\n**bold**\n")
        let before = view.textStorage!.copy() as! NSAttributedString
        let open = NSRange(location: 0, length: 0)
        if view.shouldChangeText(in: open, replacementString: "```\n") {
            view.replaceCharacters(in: open, with: "```\n")
            view.didChangeText()
        }
        #expect((attributes(view, of: "**bold**")[.font] as? NSFont)?.fontDescriptor.symbolicTraits.contains(.monoSpace) == true)
        let remove = NSRange(location: 0, length: 4)
        if view.shouldChangeText(in: remove, replacementString: "") {
            view.replaceCharacters(in: remove, with: "")
            view.didChangeText()
        }
        #expect(view.textStorage!.isEqual(to: before))
    }

    @Test func aKeystrokeRestylesTheParagraphItTouches() {
        let lines = (0 ..< 3_000).map { $0 % 7 == 0 ? "## Heading \($0)" : $0 % 5 == 0 ? "- [ ] item \($0) **bold**" : "Some text \($0) with `code` and [a](b.md)" }
        let (view, _) = makeView(lines.joined(separator: "\n") + "\n")
        let styler = view.styler!
        let all = styler.paragraphsStyled
        #expect(all >= 3_000)

        let middle = (view.string as NSString).range(of: "Some text 1501").location
        let typed = NSRange(location: middle, length: 0)
        if view.shouldChangeText(in: typed, replacementString: "x") {
            view.replaceCharacters(in: typed, with: "x")
            view.didChangeText()
        }
        #expect(styler.paragraphsStyled - all == 1)

        // A line break makes two paragraphs from one.
        let before = styler.paragraphsStyled
        let split = NSRange(location: middle + 4, length: 0)
        if view.shouldChangeText(in: split, replacementString: "\n") {
            view.replaceCharacters(in: split, with: "\n")
            view.didChangeText()
        }
        #expect(styler.paragraphsStyled - before == 2)
    }

    @Test func aLargeNoteIsStyledOnceAndMeasured() {
        let lines = (0 ..< 25_000).map { "Line \($0): some **bold** words, `code`, and [a link](Backups.md) to follow." }
        let text = lines.joined(separator: "\n") + "\n"
        let started = Date()
        let (view, _) = makeView(text)
        let ms = Int(Date().timeIntervalSince(started) * 1000)
        let again = Date()
        view.styler!.restyleAll()
        let msAgain = Int(Date().timeIntervalSince(again) * 1000)
        print("note styling: \(text.utf8.count / 1024) KiB, \(view.styler!.paragraphsStyled) paragraphs, \(ms) ms, again \(msAgain) ms")
        #expect(utf8(view) == Array(text.utf8))
    }

    @Test func heightsOfPlainLinesDoNotChangeWhenAnotherLineIsStyled() {
        let (view, _) = makeView("plain one\nplain two\n")
        let font = attributes(view, of: "plain two")[.font] as? NSFont
        let range = NSRange(location: 0, length: 0)
        if view.shouldChangeText(in: range, replacementString: "# ") {
            view.replaceCharacters(in: range, with: "# ")
            view.didChangeText()
        }
        #expect(attributes(view, of: "plain two")[.font] as? NSFont == font)
    }
}

// MARK: - In the note's tab

// In the serialized suite of the note editing tests: they open workspaces in
// the shared workspace store, which the tests of the main window read.
extension NoteEditingTests {
    private func openStyled(followed: @escaping (NoteLink) -> Void = { _ in }) async throws -> (URL, LoadedWorkspace, DocumentTabController) {
        NoteEditingTests.useTestDrafts()
        let example = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("fixtures/example-workspace")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("leyline-test-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: example, to: dir)
        guard case let .success(workspace) = await WorkspaceStore.shared.open(dir),
              let document = workspace.core.document(path: Self.note)
        else { throw CocoaError(.fileReadUnknown) }
        var actions = ViewActions()
        actions.followLink = { link, _, _ in followed(link) }
        let tab = DocumentTabController(document: document, workspaceID: workspace.id, actions: actions)
        _ = tab.view
        return (dir, workspace, tab)
    }

    private func closeStyled(_ dir: URL, _ workspace: LoadedWorkspace) {
        Alerts.answer = nil
        WorkspaceStore.shared.close(workspace.id)
        try? FileManager.default.removeItem(at: dir)
    }

    /// Opening a note for editing styles it, and the text is what the file
    /// holds: nothing to save until the person types.
    @Test func editingStartsStyledAndNotDirty() async throws {
        let (dir, workspace, tab) = try await openStyled()
        defer { closeStyled(dir, workspace) }
        let onDisk = try Data(contentsOf: dir.appendingPathComponent(Self.note))
        tab.beginEditing()
        let editor = try #require(tab.editor)
        #expect(!tab.isDirty)
        #expect(Array(editor.string.utf8) == Array(onDisk))
        let heading = (editor.string as NSString).range(of: "Backups")
        let font = editor.textStorage?.attribute(.font, at: heading.location, effectiveRange: nil) as? NSFont
        #expect(font?.fontDescriptor.symbolicTraits.contains(.monoSpace) == false)
        #expect((font?.pointSize ?? 0) > MarkdownText.body.pointSize)
        // The editor's text is plain: copying gives no rich text.
        #expect(!editor.isRichText)
    }

    @Test func aDraftThatIsRecoveredIsStyledToo() async throws {
        let (dir, workspace, tab) = try await openStyled()
        defer { closeStyled(dir, workspace) }
        let draft = NoteDraft(note: Self.note, baseVersion: tab.document.version, saved: 1, text: "## Recovered\n- [ ] box\n")
        #expect(tab.recover(draft))
        let editor = try #require(tab.editor)
        #expect(editor.string == "## Recovered\n- [ ] box\n")
        let box = (editor.string as NSString).range(of: "[ ]")
        #expect((editor.textStorage?.attribute(NoteStyler.checkbox, at: box.location, effectiveRange: nil) as? Bool) == false)
        let head = (editor.string as NSString).range(of: "Recovered")
        let font = editor.textStorage?.attribute(.font, at: head.location, effectiveRange: nil) as? NSFont
        #expect((font?.pointSize ?? 0) > MarkdownText.body.pointSize)
    }

    /// Command-click goes through the core's reading of the text as it is in
    /// the editor, so a link typed a moment ago works, and the click opens an
    /// object or a note through the usual link code, never as a URL.
    @Test func commandClickFollowsALinkInTheTypedText() async throws {
        var followed: [NoteLink] = []
        let (dir, workspace, tab) = try await openStyled { followed.append($0) }
        defer { closeStyled(dir, workspace) }
        tab.beginEditing()
        let editor = try #require(tab.editor)
        tab.debugSetText("Go to [the NAS](../resources/nas01.yml#id=eeeeeeee-0000-4000-8000-000000000024) or [router](router01.md).\n[bad](file:///etc/passwd)\n", append: false)
        let text = editor.string as NSString
        let nas = text.range(of: "the NAS").location
        #expect(tab.followLink(inEditorAt: nas + 2, point: .zero))
        #expect(followed.count == 1)
        if case let .object(_, id, _) = followed.first?.target { #expect(id == "eeeeeeee-0000-4000-8000-000000000024") } else { Issue.record("not an object link: \(String(describing: followed.first))") }
        let router = text.range(of: "router").location
        #expect(tab.followLink(inEditorAt: router + 1, point: .zero))
        #expect(followed.count == 2)
        // Text that is not a link, and a link that Leyline does not open.
        #expect(!tab.followLink(inEditorAt: 0, point: .zero))
        #expect(!tab.followLink(inEditorAt: text.range(of: "bad").location, point: .zero))
        #expect(followed.count == 2)
        // Nothing was written by clicking.
        #expect(tab.isDirty)
        let onDisk = try String(contentsOf: dir.appendingPathComponent(Self.note), encoding: .utf8)
        #expect(!onDisk.contains("Go to [the NAS]"))
    }

    /// The tracker's "done when": a note with the bytes that Markdown makes
    /// difficult opens for editing as the file is, and after a tick, typing and
    /// Save the file is the old bytes with only those changes.
    @Test func aStyledNoteSavesExactlyTheBytesThatWereTyped() async throws {
        NoteEditingTests.useTestDrafts()
        let example = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("fixtures/example-workspace")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("leyline-test-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: example, to: dir)
        let original = "# Zażółć gęślą\r\n\r\n- [ ] one\r\n- [x] two   \r\n\tTabbed **bold** and an **unclosed\r\nNFD: a\u{0328} o\u{0301} \u{1F600} `x` \\*escaped\\*\r\n```swift\r\n# not a heading\r\n```\r\n~~~\r\n- [ ] not a box\r\n~~~\r\n==mark== %% comment %% [[Wiki|alias]] ^block\r\nnotes: [a](router01.md) <https://example.com> [c](ssh://host)\r\n"
        let path = dir.appendingPathComponent(Self.note)
        try Data(original.utf8).write(to: path)
        guard case let .success(workspace) = await WorkspaceStore.shared.open(dir),
              let document = workspace.core.document(path: Self.note)
        else { throw CocoaError(.fileReadUnknown) }
        defer { closeStyled(dir, workspace) }
        let tab = DocumentTabController(document: document, workspaceID: workspace.id, actions: ViewActions())
        _ = tab.view
        tab.beginEditing()
        let editor = try #require(tab.editor)
        #expect(!tab.isDirty)
        #expect(Array(editor.string.utf8) == Array(original.utf8))

        let box = (editor.string as NSString).range(of: "[ ] one").location
        #expect(editor.tickCheckbox(at: box + 1))
        #expect(editor.tickCheckbox(at: box + 1))
        #expect(Array(editor.string.utf8) == Array(original.utf8))
        #expect(!tab.isDirty)
        // The box in a fence is not a box.
        #expect(!editor.tickCheckbox(at: (editor.string as NSString).range(of: "[ ] not a box").location + 1))

        tab.debugSetText("tail **x**\r\n", append: true)
        #expect(await tab.save() == .saved)
        let saved = try Data(contentsOf: path)
        #expect(Array(saved) == Array((original + "tail **x**\r\n").utf8))
    }

    @Test func editingStaysOnTextKit2AfterStylingAndClicks() async throws {
        let (dir, workspace, tab) = try await openStyled()
        defer { closeStyled(dir, workspace) }
        tab.beginEditing()
        let editor = try #require(tab.editor)
        tab.debugSetText("- [ ] a\n", append: true)
        _ = tab.followLink(inEditorAt: 1, point: .zero)
        #expect(editor.textLayoutManager != nil)
    }
}
