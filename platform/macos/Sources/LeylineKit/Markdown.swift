import Foundation

/// One block of a Markdown note or procedure.
///
/// Notes are plain Markdown with no schema ([ADR 0018]). The shell shows them
/// as text: this reader knows the blocks that notes use (headings, paragraphs,
/// lists with checkboxes, code, quotes, tables and rules) and leaves inline
/// markup, such as emphasis, code spans and links, to `AttributedString`.
/// Raw HTML is shown as text, and images are never loaded.
public indirect enum MarkdownBlock: Equatable, Sendable {
    case heading(level: Int, text: String)
    case paragraph(String)
    case code(language: String?, text: String)
    case quote([MarkdownBlock])
    case list(ordered: Bool, start: Int, items: [MarkdownListItem])
    case table(header: [String], rows: [[String]])
    case rule
}

/// One item of a list, with the blocks inside it.
public struct MarkdownListItem: Equatable, Sendable {
    /// `true` or `false` for a checkbox (`- [x]`, `- [ ]`), else `nil`.
    public var checked: Bool?
    public var blocks: [MarkdownBlock]

    public init(checked: Bool? = nil, blocks: [MarkdownBlock]) {
        self.checked = checked
        self.blocks = blocks
    }
}

/// Blocks of a note, at most as many as a limit allows.
public struct MarkdownDocument: Equatable, Sendable {
    public var blocks: [MarkdownBlock]
    /// Whether blocks were left out because of the limit.
    public var truncated: Bool
    /// Whether a table had more than `Markdown.maxColumns` columns, so the
    /// rest were left out.
    public var columnsCut = false
}

public enum Markdown {
    /// Reads Markdown text into blocks. It never fails: text that is not a
    /// known block is a paragraph.
    public static func parse(_ text: String) -> [MarkdownBlock] {
        let lines = SafeText.block(text).components(separatedBy: "\n")
        return parseBlocks(lines[...], depth: 0)
    }

    /// Reads at most `maxBlocks` blocks, counting every block and list item at
    /// any depth, so that a long note cannot make the window stop answering.
    /// Notes can be as large as the core's file limit (1 MiB by default).
    public static func parse(_ text: String, maxBlocks: Int) -> MarkdownDocument {
        var limiter = Limiter(budget: maxBlocks)
        let blocks = limiter.limit(parse(text))
        return MarkdownDocument(blocks: blocks, truncated: limiter.truncated, columnsCut: limiter.columnsCut)
    }

    /// The text without its HTML comments, for the reading view; the file
    /// and the editor keep them. A comment in code, fenced, indented or
    /// inline, is text, and so is a `<!--` that nothing closes.
    public static func removingComments(_ text: String) -> String {
        guard text.contains("<!--") else { return text }
        var out: [String] = []
        var open: Fence?
        var inComment = false
        var codeBefore = true
        let lines = text.components(separatedBy: "\n")
        // The last line that closes a comment: an opening after it stays.
        let lastClose = lines.lastIndex { $0.contains("-->") } ?? -1
        for (n, line) in lines.enumerated() {
            if !inComment {
                if let fence = open {
                    if let close = Self.fence(Substring(line)), close.marker == fence.marker, close.length >= fence.length, close.info.isEmpty {
                        open = nil
                    }
                    out.append(line)
                    continue
                }
                if let fence = Self.fence(Substring(line)) {
                    open = fence
                    out.append(line)
                    continue
                }
                if codeBefore, indent(Substring(line)) >= 4 {
                    out.append(line)
                    continue
                }
            }
            var kept = ""
            var rest = Substring(line)
            while !rest.isEmpty {
                if inComment {
                    guard let end = rest.range(of: "-->") else { break }
                    rest = rest[end.upperBound...]
                    inComment = false
                } else if rest.first == "`" {
                    // A code span runs to the next run of as many backticks.
                    let run = rest.prefix { $0 == "`" }
                    var after = rest.dropFirst(run.count)
                    var span = String(run)
                    var found = false
                    while let next = after.firstIndex(of: "`") {
                        let other = after[next...].prefix { $0 == "`" }
                        span += after[..<next] + other
                        after = after[next...].dropFirst(other.count)
                        if other.count == run.count { found = true; break }
                    }
                    if found {
                        kept += span
                        rest = after
                    } else {
                        kept += run
                        rest = rest.dropFirst(run.count)
                    }
                } else if rest.hasPrefix("<!--"), rest.dropFirst(2).range(of: "-->") != nil || n < lastClose {
                    inComment = true
                    rest = rest.dropFirst(2)
                } else {
                    kept.append(rest.removeFirst())
                }
            }
            codeBefore = isBlank(Substring(line))
            // A line that held only a comment leaves a blank line.
            out.append(isBlank(Substring(kept)) ? "" : kept)
        }
        return out.joined(separator: "\n")
    }

