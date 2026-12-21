import Foundation

// Styling for the note editor (issue #95). The editor shows the person's
// Markdown as typed, with markers kept in the text, and only changes how it
// looks. This reader says which part of a line is a heading, emphasis, code,
// a link or a checklist box. It never changes or returns text: it gives
// UTF-16 ranges into the line, the unit of NSString and NSTextView, so a
// view paints attributes and the file stays byte for byte as typed.
//
// It reads one line at a time, with the state that only fenced code adds
// from the lines above, so a view can restyle just the line that changed.
// Obsidian's own syntax (==highlight==, %% comment %%, [[wikilinks]],
// ^block ids) has no style: GitHub and Gitea show it as plain characters, and
// styling it would suggest that Leyline supports it.

/// How one part of a line is styled. Roles combine: a `strong` range inside
/// a `heading` is bold at the heading's size.
public enum NoteStyleRole: Equatable, Sendable {
    /// The line's text, at the size of a heading from 1 to 6.
    case heading(level: Int)
    /// Characters of the syntax, such as `#`, `**`, `[`, `](` or a list
    /// marker, which stay in the text and are dimmed.
    case marker
    case strong
    case emphasis
    case strikethrough
    /// An inline code span's text.
    case code
    /// A line of fenced code.
    case codeBlock
    /// Text of a block quote.
    case quote
    /// The text of a link that Leyline or the browser opens.
    case link
    /// A link's destination.
    case destination
    /// The `[ ]` or `[x]` of a checklist item, three characters.
    case checkbox(checked: Bool)
}

/// One styled range of a line, in UTF-16 units from the line's start.
public struct NoteStyleSpan: Equatable, Sendable {
    public var range: NSRange
    public var role: NoteStyleRole

    public init(_ range: NSRange, _ role: NoteStyleRole) {
        self.range = range
        self.role = role
    }
}

/// An open fence of code, carried from line to line.
public struct NoteFence: Equatable, Sendable {
    public var tilde: Bool
    public var length: Int

    public init(tilde: Bool, length: Int) {
        self.tilde = tilde
        self.length = length
    }

    /// A number for a line's state: 0 for no fence. A view stores it with
    /// the line, to know where the state changes.
    public static func code(_ fence: NoteFence?) -> Int {
        guard let fence else { return 0 }
        return fence.length << 1 | (fence.tilde ? 1 : 0)
    }
}

/// What reading one line gave.
public struct NoteLineStyle: Equatable, Sendable {
    public var spans: [NoteStyleSpan]
    /// The fence that is open after this line.
    public var fence: NoteFence?
}

public enum NoteStyle {
    /// Lines longer than this get block styling only. Matching emphasis scans
    /// forward from each marker, so a very long line of markers would take
    /// time that grows with its square.
    public static let maxInlineLength = 4_000

    /// Reads `line`, one line of a note without its line break, that starts
    /// inside `fence` if it is not `nil`.
    public static func scan(_ line: [UInt16], fence: NoteFence? = nil) -> NoteLineStyle {
        var spans: [NoteStyleSpan] = []
        let n = line.count
        func add(_ from: Int, _ to: Int, _ role: NoteStyleRole) {
            guard to > from else { return }
            spans.append(NoteStyleSpan(NSRange(location: from, length: to - from), role))
        }

        if let fence {
            if let run = fenceRun(line, at: 0), run.tilde == fence.tilde, run.length >= fence.length,
               line[run.end...].allSatisfy(isSpace) {
                add(0, n, .codeBlock)
                add(run.start, run.end, .marker)
                return NoteLineStyle(spans: spans, fence: nil)
            }
            add(0, n, .codeBlock)
            return NoteLineStyle(spans: spans, fence: fence)
        }
        if let run = fenceRun(line, at: 0), run.tilde || !line[run.end...].contains(Ch.backtick) {
            add(0, n, .codeBlock)
            add(run.start, run.end, .marker)
            return NoteLineStyle(spans: spans, fence: NoteFence(tilde: run.tilde, length: run.length))
        }

        var pos = 0
        var quoted = false
        // Block quotes, which may nest: `> > text`.
        while let at = indentEnd(line, from: pos, limit: 3), at < n, line[at] == Ch.greater {
            var after = at + 1
            if after < n, line[after] == Ch.space { after += 1 }
            add(at, after, .marker)
            pos = after
            quoted = true
        }
        if quoted { add(pos, n, .quote) }
        let inlineAllowed = n <= maxInlineLength
        func inline(_ from: Int) {
            if inlineAllowed { inlineSpans(line, from ..< n, into: &spans) }
        }

        // A heading.
        if let at = indentEnd(line, from: pos, limit: 3), at < n, line[at] == Ch.hash {
            var end = at
            while end < n, line[end] == Ch.hash { end += 1 }
            let level = end - at
            if level <= 6, end == n || isSpace(line[end]) {
                add(at, n, .heading(level: level))
                var content = end
                if content < n { content += 1 }
                add(at, content, .marker)
                inline(content)
                return NoteLineStyle(spans: spans, fence: nil)
            }
        }
        // A rule: three or more of `-`, `*` or `_`, and nothing else.
        if isRule(line, from: pos) {
            add(pos, n, .marker)
            return NoteLineStyle(spans: spans, fence: nil)
        }
        // A list item, perhaps a checklist item.
        if let item = listMarker(line, from: pos) {
            add(item.start, item.end, .marker)
            var content = item.end
            if content < n { content += 1 }
            if content + 3 <= n, line[content] == Ch.leftBracket, line[content + 2] == Ch.rightBracket,
               [Ch.space, Ch.lowerX, Ch.upperX].contains(line[content + 1]),
               content + 3 == n || isSpace(line[content + 3]) {
                add(content, content + 3, .checkbox(checked: line[content + 1] != Ch.space))
                content += 3
            }
            inline(content)
            return NoteLineStyle(spans: spans, fence: nil)
        }
        inline(pos)
        return NoteLineStyle(spans: spans, fence: nil)
    }

