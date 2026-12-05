import Foundation

/// A piece of inline text with one style.
public struct InlineRun: Equatable, Sendable {
    public var text: String
    public var strong = false
    public var emphasis = false
    public var code = false
    public var strikethrough = false
    /// A web or mail link that a person may open, after confirming it.
    public var link: URL?
    /// A link that Leyline never opens, such as `file:` or `ssh:`. The text is
    /// shown as plain text.
    public var blockedLink: URL?
    /// The link's text looks like a web address or domain other than where
    /// the link goes, so the destination is shown after it.
    public var showsDestination = false
    /// The number of a note's link that this text is, from `LinkedMarkdown`:
    /// an object or a note that Leyline opens itself, never through a URL.
    public var noteLink: Int?

    public init(text: String, strong: Bool = false, emphasis: Bool = false, code: Bool = false, strikethrough: Bool = false,
                link: URL? = nil, blockedLink: URL? = nil, showsDestination: Bool = false, noteLink: Int? = nil) {
        self.text = text
        self.strong = strong
        self.emphasis = emphasis
        self.code = code
        self.strikethrough = strikethrough
        self.link = link
        self.blockedLink = blockedLink
        self.showsDestination = showsDestination
        self.noteLink = noteLink
    }
}

/// Inline Markdown: emphasis, code spans and links.
///
/// `AttributedString` parses it, which also decodes entity and numeric
/// character references such as `&#x202E;`. The text is therefore made safe
/// after parsing, run by run (`SafeText.block`), never only before it.
public enum Inline {
    /// With `linked`, a destination that is one of its markers gives the
    /// run a `noteLink`, and no URL.
    public static func runs(_ markdown: String, linked: LinkedMarkdown? = nil) -> [InlineRun] {
        let options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: false,
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        guard let parsed = try? AttributedString(markdown: markdown, options: options) else {
            return [InlineRun(text: SafeText.block(markdown))]
        }
        var runs: [InlineRun] = []
        for run in parsed.runs {
            var item = InlineRun(text: SafeText.block(String(parsed[run.range].characters)))
            if let intent = run.inlinePresentationIntent {
                item.strong = intent.contains(.stronglyEmphasized)
                item.emphasis = intent.contains(.emphasized)
                item.code = intent.contains(.code)
                item.strikethrough = intent.contains(.strikethrough)
            }
            if let url = run.link {
                if let linked, let index = linked.index(of: url) {
                    item.noteLink = index
                } else if SafeText.mayOpen(url) {
                    item.link = url
                } else {
                    item.blockedLink = url
                }
            }
            runs.append(item)
        }
        return markSpoofedLinks(runs)
    }

    /// Marks links whose whole text looks like another web or mail address
    /// than the destination, such as `[https://example.com](https://example.net)`.
    static func markSpoofedLinks(_ input: [InlineRun]) -> [InlineRun] {
        var runs = input
        var i = 0
        while i < runs.count {
            guard let url = runs[i].link else { i += 1; continue }
            var j = i
            var text = ""
            while j < runs.count, runs[j].link == url {
                text += runs[j].text
                j += 1
            }
            if looksLikeAddress(text), normalised(text) != normalised(url.absoluteString) {
                runs[j - 1].showsDestination = true
            }
            i = j
        }
        return runs
    }

    /// Text that a person would read as a web or mail address.
    static func looksLikeAddress(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespaces)
        if t.contains("://") || t.lowercased().hasPrefix("www.") || t.lowercased().hasPrefix("mailto:") { return true }
        if t.contains("@"), !t.contains(" ") { return true }
        return t.range(of: #"^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}(:\d+)?(/\S*)?$"#, options: .regularExpression) != nil
    }

    /// An address without its scheme, `www.`, case and trailing slash.
    static func normalised(_ text: String) -> String {
        var t = text.trimmingCharacters(in: .whitespaces).lowercased()
        for prefix in ["https://", "http://", "mailto:"] where t.hasPrefix(prefix) {
            t.removeFirst(prefix.count)
        }
        if t.hasPrefix("www.") { t.removeFirst(4) }
        while t.hasSuffix("/") { t.removeLast() }
        return t
    }

    /// The plain text of the runs, as a screen reader or a test reads it.
    public static func plain(_ runs: [InlineRun]) -> String {
        runs.map { $0.text + ($0.showsDestination ? " (\($0.link?.absoluteString ?? ""))" : "") }.joined()
    }
}