    /// The most columns of a table that are shown. Each column is a tab stop
    /// in the reading view, and a paragraph with very many tab stops takes
    /// TextKit minutes to lay out.
    public static let maxColumns = 32

    /// Keeps blocks while a budget lasts. A table costs one part per cell,
    /// header included, so one wide table cannot use up more than a long note.
    struct Limiter {
        var budget: Int
        var truncated = false
        var columnsCut = false

        mutating func limit(_ blocks: [MarkdownBlock]) -> [MarkdownBlock] {
            var kept: [MarkdownBlock] = []
            for block in blocks {
                guard budget > 0 else {
                    truncated = true
                    break
                }
                budget -= 1
                switch block {
                case let .quote(inner):
                    kept.append(.quote(limit(inner)))
                case let .list(ordered, start, items):
                    var keptItems: [MarkdownListItem] = []
                    for item in items {
                        guard budget > 0 else {
                            truncated = true
                            break
                        }
                        budget -= 1
                        keptItems.append(MarkdownListItem(checked: item.checked, blocks: limit(item.blocks)))
                    }
                    kept.append(.list(ordered: ordered, start: start, items: keptItems))
                case let .table(header, rows):
                    let columns = min(header.count, Markdown.maxColumns)
                    if header.count > columns { columnsCut = true }
                    let cut = { (row: [String]) in Array(row.prefix(columns)) }
                    budget -= min(budget, columns)
                    var keptRows: [[String]] = []
                    for row in rows {
                        guard budget >= columns else {
                            truncated = true
                            break
                        }
                        budget -= columns
                        keptRows.append(cut(row))
                    }
                    kept.append(.table(header: cut(header), rows: keptRows))
                default:
                    kept.append(block)
                }
            }
            return kept
        }
    }

    /// Lists and quotes nest. Deeper text is shown as it is.
    static let maxDepth = 16

    // MARK: - Line tests

    static func indent(_ line: Substring) -> Int {
        var n = 0
        for c in line {
            if c == " " { n += 1 } else if c == "\t" { n += 4 - n % 4 } else { break }
        }
        return n
    }

    static func isBlank(_ line: Substring) -> Bool {
        line.allSatisfy { $0 == " " || $0 == "\t" }
    }

    /// Removes up to `count` columns of leading white space.
    static func dedent(_ line: Substring, _ count: Int) -> Substring {
        var removed = 0
        var index = line.startIndex
        while index < line.endIndex, removed < count {
            let c = line[index]
            if c == " " { removed += 1 } else if c == "\t" { removed += 4 - removed % 4 } else { break }
            index = line.index(after: index)
        }
        return line[index...]
    }

    struct Fence {
        let marker: Character
        let length: Int
        let info: String
    }

    static func fence(_ line: Substring) -> Fence? {
        guard indent(line) <= 3 else { return nil }
        let rest = line.drop { $0 == " " }
        guard let first = rest.first, first == "`" || first == "~" else { return nil }
        let run = rest.prefix { $0 == first }.count
        guard run >= 3 else { return nil }
        let info = rest.dropFirst(run).trimmingCharacters(in: .whitespaces)
        if first == "`", info.contains("`") { return nil }
        return Fence(marker: first, length: run, info: info)
    }

