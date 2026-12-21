import Foundation
import Testing
@testable import LeylineKit

// What the note editor styles in a line of Markdown (issue #95). The
// scanner gives ranges and roles, never text, so what the person typed is
// not changed by it. These tests read the part of the line that each range
// covers.

private struct Piece: Equatable, CustomStringConvertible {
    let text: String
    let role: NoteStyleRole
    var description: String { "\(role):\(text)" }
}

private func scan(_ line: String, fence: NoteFence? = nil) -> (pieces: [Piece], fence: NoteFence?) {
    let units = Array(line.utf16)
    let result = NoteStyle.scan(units, fence: fence)
    let pieces = result.spans.map { span in
        Piece(text: (line as NSString).substring(with: span.range), role: span.role)
    }
    return (pieces, result.fence)
}

private func roles(_ line: String) -> [Piece] { scan(line).pieces }

@Suite struct NoteStyleTests {
    @Test func aHeadingHasItsMarkerDimmed() {
        let pieces = roles("## Backups")
        #expect(pieces.contains(Piece(text: "## Backups", role: .heading(level: 2))))
        #expect(pieces.contains(Piece(text: "## ", role: .marker)))
    }

    @Test func sevenHashesAndHashesWithoutASpaceAreNotHeadings() {
        #expect(roles("####### x").isEmpty)
        #expect(roles("#tag").isEmpty)
        #expect(roles("    # four spaces").isEmpty)
    }

    @Test func emphasisCodeAndStrikethroughKeepTheirMarkers() {
        let pieces = roles("a **bold**, *it*, `code` and ~~gone~~")
        #expect(pieces.contains(Piece(text: "bold", role: .strong)))
        #expect(pieces.contains(Piece(text: "it", role: .emphasis)))
        #expect(pieces.contains(Piece(text: "code", role: .code)))
        #expect(pieces.contains(Piece(text: "gone", role: .strikethrough)))
        #expect(pieces.filter { $0.role == .marker }.map(\.text) == ["**", "**", "*", "*", "`", "`", "~~", "~~"])
    }

    @Test func tripleMarkersAreBoldAndItalic() {
        let pieces = roles("***both***")
        #expect(pieces.contains(Piece(text: "both", role: .strong)))
        #expect(pieces.contains(Piece(text: "both", role: .emphasis)))
    }

    @Test func emphasisThatIsNotClosedIsNotStyledYet() {
        #expect(roles("an **unclosed bold").isEmpty)
        #expect(roles("2 * 3 * 4").isEmpty)
        #expect(roles("snake_case_name").isEmpty)
        #expect(roles("a \\*escaped\\* star").isEmpty)
    }

    @Test func markersInsideCodeAreNotEmphasis() {
        let pieces = roles("`a **b** c`")
        #expect(pieces.map(\.role).contains(.strong) == false)
        #expect(pieces.contains(Piece(text: "a **b** c", role: .code)))
    }

    @Test func emphasisNests() {
        let pieces = roles("**bold *and* more**")
        #expect(pieces.contains(Piece(text: "bold *and* more", role: .strong)))
        #expect(pieces.contains(Piece(text: "and", role: .emphasis)))
    }

    @Test func aChecklistBoxIsThreeCharactersAndTellsIfItIsTicked() {
        #expect(roles("- [ ] open").contains(Piece(text: "[ ]", role: .checkbox(checked: false))))
        #expect(roles("- [x] done").contains(Piece(text: "[x]", role: .checkbox(checked: true))))
        #expect(roles("  * [X] nested").contains(Piece(text: "[X]", role: .checkbox(checked: true))))
        #expect(roles("1. [ ] numbered").contains(Piece(text: "[ ]", role: .checkbox(checked: false))))
        #expect(roles("- item").contains(Piece(text: "-", role: .marker)))
    }

    @Test func aBoxOutsideAListItemOrWithTextStuckToItIsNotACheckbox() {
        func hasBox(_ line: String) -> Bool {
            roles(line).contains { if case .checkbox = $0.role { true } else { false } }
        }
        #expect(!hasBox("[ ] not an item"))
        #expect(!hasBox("- [ ]stuck"))
        #expect(!hasBox("- [y] other"))
        #expect(!hasBox("-[ ] no space"))
        #expect(!hasBox("- [[wiki]] link"))
    }

