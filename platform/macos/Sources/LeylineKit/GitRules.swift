import Foundation

/// Rules of the git sheets that need no AppKit, so they can be tested
/// (ADR 0025). The core runs git and decides what is allowed; these only
/// shape what the shell shows.
public enum GitRules {
    /// Whether a name and an e-mail address can be an author, so the
    /// shell can dim Save until they can. The core decides
    /// (`GitAuthor::check`) and takes the trimmed values: not empty, at
    /// most 256 bytes, no control characters, `<` or `>`, and an address
    /// with `@` and no space.
    public static func authorIsComplete(name: String, email: String) -> Bool {
        func good(_ text: String) -> Bool {
            !text.isEmpty && text.utf8.count <= 256
                && !text.unicodeScalars.contains { $0.properties.generalCategory == .control || $0 == "<" || $0 == ">" }
        }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let email = email.trimmingCharacters(in: .whitespacesAndNewlines)
        return good(name) && good(email) && email.contains("@") && !email.contains(where: \.isWhitespace)
    }

    /// The path in the workspace that a note link names, as the core
    /// resolves it (`links/target.rs`, `workspace_path`): relative to the
    /// note's folder, `.` and empty parts dropped, `..` going up. `nil` for
    /// an absolute path or one above the workspace.
    public static func missingPath(note: String, relative: String) -> String? {
        if relative.hasPrefix("/") || relative.hasPrefix("\\") { return nil }
        var parts = note.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        parts.removeLast()
        for part in relative.split(separator: "/", omittingEmptySubsequences: false) {
            switch part {
            case "", ".": continue
            case "..":
                guard !parts.isEmpty else { return nil }
                parts.removeLast()
            default: parts.append(String(part))
            }
        }
        return parts.joined(separator: "/")
    }

    /// A remote URL to show: without a user name or password. `ssh://` and
    /// other URLs lose what is before `@` in their host part; the scp form
    /// `user@host:path` becomes `host:path`. The core gives the push sheet
    /// its own shown URL; this is for URLs that only local state or an error
    /// carry.
    public static func shownURL(_ url: String) -> String {
        if let scheme = url.range(of: "://") {
            let rest = url[scheme.upperBound...]
            let hostEnd = rest.firstIndex(of: "/") ?? rest.endIndex
            let authority = rest[rest.startIndex ..< hostEnd]
            guard let at = authority.lastIndex(of: "@") else { return url }
            return String(url[..<scheme.upperBound]) + String(rest[rest.index(after: at)...])
        }
        // scp form: no slash before the first colon.
        if let colon = url.firstIndex(of: ":"), !url[..<colon].contains("/"), let at = url[..<colon].lastIndex(of: "@") {
            return String(url[url.index(after: at)...])
        }
        return url
    }

    /// The names that a suggested first line of a commit message names: the
    /// file names, without their extension, of the changed files in order,
    /// each once.
    public static func objectNames(_ paths: [String]) -> [String] {
        var names: [String] = []
        for path in paths {
            let file = path.split(separator: "/").last.map(String.init) ?? path
            let stem = file.contains(".") && !file.hasPrefix(".") ? String(file[..<file.lastIndex(of: ".")!]) : file
            // A space's front page and its space.yml are named by the space.
            let parts = path.split(separator: "/").map(String.init)
            let space = parts.first == "spaces" && parts.count > 2 ? parts[1] : nil
            let name = (stem == "README" || stem == "space") ? (space ?? stem) : stem
            if !names.contains(name) { names.append(name) }
        }
        return names
    }

    /// The entry of the core's suggestions (`GitRepo.noteSuggestions`) that
    /// certainly comes from git: the core puts the note git recorded first,
    /// then the notes with the same file name, which the link's own state
    /// lists. When git's note is also the first of those, the two lists
    /// are the same and no entry is marked, rather than a wrong one.
    public static func fromGit(withGit: [String], plain: [String]) -> String? {
        guard let first = withGit.first, first != plain.first else { return nil }
        return first
    }
}

