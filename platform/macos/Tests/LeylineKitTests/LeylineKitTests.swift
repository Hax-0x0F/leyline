import Foundation
import LeylineFFI
import Testing

@testable import LeylineKit

// MARK: - Safe text

@Suite struct SafeTextTests {
    @Test func reorderingAndControlCharactersBecomeVisible() {
        #expect(SafeText.line("evil\u{202E}txt.exe") == "evil\u{FFFD}txt.exe")
        #expect(SafeText.line("a\u{2066}b\u{2069}") == "a\u{FFFD}b\u{FFFD}")
        #expect(SafeText.line("bell\u{07}") == "bell\u{FFFD}")
        #expect(SafeText.line("c1\u{9B}") == "c1\u{FFFD}")
        #expect(SafeText.line("two\nlines\tand tab") == "two lines and tab")
        #expect(SafeText.line("zażółć 漢字 😀") == "zażółć 漢字 😀")
    }

    @Test func blocksKeepLines() {
        #expect(SafeText.block("a\r\nb\rc\td") == "a\nb\nc\td")
        #expect(SafeText.block("x\u{202D}y\n") == "x\u{FFFD}y\n")
    }

    @Test func onlyWebAndMailLinksOpen() {
        #expect(SafeText.mayOpen(URL(string: "https://docs.example.com/")!))
        #expect(SafeText.mayOpen(URL(string: "HTTP://example.com")!))
        #expect(SafeText.mayOpen(URL(string: "mailto:ops@example.com")!))
        #expect(!SafeText.mayOpen(URL(string: "file:///etc/passwd")!))
        #expect(!SafeText.mayOpen(URL(string: "ssh://router01.example.com")!))
        #expect(!SafeText.mayOpen(URL(string: "x-leyline://open")!))
        #expect(!SafeText.mayOpen(URL(string: "relative/path")!))
    }
}

// MARK: - Markdown

@Suite struct MarkdownTests {
    @Test func headingsParagraphsAndRules() {
        let blocks = Markdown.parse("# Title #\n\nOne\nline.  \nNext\n\n---\n\nSetext\n===\n## \n#nothing")
        #expect(blocks == [
            .heading(level: 1, text: "Title"),
            .paragraph("One line.\nNext"),
            .rule,
            .heading(level: 1, text: "Setext"),
            .heading(level: 2, text: ""),
            .paragraph("#nothing"),
        ])
    }

    @Test func fencedCodeKeepsItsText() {
        let blocks = Markdown.parse("```text\n# not a heading\n  indented\n```\n~~~\nopen to the end")
        #expect(blocks == [
            .code(language: "text", text: "# not a heading\n  indented"),
            .code(language: nil, text: "open to the end"),
        ])
    }

    @Test func indentedCode() {
        #expect(Markdown.parse("    code\n      more\n\ntext") == [
            .code(language: nil, text: "code\n  more"),
            .paragraph("text"),
        ])
    }

    @Test func listsWithCodeInsideItems() {
        let text = """
        1. Export it:

           ```text
           /export file=before
           ```

        2. Install it.
        3. Done
           lazily continued.
        """
        let blocks = Markdown.parse(text)
        #expect(blocks == [
            .list(ordered: true, start: 1, items: [
                MarkdownListItem(blocks: [.paragraph("Export it:"), .code(language: "text", text: "/export file=before")]),
                MarkdownListItem(blocks: [.paragraph("Install it.")]),
                MarkdownListItem(blocks: [.paragraph("Done lazily continued.")]),
            ]),
        ])
    }

    @Test func checkboxesAndNestedLists() {
        let blocks = Markdown.parse("- [ ] Read\n- [x] Check\n  - nested\n* other list")
        #expect(blocks == [
            .list(ordered: false, start: 1, items: [
                MarkdownListItem(checked: false, blocks: [.paragraph("Read")]),
                MarkdownListItem(checked: true, blocks: [
                    .paragraph("Check"),
                    .list(ordered: false, start: 1, items: [MarkdownListItem(blocks: [.paragraph("nested")])]),
                ]),
            ]),
            .list(ordered: false, start: 1, items: [MarkdownListItem(blocks: [.paragraph("other list")])]),
        ])
    }

    @Test func quotesAndTables() {
        let blocks = Markdown.parse("> quoted\n> more\n\n| What | Where |\n|---|:--|\n| a \\| b | x |\n| short |")
        #expect(blocks == [
            .quote([.paragraph("quoted more")]),
            .table(header: ["What", "Where"], rows: [["a | b", "x"], ["short", ""]]),
        ])
    }

    @Test func aListEndsAtARule() {
        #expect(Markdown.parse("- a\n***\n") == [
            .list(ordered: false, start: 1, items: [MarkdownListItem(blocks: [.paragraph("a")])]),
            .rule,
        ])
    }

    @Test func deepNestingStops() {
        let deep = String(repeating: ">", count: 100) + " x"
        let blocks = Markdown.parse(deep)
        #expect(!blocks.isEmpty)
    }

    @Test func reorderingCharactersAreReplaced() {
        #expect(Markdown.parse("a\u{202E}b") == [.paragraph("a\u{FFFD}b")])
    }

    @Test func outlineListsHeadings() {
        let outline = Markdown.outline(Markdown.parse("# A\ntext\n## B"))
        #expect(outline.map(\.text) == ["A", "B"])
        #expect(outline.map(\.level) == [1, 2])
    }
}

