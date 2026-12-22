import Foundation
import LeylineFFI
import LeylineKit

/// Text of editing spaces and resources. These strings live in their own
/// catalogue, Resources/Objects.xcstrings (table "Objects"), so other work on
/// the shell can add strings elsewhere without touching them.
func LO(_ key: String) -> String {
    L10n.bundle.localizedString(forKey: key, value: nil, table: "Objects")
}

/// A formatted string from the Objects catalogue.
func LOf(_ key: String, _ args: CVarArg...) -> String {
    String(format: LO(key), locale: L10n.locale, arguments: args)
}

/// The bar above a note, space, location or resource says where it is
/// saved in one short line (HIG, Toolbars: short, scannable text). What the
/// person may want to know next is the help text, on hover and for
/// VoiceOver; only what needs attention now is a second line.
struct PlaceLine: Equatable {
    /// "File: spaces/lab/space.yml".
    let line: String
    /// Something to read now, such as a file where only a copy can be saved.
    var notice: String?
    /// Who gets a saved change.
    let help: String

    var text: String { notice.map { line + "\n" + $0 } ?? line }
}

/// What the shell says about editing a space or resource, and why a save
/// did not happen. The core decides (ADR 0023); this only puts it in words.
enum ObjectText {
    /// Why nothing in this workspace can be edited.
    static func refusal(_ refusal: WriteRefusal) -> String {
        switch refusal {
        case .archive:
            LF("This change cannot be saved in a .leyline file.")
        case let .readOnly(reasons) where reasons.contains(.notRead) || reasons.contains(.inStore):
            LF("This file opens read-only, so spaces and resources cannot be edited.") + " " + FileText.readOnly(reasons)
        case let .readOnly(reasons) where reasons.contains(.newerSchema):
            LO("This workspace opens read-only: some files have a newer schema or fields that this version of Leyline does not know. Spaces and resources cannot be edited.")
        case .readOnly:
            LO("This workspace opens read-only, so spaces and resources cannot be edited.")
        case .notFromFolder, .otherFolder:
            LO("Spaces and resources in this workspace cannot be edited.")
        }
    }

    /// The line above a space, location or resource: where it is saved, in
    /// one short line. Who gets a change is its help text.
    @MainActor
    static func place(path: String, in workspace: LoadedWorkspace, resource: Bool, location: Bool = false) -> PlaceLine {
        if workspace.isFile { return FileText.place(path: path, in: workspace) }
        return PlaceLine(line: Lf("File: %@", SafeText.line(path)), notice: nil,
                         help: audience(workspace.writing, resource: resource, location: location))
    }

    /// Who gets a saved space or resource: in a `.leyline` file, anyone who
    /// has the file; in a folder, as `audience(_ writing:resource:)` says.
    @MainActor
    static func audience(_ workspace: LoadedWorkspace, resource: Bool, location: Bool = false) -> String {
        workspace.isFile ? FileText.audience : audience(workspace.writing, resource: resource, location: location)
    }

    /// The same rules as for a note (`NoteText.audience`), in sentences that
    /// name what is being saved: Polish words them by the noun's gender.
    static func audience(_ writing: NoteWriting, resource: Bool, location: Bool = false) -> String {
        if location {
            if writing.gitRepositoryAbove {
                return LO("The location is in a git repository above this folder: others get it after a commit and push. Anyone with access to this folder may also see it at once.")
            }
            return writing.gitWorkingTree
                ? LO("Others get the location once you send your changes.")
                : LO("Anyone with access to this folder may see the location at once.")
        }
        if writing.gitRepositoryAbove {
            return resource
                ? LO("The resource is in a git repository above this folder: others get it after a commit and push. Anyone with access to this folder may also see it at once.")
                : LO("The space is in a git repository above this folder: others get it after a commit and push. Anyone with access to this folder may also see it at once.")
        }
        if writing.gitWorkingTree {
            return resource ? LO("Others get the resource once you send your changes.") : LO("Others get the space once you send your changes.")
        }
        return resource
            ? LO("Anyone with access to this folder may see the resource at once.")
            : LO("Anyone with access to this folder may see the space at once.")
    }

