import Foundation
import LeylineFFI

/// One row of Open Quickly: something that opens, with the best match for it.
public struct PaletteItem: Equatable, Sendable {
    /// What opens.
    public var target: OpenTarget
    /// The best match for the target.
    public var hit: SearchHit
    /// Higher is better.
    public var score: Int
}

/// Orders the core's search matches for Open Quickly. The core returns
/// matches in file order; a person typing a name expects that name first.
/// Each target is listed once, with its best match.
public enum PaletteRanking {
    /// How well one match fits the query.
    public static func score(_ hit: SearchHit, query: String) -> Int {
        let q = TreeFilter.fold(query.trimmingCharacters(in: .whitespacesAndNewlines))
        var score: Int
        switch hit.field {
        case "name", "title":
            let name = TreeFilter.fold(hit.text)
            if name == q {
                score = 100
            } else if name.hasPrefix(q) {
                score = 80
            } else {
                score = 60
            }
        case "text":
            score = 20
        default:
            score = 40
        }
        score += kindBonus(hit.kind)
        return score
    }

    static func kindBonus(_ kind: FoundKind) -> Int {
        switch kind {
        case .resource: 5
        case .space, .location: 4
        case .procedure: 3
        case .note: 2
        case .route, .network, .event: 1
        case .workspace, .unknown: 0
        }
    }

    /// The score of a row for one of a resource's access entries in Open
    /// Quickly (ADR 0020: the palette offers each entry directly). It sorts
    /// just above its resource when a word of the query names the entry, by
    /// its id, a word of its label or its protocol, as in "pve ssh";
    /// otherwise just below it.
    public static func accessScore(resource: Int, id: String, label: String?, protocolName: String, query: String) -> Int {
        let names = Set(([id, protocolName] + words(label ?? "")).map(TreeFilter.fold))
        let named = words(query).contains { word in names.contains(word) }
        return named ? resource + 1 : resource - 1
    }

    /// The words of a query, folded.
    static func words(_ query: String) -> [String] {
        TreeFilter.fold(query).split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }

    /// What to ask the core for: the whole query, as typed. The core finds
    /// the files that have every word, ignoring case but not diacritics, so
    /// `zazolc` would not find "Zażółć". More than `maxSearchWords()`
    /// different words find nothing (`SearchOutcome.tooManyWords`).
    public static func searchTerm(_ query: String) -> String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func rank(_ hits: [SearchHit], query: String) -> [PaletteItem] {
        var best: [OpenTarget: PaletteItem] = [:]
        var order: [OpenTarget] = []
        for hit in hits {
            let s = score(hit, query: query)
            if let existing = best[hit.target] {
                if s > existing.score { best[hit.target] = PaletteItem(target: hit.target, hit: hit, score: s) }
            } else {
                best[hit.target] = PaletteItem(target: hit.target, hit: hit, score: s)
                order.append(hit.target)
            }
        }
        // Stable: equal scores keep the core's file order.
        return order.enumerated()
            .compactMap { index, target in best[target].map { (index, $0) } }
            .sorted { a, b in a.1.score != b.1.score ? a.1.score > b.1.score : a.0 < b.0 }
            .map(\.1)
    }
}
