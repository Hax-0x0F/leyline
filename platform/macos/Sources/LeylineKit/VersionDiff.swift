import Foundation

// What the merge sheet shows of the three versions of a place: the lines of
// this computer's and the remote's text that differ from the version before,
// the words that differ inside a changed line, and which unchanged lines and
// words are folded away, so a change is in sight without scrolling. The texts
// are compared as they are; the shell makes them safe to show.

/// Part of a line. `changed` marks the words that differ from the other
/// version. An empty changed span marks the point where the other version has
/// words that this one does not.
public struct DiffSpan: Equatable, Sendable {
    public let text: String
    public let changed: Bool
    public init(_ text: String, changed: Bool = false) {
        self.text = text
        self.changed = changed
    }
}

public struct DiffRow: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// The line is as it was before, or there is nothing to compare.
        case same
        /// A line of the version before that this version does not have.
        case removed
        /// A line that the version before does not have.
        case added
    }

    public enum Content: Equatable, Sendable {
        case line(Kind, [DiffSpan])
        /// Unchanged lines that are folded away.
        case gap(Int)
    }

    public let id: Int
    public let content: Content

    /// The text of the line, empty for folded lines.
    public var text: String {
        guard case let .line(_, spans) = content else { return "" }
        return spans.map(\.text).joined()
    }
}

/// One of the three boxes.
public struct DiffColumn: Equatable, Sendable {
    public let rows: [DiffRow]
    /// The row to show at the top, so the first change is in sight.
    public let start: Int?
    /// The text differs from the version before only in its line endings.
    public let onlyEndings: Bool
}

public struct VersionComparison: Equatable, Sendable {
    /// `nil` when the version has no such place: it was not there, or it was
    /// removed.
    public let before: DiffColumn?
    public let mine: DiffColumn?
    public let theirs: DiffColumn?
    /// There is a version before to compare with.
    public let compared: Bool
    /// The folded form hides something, so "show all" has something to show.
    public let folds: Bool

    /// Unchanged lines kept around a change.
    static let contextLines = 2
    /// Unchanged characters kept on each side of changed words.
    static let contextCharacters = 24
    /// A pair of texts whose sizes multiply to more than this is not compared
    /// line by line: everything between the equal ends counts as changed.
    static let largestComparison = 4_000_000

    public init(base: String?, mine: String?, theirs: String?, all: Bool) {
        compared = base != nil
        guard let base else {
            before = nil
            self.mine = mine.map(Self.plain)
            self.theirs = theirs.map(Self.plain)
            folds = false
            return
        }
        let old = Self.lines(base)
        let sides = [mine, theirs].map { text in text.map { Side(old: old, base: base, text: $0) } }

        // The lines of the version before that stay in sight.
        var touched = Set<Int>()
        var near = Set<Int>()
        for side in sides.compactMap({ $0 }) {
            for index in side.removed {
                touched.insert(index)
                near.formUnion(index - Self.contextLines ... index + Self.contextLines)
            }
            for point in side.insertions {
                touched.insert(point)
                near.formUnion(point - Self.contextLines ... point + Self.contextLines - 1)
            }
        }
        // Nothing differs in words: fold nothing.
        if near.isEmpty { near = Set(old.indices) }

        let folded = [
            Self.beforeColumn(old, sides: sides.compactMap { $0 }, near: near, touched: touched, all: false),
            sides[0].map { $0.column(near: near, all: false) },
            sides[1].map { $0.column(near: near, all: false) },
        ]
        let full = [
            Self.beforeColumn(old, sides: sides.compactMap { $0 }, near: near, touched: touched, all: true),
            sides[0].map { $0.column(near: near, all: true) },
            sides[1].map { $0.column(near: near, all: true) },
        ]
        folds = folded.map { $0?.rows } != full.map { $0?.rows }
        let shown = all ? full : folded
        before = shown[0]
        self.mine = shown[1]
        self.theirs = shown[2]
    }

    // MARK: Columns

    private static func plain(_ text: String) -> DiffColumn {
        let rows = lines(text).enumerated().map { DiffRow(id: $0.offset, content: .line(.same, [DiffSpan($0.element)])) }
        return DiffColumn(rows: rows, start: nil, onlyEndings: false)
    }