// MARK: - With the example workspace

/// The bundled example, opened through the Rust core.
func openExample() throws -> OpenWorkspace {
    let here = URL(fileURLWithPath: #filePath)
    let example = here.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("fixtures/example-workspace")
    return try openWorkspace(path: example.path, limits: defaultLimits())
}

@Suite struct ExampleTests {
    @Test func theCoreOpensTheExample() throws {
        let workspace = try openExample()
        #expect(workspace.info().name == "Example workspace")
        #expect(workspace.report().summary.passed)
        #expect(workspace.tree().spaces.map(\.name) == ["Example office", "Home lab"])
    }

    @Test func openErrorsAreTyped() {
        #expect(throws: OpenError.self) {
            _ = try openWorkspace(path: "/nonexistent/leyline-test", limits: defaultLimits())
        }
    }

    @Test func filterKeepsMatchingResourcesAndTheirParents() throws {
        let tree = try openExample().tree()
        let byAddress = TreeFilter.apply("192.0.2.40", to: tree)
        #expect(byAddress.spaces.map(\.folder) == ["lab"])
        #expect(byAddress.spaces[0].locations.map(\.name) == ["Desk"])
        #expect(byAddress.spaces[0].locations[0].resources.map(\.name) == ["nas01"])
        #expect(byAddress.spaces[0].resources.isEmpty)

        let byLocation = TreeFilter.apply("rack", to: tree)
        #expect(byLocation.spaces[0].locations[0].resources.count == 3)

        let bySpace = TreeFilter.apply("HOME LAB", to: tree)
        #expect(bySpace.spaces.first?.locations.count == 2)

        #expect(TreeFilter.apply("  ", to: tree) == tree)
        #expect(TreeFilter.apply("no such thing", to: tree).spaces.isEmpty)
        #expect(TreeFilter.apply("linux", to: tree).sharedProcedures.map(\.title) == ["Restart a Linux service"])
    }

    @Test func paletteListsANameFirstAndEachTargetOnce() throws {
        let workspace = try openExample()
        let outcome = workspace.search(query: "router01", limit: 500)
        let items = PaletteRanking.rank(outcome.hits, query: "router01")
        #expect(items.first?.target == .resource(file: "spaces/lab/resources/router01.yml"))
        #expect(items.first?.hit.field == "name")
        let targets = items.map(\.target)
        #expect(Set(targets).count == targets.count)
        #expect(targets.contains(.document(path: "spaces/lab/notes/router01.md")))
    }

    @Test func paletteMatchesEveryWord() throws {
        let workspace = try openExample()
        let query = "check vpn"
        #expect(PaletteRanking.searchTerm(query) == "check vpn")
        let items = PaletteRanking.rank(workspace.search(query: PaletteRanking.searchTerm(query), limit: 500).hits, query: query)
        #expect(items.first?.target == .document(path: "procedures/check-vpn-tunnel.md"))
        #expect(PaletteRanking.searchTerm("  router01 ") == "router01")
        // Too many different words are told apart from no match.
        let many = (0...Int(maxSearchWords())).map { "w\($0)" }.joined(separator: " ")
        let refused = workspace.search(query: PaletteRanking.searchTerm(many), limit: 10)
        #expect(refused.tooManyWords && refused.hits.isEmpty)
        #expect(!workspace.search(query: "check vpn", limit: 10).tooManyWords)
    }

    @Test func palettePrefersAPrefixOverText() throws {
        let workspace = try openExample()
        let items = PaletteRanking.rank(workspace.search(query: "back", limit: 500).hits, query: "back")
        // "backups" note text and the "backup" user name both match; the note
        // titled "Backups" is text, so a name match ranks first.
        #expect(items.first?.hit.field != "text")
    }
}