    /// Whether a link with this destination is one that Leyline or the
    /// browser opens (ADR 0018): a web or mail address, a note (a relative
    /// path ending in `.md`) or an object (a relative path with `id=` in its
    /// fragment). Anything else, such as `file:` or `ssh:`, is plain text.
    public static func opensAsLink(_ destination: String) -> Bool {
        var d = destination.trimmingCharacters(in: .whitespacesAndNewlines)
        if d.hasPrefix("<"), d.hasSuffix(">"), d.count >= 2 { d = String(d.dropFirst().dropLast()) }
        guard !d.isEmpty else { return false }
        if let colon = d.firstIndex(of: ":") {
            let scheme = d[..<colon]
            if let first = scheme.first, first.isLetter, !scheme.contains("/"), !scheme.contains("#"), !scheme.contains("?") {
                return ["http", "https", "mailto"].contains(scheme.lowercased())
            }
        }
        if d.hasPrefix("//") || d.hasPrefix("#") { return false }
        let parts = d.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        let path = parts[0]
        guard !path.isEmpty, !path.contains("?") else { return false }
        if parts.count > 1, parts[1].contains("id=") { return true }
        return path.lowercased().hasSuffix(".md")
    }

    // MARK: - Characters

    enum Ch {
        static let tab: UInt16 = 9
        static let space: UInt16 = 32
        static let bang: UInt16 = 33
        static let hash: UInt16 = 35
        static let leftParen: UInt16 = 40
        static let rightParen: UInt16 = 41
        static let star: UInt16 = 42
        static let plus: UInt16 = 43
        static let dash: UInt16 = 45
        static let dot: UInt16 = 46
        static let less: UInt16 = 60
        static let greater: UInt16 = 62
        static let at: UInt16 = 64
        static let upperX: UInt16 = 88
        static let leftBracket: UInt16 = 91
        static let backslash: UInt16 = 92
        static let rightBracket: UInt16 = 93
        static let underscore: UInt16 = 95
        static let backtick: UInt16 = 96
        static let lowerX: UInt16 = 120
        static let tilde: UInt16 = 126
    }

    static func isSpace(_ c: UInt16) -> Bool { c == Ch.space || c == Ch.tab }

    static func isWhitespace(_ c: UInt16) -> Bool {
        c == Ch.space || c == Ch.tab || c == 10 || c == 13 || c == 0xA0
    }

    static func isAlphanumeric(_ c: UInt16) -> Bool {
        guard let scalar = UnicodeScalar(c) else { return false }
        return CharacterSet.alphanumerics.contains(scalar)
    }

    static func isPunctuation(_ c: UInt16) -> Bool {
        // ASCII punctuation, which a backslash escapes.
        (33 ... 47).contains(c) || (58 ... 64).contains(c) || (91 ... 96).contains(c) || (123 ... 126).contains(c)
    }

    // MARK: - Blocks

    /// The index after up to `limit` columns of indentation, or nil if the
    /// line is indented more.
    static func indentEnd(_ line: [UInt16], from: Int, limit: Int) -> Int? {
        var columns = 0
        var i = from
        while i < line.count, isSpace(line[i]) {
            columns += line[i] == Ch.tab ? 4 - columns % 4 : 1
            if columns > limit { return nil }
            i += 1
        }
        return i
    }

    struct FenceRun {
        var start: Int
        var end: Int
        var tilde: Bool
        var length: Int { end - start }
    }