    private static func beforeColumn(_ old: [String], sides: [Side], near: Set<Int>, touched: Set<Int>,
                                     all: Bool) -> DiffColumn {
        var builder = Builder(all: all)
        for (index, line) in old.enumerated() {
            guard all || near.contains(index) else {
                builder.hide(.same, [DiffSpan(line)])
                continue
            }
            var spans = [DiffSpan(line)]
            if !all {
                if sides.contains(where: { $0.wholeLines.contains(index) }) {
                    // A side replaced or removed all of it: all of it matters.
                } else {
                    spans = clip(marked(line, sides.compactMap { $0.ranges[index] }.flatMap { $0 }))
                }
            }
            builder.add(.same, spans, isChange: touched.contains(index))
        }
        return builder.column(onlyEndings: false)
    }

    /// This computer's or the remote's text against the version before.
    private struct Side {
        /// The lines of the unified form, with the index in the version
        /// before of an unchanged line.
        var lines: [(kind: DiffRow.Kind, spans: [DiffSpan], paired: Bool, old: Int?)] = []
        /// Indices of the version before that this side does not have.
        var removed: [Int] = []
        /// Indices of the version before in front of which this side added
        /// lines.
        var insertions: [Int] = []
        /// Removed lines with no counterpart.
        var wholeLines = Set<Int>()
        /// The changed characters of a removed line that has a counterpart.
        var ranges: [Int: [Range<Int>]] = [:]
        let onlyEndings: Bool

        init(old: [String], base: String, text: String) {
            let new = VersionComparison.lines(text)
            let edits = VersionComparison.edits(old, new) { $0.utf8.elementsEqual($1.utf8) }
            onlyEndings = edits.allSatisfy(\.isSame) && !base.utf8.elementsEqual(text.utf8)

            var index = 0
            var point = 0
            while index < edits.count {
                if case let .same(a, b) = edits[index] {
                    lines.append((.same, [DiffSpan(new[b])], false, a))
                    point = a + 1
                    index += 1
                    continue
                }
                // One run of removed and added lines.
                var gone: [Int] = []
                var come: [Int] = []
                run: while index < edits.count {
                    switch edits[index] {
                    case let .removed(a): gone.append(a)
                    case let .added(b): come.append(b)
                    case .same: break run
                    }
                    index += 1
                }
                let pairs = VersionComparison.pairs(gone.map { old[$0] }, come.map { new[$0] })
                for (i, a) in gone.enumerated() {
                    removed.append(a)
                    if let pair = pairs.first(where: { $0.old == i }) {
                        ranges[a] = VersionComparison.changedRanges(pair.oldSpans)
                        lines.append((.removed, pair.oldSpans, true, nil))
                    } else {
                        wholeLines.insert(a)
                        lines.append((.removed, [DiffSpan(old[a])], false, nil))
                    }
                }
                if !come.isEmpty { insertions.append(gone.last.map { $0 + 1 } ?? point) }
                for (j, b) in come.enumerated() {
                    if let pair = pairs.first(where: { $0.new == j }) {
                        lines.append((.added, pair.newSpans, true, nil))
                    } else {
                        lines.append((.added, [DiffSpan(new[b])], false, nil))
                    }
                }
                point = gone.last.map { $0 + 1 } ?? point
            }
        }

        func column(near: Set<Int>, all: Bool) -> DiffColumn {
            var builder = Builder(all: all)
            for line in lines {
                if let old = line.old, !all, !near.contains(old) {
                    builder.hide(line.kind, line.spans)
                    continue
                }
                let folds = !all && (line.kind == .same || line.paired)
                builder.add(line.kind, folds ? VersionComparison.clip(line.spans) : line.spans, isChange: line.kind != .same)
            }
            return builder.column(onlyEndings: onlyEndings)
        }
    }

    /// Collects the rows, with a run of hidden lines as one row.
    private struct Builder {
        let all: Bool
        var rows: [DiffRow] = []
        var hidden: [(DiffRow.Kind, [DiffSpan])] = []
        var first: Int?

        mutating func hide(_ kind: DiffRow.Kind, _ spans: [DiffSpan]) { hidden.append((kind, spans)) }

        mutating func add(_ kind: DiffRow.Kind, _ spans: [DiffSpan], isChange: Bool) {
            flush()
            if isChange, first == nil { first = rows.count }
            rows.append(DiffRow(id: rows.count, content: .line(kind, spans)))
        }

