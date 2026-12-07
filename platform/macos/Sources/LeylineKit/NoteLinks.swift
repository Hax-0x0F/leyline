import Foundation
import LeylineFFI

// Links in notes (ADR 0018, decided on 2026-12-04). The core finds and
// resolves them; this file decides what a click on one does, and prepares
// a note's text so that a rendered link can be tied to the core's link
// without guessing. Nothing here opens anything, and nothing connects.

/// What a click on an object link opens inside Leyline.
public enum ObjectTarget: Equatable, Sendable {
    /// A resource's details.
    case resource(file: String)
    /// A procedure, for reading.
    case document(path: String)
    /// A space's overview, or a location's.
    case overview(space: String, locationFile: String?)
    /// An object that has no view in this version: a route, network or event.
    case noView(kind: String?, path: String)

    /// The view for an object of `kind` in the file at `path`
    /// (`spaces/<space>/space.yml`, `spaces/<space>/locations/<name>.yml`).
    public static func make(kind: String?, path: String) -> ObjectTarget {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        switch kind {
        case "resource": return .resource(file: path)
        case "procedure": return .document(path: path)
        case "space":
            if parts.count == 3, parts[0] == "spaces", parts[2] == "space.yml" { return .overview(space: parts[1], locationFile: nil) }
        case "location":
            if parts.count == 4, parts[0] == "spaces", parts[2] == "locations" { return .overview(space: parts[1], locationFile: path) }
        default: break
        }
        return .noView(kind: kind, path: path)
    }
}

/// What is said next to a link that opened an object, in the object's tab.
public enum LinkNotice: Equatable, Sendable {
    /// The link's path is out of date; `destination` is what it should be.
    case outOfDate(destination: String)
    /// The access entry that the link names is gone, so the resource opened.
    case accessMissing(access: String)
}

/// What a click on a link in a note does. Web and mail links are not here:
/// they are shown to the person first, as before.
public enum LinkClick: Equatable, Sendable {
    /// Open an object. `access` names the entry to select, if it exists.
    case object(ObjectTarget, access: String?, notice: LinkNotice?)
    /// Open another note.
    case note(path: String)
    /// Leads nowhere: say so, with the core's suggestions.
    case broken(BrokenLink, suggestions: [String])
    /// Nothing opens inside Leyline.
    case none

    public init(_ link: NoteLink) {
        switch link.state {
        case let .object(path, kind, stale, accessMissing):
            var access: String?
            var notice: LinkNotice?
            if case let .object(_, _, named) = link.target, let named {
                if accessMissing { notice = .accessMissing(access: named) } else { access = named }
            }
            if let stale { notice = .outOfDate(destination: stale) }
            self = .object(ObjectTarget.make(kind: kind, path: path), access: access, notice: notice)
        case let .note(path):
            self = .note(path: path)
        case let .broken(reason, suggestions):
            self = .broken(reason, suggestions: suggestions)
        case .notResolved:
            self = .none
        }
    }
}

/// How a link is marked in the text, in words as well as colour.
public enum LinkMark: Equatable, Sendable {
    case plain
    case outOfDate
    case broken

    public init(_ link: NoteLink) {
        switch link.state {
        case .broken: self = .broken
        case let .object(_, _, stale, _): self = stale == nil ? .plain : .outOfDate
        default: self = .plain
        }
    }
}

public extension NoteLink {
    /// What the link names, for a tooltip and for VoiceOver. Names come from
    /// the note, so they are made safe for one line.
    var summary: String {
        switch target {
        case let .object(path, _, access):
            access.map { "\(SafeText.line(path)) · \(SafeText.line($0))" } ?? SafeText.line(path)
        case let .note(path, _): SafeText.line(path)
        case let .web(url): SafeText.line(url)
        case let .mail(address): SafeText.line(address)
        case .other: ""
        }
    }
}

/// A note's text with the destination of each object and note link replaced
/// by a marker, so that the rendered text and the core's links match one to
/// one. Parsing Markdown again to find links would disagree with the core on
/// escapes, entities and non-ASCII paths.
///
/// The marker's scheme is random for each text, so a note that holds the
/// same words in its own link cannot pass for one.
public struct LinkedMarkdown: Sendable {
    public let text: String
    /// The scheme of the markers; give it to `Inline.runs`.
    public let scheme: String
    /// The core's links, by the number in a marker.
    public let links: [NoteLink]

    /// Replaces the destination of each inline object or note link. A link
    /// whose range does not fit the text, or overlaps another, is left as
    /// written: it stays plain text that opens nothing.
    public init(source: String, links: [NoteLink], scheme: String = LinkedMarkdown.randomScheme()) {
        var bytes = Array(source.utf8)
        var candidates: [(index: Int, start: Int, end: Int)] = []
        for (index, link) in links.enumerated() where link.form == .inline {
            switch link.target {
            case .object, .note: break
            default: continue
            }
            guard let start = Int(exactly: link.destinationStart), let end = Int(exactly: link.destinationEnd),
                  start <= end, end <= bytes.count else { continue }
            candidates.append((index, start, end))
        }
        candidates.sort { $0.start > $1.start }
        var floor = bytes.count
        for c in candidates where c.end <= floor {
            bytes.replaceSubrange(c.start ..< c.end, with: Array("\(scheme):\(c.index)".utf8))
            floor = c.start
        }
        self.text = String(decoding: bytes, as: UTF8.self)
        self.scheme = scheme
        self.links = links
    }