// MARK: - Review fixes

@Suite struct InlineTests {
    @Test func characterReferencesAreMadeSafeAfterDecoding() {
        for reference in ["&#x202E;", "&#8238;", "&#x2066;", "&#x2028;", "&#x200B;"] {
            let text = Inline.plain(Inline.runs("abc \(reference)fdp.exe"))
            #expect(!text.unicodeScalars.contains { [0x202E, 0x2066, 0x2028, 0x200B].contains($0.value) }, "\(reference)")
        }
        #expect(Inline.plain(Inline.runs("a &#x202E;b")) == "a \u{FFFD}b")
    }

    @Test func linksThatLeylineNeverOpensAreNotLinks() {
        let runs = Inline.runs("<file:///etc/hosts> [x](ssh://h.example.com) [ok](https://example.com/)")
        #expect(runs.compactMap(\.link) == [URL(string: "https://example.com/")!])
        #expect(runs.compactMap(\.blockedLink).count == 2)
    }

    @Test func aLinkThatShowsAnotherAddressShowsItsDestination() {
        let spoof = Inline.runs("[https://example.com/docs](https://attacker.example.net/)")
        #expect(spoof.contains { $0.showsDestination })
        #expect(Inline.plain(spoof) == "https://example.com/docs (https://attacker.example.net/)")
        let domain = Inline.runs("[example.com](https://example.net/)")
        #expect(domain.contains { $0.showsDestination })
        // Ordinary links, autolinks and the same address are not marked.
        for honest in ["[the docs](https://example.com/)", "<https://example.com/>", "[https://example.com](https://example.com/)",
                       "[www.example.com](https://example.com)", "[ops@example.com](mailto:ops@example.com)"] {
            #expect(!Inline.runs(honest).contains { $0.showsDestination }, "\(honest)")
        }
    }

    @Test func emphasisAndCodeAreKept() {
        let runs = Inline.runs("**bold** *it* `code`")
        #expect(runs.contains { $0.strong && $0.text == "bold" })
        #expect(runs.contains { $0.emphasis && $0.text == "it" })
        #expect(runs.contains { $0.code && $0.text == "code" })
    }
}

@Suite struct MoreSafeTextTests {
    @Test func separatorsBreakLinesAndInvisibleCharactersShow() {
        #expect(SafeText.line("a\u{2028}b\u{2029}c") == "a b c")
        #expect(SafeText.block("a\u{2028}b") == "a\nb")
        for hidden: UInt32 in [0x200B, 0x2060, 0xFEFF, 0xE0001, 0xE007F, 0x061C] {
            let s = "x" + String(Character(Unicode.Scalar(hidden)!)) + "y"
            #expect(SafeText.line(s) == "x\u{FFFD}y", "\(String(hidden, radix: 16))")
        }
        // Joiners that emoji and some scripts need are kept.
        #expect(SafeText.line("👩\u{200D}💻") == "👩\u{200D}💻")
        #expect(SafeText.line("a\u{200C}b") == "a\u{200C}b")
    }
}

