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
        #expect(PaletteRanking.searchTerm(query) == "check")
        let items = PaletteRanking.rank(workspace.search(query: PaletteRanking.searchTerm(query), limit: 500).hits, query: query)
        #expect(items.first?.target == .document(path: "procedures/check-vpn-tunnel.md"))
        #expect(items.allSatisfy { TreeFilter.fold(($0.hit.name ?? "") + $0.hit.text).contains("vpn") })
        #expect(PaletteRanking.searchTerm("router01") == "router01")
    }

    @Test func palettePrefersAPrefixOverText() throws {
        let workspace = try openExample()
        let items = PaletteRanking.rank(workspace.search(query: "back", limit: 500).hits, query: "back")
        // "backups" note text and the "backup" user name both match; the note
        // titled "Backups" is text, so a name match ranks first.
        #expect(items.first?.hit.field != "text")
    }
}