    /// Letters only, so it is a valid scheme.
    public static func randomScheme() -> String {
        "leyline" + String((0 ..< 12).map { _ in "abcdefghijklmnopqrstuvwxyz".randomElement() ?? "x" })
    }

    /// The number in a marker, if `url` is one of this text's markers.
    public func index(of url: URL) -> Int? {
        let prefix = scheme + ":"
        let text = url.absoluteString
        guard text.hasPrefix(prefix), let index = Int(text.dropFirst(prefix.count)), links.indices.contains(index) else { return nil }
        return index
    }
}

// MARK: - Saving what a person confirmed

/// What one call to the core's save of link fixes gave, without the
/// core's types that a test cannot make.
public struct LinkSaveReport: Sendable {
    public var saved: [SavedLinkNote]
    public var failed: [FailedLinkNote]
    /// What the shell made from the workspace read again, off the main
    /// thread; `nil` in a test.
    public var prepared: (any Sendable)?

    public init(saved: [SavedLinkNote], failed: [FailedLinkNote], prepared: (any Sendable)? = nil) {
        self.saved = saved
        self.failed = failed
        self.prepared = prepared
    }
}

/// One try to save.
public enum LinkSaveStep: Sendable {
    case saved(LinkSaveReport)
    /// Nothing was written; the texts look like they hold secrets.
    case suspected([NoteSuspectedSecrets])
    /// Nothing was written.
    case refused(NoteWriteError)
}

/// What the person is asked in a flow that saves link fixes.
@MainActor
public protocol LinkPrompts {
    /// Shows every change of `edits` and asks. The only way to a save.
    func confirmChanges(_ edits: [LinkEdit]) async -> Bool
    /// Shows the places per note, and asks whether to save anyway. The
    /// default is not to.
    func confirmSecrets(_ notes: [NoteSuspectedSecrets]) async -> Bool
    /// Nothing was saved, and why.
    func refused(_ error: NoteWriteError) async
}

public enum LinkFixOutcome: Sendable {
    case cancelled
    case refused
    case saved(LinkSaveReport)
}

public enum LinkFlow {
    /// Fixes links: shows the changes, saves only after the person confirms,
    /// and sends the set again with the check for secrets off only if the
    /// person chose to. Edits with no change are left out first.
    @MainActor
    public static func fix(
        _ edits: [LinkEdit],
        prompts: some LinkPrompts,
        save: (_ edits: [LinkEdit], _ acceptSecrets: Bool) async -> LinkSaveStep
    ) async -> LinkFixOutcome {
        let edits = edits.filter { !$0.changes.isEmpty }
        guard !edits.isEmpty else { return .cancelled }
        guard await prompts.confirmChanges(edits) else { return .cancelled }
        return await run(edits, prompts: prompts, save: save)
    }

    /// The save loop of a set that the person has confirmed.
    @MainActor
    static func run(
        _ edits: [LinkEdit],
        prompts: some LinkPrompts,
        save: (_ edits: [LinkEdit], _ acceptSecrets: Bool) async -> LinkSaveStep
    ) async -> LinkFixOutcome {
        var accept = false
        while true {
            switch await save(edits, accept) {
            case let .saved(report):
                return .saved(report)
            case let .suspected(notes):
                guard await prompts.confirmSecrets(notes) else { return .cancelled }
                accept = true
            case let .refused(error):
                await prompts.refused(error)
                return .refused
            }
        }
    }
}

// MARK: - Renaming or moving a note

/// One note of a move whose links change.
public struct MoveRow: Equatable, Sendable {
    public var path: String
    public var changes: [LinkChange]
}

/// What the sheet of a rename or move shows: the notes that link to the
/// note, with their changes, and what cannot be fixed.
public struct NoteMoveSheet: Equatable, Sendable {
    public let proposal: NoteMoveProposal
    /// The note's own links that change for its new folder.
    public let own: [LinkChange]
    /// Other notes, with the links that point at the note.
    public let rows: [MoveRow]
    /// Procedures that link to the note: Leyline does not write them.
    public let unfixed: [String]

    public init(_ proposal: NoteMoveProposal) {
        self.proposal = proposal
        own = proposal.own?.changes ?? []
        rows = proposal.edits.filter { !$0.changes.isEmpty }.map { MoveRow(path: $0.path, changes: $0.changes) }
        unfixed = proposal.unfixed
    }