    static func fenceRun(_ line: [UInt16], at from: Int) -> FenceRun? {
        guard let start = indentEnd(line, from: from, limit: 3), start < line.count else { return nil }
        let c = line[start]
        guard c == Ch.backtick || c == Ch.tilde else { return nil }
        var end = start
        while end < line.count, line[end] == c { end += 1 }
        guard end - start >= 3 else { return nil }
        return FenceRun(start: start, end: end, tilde: c == Ch.tilde)
    }

    static func isRule(_ line: [UInt16], from: Int) -> Bool {
        guard let start = indentEnd(line, from: from, limit: 3), start < line.count else { return false }
        let c = line[start]
        guard c == Ch.dash || c == Ch.star || c == Ch.underscore else { return false }
        var count = 0
        for u in line[start...] {
            if u == c { count += 1 } else if !isSpace(u) { return false }
        }
        return count >= 3
    }

    /// A bullet (`-`, `*`, `+`) or a number with `.` or `)`, then a space or
    /// the end of the line. Items nest, so any indentation is allowed.
    static func listMarker(_ line: [UInt16], from: Int) -> (start: Int, end: Int)? {
        var start = from
        while start < line.count, isSpace(line[start]) { start += 1 }
        guard start < line.count else { return nil }
        var end = start
        let c = line[start]
        if c == Ch.dash || c == Ch.star || c == Ch.plus {
            end += 1
        } else if (48 ... 57).contains(c) {
            while end < line.count, (48 ... 57).contains(line[end]) { end += 1 }
            guard end - start <= 9, end < line.count, line[end] == Ch.dot || line[end] == Ch.rightParen else { return nil }
            end += 1
        } else {
            return nil
        }
        guard end == line.count || isSpace(line[end]) else { return nil }
        return (start, end)
    }

    // MARK: - Inline

    static func inlineSpans(_ line: [UInt16], _ range: Range<Int>, into spans: inout [NoteStyleSpan]) {
        func add(_ from: Int, _ to: Int, _ role: NoteStyleRole) {
            guard to > from else { return }
            spans.append(NoteStyleSpan(NSRange(location: from, length: to - from), role))
        }
        let end = range.upperBound
        var i = range.lowerBound
        while i < end {
            let c = line[i]
            switch c {
            case Ch.backslash:
                i += i + 1 < end && isPunctuation(line[i + 1]) ? 2 : 1
            case Ch.backtick:
                let run = runLength(line, i, end)
                if let close = closingBackticks(line, from: i + run, end, length: run), close > i + run {
                    add(i, i + run, .marker)
                    add(i + run, close, .code)
                    add(close, close + run, .marker)
                    i = close + run
                } else {
                    i += run
                }
            case Ch.star, Ch.underscore:
                let run = runLength(line, i, end)
                guard run <= 3, canOpen(line, i, run, end), let close = closingEmphasis(line, from: i + run, end, marker: c, length: run) else {
                    i += run
                    continue
                }
                add(i, i + run, .marker)
                if run >= 2 { add(i + run, close, .strong) }
                if run != 2 { add(i + run, close, .emphasis) }
                add(close, close + run, .marker)
                inlineSpans(line, i + run ..< close, into: &spans)
                i = close + run
            case Ch.tilde:
                let run = runLength(line, i, end)
                guard run == 2, canOpen(line, i, run, end), let close = closingEmphasis(line, from: i + 2, end, marker: c, length: 2) else {
                    i += run
                    continue
                }
                add(i, i + 2, .marker)
                add(i + 2, close, .strikethrough)
                add(close, close + 2, .marker)
                inlineSpans(line, i + 2 ..< close, into: &spans)
                i = close + 2
            case Ch.leftBracket:
                i = link(line, at: i, end, into: &spans)
            case Ch.less:
                i = autolink(line, at: i, end, into: &spans)
            default:
                i += 1
            }
        }
    }

    static func runLength(_ line: [UInt16], _ from: Int, _ end: Int) -> Int {
        var j = from
        while j < end, line[j] == line[from] { j += 1 }
        return j - from
    }

    /// The start of the next run of exactly `length` backticks, if any.
    static func closingBackticks(_ line: [UInt16], from: Int, _ end: Int, length: Int) -> Int? {
        var j = from
        while j < end {
            if line[j] == Ch.backtick {
                let run = runLength(line, j, end)
                if run == length { return j }
                j += run
            } else {
                j += 1
            }
        }
        return nil
    }

    /// Whether a run of emphasis characters at `i` can begin: text follows
    /// it, and for `_` no word comes before it (`snake_case` is not emphasis).
    static func canOpen(_ line: [UInt16], _ i: Int, _ run: Int, _ end: Int) -> Bool {
        guard i + run < end, !isWhitespace(line[i + run]) else { return false }
        if line[i] == Ch.underscore, i > 0, isAlphanumeric(line[i - 1]) { return false }
        return true
    }