/// A file with git's conflict markers, in parts: text both sides share, and
/// conflicts with this computer's and the remote's lines. The core merges
/// with `merge.conflictStyle=merge` and refuses a marker size other than 7,
/// so a conflict is `<<<<<<<`, `=======` and `>>>>>>>` at the start of a
/// line, without a base section.
public enum ConflictPart: Equatable, Sendable {
    case common(String)
    case conflict(ours: String, theirs: String)
}

public enum ConflictMarkers {
    /// The parts of `text`. A conflict whose markers do not close is kept
    /// as common text, so nothing is lost; the core refuses to save it.
    public static func parse(_ text: String) -> [ConflictPart] {
        var parts: [ConflictPart] = []
        var common = ""
        var ours = ""
        var theirs = ""
        var opening = ""
        var middle = ""
        enum Place { case common, ours, theirs }
        var place = Place.common
        for line in lines(text) {
            switch place {
            case .common:
                if isMarker(line, "<") {
                    place = .ours
                    opening = line
                    ours = ""
                    theirs = ""
                } else {
                    common += line
                }
            case .ours:
                if isMarker(line, "=") {
                    place = .theirs
                    middle = line
                } else {
                    ours += line
                }
            case .theirs:
                if isMarker(line, ">") {
                    if !common.isEmpty { parts.append(.common(common)) }
                    common = ""
                    parts.append(.conflict(ours: ours, theirs: theirs))
                    place = .common
                } else {
                    theirs += line
                }
            }
        }
        switch place {
        case .common: break
        case .ours: common += opening + ours
        case .theirs: common += opening + ours + middle + theirs
        }
        if !common.isEmpty { parts.append(.common(common)) }
        return parts
    }

    /// Whether any line of `text` is a conflict marker.
    public static func hasMarkers(_ text: String) -> Bool {
        lines(text).contains { isMarker($0, "<") || isMarker($0, "=") || isMarker($0, ">") }
    }

    /// The number of conflicts in `text`.
    public static func count(_ text: String) -> Int {
        parse(text).filter { if case .conflict = $0 { true } else { false } }.count
    }

    public enum Choice: Sendable {
        case ours, theirs, both
    }

    /// `text` with its conflict number `index` (from 0) replaced by the
    /// chosen side, or both, this computer's first. Other conflicts keep
    /// their markers.
    public static func resolve(_ text: String, conflict index: Int, with choice: Choice) -> String {
        // Walks the lines as `parse` does, so the other conflicts keep their
        // marker lines exactly as git wrote them.
        enum Place { case common, ours, theirs }
        var place = Place.common
        var seen = 0
        var out = ""
        var held = ""
        var ours = ""
        var theirs = ""
        for line in lines(text) {
            switch place {
            case .common:
                if isMarker(line, "<") {
                    place = .ours
                    held = line
                    ours = ""
                    theirs = ""
                } else {
                    out += line
                }
            case .ours:
                held += line
                if isMarker(line, "=") { place = .theirs } else { ours += line }
            case .theirs:
                held += line
                if isMarker(line, ">") {
                    if seen == index {
                        switch choice {
                        case .ours: out += ours
                        case .theirs: out += theirs
                        case .both: out += ours + theirs
                        }
                    } else {
                        out += held
                    }
                    seen += 1
                    place = .common
                } else {
                    theirs += line
                }
            }
        }
        if place != .common { out += held }
        return out
    }

    /// Lines with their line breaks.
    private static func lines(_ text: String) -> [String] {
        var out: [String] = []
        var current = ""
        for c in text {
            current.append(c)
            if c == "\n" || c == "\r\n" {
                out.append(current)
                current = ""
            }
        }
        if !current.isEmpty { out.append(current) }
        return out
    }

    /// Seven of `mark` at the start of the line, then the end of the line or
    /// a space (`=======` stands alone).
    private static func isMarker(_ line: String, _ mark: Character) -> Bool {
        let body = line.hasSuffix("\r\n") ? String(line.dropLast(2)) : line.hasSuffix("\n") ? String(line.dropLast()) : line
        let seven = String(repeating: mark, count: 7)
        guard body.hasPrefix(seven) else { return false }
        let rest = body.dropFirst(7)
        if mark == "=" { return rest.isEmpty }
        return rest.isEmpty || rest.first == " "
    }
}