        private mutating func flush() {
            // One line is not worth a row that says one line is folded.
            if hidden.count == 1 {
                rows.append(DiffRow(id: rows.count, content: .line(hidden[0].0, VersionComparison.clip(hidden[0].1))))
            } else if !hidden.isEmpty {
                rows.append(DiffRow(id: rows.count, content: .gap(hidden.count)))
            }
            hidden = []
        }

        mutating func column(onlyEndings: Bool) -> DiffColumn {
            flush()
            var start = first
            // The line before the change, unless it is long enough to push
            // the change out of sight.
            if let at = first, at > 0, rows[at - 1].text.count <= 2 * VersionComparison.contextCharacters + 8 {
                start = at - 1
            }
            return DiffColumn(rows: rows, start: start, onlyEndings: onlyEndings)
        }
    }

    // MARK: Lines and words

    /// The lines without their endings. A final ending adds no empty line.
    static func lines(_ text: String) -> [String] {
        var lines: [String] = []
        var line = String.UnicodeScalarView()
        var afterReturn = false
        for scalar in text.unicodeScalars {
            if scalar == "\n", afterReturn {
                afterReturn = false
                continue
            }
            afterReturn = scalar == "\r"
            if SafeText.isLineBreak(scalar.value) {
                lines.append(String(line))
                line = String.UnicodeScalarView()
            } else {
                line.append(scalar)
            }
        }
        if !line.isEmpty { lines.append(String(line)) }
        return lines
    }

    enum Edit: Equatable {
        case same(Int, Int)
        case removed(Int)
        case added(Int)

        var isSame: Bool {
            if case .same = self { true } else { false }
        }
    }

    /// The steps from `old` to `new`, removed before added where both change.
    static func edits<T>(_ old: [T], _ new: [T], equal: (T, T) -> Bool) -> [Edit] {
        var head = 0
        while head < old.count, head < new.count, equal(old[head], new[head]) { head += 1 }
        var tail = 0
        while tail < old.count - head, tail < new.count - head,
              equal(old[old.count - 1 - tail], new[new.count - 1 - tail]) { tail += 1 }
        let a = Array(old[head ..< old.count - tail])
        let b = Array(new[head ..< new.count - tail])

        var gone = Set<Int>()
        var come = Set<Int>()
        if a.count * b.count > largestComparison {
            gone = Set(a.indices)
            come = Set(b.indices)
        } else {
            for change in b.difference(from: a, by: equal) {
                switch change {
                case let .remove(offset, _, _): gone.insert(offset)
                case let .insert(offset, _, _): come.insert(offset)
                }
            }
        }

        var edits = (0 ..< head).map { Edit.same($0, $0) }
        var i = 0
        var j = 0
        while i < a.count || j < b.count {
            if i < a.count, gone.contains(i) {
                edits.append(.removed(head + i))
                i += 1
            } else if j < b.count, come.contains(j) {
                edits.append(.added(head + j))
                j += 1
            } else {
                edits.append(.same(head + i, head + j))
                i += 1
                j += 1
            }
        }
        edits += (0 ..< tail).map { Edit.same(old.count - tail + $0, new.count - tail + $0) }
        return edits
    }

    /// Words, runs of spaces and every other character on its own.
    static func words(_ line: String) -> [String] {
        var words: [String] = []
        var word = ""
        var kind = 0
        for character in line {
            let next = character.isLetter || character.isNumber ? 1 : character.isWhitespace ? 2 : 0
            if !word.isEmpty, next == 0 || next != kind {
                words.append(word)
                word = ""
            }
            word.append(character)
            kind = next
        }
        if !word.isEmpty { words.append(word) }
        return words
    }

    struct Pair {
        let old: Int
        let new: Int
        let oldSpans: [DiffSpan]
        let newSpans: [DiffSpan]
    }

    /// The removed and added lines of one run that are a line changed in
    /// place, in order, with their changed words.
    static func pairs(_ old: [String], _ new: [String]) -> [Pair] {
        var pairs: [Pair] = []
        var next = 0
        // A run of thousands of lines is a rewrite; it is not searched.
        guard old.count <= 2000, new.count <= 2000 else { return pairs }
        let oldWords = old.map(words)
        for (j, line) in new.enumerated() where next < old.count {
            let newWords = words(line)
            for i in next ..< min(next + 4, old.count) {
                guard let (oldSpans, newSpans) = compare(oldWords[i], newWords) else { continue }
                pairs.append(Pair(old: i, new: j, oldSpans: oldSpans, newSpans: newSpans))
                next = i + 1
                break
            }
        }
        return pairs
    }