    /// Whether there is anything to fix, so that a choice is worth asking.
    public var hasLinks: Bool { !own.isEmpty || !rows.isEmpty || !unfixed.isEmpty }
    public var fixableCount: Int { own.count + rows.reduce(0) { $0 + $1.changes.count } }

    /// The proposal to send for a choice: without fixing, nothing but the
    /// move itself.
    public func proposal(fixing: Bool) -> NoteMoveProposal {
        guard !fixing else { return proposal }
        var plain = proposal
        plain.own = nil
        plain.edits = []
        return plain
    }

    /// Notes of the proposal that are open with unsaved changes, by path.
    public func affected(amongUnsaved unsaved: Set<String>) -> [String] {
        rows.map(\.path).filter { unsaved.contains($0) }
    }
}

public enum MoveChoice: Equatable, Sendable {
    case moveAndFix
    case moveOnly
    case cancel
}

@MainActor
public protocol MovePrompts: LinkPrompts {
    func choose(_ sheet: NoteMoveSheet) async -> MoveChoice
}

public enum NoteMoveOutcome: Sendable {
    case cancelled
    case refused
    case moved(LinkSaveReport, fixed: Bool)
}

public extension LinkFlow {
    /// Asks what to do about links, then moves the note. With no links to
    /// fix there is nothing to ask: the move needs one confirmation, from
    /// the caller. Secrets are handled as for any fix.
    @MainActor
    static func move(
        _ sheet: NoteMoveSheet,
        prompts: some MovePrompts,
        save: (_ proposal: NoteMoveProposal, _ acceptSecrets: Bool) async -> LinkSaveStep
    ) async -> NoteMoveOutcome {
        let choice = await prompts.choose(sheet)
        guard choice != .cancel else { return .cancelled }
        let fixing = choice == .moveAndFix
        let proposal = sheet.proposal(fixing: fixing)
        var accept = false
        while true {
            switch await save(proposal, accept) {
            case let .saved(report):
                return .moved(report, fixed: fixing)
            case let .suspected(notes):
                guard await prompts.confirmSecrets(notes) else { return .cancelled }
                accept = true
            case let .refused(error):
                await prompts.refused(error)
                return .refused
            }
        }
    }
}

// MARK: - Inserting a link

/// What a person chose in the workspace to link to.
public enum LinkPick: Equatable, Sendable {
    case resource(id: String, name: String)
    case access(id: String, name: String, access: String)
    case note(path: String, title: String)
}

public enum LinkInsertion {
    /// The Markdown to insert for `pick` in the note at `note`: the standard
    /// inline link, with no new syntax. `selection` becomes the link's text
    /// when it is one line; otherwise the chosen name is the text. `nil` if
    /// the core cannot give a destination, such as a resource that has no id
    /// or an access entry it no longer has.
    public static func markdown(
        _ pick: LinkPick, from note: String, selection: String,
        destination: (_ id: String, _ access: String?) -> String?
    ) -> String? {
        let chosen: String
        let target: String?
        switch pick {
        case let .resource(id, name):
            chosen = name
            target = destination(id, nil)
        case let .access(id, name, access):
            chosen = "\(name) (\(access))"
            target = destination(id, access)
        case let .note(path, title):
            chosen = title
            target = noteLinkDestination(from: note, to: path)
        }
        guard let target else { return nil }
        let typed = selection.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = typed.isEmpty || typed.contains("\n") || typed.contains("\r") ? SafeText.line(chosen) : typed
        return markdownLink(text: text, destination: target)
    }

    /// `range` limited to a text of `length` UTF-16 units. A range that
    /// starts at the end stays there. `NSIntersectionRange` would move such
    /// an empty range to location 0, which put a link at the start of the
    /// note whenever the caret stood at its end (F-LINK2).
    public static func clamped(_ range: NSRange, toLength length: Int) -> NSRange {
        let location = min(max(range.location, 0), length)
        return NSRange(location: location, length: min(max(range.length, 0), length - location))
    }

    /// The text to insert at `location` in `text`: `markdown`, with a space
    /// before it when the character before `location` is not whitespace, so
    /// a link after "first." does not run into it (GUI round 5b). Nothing is
    /// added at the start of the text or after a space or a line break.
    public static func spaced(_ markdown: String, at location: Int, in text: NSString) -> String {
        guard location > 0, location <= text.length else { return markdown }
        // A lone surrogate (nil) ends a character that is not whitespace,
        // such as an emoji.
        let before = UnicodeScalar(text.character(at: location - 1))
        if let before, CharacterSet.whitespacesAndNewlines.contains(before) { return markdown }
        return " " + markdown
    }

    /// Whether `selection` can be the link's text. A selection over several
    /// lines is kept, and the link goes after it.
    public static func replacesSelection(_ selection: String) -> Bool {
        let typed = selection.trimmingCharacters(in: .whitespacesAndNewlines)
        return !typed.isEmpty && !typed.contains("\n") && !typed.contains("\r")
    }
}