    // MARK: Fields

    /// A field of a space or resource, by its name in the file.
    static func field(_ key: String) -> String {
        switch key {
        case "name": LO("Name")
        case "type": LO("Type")
        case "category": LO("Category")
        case "platform": LO("Platform")
        case "version": LO("Version")
        case "model": LO("Model")
        case "serial": LO("Serial number")
        case "status": LO("Status")
        case "location": LO("Location")
        case "parent": LO("Parent")
        case "address": LO("Address")
        case "tags": LO("Tags")
        case "description": LO("Description")
        case "colour": LO("Colour")
        case "defaults": LO("Defaults for access entries")
        case "access": LO("Access entries")
        case "label": LO("Label")
        case "protocol": LO("Protocol")
        case "host": LO("Host")
        case "port": LO("Port")
        case "url": LO("URL")
        case "login": LO("Login")
        case "route": LO("Route")
        case "connector": LO("Connector")
        case "emergency": LO("Emergency access")
        case "id": LO("ID")
        default: D(key)
        }
    }

    /// An access entry for people, by its place in the form, its protocol
    /// and its id. Never by its label: the label may be the field that looks
    /// like a secret.
    static func entry(_ index: Int, _ form: AccessForm?) -> String {
        guard let form else { return LOf("Access entry %lld", Int64(index + 1)) }
        let name = Format.accessProtocol(form.protocol) + (form.id.map { ", " + D($0) } ?? "")
        return LOf("Access entry %lld (%@)", Int64(index + 1), name)
    }

    /// The heading of an access entry's section in the form: with its label,
    /// which the person sees in the form anyway.
    static func entryHeading(_ index: Int, _ form: AccessForm) -> String {
        let name = form.label.map(D) ?? Format.accessProtocol(form.protocol)
        return LOf("Access entry %lld (%@)", Int64(index + 1), name)
    }

    /// A field named by its JSON Pointer, such as “Access entry 2 (SSH):
    /// Label”. `access` is the form's entries, to name an entry.
    static func pointer(_ pointer: String, access: [AccessForm] = []) -> String {
        switch FieldPointer.place(pointer) {
        case let .object(key): return field(key)
        case let .access(index, key):
            let entry = entry(index, access.indices.contains(index) ? access[index] : nil)
            return key.map { "\(entry): \(field($0))" } ?? entry
        case let .defaults(proto, key):
            let name = FieldPointer.proto(named: proto).map(Format.accessProtocol) ?? D(proto)
            let defaults = LOf("Defaults for %@", name)
            return key.map { "\(defaults): \(field($0))" } ?? defaults
        case .unknown: return LO("The file")
        }
    }

    // MARK: Inherited values

    /// What an empty port field says it will use, or `nil` where Leyline
    /// chooses no port.
    static func portPlaceholder(_ source: InheritedValues.Source<UInt16>, _ proto: AccessProtocol) -> String? {
        let standard = InheritedValues.standardPort(proto).map(String.init)
        return switch source {
        case let .inherited(port, level): from(level, String(port))
        case .unset: standard.map { LOf("%@, the %@ default", $0, Format.accessProtocol(proto)) }
        case .locationOrSpace:
            standard.map { LOf("From the location or the space, or else %@", $0) } ?? LO("From the location or the space")
        case .unreadable: LO("Unknown: the defaults cannot be read")
        }
    }

    /// What an empty route field says it will use. `name` finds a route's
    /// name where only its id is known.
    static func routePlaceholder(_ source: InheritedValues.Source<InheritedValues.Route>,
                                 name: (String) -> String?) -> String {
        switch source {
        case let .inherited(route, level): from(level, D(route.name ?? name(route.id) ?? route.id))
        case .unset: LO("No route: connects directly")
        case .locationOrSpace: LO("From the location or the space, if they set one")
        case .unreadable: LO("Unknown: the defaults cannot be read")
        }
    }

