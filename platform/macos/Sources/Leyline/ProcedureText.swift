import Foundation
import LeylineFFI
import LeylineKit

/// Text of creating and editing procedures (issue #98). These strings live
/// in their own catalogue, Resources/Procedures.xcstrings (table
/// "Procedures"), so that other work on the shell can add strings elsewhere
/// without touching them.
func LP(_ key: String) -> String {
    L10n.bundle.localizedString(forKey: key, value: nil, table: "Procedures")
}

/// A formatted string from the Procedures catalogue.
func LPf(_ key: String, _ args: CVarArg...) -> String {
    String(format: LP(key), locale: L10n.locale, arguments: args)
}

/// What the shell says about procedures. The core decides what can be
/// saved; this only puts it in words.
enum ProcedureText {
    /// The section headings stay in English in the file, because the check
    /// reads them (data model, Procedures). Shown while the text is edited.
    static var headingsHint: String {
        LP("Section headings start with English words, such as “## Steps”, because the check looks for them. You can add your own words after them.")
    }

    /// Why a procedure cannot be edited, when the workspace can be written.
    static var notChecked: String {
        LP("This procedure does not pass its checks, so Leyline does not edit it. Fix the problems below in another editor first.")
    }

    /// A space's name for a pop-up, or the shared procedures.
    @MainActor
    static func spaceName(_ folder: String?, in workspace: LoadedWorkspace) -> String {
        folder.map { workspace.spaceName($0) } ?? LP("Shared by every space")
    }

    /// The title of a failed save of `title`.
    static func notSaved(_ title: String) -> String { LPf("“%@” was not saved", D(title)) }

    /// A copy's title after a conflict, as for a note.
    static func copyTitle(_ title: String) -> String { NoteText.copyTitle(title) }

    /// A procedure's text that looks like a secret, as for a note.
    static var secretTitle: String { LP("This procedure may contain a secret") }

    static var secretInfo: String {
        LP("Procedures are not for secrets: everyone with access to the workspace can read them, and a saved secret can stay in copies and history. Remove it and refer to a vault item instead, or save anyway if this is a false alarm.")
    }

    /// The fields that look like secrets, by their labels in the form.
    static func secretFields(_ found: [SuspectedField], limit: Int = 8) -> String {
        var lines = found.prefix(limit).map { field -> String in
            let name = switch field.field.split(separator: "/").first.map(String.init) ?? "" {
            case "title": LP("Title")
            case "owner": LP("Owner")
            case "applies_to": LP("Applies to")
            default: SafeText.line(field.field)
            }
            return "• " + (field.inForm ? name : LPf("%@ (not in the form: fix it in another editor)", name))
        }
        if found.count > limit { lines.append(LPf("and %lld more", Int64(found.count - limit))) }
        return lines.joined(separator: "\n")
    }

    /// An error of a save as words, after the core's reason.
    static func reason(_ error: ObjectWriteError) -> String {
        switch error {
        case .NotAnObject(.badName):
            LP("The name has characters that a file name cannot have, such as a leading dot, : or a control character.")
        case .NotAnObject(.noSuchSpace):
            LP("The space is not in the workspace any more.")
        case .NotAnObject:
            LP("Leyline saves procedures only in a space’s procedures folder or in the shared procedures folder.")
        case let .Invalid(problems):
            problems.prefix(3).map { "\($0.displayText) \($0.displayFix)" }.joined(separator: "\n")
        case let .SuspectedSecretsInText(found):
            NoteText.secrets(found)
        default:
            ObjectText.reason(error)
        }
    }

    /// The same error as a note's save gives, for the note editor, which
    /// edits a procedure's text as a note's.
    static func noteError(_ error: ObjectWriteError) -> NoteWriteError {
        switch error {
        case let .NotWritable(refusal): .NotWritable(refusal: refusal)
        case let .Conflict(kind, current, other, isFolder, kept, written):
            .Conflict(kind: kind, currentVersion: current, otherName: other, otherIsFolder: isFolder, keptFile: kept, written: written)
        case let .SuspectedSecretsInText(found): .SuspectedSecrets(found: found)
        case let .TooLarge(limit): .TooLarge(limit: limit)
        case let .Unsafe(kind): .Unsafe(kind: kind)
        case .NotText: .NotText
        case .NoSpace: .NoSpace
        case .BadVersion: .BadVersion
        case let .GitOperation(operation): .GitOperation(operation: operation)
        case let .ConflictMarkers(line, onDisk): .ConflictMarkers(line: line, onDisk: onDisk)
        default: .Other(message: reason(error))
        }
    }
}
