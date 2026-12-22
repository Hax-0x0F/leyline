import Foundation
import LeylineFFI

// What the merge sheet knows, without any view or words (ADR 0033, section
// 10): the core's plan, the sides the person chose and the core's preview for
// them. Nothing is chosen here: a side is in `picks` only after the person
// picked it.

/// A choice with the file it is in.
public struct MergeChoiceRow: Identifiable, Equatable, Sendable {
    public let path: String
    public let choice: MergeChoiceInfo
    public var id: UInt32 { choice.id }
}

/// One change that was combined, for its line.
public struct MergeCombinedItem: Equatable, Sendable {
    public let place: MergePlace
    public let by: MergeChangedBy
}

/// What was combined in one object, note or file: one line of the sheet.
public struct MergeCombinedRow: Identifiable, Equatable, Sendable {
    public let path: String
    public let items: [MergeCombinedItem]
    public var id: String { path }
}

public struct MergeSheetState: Sendable {
    public private(set) var plan: MergePlanInfo
    public private(set) var picks: [UInt32: MergeSide] = [:]
    /// The preview for `previewPicks`; `nil` until one was read.
    public private(set) var preview: MergePreviewInfo?
    private var previewPicks: [MergePick] = []

    public init(plan: MergePlanInfo) { self.plan = plan }

    /// The plan read again, such as after a file was resolved by hand or the
    /// repository changed. A choice stays only if its place and all three of
    /// its texts are as the person saw them.
    public mutating func replace(plan new: MergePlanInfo) {
        let old = Self.rows(plan)
        var kept: [UInt32: MergeSide] = [:]
        for row in Self.rows(new) {
            guard let same = old.first(where: { Self.same($0, row) }), let side = picks[same.id] else { continue }
            kept[row.id] = side
        }
        plan = new
        picks = kept
        preview = nil
        previewPicks = []
    }

    public mutating func pick(_ id: UInt32, _ side: MergeSide) {
        guard choices.contains(where: { $0.id == id }) else { return }
        picks[id] = side
    }

    /// Keeps a preview, with the picks it was made for.
    public mutating func set(preview: MergePreviewInfo, for picks: [MergePick]) {
        self.preview = preview
        previewPicks = picks
    }

    /// The picks as the core takes them, in the order of their ids.
    public var picked: [MergePick] {
        picks.keys.sorted().map { MergePick(id: $0, side: picks[$0]!) }
    }

    /// Every place that needs a choice, in the order of the files.
    public var choices: [MergeChoiceRow] { Self.rows(plan) }

    public var open: Int { choices.filter { picks[$0.id] == nil }.count }

    /// Files that are not Leyline's, or cannot be read as text: they are
    /// resolved in the old view, and Finish waits for them.
    public var byHand: [String] { plan.files.filter { $0.byHand != nil }.map(\.path) }

    /// One row per file with what was combined in it. A file holds one
    /// object or one note, so this is one line per object.
    public var combined: [MergeCombinedRow] {
        plan.files.compactMap { file in
            guard !file.changes.isEmpty else { return nil }
            return MergeCombinedRow(path: file.path, items: file.changes.map { MergeCombinedItem(place: $0.place, by: $0.by) })
        }
    }

    /// Whether the preview is for the picks as they are now.
    public var previewIsCurrent: Bool { preview != nil && previewPicks == picked }

    /// Files whose choices do not fit together.
    public var unfit: [String] { previewIsCurrent ? preview?.unfit ?? [] : [] }

    /// The errors of Leyline's check on the merged files.
    public var problems: [MergeProblemInfo] { previewIsCurrent ? preview?.problems ?? [] : [] }

    /// Files that another program changed while the merge waited.
    public var edited: [String] { previewIsCurrent ? preview?.edited ?? [] : [] }

    /// What the preview makes of `path`.
    public func result(_ path: String) -> MergeResultInfo? {
        previewIsCurrent ? preview?.results.first { $0.path == path } : nil
    }

    /// Finish: every choice made, nothing left to resolve by hand, and the
    /// core says that the result of exactly these picks passes.
    public var canFinish: Bool {
        open == 0 && byHand.isEmpty && previewIsCurrent && preview?.canFinish == true
    }

    private static func rows(_ plan: MergePlanInfo) -> [MergeChoiceRow] {
        plan.files.flatMap { file in file.choices.map { MergeChoiceRow(path: file.path, choice: $0) } }
    }

    private static func same(_ a: MergeChoiceRow, _ b: MergeChoiceRow) -> Bool {
        a.path == b.path && a.choice.place == b.choice.place && a.choice.why == b.choice.why
            && a.choice.base == b.choice.base && a.choice.mine == b.choice.mine && a.choice.theirs == b.choice.theirs
    }
}

/// The name of the object or note in a text, for the sheet's headings: the
/// top-level `name` or `title`, or a note's first heading. A merge that
/// waits leaves conflict markers in the files, so the name comes from one
/// side's version and not from the loaded workspace.
public enum MergeNames {
    public static func name(in text: String?) -> String? {
        guard let text else { return nil }
        var heading: String?
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            for key in ["name:", "title:"] where line.hasPrefix(key) {
                let value = line.dropFirst(key.count).trimmingCharacters(in: .whitespaces)
                let plain = value.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                if !plain.isEmpty { return plain }
            }
            if heading == nil, line.hasPrefix("# ") {
                heading = line.dropFirst(2).trimmingCharacters(in: .whitespaces)
            }
        }
        return heading
    }

    /// A section's heading without its `#` marks; `nil` for the text before
    /// the first heading. `(body) ` marks a section of a procedure.
    public static func heading(_ name: String) -> String? {
        var text = name[...]
        if text.hasPrefix("(body)") { text = text.dropFirst("(body)".count) }
        let plain = text.drop { $0 == " " || $0 == "#" }.trimmingCharacters(in: .whitespaces)
        return plain.isEmpty ? nil : plain
    }
}