    /// The spans of two lines, or `nil` when they have too little in common
    /// to be one line changed.
    private static func compare(_ old: [String], _ new: [String]) -> ([DiffSpan], [DiffSpan])? {
        let edits = edits(old, new) { $0.utf8.elementsEqual($1.utf8) }
        func letters(_ words: [String]) -> Int { words.reduce(0) { $0 + ($1.first?.isWhitespace == true ? 0 : $1.count) } }
        let common = edits.reduce(0) { sum, edit in
            if case let .same(a, _) = edit, old[a].first?.isWhitespace != true { return sum + old[a].count }
            return sum
        }
        guard common * 10 >= (letters(old) + letters(new)) * 2 else { return nil }

        var left = Spans()
        var right = Spans()
        var index = 0
        while index < edits.count {
            if case let .same(a, b) = edits[index] {
                left.add(old[a], changed: false)
                right.add(new[b], changed: false)
                index += 1
                continue
            }
            var gone = ""
            var come = ""
            run: while index < edits.count {
                switch edits[index] {
                case let .removed(a): gone += old[a]
                case let .added(b): come += new[b]
                case .same: break run
                }
                index += 1
            }
            left.add(gone, changed: true)
            right.add(come, changed: true)
        }
        return (left.spans, right.spans)
    }

    private struct Spans {
        var spans: [DiffSpan] = []

        mutating func add(_ text: String, changed: Bool) {
            if let last = spans.last, last.changed == changed {
                spans[spans.count - 1] = DiffSpan(last.text + text, changed: changed)
            } else {
                spans.append(DiffSpan(text, changed: changed))
            }
        }
    }

    /// The character ranges of the changed spans, an empty one for a point.
    static func changedRanges(_ spans: [DiffSpan]) -> [Range<Int>] {
        var at = 0
        var ranges: [Range<Int>] = []
        for span in spans {
            let end = at + span.text.count
            if span.changed { ranges.append(at ..< end) }
            at = end
        }
        return ranges
    }

    /// The line as spans, with the given ranges as changed.
    static func marked(_ line: String, _ ranges: [Range<Int>]) -> [DiffSpan] {
        let characters = Array(line)
        var spans: [DiffSpan] = []
        var at = 0
        for range in ranges.sorted(by: { ($0.lowerBound, $0.upperBound) < ($1.lowerBound, $1.upperBound) }) {
            let from = max(at, min(range.lowerBound, characters.count))
            let to = max(from, min(range.upperBound, characters.count))
            if from > at { spans.append(DiffSpan(String(characters[at ..< from]))) }
            spans.append(DiffSpan(String(characters[from ..< to]), changed: true))
            at = to
        }
        if at < characters.count || spans.isEmpty { spans.append(DiffSpan(String(characters[at...]))) }
        return spans
    }

    /// Long unchanged words become "…", keeping those next to a changed span.
    /// A line with no changed span keeps its start.
    static func clip(_ spans: [DiffSpan]) -> [DiffSpan] {
        let keep = contextCharacters
        let marked = spans.contains(where: \.changed)
        return spans.enumerated().map { index, span in
            guard !span.changed else { return span }
            let head = marked ? (index > 0 ? keep : 0) : 2 * keep
            let tail = marked && index < spans.count - 1 ? keep : 0
            guard span.text.count > head + tail + 8 else { return span }
            return DiffSpan(start(of: span.text, head) + "…" + end(of: span.text, tail))
        }
    }

    /// About `count` characters from the start, cut at a space when one is near.
    private static func start(of text: String, _ count: Int) -> String {
        let part = text.prefix(count)
        if let space = part.lastIndex(of: " "), part.distance(from: space, to: part.endIndex) <= 10 {
            return String(part[...space])
        }
        return String(part)
    }

    /// About `count` characters from the end, cut at a space when one is near.
    private static func end(of text: String, _ count: Int) -> String {
        let part = text.suffix(count)
        if let space = part.firstIndex(of: " "), part.distance(from: part.startIndex, to: space) < 10 {
            return String(part[space...])
        }
        return String(part)
    }
}
