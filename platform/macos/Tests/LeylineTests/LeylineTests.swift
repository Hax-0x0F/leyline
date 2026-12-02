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
}

@MainActor @Suite struct ReadingTextTests {
    /// The reading tab's text never contains a reordering character, even
    /// one written as a character reference.
    @Test func referencesCannotReorderTheText() throws {
        let markdown = "# Head &#x202E;ing\n\nSafe &#x202E;txt.exe and &#8238;x\n\n| a&#x2066; | b |\n|---|---|\n| c&#x202E; | d |\n"
        let document = ReadingDocument(
            reference: DocumentRef(path: "spaces/a/notes/x.md", space: "a", kind: .note, title: "x"),
            markdown: markdown, firstLine: 1, procedure: nil, problems: []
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
            markdown: markdown, firstLine: 1, procedure: nil, problems: []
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
            markdown: markdown, firstLine: 1, procedure: nil, problems: []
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
}
#endif