    @Test func linksThatLeylineOrTheBrowserOpenAreStyled() {
        let id = "eeeeeeee-0000-4000-8000-000000000024"
        for destination in ["https://example.com/a", "../resources/nas01.yml#id=\(id)", "Backups%20old.md", "mailto:a@example.com"] {
            let pieces = roles("see [the link](\(destination)) now")
            #expect(pieces.contains(Piece(text: "the link", role: .link)), "\(destination)")
            #expect(pieces.contains(Piece(text: destination, role: .destination)), "\(destination)")
        }
    }

    @Test func linksThatNothingOpensAreNotStyled() {
        for destination in ["file:///etc/passwd", "ssh://host", "#heading", "//example.com/x", "notes.txt", "a.md?x=1", "../a.yml#section"] {
            let pieces = roles("[text](\(destination))")
            #expect(!pieces.contains { $0.role == .link }, "\(destination)")
        }
    }

    @Test func anImageIsNotStyledAsALink() {
        #expect(roles("![alt](https://example.com/a.png)").isEmpty)
        #expect(roles("\\![alt](https://example.com)").contains(Piece(text: "alt", role: .link)))
    }

    @Test func autolinksAreStyled() {
        #expect(roles("<https://example.com>").contains(Piece(text: "https://example.com", role: .link)))
        #expect(roles("<name@example.com>").contains(Piece(text: "name@example.com", role: .link)))
        #expect(roles("<b>").isEmpty)
    }

    @Test func linksInsideCodeAreNotLinks() {
        #expect(roles("`[a](https://example.com)`").map(\.role).contains(.link) == false)
    }

    @Test func aQuoteIsDimmedAndItsContentIsStillRead() {
        let pieces = roles("> a **b**")
        #expect(pieces.contains(Piece(text: "> ", role: .marker)))
        #expect(pieces.contains(Piece(text: "a **b**", role: .quote)))
        #expect(pieces.contains(Piece(text: "b", role: .strong)))
    }

    @Test func aRuleIsDimmed() {
        #expect(roles("---") == [Piece(text: "---", role: .marker)])
        #expect(roles("* * *") == [Piece(text: "* * *", role: .marker)])
    }

    @Test func fencedCodeCarriesFromLineToLine() {
        let open = scan("```swift")
        #expect(open.fence == NoteFence(tilde: false, length: 3))
        #expect(open.pieces.contains(Piece(text: "```", role: .marker)))
        let inside = scan("# not a heading **x**", fence: open.fence)
        #expect(inside.pieces == [Piece(text: "# not a heading **x**", role: .codeBlock)])
        #expect(inside.fence == open.fence)
        // A shorter fence of the other kind does not close it.
        #expect(scan("~~~", fence: open.fence).fence == open.fence)
        #expect(scan("``", fence: open.fence).fence == open.fence)
        #expect(scan("``` text", fence: open.fence).fence == open.fence)
        #expect(scan("````", fence: open.fence).fence == nil)
    }

    @Test func aTildeFenceAndABacktickLineWithBackticksInItsInfo() {
        #expect(scan("~~~").fence == NoteFence(tilde: true, length: 3))
        #expect(scan("``` a`b").fence == nil)
    }

    @Test func obsidianSyntaxHasNoStyle() {
        for line in ["==highlight==", "%% a comment %%", "[[A Note]]", "[[A Note|alias]]", "![[embed]]", "text ^block-id", "- [[wiki]]"] {
            #expect(roles(line).filter { $0.role != .marker }.isEmpty, "\(line)")
        }
        #expect(roles("==highlight==").isEmpty)
        #expect(roles("%% a comment %%").isEmpty)
        #expect(roles("[[A Note]]").isEmpty)
        #expect(roles("[[A Note|alias]]").isEmpty)
        #expect(roles("text ^block-id").isEmpty)
    }

    @Test func rangesCountUTF16UnitsAfterEmojiAndAccents() {
        let pieces = roles("😀 zażółć **b**")
        #expect(pieces.contains(Piece(text: "b", role: .strong)))
    }

    @Test func aVeryLongLineIsOnlyReadForItsBlock() {
        let line = "# " + String(repeating: "*a ", count: NoteStyle.maxInlineLength)
        let pieces = roles(line)
        #expect(pieces.contains { if case .heading = $0.role { true } else { false } })
        #expect(!pieces.contains { $0.role == .strong || $0.role == .emphasis })
    }

    @Test func lineStatesNeverReadPastTheLine() {
        // A pathological line: many unmatched markers must not take long.
        let line = String(repeating: "*a ", count: 1_300)
        let result = NoteStyle.scan(Array(line.utf16))
        #expect(result.spans.allSatisfy { NSMaxRange($0.range) <= line.utf16.count })
    }
}