    /// The start of the run that closes one of `length` characters.
    static func closingEmphasis(_ line: [UInt16], from: Int, _ end: Int, marker: UInt16, length: Int) -> Int? {
        var j = from
        while j < end {
            let c = line[j]
            if c == Ch.backslash {
                j += 2
            } else if c == Ch.backtick {
                let run = runLength(line, j, end)
                j = closingBackticks(line, from: j + run, end, length: run).map { $0 + run } ?? j + run
            } else if c == marker {
                let run = runLength(line, j, end)
                if run == length, j > from, !isWhitespace(line[j - 1]),
                   marker != Ch.underscore || j + run >= end || !isAlphanumeric(line[j + run]) {
                    return j
                }
                j += run
            } else {
                j += 1
            }
        }
        return nil
    }

    /// `[text](destination)` from `i`. Returns where reading goes on. An
    /// image, `![text](…)`, is skipped and never styled as a link, and a
    /// link that nothing opens gets only the style of its text.
    static func link(_ line: [UInt16], at i: Int, _ end: Int, into spans: inout [NoteStyleSpan]) -> Int {
        // `[[x]]` is Obsidian's wikilink: plain characters.
        guard i + 1 < end, line[i + 1] != Ch.leftBracket else { return i + 1 }
        var depth = 1
        var j = i + 1
        var close: Int?
        while j < end {
            let c = line[j]
            if c == Ch.backslash {
                j += 2
                continue
            }
            if c == Ch.backtick {
                let run = runLength(line, j, end)
                j = closingBackticks(line, from: j + run, end, length: run).map { $0 + run } ?? j + run
                continue
            }
            if c == Ch.leftBracket { depth += 1 }
            if c == Ch.rightBracket {
                depth -= 1
                if depth == 0 {
                    close = j
                    break
                }
            }
            j += 1
        }
        guard let close, close + 1 < end, line[close + 1] == Ch.leftParen else { return i + 1 }
        // The destination, then an optional title, up to the matching `)`.
        var parens = 1
        var p = close + 2
        while p < end {
            let c = line[p]
            if c == Ch.backslash {
                p += 2
                continue
            }
            if c == Ch.leftParen { parens += 1 }
            if c == Ch.rightParen {
                parens -= 1
                if parens == 0 { break }
            }
            p += 1
        }
        guard p < end else { return i + 1 }
        var isImage = i > 0 && line[i - 1] == Ch.bang
        if isImage {
            var slashes = 0
            var k = i - 2
            while k >= 0, line[k] == Ch.backslash {
                slashes += 1
                k -= 1
            }
            if slashes % 2 == 1 { isImage = false }
        }
        if isImage { return p + 1 }

        var start = close + 2
        while start < p, isWhitespace(line[start]) { start += 1 }
        var stop = start
        if start < p, line[start] == Ch.less {
            while stop < p, line[stop] != Ch.greater { stop += 1 }
            stop = min(stop + 1, p)
        } else {
            while stop < p, !isWhitespace(line[stop]) { stop += 1 }
        }
        let destination = String(utf16CodeUnits: Array(line[start ..< stop]), count: stop - start)
        func add(_ from: Int, _ to: Int, _ role: NoteStyleRole) {
            guard to > from else { return }
            spans.append(NoteStyleSpan(NSRange(location: from, length: to - from), role))
        }
        if opensAsLink(destination) {
            add(i, i + 1, .marker)
            add(i + 1, close, .link)
            add(close, close + 2, .marker)
            add(close + 2, p, .destination)
            add(p, p + 1, .marker)
        }
        inlineSpans(line, i + 1 ..< close, into: &spans)
        return p + 1
    }

    /// `<https://example.com>` and `<name@example.com>`.
    static func autolink(_ line: [UInt16], at i: Int, _ end: Int, into spans: inout [NoteStyleSpan]) -> Int {
        var j = i + 1
        while j < end, line[j] != Ch.greater, !isWhitespace(line[j]), line[j] != Ch.less { j += 1 }
        guard j < end, line[j] == Ch.greater, j > i + 1 else { return i + 1 }
        let text = String(utf16CodeUnits: Array(line[i + 1 ..< j]), count: j - i - 1).lowercased()
        let web = text.hasPrefix("http://") || text.hasPrefix("https://") || text.hasPrefix("mailto:")
        let mail = !text.contains(":") && text.contains("@")
        guard web || mail else { return i + 1 }
        spans.append(NoteStyleSpan(NSRange(location: i, length: 1), .marker))
        spans.append(NoteStyleSpan(NSRange(location: i + 1, length: j - i - 1), .link))
        spans.append(NoteStyleSpan(NSRange(location: j, length: 1), .marker))
        return j + 1
    }
}