    static func heading(_ line: Substring) -> (Int, String)? {
        guard indent(line) <= 3 else { return nil }
        let rest = line.drop { $0 == " " }
        let hashes = rest.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes) else { return nil }
        let after = rest.dropFirst(hashes)
        guard after.isEmpty || after.first == " " || after.first == "\t" else { return nil }
        var text = after.trimmingCharacters(in: .whitespaces)
        // A closing sequence of `#` after a space is not part of the text.
        if let range = text.range(of: #"(^|\s)#+$"#, options: .regularExpression) {
            text = String(text[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
        }
        return (hashes, text)
    }

    static func isRule(_ line: Substring) -> Bool {
        guard indent(line) <= 3 else { return false }
        let chars = line.filter { $0 != " " && $0 != "\t" }
        guard let first = chars.first, "-*_".contains(first), chars.count >= 3 else { return false }
        return chars.allSatisfy { $0 == first }
    }

    static func quoteContent(_ line: Substring) -> Substring? {
        guard indent(line) <= 3 else { return nil }
        let rest = line.drop { $0 == " " }
        guard rest.first == ">" else { return nil }
        let after = rest.dropFirst()
        return after.first == " " ? after.dropFirst() : after
    }

    struct ListMarker {
        let ordered: Bool
        let number: Int
        let delimiter: Character
        /// The column where the item's content starts.
        let contentIndent: Int
        let content: Substring
    }

    static func listMarker(_ line: Substring) -> ListMarker? {
        let lead = indent(line)
        guard lead <= 3 else { return nil }
        let rest = line.drop { $0 == " " || $0 == "\t" }
        var ordered = false
        var number = 1
        var delimiter: Character = "-"
        var markerLength = 0
        if let first = rest.first, "-*+".contains(first) {
            delimiter = first
            markerLength = 1
        } else {
            let digits = rest.prefix { $0.isASCII && $0.isNumber }
            guard (1...9).contains(digits.count), let delim = rest.dropFirst(digits.count).first, delim == "." || delim == ")" else {
                return nil
            }
            ordered = true
            number = Int(digits) ?? 1
            delimiter = delim
            markerLength = digits.count + 1
        }
        let afterMarker = rest.dropFirst(markerLength)
        if afterMarker.isEmpty {
            return ListMarker(ordered: ordered, number: number, delimiter: delimiter, contentIndent: lead + markerLength + 1, content: "")
        }
        guard afterMarker.first == " " || afterMarker.first == "\t" else { return nil }
        let spaces = afterMarker.prefix { $0 == " " }.count
        // Five or more spaces start indented code inside the item, so the
        // content starts after one.
        let gap = (1...4).contains(spaces) ? spaces : 1
        return ListMarker(
            ordered: ordered, number: number, delimiter: delimiter,
            contentIndent: lead + markerLength + gap,
            content: afterMarker.dropFirst(gap)
        )
    }

    static func tableCells(_ line: Substring) -> [String] {
        var text = line.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("|") { text.removeFirst() }
        if text.hasSuffix("|"), !text.hasSuffix("\\|") { text.removeLast() }
        var cells: [String] = []
        var current = ""
        var escaped = false
        for c in text {
            if escaped {
                current.append(c == "|" ? "|" : "\\\(c)")
                escaped = false
            } else if c == "\\" {
                escaped = true
            } else if c == "|" {
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                current.append(c)
            }
        }
        if escaped { current.append("\\") }
        cells.append(current.trimmingCharacters(in: .whitespaces))
        return cells
    }

    static func isTableDelimiter(_ line: Substring) -> Bool {
        guard line.contains("-") else { return false }
        let cells = tableCells(line)
        return !cells.isEmpty && cells.allSatisfy { $0.range(of: #"^:?-+:?$"#, options: .regularExpression) != nil }
    }

    /// Whether a line starts a block other than a paragraph, which ends the
    /// paragraph before it.
    static func interrupts(_ line: Substring) -> Bool {
        if fence(line) != nil || heading(line) != nil || isRule(line) || quoteContent(line) != nil { return true }
        if let marker = listMarker(line), !marker.content.isEmpty, !marker.ordered || marker.number == 1 { return true }
        return false
    }

    // MARK: - Blocks

    static func parseBlocks(_ lines: ArraySlice<String>, depth: Int) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var i = lines.startIndex
        let end = lines.endIndex
        func line(_ index: Int) -> Substring { Substring(lines[index]) }

        while i < end {
            let current = line(i)
            if isBlank(current) { i += 1; continue }

            if depth >= maxDepth {
                blocks.append(.paragraph(lines[i...].joined(separator: "\n")))
                break
            }

            if let open = fence(current) {
                let lead = indent(current)
                var body: [String] = []
                i += 1
                while i < end {
                    let l = line(i)
                    if let close = fence(l), close.marker == open.marker, close.length >= open.length, close.info.isEmpty {
                        i += 1
                        break
                    }
                    body.append(String(dedent(l, lead)))
                    i += 1
                }
                let language = open.info.split(separator: " ").first.map(String.init)
                blocks.append(.code(language: language, text: body.joined(separator: "\n")))
                continue
            }

            if indent(current) >= 4 {
                var body: [String] = []
                while i < end, isBlank(line(i)) || indent(line(i)) >= 4 {
                    body.append(String(dedent(line(i), 4)))
                    i += 1
                }
                while let last = body.last, last.allSatisfy({ $0 == " " }) { body.removeLast() }
                blocks.append(.code(language: nil, text: body.joined(separator: "\n")))
                continue
            }

            if let (level, text) = heading(current) {
                blocks.append(.heading(level: level, text: text))
                i += 1
                continue
            }

            if isRule(current) {
                blocks.append(.rule)
                i += 1
                continue
            }

            if quoteContent(current) != nil {
                var inner: [String] = []
                while i < end, let content = quoteContent(line(i)) {
                    inner.append(String(content))
                    i += 1
                }
                blocks.append(.quote(parseBlocks(inner[...], depth: depth + 1)))
                continue
            }

            if let first = listMarker(current) {
                var items: [MarkdownListItem] = []
                var marker: ListMarker? = first
                while let m = marker, m.ordered == first.ordered, m.delimiter == first.delimiter {
                    var body: [String] = [String(m.content)]
                    i += 1
                    var sawBlank = false
                    marker = nil
                    while i < end {
                        let l = line(i)
                        if isBlank(l) {
                            sawBlank = true
                            body.append("")
                            i += 1
                            continue
                        }
                        if indent(l) >= m.contentIndent {
                            body.append(String(dedent(l, m.contentIndent)))
                            sawBlank = false
                            i += 1
                            continue
                        }
                        if isRule(l) { break }
                        if let next = listMarker(l) {
                            marker = next
                            break
                        }
                        // A lazy continuation of the item's paragraph.
                        if !sawBlank, !interrupts(l) {
                            body.append(String(l.drop { $0 == " " }))
                            i += 1
                            continue
                        }
                        break
                    }
                    while body.last == "" { body.removeLast() }
                    var checked: Bool?
                    if let head = body.first {
                        if head.hasPrefix("[ ] ") || head == "[ ]" {
                            checked = false
                        } else if head.hasPrefix("[x] ") || head.hasPrefix("[X] ") || head == "[x]" || head == "[X]" {
                            checked = true
                        }
                        if checked != nil { body[0] = String(head.dropFirst(min(4, head.count))) }
                    }
                    items.append(MarkdownListItem(checked: checked, blocks: parseBlocks(body[...], depth: depth + 1)))
                    if marker == nil { break }
                }
                blocks.append(.list(ordered: first.ordered, start: first.number, items: items))
                continue
            }

            if current.contains("|"), i + 1 < end, isTableDelimiter(line(i + 1)) {
                let header = tableCells(current)
                var rows: [[String]] = []
                i += 2
                while i < end, !isBlank(line(i)), line(i).contains("|") {
                    var cells = tableCells(line(i))
                    if cells.count < header.count { cells += Array(repeating: "", count: header.count - cells.count) }
                    rows.append(Array(cells.prefix(header.count)))
                    i += 1
                }
                blocks.append(.table(header: header, rows: rows))
                continue
            }

            // A paragraph, or a heading underlined with `=` or `-`.
            var parts: [String] = []
            var hardBreaks: [Bool] = []
            while i < end {
                let l = line(i)
                if isBlank(l) { break }
                if !parts.isEmpty {
                    let underline = l.trimmingCharacters(in: .whitespaces)
                    if indent(l) <= 3, !underline.isEmpty, underline.allSatisfy({ $0 == "=" }) || underline.allSatisfy({ $0 == "-" }) {
                        let level = underline.first == "=" ? 1 : 2
                        blocks.append(.heading(level: level, text: parts.joined(separator: " ")))
                        parts = []
                        i += 1
                        break
                    }
                    if interrupts(l) { break }
                }
                hardBreaks.append(l.hasSuffix("  ") || l.hasSuffix("\\"))
                var text = l.trimmingCharacters(in: .whitespaces)
                if text.hasSuffix("\\") { text.removeLast() }
                parts.append(text)
                i += 1
            }
            if !parts.isEmpty {
                var text = ""
                for (index, part) in parts.enumerated() {
                    text += part
                    if index < parts.count - 1 { text += hardBreaks[index] ? "\n" : " " }
                }
                blocks.append(.paragraph(text))
            }
        }
        return blocks
    }

    /// The text of every heading, with its level, for an outline.
    public static func outline(_ blocks: [MarkdownBlock]) -> [(level: Int, text: String)] {
        blocks.compactMap {
            if case let .heading(level, text) = $0 { return (level, text) }
            return nil
        }
    }
}