    /// The login that None stands for, or `nil` when the pop-up's own words
    /// are all there is to say.
    static func inheritedLogin(_ source: InheritedValues.Source<LoginSuggestion>) -> String? {
        switch source {
        case let .inherited(login, level):
            let text = Format.login(login).joined(separator: ", ")
            return level == .location ? LOf("From the location: %@", text) : LOf("From the space: %@", text)
        case .unset: return nil
        case .locationOrSpace: return LO("The location or the space may set one.")
        case .unreadable: return LO("Unknown: the defaults cannot be read")
        }
    }

    private static func from(_ level: Level, _ value: String) -> String {
        level == .location ? LOf("%@, from the location", value) : LOf("%@, from the space", value)
    }

    /// What the choice of no login means where it is made, as a line under
    /// the pop-up, so that the pop-up's own value stays short (ADR 0033, #87;
    /// HIG, Pop-up buttons: keep the values short).
    static func noLoginNote(inherits: Bool, emergency: Bool, spaceDefaults: Bool = false) -> String {
        if emergency { return LO("Emergency access needs its own login.") }
        if spaceDefaults { return LO("A location may set one, or each person chooses.") }
        return inherits ? LO("From the defaults, or each person chooses.") : LO("Each person chooses when connecting.")
    }

    /// The choice of no login, worded for where it is made: in an access
    /// entry that inherits a login, in a space's defaults, where a location
    /// may still set one (the user's decision in issue #75), or where
    /// nothing is inherited.
    static func noLogin(inherits: Bool, emergency: Bool, spaceDefaults: Bool = false) -> String {
        if emergency { return LO("None (emergency access needs its own login)") }
        if spaceDefaults { return LO("None (a location may set one, or each person chooses)") }
        return inherits ? LO("None (from the defaults, or each person chooses)")
            : LO("None (each person chooses when connecting)")
    }

    // MARK: Suspected secrets

    /// The fields that look like secrets, at most `limit` of them: each
    /// field, its line and what it looks like, never the text. A field that
    /// the form does not show, such as one in `facts`, is named by its place
    /// in the file, and the person is told to fix it by hand in `path`.
    static func secrets(_ found: [SuspectedField], access: [AccessForm], path: String, limit: Int = 8) -> String {
        var lines = found.prefix(limit).map { field in
            field.inForm
                ? LOf("%@, line %lld: %@", pointer(field.field, access: access), Int64(field.line), NoteText.secret(field.kind))
                : LOf("%@ (not in the form), line %lld: %@", outside(field.field, access: access), Int64(field.line), NoteText.secret(field.kind))
        }
        if found.count > limit { lines.append(LOf("and %lld more", Int64(found.count - limit))) }
        var text = lines.joined(separator: "\n")
        if found.contains(where: { !$0.inForm }) {
            text += "\n\n" + LOf("A field that is not in the form cannot be changed here. Fix it by hand in %@.", SafeText.line(path))
        }
        return text
    }

    /// A field that the form does not show, by its keys in the file, such
    /// as “facts › banner”; an access entry is named as in the form.
    static func outside(_ pointer: String, access: [AccessForm]) -> String {
        let keys = pointer.split(separator: "/", omittingEmptySubsequences: false).dropFirst()
            .map { $0.replacingOccurrences(of: "~1", with: "/").replacingOccurrences(of: "~0", with: "~") }
        if keys.count >= 2, keys[0] == "access", let index = Int(keys[1]) {
            let entry = entry(index, access.indices.contains(index) ? access[index] : nil)
            let rest = keys.dropFirst(2)
            return rest.isEmpty ? entry : "\(entry): \(D(rest.joined(separator: " › ")))"
        }
        return D(keys.joined(separator: " › "))
    }