@Suite struct LimitTests {
    @Test func blocksAreCountedAtEveryDepth() {
        let list = (1...10).map { "- item \($0)" }.joined(separator: "\n")
        let limited = Markdown.parse("# A\n\n" + list, maxBlocks: 5)
        #expect(limited.truncated)
        guard case let .list(_, _, items)? = limited.blocks.last else { Issue.record("no list"); return }
        #expect(items.count < 5)
        let whole = Markdown.parse("# A\n\ntext", maxBlocks: 5)
        #expect(!whole.truncated)
        #expect(whole.blocks.count == 2)
    }

    @Test func aNoteAtTheSizeLimitParsesQuickly() {
        let markdown = String(repeating: "A short paragraph of text.\n\n", count: 38_000)
        let start = Date()
        let limited = Markdown.parse(markdown, maxBlocks: 5_000)
        #expect(Date().timeIntervalSince(start) < 3)
        #expect(limited.truncated)
        #expect(limited.blocks.count == 5_000)
    }
}

@Suite struct PolishSearchTests {
    @Test func aWordWithDiacriticsIsSentAsTyped() throws {
        #expect(PaletteRanking.searchTerm("zażółć jaźń") == "zażółć jaźń")
        #expect(PaletteRanking.searchTerm("  router01  ") == "router01")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("leyline-pl-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("spaces/a/notes"), withIntermediateDirectories: true)
        try "schema: leyline/v0\nkind: workspace\nid: eeeeeeee-0000-4000-8000-0000000000f1\nname: PL\n"
            .write(to: dir.appendingPathComponent("leyline.yml"), atomically: true, encoding: .utf8)
        try "schema: leyline/v0\nkind: space\nid: eeeeeeee-0000-4000-8000-0000000000f2\nname: A\n"
            .write(to: dir.appendingPathComponent("spaces/a/space.yml"), atomically: true, encoding: .utf8)
        try "# Notatka\n\nZażółć gęślą jaźń.\n"
            .write(to: dir.appendingPathComponent("spaces/a/notes/pl.md"), atomically: true, encoding: .utf8)
        let workspace = try openWorkspace(path: dir.path, limits: defaultLimits())
        let query = "zażółć jaźń"
        let items = PaletteRanking.rank(workspace.search(query: PaletteRanking.searchTerm(query), limit: 100).hits, query: query)
        #expect(items.first?.target == .document(path: "spaces/a/notes/pl.md"))
    }
}

@Suite struct WideTableTests {
    /// The reviewer's note: one table with 100,000 columns (about 890 KB).
    static let wide: String = {
        let n = 100_000
        let header = "|" + (0..<n).map { "c\($0)" }.joined(separator: "|") + "|"
        let delimiter = "|" + String(repeating: "-|", count: n)
        let row = "|" + String(repeating: "x|", count: n)
        return "# Wide\n\n\(header)\n\(delimiter)\n\(row)\n"
    }()

    @Test func columnsAreCappedAndCellsCount() {
        #expect(Self.wide.utf8.count > 800_000)
        let start = Date()
        let limited = Markdown.parse(Self.wide, maxBlocks: 5_000)
        #expect(Date().timeIntervalSince(start) < 5)
        #expect(limited.columnsCut)
        guard case let .table(header, rows)? = limited.blocks.last else { Issue.record("no table"); return }
        #expect(header.count == Markdown.maxColumns)
        #expect(rows.allSatisfy { $0.count == Markdown.maxColumns })
    }

    @Test func cellsCountAgainstTheBudget() {
        let row = "|" + String(repeating: "x|", count: 10)
        let table = "|" + String(repeating: "h|", count: 10) + "\n|" + String(repeating: "-|", count: 10) + "\n"
            + Array(repeating: row, count: 100).joined(separator: "\n")
        let limited = Markdown.parse(table, maxBlocks: 50)
        guard case let .table(_, rows)? = limited.blocks.first else { Issue.record("no table"); return }
        // 1 part for the table, 10 for the header, 10 for each row.
        #expect(rows.count == 3)
        #expect(limited.truncated)
        #expect(!limited.columnsCut)
    }
}