    // MARK: Refusals

    /// Why a space or resource cannot be shown in a form, from
    /// `editSpace`/`editResource`, with its title.
    static func notEditable(name: String, path: String, reason: NotEditableReason, generatedBy: String?) -> (title: String, info: String) {
        switch reason {
        case .generated:
            // A title and one sentence (ADR 0033, section 6; HIG, Alerts).
            let owner = generatedBy.map { LOf("It comes from %@, so change it there.", D($0)) }
                ?? LO("It comes from an inventory, so change it there.")
            return (LOf("“%@” is generated", name), owner)
        case .notChecked:
            return (LOf("“%@” cannot be edited here", name),
                    LO("The file does not pass its checks. Fix its problems first: the check report lists them."))
        default:
            return (LOf("“%@” cannot be edited here", name), LOf("Edit the file by hand: %@.", SafeText.line(path)))
        }
    }

    /// Why a save was refused because of how the file is written.
    static func notEditableOnSave(reason: NotEditableReason, field: String?, path: String, access: [AccessForm]) -> String {
        let named = field.map { pointer($0, access: access) } ?? LO("A value")
        let byHand = LOf("Make this change by hand in %@.", SafeText.line(path))
        switch reason {
        case .generated:
            return LO("The resource is generated by an inventory, which owns it.") + " " + byHand
        case .notChecked:
            return LO("The file does not pass its checks any more. Fix its problems by hand first.") + " " + byHand
        case .noSuchAccess:
            return LOf("The access entry “%@” is no longer in the file. Close the form, open the resource again, and edit it.", D(field ?? ""))
        case .flowOverLines:
            return LOf("“%@” is a list or mapping in brackets written over several lines. Leyline does not rewrite it.", named) + " " + byHand
        case .blockText:
            return LOf("“%@” is a block of text (written with | or >). Leyline does not rewrite it.", named) + " " + byHand
        case .reorder:
            return LOf("The order of the items in “%@” would change. Leyline does not reorder items.", named) + " " + byHand
        case .firstField:
            return LOf("“%@” is the first field of its list item, on the line of its “-”, so Leyline does not remove it.", named) + " " + byHand
        case .shape:
            return LOf("“%@” is written in a way that Leyline does not change.", named) + " " + byHand
        case .unverified:
            return LO("Leyline could not make the change so that the file reads back exactly as intended.") + " " + byHand
        }
    }

    /// Why a write failed, for an error that is not a conflict, a refusal
    /// of a field, invalid values or a secret.
    static func reason(_ error: ObjectWriteError) -> String {
        switch error {
        case let .NotWritable(refusal): return Self.refusal(refusal)
        case let .NotAnObject(reason):
            return switch reason {
            case .badName: LO("The name has characters that a file or folder name cannot have, such as a leading dot, : or a control character.")
            case .noSuchSpace: LO("The space is not in the workspace any more.")
            case .noSuchFile: LO("The file is not in the workspace any more.")
            case .badPath, .outsideLayout, .wrongKind: LO("Leyline saves only a space’s space.yml and the files in its resources folder.")
            }
        case let .BadForm(message): return LOf("The form does not fit the file’s rules: %@", SafeText.line(message))
        case let .Unsafe(kind):
            return switch kind {
            case .link: LO("A symbolic link is in the way. Leyline never writes through links.")
            case .hardLink: LO("The file has more than one hard link, so it may be a file from outside the workspace.")
            case .specialFile: LO("A device, socket or other special file is in the way.")
            case .notAFolder: LO("A file is where a folder should be.")
            case .readOnlyFile: LO("The file is read-only. If it should be edited, allow writing in its Get Info window in the Finder, or with chmod.")
            case .locked: LO("The file is locked. If it should be edited, unlock it in its Get Info window in the Finder.")
            }
        case .NotText: return LO("The file on disk is not UTF-8 text, so Leyline does not replace it.")
        case .NoSpace: return LO("The disk is full. Free some space and save again.")
        case let .TooLarge(limit): return LOf("The file would be larger than %lld KiB.", Int64(limit / 1024))
        case .BadVersion: return LO("Leyline could not tell which version of the file you edited. Close the form and edit again.")
        case let .GitOperation(operation): return gitOperation(operation)
        case let .ConflictMarkers(line, _):
            return LOf("The file on disk has git conflict markers from line %lld. Resolve the conflict with git or another editor first.", Int64(line))
        case let .Other(message): return SafeText.line(message)
        case let .NotEditable(reason, field, _):
            return notEditableOnSave(reason: reason, field: field, path: "", access: [])
        case let .NotCleared(path, reason, field, _):
            return notEditableOnSave(reason: reason, field: field, path: path, access: [])
        // Only a deletion's move to the Trash gives these; its flow says
        // what happened in its own words.
        case .Invalid, .Conflict, .SuspectedSecrets, .SuspectedSecretsInText, .LeftInTrash, .NotTrashed: return ""
        }
    }

    /// As `NoteText.gitOperation`, for spaces, resources and locations.
    static func gitOperation(_ operation: GitOperationKind) -> String {
        if operation == .merge { return LO("Changes are waiting to be combined. Nothing is saved until then.") }
        let name = switch operation {
        case .merge: "merge"
        case .rebase: "rebase"
        case .cherryPick: "cherry-pick"
        case .revert: "revert"
        }
        return LOf("A git %@ is in progress in this workspace’s repository. Nothing is saved until it is finished or aborted with git.", name)
    }

    // MARK: Conflicts

    /// What a conflict alert says while editing, and its buttons. The
    /// person's changes are never written over the file on disk.
    struct Conflict: Equatable {
        let title: String
        let info: String
        /// Reload and reapply; empty for an alert without it.
        let primary: String
        /// Reload and discard the changes.
        let destructive: String
    }

    static func conflict(kind: ConflictKind, name: String, kept: String?, written: Bool) -> Conflict {
        let keptText = kept.map { "\n\n" + LOf("Another version of the file was kept in %@.", SafeText.line($0)) } ?? ""
        if written {
            return Conflict(
                title: LOf("“%@” was saved, but changed on disk at the same time", name),
                info: LO("Your changes were saved. Another person or program changed the file at the same moment, and Leyline could not put their version back.") + keptText,
                primary: "", destructive: ""
            )
        }
        switch kind {
        case .removed:
            return Conflict(
                title: LOf("“%@” was removed on disk", name),
                info: LO("Another person or program removed this file after you started editing. Nothing was saved. Your changes are still in the form.") + keptText,
                primary: "", destructive: LO("Discard My Changes")
            )
        case .changed, .exists, .similarName:
            return Conflict(
                title: LOf("“%@” changed on disk", name),
                info: LO("Another person or program changed this file after you started editing. Nothing was saved and nothing was overwritten. Leyline can read the file again and put your changes back on it, for you to check and save.") + keptText,
                primary: LO("Reload and Reapply My Changes"), destructive: LO("Reload and Discard My Changes")
            )
        }
    }

    /// Why a new space or resource was not created, for a conflict.
    static func createConflict(kind: ConflictKind, other: String?, otherIsFolder: Bool) -> String {
        switch (kind, otherIsFolder) {
        case (.similarName, true):
            LOf("A folder named “%@” differs only in case or accents from the name this needs. Choose another name.", D(other ?? ""))
        case (.similarName, false):
            LOf("A file named “%@” differs only in case or accents from the name this needs. Choose another name.", D(other ?? ""))
        case (.exists, true):
            LOf("A folder named “%@” is already in the spaces folder, even if it holds no space Leyline can read. Choose another name.", D(other ?? ""))
        default:
            LO("A file with this name appeared on disk. Choose another name.")
        }
    }
}
