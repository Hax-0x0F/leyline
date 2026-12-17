import AppKit
import LeylineFFI
import LeylineKit
import SwiftUI

/// Text of the note editor. These strings live in their own catalogue,
/// Resources/Notes.xcstrings (table "Notes"), so that other work on the shell
/// can add strings to Localizable.xcstrings without touching them.
func LN(_ key: String) -> String {
    L10n.bundle.localizedString(forKey: key, value: nil, table: "Notes")
}

/// A formatted string from the Notes catalogue.
func LNf(_ key: String, _ args: CVarArg...) -> String {
    String(format: LN(key), locale: L10n.locale, arguments: args)
}

// MARK: - Words

/// What the editor says about where a note is saved, who gets it, and why a
/// save did not happen. The core decides; this only puts it in words.
enum NoteText {
    /// Who gets a saved note (ADR 0018): in a git working tree after a commit
    /// and push, in a plain folder possibly at once.
    /// When the repository's `.git` is above the workspace, git may ignore
    /// the folder, so both are said.
    static func audience(_ writing: NoteWriting) -> String {
        if writing.gitRepositoryAbove {
            return LN("It is in a git repository above this folder: others get it after a commit and push. Anyone with access to this folder may also see it at once.")
        }
        return writing.gitWorkingTree
            ? LN("Others get it after a commit and push.")
            : LN("Anyone with access to this folder may see it at once.")
    }

    /// Who gets a saved note: in a `.leyline` file, anyone who has the
    /// file; in a folder, as `audience(_ writing:)` says.
    @MainActor
    static func audience(_ workspace: LoadedWorkspace) -> String {
        workspace.isFile ? FileText.audience : audience(workspace.writing)
    }

    /// The line above a note: where it is saved. Who gets it is its help.
    @MainActor
    static func place(path: String, in workspace: LoadedWorkspace) -> PlaceLine {
        if workspace.isFile {
            return FileText.place(path: path, in: workspace)
        }
        return place(path: path, writing: workspace.writing)
    }

    /// The line above a note in a folder.
    static func place(path: String, writing: NoteWriting) -> PlaceLine {
        PlaceLine(line: Lf("File: %@", SafeText.line(path)), notice: nil, help: audience(writing))
    }

    /// Why notes cannot be edited in this workspace.
    static func refusal(_ refusal: WriteRefusal) -> String {
        switch refusal {
        case .archive:
            LF("In a .leyline file, notes are not renamed or moved, and links are not fixed, yet. Edit the text of each note instead.")
        case let .readOnly(reasons) where reasons.contains(.notRead) || reasons.contains(.inStore):
            LF("This file opens read-only, so notes cannot be edited.") + " " + FileText.readOnly(reasons)
        case let .readOnly(reasons) where reasons.contains(.newerSchema):
            LN("This workspace opens read-only: some files have a newer schema or fields that this version of Leyline does not know. Notes cannot be edited.")
        case .readOnly:
            LN("This workspace opens read-only, so notes cannot be edited.")
        case .notFromFolder, .otherFolder:
            LN("Notes in this workspace cannot be edited.")
        }
    }

    static func secret(_ kind: SecretKind) -> String {
        switch kind {
        case .privateKey: LN("a private key")
        case .assignment: LN("a value after a word such as “password” or “token”")
        case .urlCredentials: LN("a user name and password in an address")
        case .token: LN("a token or access key")
        case .passwordHash: LN("a password hash or an encoded password")
        }
    }

    /// The lines that look like secrets, at most `limit` of them.
    static func secrets(_ found: [SuspectedSecret], limit: Int = 8) -> String {
        var lines = found.prefix(limit).map { LNf("Line %lld: %@", Int64($0.line), secret($0.kind)) }
        if found.count > limit { lines.append(LNf("and %lld more", Int64(found.count - limit))) }
        return lines.joined(separator: "\n")
    }

    /// Title and text for an error that is not a conflict or a secret.
    static func failure(_ error: NoteWriteError) -> (title: String, info: String) {
        let info = reason(error)
        return (LN("The note was not saved"), info + (info.isEmpty ? "" : "\n\n") + LN("Your text is still in the editor."))
    }

    /// Why a write was refused, for an error that is not a conflict or a
    /// secret.
    static func reason(_ error: NoteWriteError) -> String {
        let info: String
        switch error {
        case let .NotWritable(refusal): info = Self.refusal(refusal)
        case let .NotANote(reason):
            info = switch reason {
            case .badName: LN("The name has characters that a note’s name cannot have, such as a leading dot, : or a control character.")
            case .noSuchSpace: LN("The space of this note is not in the workspace any more.")
            case .badPath, .outsideNotes: LN("Only notes in a space’s notes folder can be saved.")
            }
        case let .Unsafe(kind):
            info = switch kind {
            case .link: LN("A symbolic link is in the way. Leyline never writes through links.")
            case .hardLink: LN("The file has more than one hard link, so it may be a file from outside the workspace.")
            case .specialFile: LN("A device, socket or other special file is in the way.")
            case .notAFolder: LN("A file is where a folder of the note should be.")
            case .readOnlyFile: LN("The note is read-only. If it should be edited, allow writing in its Get Info window in the Finder, or with chmod.")
            case .locked: LN("The note is locked. If it should be edited, unlock it in its Get Info window in the Finder.")
            }
        case .NotText: info = LN("The file on disk is not UTF-8 text, so Leyline does not replace it.")
        case .NoSpace: info = LN("The disk is full. Free some space and save again.")
        case let .TooLarge(limit): info = LNf("The note is larger than %lld KiB.", Int64(limit / 1024))
        case .BadVersion: info = LN("Leyline could not tell which version of the note you edited. Reload it and edit again.")
        case let .Other(message): info = SafeText.line(message)
        case let .GitOperation(operation): info = gitOperation(operation)
        case let .ConflictMarkers(line, onDisk):
            info = onDisk
                ? LNf("The note on disk has git conflict markers from line %lld. Resolve the conflict with git or another editor first.", Int64(line))
                : LNf("The text has git conflict markers from line %lld. Remove them before you save.", Int64(line))
        case .LeftInTrash: info = LN("The note was left in the Trash.")
        case .NotTrashed: info = LN("Another person or program renamed the note at the same moment, so it was not moved to the Trash.")
        case .Conflict, .SuspectedSecrets: info = ""
        }
        return info
    }

    /// What a conflict alert says, and its buttons.
    struct Conflict: Equatable {
        let title: String
        let info: String
        /// The first button: save the text again or as a copy. Empty for an
        /// alert with only OK.
        let primary: String
        /// The destructive button: discard the changes.
        let destructive: String
    }

    /// The alert for a conflict: what happened, for each kind, and, when the
    /// text was saved in a race, that it was and where the other version is.
    /// `title` is the note's title, `name` its file name; `other` is the
    /// similar name on disk, a folder on the note's path if `otherIsFolder`.
    static func conflict(
        kind: ConflictKind, title: String, name: String, other: String?, otherIsFolder: Bool, kept: String?, written: Bool
    ) -> Conflict {
        let keptText = kept.map { "\n\n" + LNf("Another version of the note was kept in %@.", SafeText.line($0)) } ?? ""
        if written {
            return Conflict(
                title: LNf("“%@” was saved, but changed on disk at the same time", title),
                info: LN("Your text was saved. Another person or program changed the note at the same moment, and Leyline could not put their version back.") + keptText,
                primary: "", destructive: ""
            )
        }
        switch kind {
        case .removed:
            return Conflict(
                title: LNf("“%@” was removed on disk", title),
                info: LN("Another person or program removed this note after you started editing. Nothing was saved. Your text is still in the editor.") + keptText,
                primary: LN("Save Again"), destructive: LN("Discard My Changes")
            )
        case .exists:
            return Conflict(
                title: LNf("A file named “%@” appeared on disk", name),
                info: LN("A file with the note’s name appeared in its folder. Nothing was saved and nothing was overwritten. Your text is still in the editor.") + keptText,
                primary: LN("Save My Text as a Copy"), destructive: LN("Discard My Changes")
            )
        case .similarName where otherIsFolder:
            return Conflict(
                title: LNf("A folder with a similar name, “%@”, is on the note’s path", SafeText.line(other ?? name)),
                info: LN("Its name differs only in case or accents from a folder that this note needs, so Leyline does not make a second one. Nothing was saved. Your text is still in the editor.") + keptText,
                primary: LN("Save My Text as a Copy"), destructive: LN("Discard My Changes")
            )
        case .similarName:
            return Conflict(
                title: LNf("A note with a similar name, “%@”, is in the folder", SafeText.line(other ?? title)),
                info: LN("Its name differs only in case or accents, so Leyline does not save a second one. Nothing was saved. Your text is still in the editor.") + keptText,
                primary: LN("Save My Text as a Copy"), destructive: LN("Discard My Changes")
            )
        case .changed:
            return Conflict(
                title: LNf("“%@” changed on disk", title),
                info: LN("Another person or program changed this note after you started editing. Nothing was saved and nothing was overwritten. Your text is still in the editor.") + keptText,
                primary: LN("Save My Text as a Copy"), destructive: LN("Reload and Discard My Changes")
            )
        }
    }

    /// The title of a copy of a note, and of a new note.
    static func copyTitle(_ title: String) -> String { LNf("%@ (my copy)", title) }

    /// The folder of a note: its path without the file name.
    static func folder(of path: String) -> String {
        path.split(separator: "/", omittingEmptySubsequences: false).dropLast().joined(separator: "/")
    }
}

// MARK: - Alerts

/// Shows alerts as sheets and keeps every one that is open or waits for its
/// window, so the Debug bridge can read and answer them. A window shows one
/// sheet at a time: a second alert for it waits until the first one ends, so
/// two tabs can each have an alert open (GUI round 5b, O1).
@MainActor
enum Alerts {
    /// One alert that `run` shows or that waits for its window.
    struct Entry {
        let alert: NSAlert
        /// The window it is a sheet of, or nil when it runs app-modal.
        weak var window: NSWindow?
        /// What asked: a tab's resource and access entry, when the flow
        /// that asked set `owner`.
        let owner: String?
    }

    /// Oldest first. Each `run` removes only its own entry, so a newer
    /// alert that ends never hides an older one that is still open.
    private(set) static var open: [Entry] = []

    /// The tab whose flow asks, for the Debug bridge. Set with
    /// `Alerts.$owner.withValue(_:operation:)` where a tab starts a flow.
    @TaskLocal static var owner: String?

    #if DEBUG
    /// Tests answer alerts with the index of a button, without showing them.
    static var answer: ((NSAlert) -> Int)?
    #endif

    /// Starts a task whose alerts name `owner`, the tab that asks.
    @discardableResult
    static func task(owner: String, _ operation: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        Task { @MainActor in await $owner.withValue(owner) { await operation() } }
    }

    static func track(_ alert: NSAlert, in window: NSWindow?) {
        open.append(Entry(alert: alert, window: window, owner: owner))
    }

    static func untrack(_ alert: NSAlert) {
        open.removeAll { $0.alert === alert }
    }

    static func run(_ alert: NSAlert, in window: NSWindow?) async -> NSApplication.ModalResponse {
        track(alert, in: window)
        DebugBridge.log("alert shown title=\(alert.messageText.debugDescription) buttons=\(alert.buttons.map(\.title))")
        defer { untrack(alert) }
        #if DEBUG
        if let answer {
            return NSApplication.ModalResponse(rawValue: NSApplication.ModalResponse.alertFirstButtonReturn.rawValue + answer(alert))
        }
        #endif
        if let window { return await alert.beginSheetModal(for: window) }
        return alert.runModal()
    }

    /// The index of the button that ended an alert, from 0.
    static func index(_ response: NSApplication.ModalResponse) -> Int {
        response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
    }
}

// MARK: - Writing off the main thread

/// What a save gave.
enum NoteSaveResult: Sendable {
    case saved(path: String, version: String, read: ReadWorkspace)
    case failed(NoteWriteError)
    /// A `.leyline` file could not be saved in place: the volume cannot
    /// exchange the file, or it changed on disk (ADR 0015).
    case fileFailed(FileFailure)
}

/// Saves notes one at a time, off the main thread, so the workspaces that
/// come back replace each other in the order they were written.
actor NoteWrites {
    static let shared = NoteWrites()

    func save(_ core: OpenWorkspace, path: String, text: String, base: String?, accept: Bool) -> NoteSaveResult {
        if let file = core.file() { return saveNote(in: file, path: path, text: text, base: base, accept: accept) }
        do {
            let saved = try core.saveNote(path: path, text: text, baseVersion: base, acceptSuspectedSecrets: accept)
            return .saved(path: saved.path, version: saved.version, read: ReadWorkspace(saved.workspace))
        } catch let error as NoteWriteError {
            return .failed(error)
        } catch {
            return .failed(.Other(message: error.localizedDescription))
        }
    }
}

// MARK: - The editor's text view

/// A text view for Markdown, in the reading column. The Markdown stays plain
/// text, styled as it is typed (`NoteStyler`). A click on a checklist box
/// ticks it, and Command-click follows a link. Escape asks to stop editing.
final class NoteTextView: ReadingTextView {
    var onCancel: (() -> Void)?
    /// Command-click at a character index and the point of the click;
    /// returns whether it followed a link.
    var onCommandClick: ((_ index: Int, _ point: NSPoint) -> Bool)?
    private(set) var styler: NoteStyler?

    /// The editor's own undo stack, as long as the view lives: typing,
    /// ticks and inserted links are undone here while the editor is the
    /// first responder. `NSUndoManager` does not keep its targets alive, so
    /// on the window's stack these actions outlived the editor, and Undo of
    /// a delete or a move, run after the note was edited, sent a message to
    /// a text view that was gone (B1 of the v0.5.0 walk). Each editing
    /// session makes a new view, so a session never inherits another's.
    private let ownUndoManager = UndoManager()
    override var undoManager: UndoManager? { ownUndoManager }

    /// Forgets what can be undone, when the editing ends.
    func forgetUndo() { ownUndoManager.removeAllActions() }

    // A text view does not answer Edit › Undo and Redo itself: the window
    // does, with its own manager, which is not this view's. The editor
    // answers them while it has the focus, with its own stack.
    @objc func undo(_ sender: Any?) { ownUndoManager.undo() }
    @objc func redo(_ sender: Any?) { ownUndoManager.redo() }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(undo(_:)):
            (item as? NSMenuItem)?.title = ownUndoManager.undoMenuItemTitle
            return ownUndoManager.canUndo
        case #selector(redo(_:)):
            (item as? NSMenuItem)?.title = ownUndoManager.redoMenuItemTitle
            return ownUndoManager.canRedo
        default:
            return super.validateUserInterfaceItem(item)
        }
    }

    /// Styles the text from now on, and reads what is in it now. The text's
    /// characters are never changed by it.
    @MainActor
    func enableMarkdownStyling() {
        guard styler == nil, let storage = textStorage else { return }
        font = MarkdownText.body
        let styler = NoteStyler(storage: storage)
        styler.isComposing = { [weak self] in self?.hasMarkedText() ?? false }
        self.styler = styler
        styler.restyleAll()
    }

    // The text of a composition is styled when it ends.
    override func unmarkText() {
        super.unmarkText()
        styler?.restyleParagraphs(around: selectedRange())
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        let composed = hasMarkedText()
        super.insertText(string, replacementRange: replacementRange)
        if composed { styler?.restyleParagraphs(around: selectedRange()) }
    }

    /// Insert Link… is also in the editor's context menu, so it is found
    /// where the text is.
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event)
        let item = NSMenuItem(title: LN("Insert Link…"), action: #selector(MainWindowController.insertLink(_:)), keyEquivalent: "")
        item.target = nil
        menu?.insertItem(item, at: 0)
        menu?.insertItem(.separator(), at: 1)
        return menu
    }

    // MARK: Clicks

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 1 {
            // Caps Lock and the function keys do not count.
            let flags = event.modifierFlags.intersection([.shift, .control, .option, .command])
            let point = convert(event.locationInWindow, from: nil)
            if flags == .command, let index = character(at: point), onCommandClick?(index, point) == true {
                return
            }
            if flags.isEmpty, isEditable, let index = character(at: point), tickCheckbox(at: index) { return }
        }
        super.mouseDown(with: event)
    }

    /// The character under `point`, not the insertion point nearest to it.
    private func character(at point: NSPoint) -> Int? {
        let length = (string as NSString).length
        let insertion = characterIndexForInsertion(at: point)
        for index in [insertion, insertion - 1] where index >= 0 && index < length {
            let screen = firstRect(forCharacterRange: NSRange(location: index, length: 1), actualRange: nil)
            guard let window, screen != .zero else { return index == insertion ? index : nil }
            let local = convert(window.convertFromScreen(screen), from: nil)
            if local.insetBy(dx: -1, dy: -1).contains(point) { return index }
        }
        return nil
    }

    /// Ticks or unticks the checklist box that has the character at `index`.
    /// It edits the text as typing would: one change to undo.
    @discardableResult
    func tickCheckbox(at index: Int) -> Bool {
        guard isEditable, let storage = textStorage, index >= 0, index < storage.length else { return false }
        var box = NSRange()
        guard storage.attribute(NoteStyler.checkbox, at: index, longestEffectiveRange: &box, in: NSRange(location: 0, length: storage.length)) != nil,
              box.length == 3 else { return false }
        let inner = NSRange(location: box.location + 1, length: 1)
        let ticked = (string as NSString).substring(with: inner) == " "
        let replacement = ticked ? "x" : " "
        // Typing before it, or after it, is a step of Undo of its own.
        breakUndoCoalescing()
        if shouldChangeText(in: inner, replacementString: replacement) {
            replaceCharacters(in: inner, with: replacement)
            didChangeText()
        }
        breakUndoCoalescing()
        return true
    }

    override func cancelOperation(_ sender: Any?) {
        if let onCancel { onCancel() } else { super.cancelOperation(sender) }
    }
}

// MARK: - The document tab

/// A note or procedure in its tab. A note that the core marks as editable
/// has a bar with where it is saved, and Edit; while editing, plain Markdown
/// text with Save and Cancel. A save names the version that the editing
/// started from, so a note that changed on disk is never overwritten: the
/// person chooses to keep a copy of their text, keep editing, or reload.
@MainActor
final class DocumentTabController: NSViewController, NSTextViewDelegate {
    let workspaceID: UUID
    let actions: ViewActions
    private(set) var document: ReadingDocument
    private(set) var editing = false
    /// The version and text that editing started from.
    private var base: String?
    private var original = ""
    private var saving = false
    /// Called when editing starts or ends, or the text changes.
    var onStateChange: (() -> Void)?
    /// Called when the note is gone and the tab should close.
    var onGone: (() -> Void)?
    /// When the text in the editor was recovered from a draft, as the
    /// draft's time; `nil` otherwise.
    private(set) var recoveredAt: UInt64?
    /// The `.leyline` file was opened again after a conflict, and the text
    /// in the editor waits for the person to check it and save.
    private(set) var reapplied = false
    /// After Reapply: the note's sections that changed differently on disk.
    private(set) var reappliedSections: String?
    /// How long the editor waits after a change before it keeps a draft.
    static var draftInterval: Duration = .seconds(2)
    private var draftTask: Task<Void, Never>?

    private let bar = NSStackView()
    private let placeLabel = NSTextField(wrappingLabelWithString: "")
    private let editButton = NSButton(title: "", target: nil, action: nil)
    private let saveButton = NSButton(title: "", target: nil, action: nil)
    private let cancelButton = NSButton(title: "", target: nil, action: nil)
    private let trashButton = NSButton(title: "", target: nil, action: nil)
    private let moveButton = NSButton(title: "", target: nil, action: nil)
    /// A procedure's front matter, in a sheet (issue #98).
    private let detailsButton = NSButton(title: "", target: nil, action: nil)
    private let moreButton = NSPopUpButton(frame: .zero, pullsDown: true)
    /// Warnings at the note: conflict copies, a git operation in progress.
    private let warningRow = NSStackView()
    /// A hint that is not a warning: the section headings of a procedure.
    private let hintRow = NSStackView()
    private let hintLabel = NSTextField(wrappingLabelWithString: "")
    private let warningLabel = NSTextField(wrappingLabelWithString: "")
    /// Links of the note that need a fix, with the actions.
    private let linkRow = NSStackView()
    private let linkLabel = NSTextField(wrappingLabelWithString: "")
    private let fixPathsButton = NSButton(title: "", target: nil, action: nil)
    private let linksListButton = NSButton(title: "", target: nil, action: nil)
    /// What a link from another note found here, for a procedure.
    private let noticeRow = NSStackView()
    private(set) var links: [NoteLink] = []
    private let content = NSView()
    private var reading: ReadingViewController?
    private var editorScroll: NSScrollView?
    private(set) var editor: NoteTextView?

    init(document: ReadingDocument, workspaceID: UUID, actions: ViewActions) {
        self.document = document
        self.workspaceID = workspaceID
        self.actions = actions
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    var path: String { document.reference.path }
    var noteTitle: String { SafeText.line(document.reference.title) }
    /// The note's file name, the last part of its path.
    var fileName: String { SafeText.line(path.split(separator: "/").last.map(String.init) ?? path) }
    private var workspace: LoadedWorkspace? { WorkspaceStore.shared.workspace(workspaceID) }

    /// Whether there are changes that are not saved.
    var isDirty: Bool { editing && (editor?.string ?? original) != original }

    /// Whether this is a note that could be edited, if the workspace allows it.
    private var isNote: Bool { document.reference.kind == .note || document.reference.kind == .frontPage }

    /// Whether this is a procedure. Its text after the front matter is
    /// edited here as a note's; its front matter in a sheet (issue #98).
    var isProcedure: Bool { document.reference.kind == .procedure }

    /// A note, or a procedure that passes its checks: the core marks which
    /// can be edited in `document.editable`.
    private var isEditableKind: Bool { isNote || isProcedure }

    /// Whether the procedure's front matter can be edited now.
    var canEditDetails: Bool { isProcedure && document.editable && !editing && !saving }

    /// The reading view, while not editing.
    var readingController: ReadingViewController? { reading }

    override func loadView() {
        let root = NSView()
        bar.orientation = .horizontal
        bar.alignment = .centerY
        bar.spacing = 8
        bar.edgeInsets = ContentBar.insets
        bar.translatesAutoresizingMaskIntoConstraints = false
        ContentBar.stylePlace(placeLabel)
        placeLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        placeLabel.setAccessibilityIdentifier("note.place")
        for (button, title, id, action) in [
            (editButton, LN("Edit"), "note.edit", #selector(editNote(_:))),
            (cancelButton, LN("Cancel"), "note.cancel", #selector(cancelEditing(_:))),
            (saveButton, LN("Save"), "note.save", #selector(saveNote(_:))),
        ] {
            button.title = title
            ContentBar.styleButton(button, primary: button === saveButton)
            button.target = self
            button.action = action
            button.setAccessibilityIdentifier(id)
        }
        editButton.toolTip = LN("Edit this note as Markdown text")
        trashButton.image = NSImage(systemSymbolName: "trash", accessibilityDescription: nil)
        trashButton.imagePosition = .imageOnly
        ContentBar.styleButton(trashButton)
        trashButton.target = self
        trashButton.action = #selector(moveToTrash(_:))
        trashButton.toolTip = LN("Move this note to the Trash")
        trashButton.setAccessibilityLabel(LN("Move to Trash"))
        trashButton.setAccessibilityIdentifier("note.trash")
        trashButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        moveButton.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
        moveButton.imagePosition = .imageOnly
        ContentBar.styleButton(moveButton)
        moveButton.target = self
        moveButton.action = #selector(moveNote(_:))
        moveButton.toolTip = LN("Rename or move this note, and fix the links to it")
        moveButton.setAccessibilityLabel(LN("Rename or Move…"))
        moveButton.setAccessibilityIdentifier("note.move")
        moveButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        bar.addArrangedSubview(placeLabel)
        bar.addArrangedSubview(NSView())
        detailsButton.title = LP("Edit Details…")
        ContentBar.styleButton(detailsButton)
        detailsButton.target = self
        detailsButton.action = #selector(editDetails(_:))
        detailsButton.toolTip = LP("Edit the title, effect, owner and what the procedure applies to")
        detailsButton.setAccessibilityIdentifier("procedure.details")
        detailsButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        // The same buttons as an object's bar: Edit and More; Save and
        // Cancel while editing (ADR 0033, issue #107). Move, Trash and
        // Edit Details are in More, which `updateBar` fills from these
        // buttons' state.
        moreButton.setAccessibilityIdentifier("note.more")
        moreButton.setAccessibilityLabel(LO("More"))
        moreButton.toolTip = LO("More commands for this object")
        moreButton.controlSize = .regular
        moreButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        bar.addArrangedSubview(editButton)
        bar.addArrangedSubview(moreButton)
        bar.addArrangedSubview(cancelButton)
        bar.addArrangedSubview(saveButton)
        let warningIcon = NSImageView(image: NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil) ?? NSImage())
        warningIcon.contentTintColor = .systemYellow
        warningIcon.setContentHuggingPriority(.required, for: .horizontal)
        warningIcon.setAccessibilityElement(false)
        warningLabel.font = .preferredFont(forTextStyle: .subheadline)
        warningLabel.isSelectable = true
        warningLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        warningLabel.setAccessibilityIdentifier("note.warning")
        warningRow.orientation = .horizontal
        warningRow.alignment = .firstBaseline
        warningRow.spacing = 6
        warningRow.edgeInsets = NSEdgeInsets(top: 0, left: ContentBar.insets.left, bottom: 6, right: ContentBar.insets.right)
        warningRow.addArrangedSubview(warningIcon)
        warningRow.addArrangedSubview(warningLabel)
        warningRow.isHidden = true
        // The hint is information, not a warning: the info symbol, in the
        // secondary colour, not a yellow triangle (HIG, Color: do not use a
        // colour that means something else).
        let hintIcon = NSImageView(image: NSImage(systemSymbolName: "info.circle", accessibilityDescription: nil) ?? NSImage())
        hintIcon.contentTintColor = .secondaryLabelColor
        hintIcon.setContentHuggingPriority(.required, for: .horizontal)
        hintIcon.setAccessibilityElement(false)
        hintLabel.font = .preferredFont(forTextStyle: .subheadline)
        hintLabel.textColor = .secondaryLabelColor
        hintLabel.isSelectable = true
        hintLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        hintLabel.setAccessibilityIdentifier("note.hint")
        hintRow.orientation = .horizontal
        hintRow.alignment = .firstBaseline
        hintRow.spacing = 6
        hintRow.edgeInsets = NSEdgeInsets(top: 0, left: ContentBar.insets.left, bottom: 6, right: ContentBar.insets.right)
        hintRow.addArrangedSubview(hintIcon)
        hintRow.addArrangedSubview(hintLabel)
        hintRow.isHidden = true
        linkLabel.font = .preferredFont(forTextStyle: .subheadline)
        linkLabel.isSelectable = true
        linkLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        linkLabel.setAccessibilityIdentifier("note.links")
        for (button, title, id, action) in [
            (fixPathsButton, LN("Fix Paths…"), "note.links.fix", #selector(fixOutOfDatePaths(_:))),
            (linksListButton, LN("Links to Fix…"), "note.links.list", #selector(showLinksToFix(_:))),
        ] {
            button.title = title
            button.bezelStyle = .push
            button.controlSize = .small
            button.target = self
            button.action = action
            button.setAccessibilityIdentifier(id)
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        let linkIcon = NSImageView(image: NSImage(systemSymbolName: "link.badge.plus", accessibilityDescription: nil) ?? NSImage())
        linkIcon.contentTintColor = .systemOrange
        linkIcon.setContentHuggingPriority(.required, for: .horizontal)
        linkIcon.setAccessibilityElement(false)
        linkRow.orientation = .horizontal
        linkRow.alignment = .firstBaseline
        linkRow.spacing = 6
        linkRow.edgeInsets = NSEdgeInsets(top: 0, left: ContentBar.insets.left, bottom: 6, right: ContentBar.insets.right)
        for v in [linkIcon, linkLabel, fixPathsButton, linksListButton] as [NSView] { linkRow.addArrangedSubview(v) }
        linkRow.isHidden = true
        noticeRow.orientation = .horizontal
        noticeRow.edgeInsets = NSEdgeInsets(top: 0, left: ContentBar.insets.left, bottom: 6, right: ContentBar.insets.right)
        noticeRow.isHidden = true
        let top = NSStackView(views: [bar, warningRow, hintRow, linkRow, noticeRow])
        top.orientation = .vertical
        top.alignment = .leading
        top.spacing = 0
        top.detachesHiddenViews = true
        top.translatesAutoresizingMaskIntoConstraints = false
        bar.translatesAutoresizingMaskIntoConstraints = false
        warningRow.translatesAutoresizingMaskIntoConstraints = false
        hintRow.translatesAutoresizingMaskIntoConstraints = false
        linkRow.translatesAutoresizingMaskIntoConstraints = false
        noticeRow.translatesAutoresizingMaskIntoConstraints = false
        let line = NSBox()
        line.boxType = .separator
        line.translatesAutoresizingMaskIntoConstraints = false
        content.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(top)
        root.addSubview(line)
        root.addSubview(content)
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: root.topAnchor),
            top.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            top.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            bar.widthAnchor.constraint(equalTo: top.widthAnchor),
            bar.heightAnchor.constraint(greaterThanOrEqualToConstant: ContentBar.minimumHeight),
            warningRow.widthAnchor.constraint(equalTo: top.widthAnchor),
            hintRow.widthAnchor.constraint(equalTo: top.widthAnchor),
            linkRow.widthAnchor.constraint(equalTo: top.widthAnchor),
            noticeRow.widthAnchor.constraint(equalTo: top.widthAnchor),
            line.topAnchor.constraint(equalTo: top.bottomAnchor),
            line.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            content.topAnchor.constraint(equalTo: line.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            content.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        view = root
        showReading()
    }

    // MARK: Showing

    private func fill(_ child: NSView) {
        for v in content.subviews { v.removeFromSuperview() }
        child.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(child)
        NSLayoutConstraint.activate([
            child.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            child.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            child.topAnchor.constraint(equalTo: content.topAnchor),
            child.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
    }

    private func showReading() {
        links = isNote ? (workspace?.core.noteLinks(note: path) ?? []) : []
        let controller = ReadingViewController(document: document, actions: actions, links: links)
        reading = controller
        editor?.forgetUndo()
        editor = nil
        editorScroll = nil
        fill(controller.view)
        updateBar()
    }

    /// The bar: for a note, where it is saved and Edit, or why it cannot be
    /// edited; while editing, Save and Cancel. A procedure has the same bar,
    /// which says it is shown for reading, so the text starts at the same
    /// place in both (issue #75).
    private func updateBar() {
        guard isViewLoaded else { return }
        let workspace = workspace
        let editable = isEditableKind && document.editable
        editButton.isHidden = editing || !editable
        detailsButton.isHidden = editing || !editable || !isProcedure
        detailsButton.isEnabled = !saving
        trashButton.isHidden = editing || !editable
        trashButton.isEnabled = !saving
        moveButton.isHidden = editing || !editable
        moveButton.isEnabled = !saving && !(workspace?.isFile ?? false)
        // In a `.leyline` file a note is deleted for good, and is not
        // renamed or moved yet: the bar says so (ADR 0015).
        if workspace?.isFile == true {
            trashButton.toolTip = isProcedure
                ? LP("Delete this procedure from the file for good. A .leyline file has no Trash.")
                : LF("Delete this note from the file for good. A .leyline file has no Trash.")
            trashButton.setAccessibilityLabel(isProcedure ? LP("Delete Procedure…") : LF("Delete Note…"))
            moveButton.toolTip = NoteText.refusal(.archive)
            moveButton.setAccessibilityHelp(NoteText.refusal(.archive))
        } else {
            trashButton.toolTip = isProcedure ? LP("Move this procedure to the Trash") : LN("Move this note to the Trash")
            trashButton.setAccessibilityLabel(LN("Move to Trash"))
            moveButton.toolTip = isProcedure ? LP("Rename this procedure, or move it to another space") : LN("Rename or move this note, and fix the links to it")
            moveButton.setAccessibilityHelp(nil)
        }
        editButton.toolTip = isProcedure ? LP("Edit the text of this procedure as Markdown") : LN("Edit this note as Markdown text")
        var warnings: [String] = []
        if editing, let recoveredAt { warnings.append(NoteText.recovered(recoveredAt, withoutBase: base == nil)) }
        if editing, reapplied { warnings.append(LF("Leyline opened the file again as it is on disk. Your text is still here: check it and save.")) }
        if editing, reapplied, let reappliedSections { warnings.append(reappliedSections) }
        if editing, workspace?.drafts == nil { warnings.append(LN("Unsaved text of this note is not kept as a draft on this computer, so it cannot be recovered after a crash. Save it when you can.")) }
        if isNote, !document.conflictCopies.isEmpty { warnings.append(NoteText.conflictCopies(document.conflictCopies)) }
        if isNote, let operation = workspace?.writing.gitOperation { warnings.append(NoteText.gitOperation(operation)) }
        warningLabel.stringValue = warnings.joined(separator: "\n")
        warningLabel.setAccessibilityLabel(LN("Warning") + ": " + warningLabel.stringValue)
        warningRow.isHidden = warnings.isEmpty
        hintLabel.stringValue = ProcedureText.headingsHint
        hintRow.isHidden = !(editing && isProcedure)
        updateLinkRow()
        cancelButton.isHidden = !editing
        saveButton.isHidden = !editing
        saveButton.keyEquivalent = editing ? "s" : ""
        saveButton.keyEquivalentModifierMask = [.command]
        saveButton.isEnabled = !saving
        cancelButton.isEnabled = !saving
        fillMoreMenu()
        // The bar says only why nothing can be edited; the file's place is
        // in More › Info (ADR 0033, section 6).
        if let workspace, isEditableKind, document.editable || editing {
            ContentBar.show(PlaceLine(line: "", help: ""), in: placeLabel)
        } else if let refusal = workspace?.writing.refusal {
            ContentBar.show(notice: NoteText.refusal(refusal), in: placeLabel)
        } else if isProcedure {
            ContentBar.show(notice: ProcedureText.notChecked, in: placeLabel)
        } else {
            ContentBar.show(notice: LN("This note cannot be edited."), in: placeLabel)
        }
    }

    /// More: Info, and the commands that the bar's buttons held before.
    private func fillMoreMenu() {
        moreButton.removeAllItems()
        moreButton.addItem(withTitle: LO("More"))
        func add(_ title: String, _ action: Selector, _ id: String, enabled: Bool = true, help: String? = nil) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.isEnabled = enabled
            item.toolTip = help
            item.setAccessibilityIdentifier(id)
            moreButton.menu?.addItem(item)
        }
        if workspace != nil { add(LO("Info"), #selector(showInfo(_:)), "note.info", help: LO("Where this is saved, and who gets a change")) }
        if !detailsButton.isHidden { add(detailsButton.title, #selector(editDetails(_:)), "procedure.details", enabled: detailsButton.isEnabled, help: detailsButton.toolTip) }
        if !moveButton.isHidden {
            add(LN("Rename or Move…"), #selector(moveNote(_:)), "note.move",
                enabled: moveButton.isEnabled, help: moveButton.toolTip)
        }
        if !trashButton.isHidden { add(trashButton.accessibilityLabel() ?? LN("Move to Trash"), #selector(moveToTrash(_:)), "note.trash", enabled: trashButton.isEnabled, help: trashButton.toolTip) }
        moreButton.isHidden = editing || moreButton.numberOfItems < 2
    }

    /// More › Info: the file's path, the workspace's kind, who gets a
    /// change and what git is doing.
    @objc private func showInfo(_ sender: Any?) {
        guard let workspace else { return }
        let place = NoteText.place(path: path, in: workspace)
        let kind = workspace.isFile ? LO("one file") : LO("a folder")
        let text = [place.line, LOf("Workspace: %@ (%@)", workspace.name, kind), place.notice, place.help]
            .compactMap { $0 }.joined(separator: "\n\n")
        let label = NSTextField(wrappingLabelWithString: text)
        label.isSelectable = true
        label.preferredMaxLayoutWidth = 380
        label.setAccessibilityIdentifier("note.info.text")
        let box = NSView()
        label.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: box.topAnchor, constant: 12),
            label.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -12),
            label.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 12),
            label.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -12),
            label.widthAnchor.constraint(lessThanOrEqualToConstant: 380),
        ])
        let content = NSViewController()
        content.view = box
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = content
        popover.show(relativeTo: moreButton.bounds, of: moreButton, preferredEdge: .minY)
        DebugBridge.log("note info shown path=\(path.debugDescription)")
    }

    // MARK: Links

    /// How many links of the note need a fix, by kind.
    var linkCounts: (outOfDate: Int, broken: Int) {
        (links.filter { LinkMark($0) == .outOfDate }.count, links.filter { LinkMark($0) == .broken }.count)
    }

    /// Says how many links need a fix. Shown while reading; the reading text
    /// marks each one in words.
    private func updateLinkRow() {
        let counts = linkCounts
        let visible = isNote && !editing && (counts.outOfDate + counts.broken) > 0
        linkRow.isHidden = !visible
        guard visible else { return }
        var parts: [String] = []
        if counts.outOfDate > 0 { parts.append(LNf("%lld with an out-of-date path", Int64(counts.outOfDate))) }
        if counts.broken > 0 { parts.append(LNf("%lld broken", Int64(counts.broken))) }
        linkLabel.stringValue = LN("Links in this note that need a fix:") + " " + parts.joined(separator: ", ") + "."
        linkLabel.setAccessibilityLabel(LN("Warning") + ": " + linkLabel.stringValue)
        fixPathsButton.isHidden = counts.outOfDate == 0
        fixPathsButton.isEnabled = document.editable && !saving && !(workspace?.isFile ?? false)
        fixPathsButton.toolTip = workspace?.isFile == true ? NoteText.refusal(.archive) : nil
    }

    @objc func fixOutOfDatePaths(_ sender: Any?) { actions.fixOutOfDate(path) }
    @objc func showLinksToFix(_ sender: Any?) { actions.showLinksToFix() }

    /// Moves the note: a command of the bar's menu and the File menu.
    @objc func moveNote(_ sender: Any?) {
        if isProcedure { actions.moveProcedure(path) } else { actions.moveNote(path) }
    }

    /// A procedure's front matter, in a sheet.
    @objc func editDetails(_ sender: Any?) {
        guard canEditDetails else { return }
        actions.editProcedureDetails(path)
    }

    /// Whether the note can be renamed or moved now.
    var canMove: Bool { isEditableKind && document.editable && !editing && !saving && !(workspace?.isFile ?? false) }

    /// What a link from another note found here, above the text.
    func setNotice(_ model: LinkNoticeModel?) {
        guard isViewLoaded else { return }
        for v in noticeRow.arrangedSubviews { v.removeFromSuperview() }
        guard let model else {
            noticeRow.isHidden = true
            return
        }
        let host = NSHostingView(rootView: LinkNoticeBar(notice: model) { [weak self] in self?.setNotice(nil) })
        noticeRow.addArrangedSubview(host)
        noticeRow.isHidden = false
    }

    /// The note was moved: show the same note at its new path, before the
    /// workspace read again replaces this one, so the tab does not close.
    func moved(to newPath: String, in read: ReadWorkspace) {
        if let latest = read.core.document(path: newPath) { document = latest }
    }

    // MARK: Inserting a link

    /// Asks for a resource, an access entry or a note in this workspace, and
    /// inserts a standard Markdown link to it at the selection (ADR 0018).
    /// The selection is kept for the choice, which a panel makes key.
    @objc func insertLink(_ sender: Any?) {
        guard editing, !saving, let editor, let workspace else { return }
        let range = editor.selectedRange()
        OpenQuickly.shared.pick(in: workspace, from: path) { [weak self] pick in
            self?.insert(pick, replacing: range)
        }
    }

    var canInsertLink: Bool { editing && !saving }

    /// Puts the link in the editor as typing would, so Undo takes it back and
    /// the draft follows. A selection of one line becomes the link's text.
    func insert(_ pick: LinkPick, replacing range: NSRange) {
        guard editing, let editor, let core = workspace?.core else { return }
        let text = editor.string as NSString
        let selected = LinkInsertion.clamped(range, toLength: text.length)
        let selection = text.substring(with: selected)
        let note = path
        guard let markdown = LinkInsertion.markdown(pick, from: note, selection: selection, destination: { id, access in
            core.linkToObject(from: note, id: id, access: access)
        }) else {
            let alert = NSAlert()
            alert.messageText = LN("This link cannot be inserted")
            alert.informativeText = LN("The workspace has no single object with this id, or the resource no longer has this access entry.")
            alert.addButton(withTitle: LN("OK"))
            Task { _ = await Alerts.run(alert, in: view.window) }
            return
        }
        let target = LinkInsertion.replacesSelection(selection) ? selected : NSRange(location: NSMaxRange(selected), length: 0)
        let inserted = LinkInsertion.spaced(markdown, at: target.location, in: text)
        if editor.shouldChangeText(in: target, replacementString: inserted) {
            editor.replaceCharacters(in: target, with: inserted)
            editor.didChangeText()
        }
        editor.setSelectedRange(NSRange(location: target.location + (inserted as NSString).length, length: 0))
        AppActivation.show(view.window)
        view.window?.makeFirstResponder(editor)
        DebugBridge.log("link inserted path=\(note.debugDescription) markdown=\(markdown.debugDescription)")
    }

    // MARK: Editing

    @objc func editNote(_ sender: Any?) { beginEditing() }

    func beginEditing(cursorAtEnd: Bool = false, cursorAfterFirstSection: Bool = false) {
        guard !editing, document.editable, isViewLoaded else { return }
        editing = true
        base = document.version
        original = document.markdown
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        let text = NoteTextView(frame: .zero)
        text.isEditable = true
        text.isSelectable = true
        text.isRichText = false
        text.importsGraphics = false
        text.allowsUndo = true
        text.usesFindBar = true
        text.isIncrementalSearchingEnabled = true
        // Markdown is kept exactly as typed.
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.isAutomaticTextReplacementEnabled = false
        text.isAutomaticLinkDetectionEnabled = false
        text.isAutomaticDataDetectionEnabled = false
        text.smartInsertDeleteEnabled = false
        text.font = MarkdownText.body
        text.textColor = .textColor
        text.drawsBackground = false
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.autoresizingMask = [.width]
        text.minSize = NSSize(width: 0, height: 0)
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        text.textContainer?.widthTracksTextView = true
        text.textContainer?.lineFragmentPadding = 0
        text.textContainerInset = NSSize(width: ViewLayout.margin, height: ViewLayout.pageInset)
        text.enableMarkdownStyling()
        text.string = original
        text.delegate = self
        text.onCommandClick = { [weak self] index, point in self?.followLink(inEditorAt: index, point: point) ?? false }
        text.onCancel = { [weak self] in self?.cancelEditing(nil) }
        text.setAccessibilityIdentifier("note.editor")
        text.setAccessibilityLabel(LNf("Markdown text of %@", noteTitle))
        scroll.documentView = text
        editor = text
        editorScroll = scroll
        reading = nil
        fill(scroll)
        updateBar()
        if cursorAtEnd { text.setSelectedRange(NSRange(location: (original as NSString).length, length: 0)) }
        // A new procedure: after its first section's heading, where its text
        // starts.
        if cursorAfterFirstSection {
            let heading = (original as NSString).range(of: "## ")
            if heading.location != NSNotFound {
                let line = (original as NSString).lineRange(for: heading)
                text.setSelectedRange(NSRange(location: NSMaxRange(line), length: 0))
            }
        }
        view.window?.makeFirstResponder(text)
        onStateChange?()
        DebugBridge.log("note editing path=\(path.debugDescription)")
    }

    /// Command-click on a link in the editor, at a character of the text. The
    /// core reads the links of the text as it is now, so a link typed a
    /// moment ago works, and decides what each one is. A link to an object or
    /// a note opens its tab, a web or mail address is shown before it goes to
    /// the browser, and nothing connects or runs (ADR 0018). Returns whether
    /// the click was on a link.
    func followLink(inEditorAt index: Int, point: NSPoint) -> Bool {
        guard editing, let editor, let core = workspace?.core else { return false }
        let found = core.linksInText(note: path, text: editor.string)
        guard let link = found.first(where: { Int($0.utf16Start) <= index && index < Int($0.utf16End) }) else { return false }
        switch link.target {
        case let .web(address):
            if let url = URL(string: address) { LinkOpener.confirmAndOpen(url, from: view.window) }
        case let .mail(address):
            if let url = URL(string: "mailto:" + address) { LinkOpener.confirmAndOpen(url, from: view.window) }
        case .object, .note:
            actions.followLink(link, path, LinkAnchor(view: editor, point: point))
        case .other:
            return false
        }
        return true
    }

    func textDidChange(_ notification: Notification) {
        onStateChange?()
        scheduleDraft()
    }

    // MARK: Drafts

    /// Keeps the editor's text as a draft after a short while, at most once
    /// per interval, off the main thread (ADR 0018). Text that is the same
    /// as the saved note removes the draft instead.
    private func scheduleDraft() {
        guard draftTask == nil, editing else { return }
        draftTask = Task { [weak self] in
            try? await Task.sleep(for: Self.draftInterval)
            guard !Task.isCancelled else { return }
            await self?.keepDraft()
        }
    }

    private func keepDraft() async {
        draftTask = nil
        guard editing, let editor, let drafts = workspace?.drafts else { return }
        let text = editor.string
        let note = path
        let generation = DraftGeneration.current
        if text == original, recoveredAt == nil {
            await DraftWrites.shared.remove(drafts, note: note, generation: generation)
            DebugBridge.log("draft removed path=\(note.debugDescription) same as saved")
            return
        }
        if await DraftWrites.shared.save(drafts, note: note, base: base, text: text, generation: generation + 1) {
            DebugBridge.log("draft kept path=\(note.debugDescription)")
        }
    }

    /// Removes the note's draft: after Save, Cancel, Don't Save or a move to
    /// the Trash. A draft save that was asked for earlier is dropped.
    @discardableResult
    func discardDraft() -> Task<Void, Never> {
        draftTask?.cancel()
        draftTask = nil
        recoveredAt = nil
        let generation = DraftGeneration.nextRemoval()
        let note = path
        guard let drafts = workspace?.drafts else { return Task {} }
        return Task {
            await DraftWrites.shared.remove(drafts, note: note, generation: generation)
            DebugBridge.log("draft discarded path=\(note.debugDescription)")
        }
    }

    /// Shows a draft that was kept before a crash or quit in the editor, not
    /// saved: the person saves it or cancels. It is based on the version it
    /// was kept from, so a note that changed since is a conflict at Save. A
    /// draft without a version was kept after its note was removed: it is
    /// saved as a new note, so the note that is at its path now gives the
    /// usual conflict and is never replaced without a choice. Returns
    /// whether the draft is shown.
    @discardableResult
    func recover(_ draft: NoteDraft) -> Bool {
        guard !editing, document.editable, isViewLoaded else { return false }
        // The note on disk has this text already: nothing would be lost.
        guard draft.text != document.markdown else {
            discardDraft()
            return false
        }
        beginEditing()
        guard let editor else { return false }
        editor.string = draft.text
        base = draft.baseVersion
        recoveredAt = draft.saved
        updateBar()
        onStateChange?()
        DebugBridge.log("draft recovered path=\(path.debugDescription) base=\(draft.baseVersion ?? "-")")
        return true
    }

    /// The tab is closing: an editor that is open drops its draft, as the
    /// person already answered about unsaved changes.
    func closing() {
        if editing { discardDraft() }
    }

    // MARK: Moving to the Trash

    @objc func moveToTrash(_ sender: Any?) { Task { await trash() } }

    /// Whether the note can be moved to the Trash now: an editable note that
    /// is not being edited or saved.
    var canMoveToTrash: Bool { isEditableKind && document.editable && !editing && !saving }

    /// Asks, then moves the note to the Trash (ADR 0018). The core checks the
    /// version before and after the move, so a note that changed in the
    /// meantime is not deleted.
    @discardableResult
    func trash() async -> Bool {
        guard canMoveToTrash, let workspace else { return false }
        // A procedure is deleted as an object: one confirmation that lists
        // what names it, the Trash or for good in a file, and Undo.
        if isProcedure {
            actions.deleteProcedure(path)
            return true
        }
        // The version the person sees when they confirm. If the workspace is
        // read again while the alert is open, a newer version is not moved.
        let version = document.version
        if workspace.isFile { return await removeFromFile(workspace, version: version) }
        let alert = NSAlert()
        alert.messageText = LNf("Move “%@” to the Trash?", noteTitle)
        alert.informativeText = LN("Undo does not bring it back. You can put it back from the Trash in the Finder.") + " "
            + (workspace.writing.gitWorkingTree
                ? LN("Others see that it was deleted after a commit and push.")
                : LN("Anyone with access to this folder may see that it was deleted at once."))
        // Styled as destructive, as every other delete is, because Undo does
        // not put a note back: only the Trash in the Finder does (the walk of
        // v0.5.0, row 7; HIG, Alerts, release 2026-09-27).
        let move = alert.addButton(withTitle: LN("Move to Trash"))
        move.hasDestructiveAction = true
        // Never the default (HIG, Alerts): Return does not move the note.
        move.keyEquivalent = ""
        let cancel = alert.addButton(withTitle: LN("Cancel"))
        cancel.keyEquivalent = "\u{1b}"
        guard Alerts.index(await Alerts.run(alert, in: view.window)) == 0 else { return false }
        saving = true
        updateBar()
        defer {
            saving = false
            updateBar()
        }
        switch await NoteWrites.shared.trash(workspace.core, path: path, version: version) {
        case let .trashed(read, landed):
            discardDraft()
            DebugBridge.log("note trashed path=\(path.debugDescription) to=\(landed.debugDescription)")
            WorkspaceStore.shared.replace(workspaceID, with: read)
            return true
        case let .failed(error, moved):
            DebugBridge.log("note not trashed path=\(path.debugDescription) moved=\(moved) error=\(error)")
            let text = NoteText.trashFailure(error, title: noteTitle, moved: moved)
            await tell(NoteText.Conflict(title: text.title, info: text.info, primary: "", destructive: ""))
            switch error {
            case .Conflict, .LeftInTrash, .NotTrashed: _ = await WorkspaceStore.shared.reload(workspaceID)
            default: break
            }
            return false
        case .removed, .fileFailed:
            // Only a `.leyline` file gives these, in `removeFromFile`.
            return false
        case let .notMoved(message):
            DebugBridge.log("note not trashed path=\(path.debugDescription) system refused")
            await tell(NoteText.Conflict(
                title: LN("The note was not moved to the Trash"),
                info: LN("macOS could not move it to the Trash. Nothing was deleted.") + "\n\n" + SafeText.line(message),
                primary: "", destructive: ""
            ))
            return false
        }
    }

    /// Ends editing without saving. Asks first if there are changes.
    @objc func cancelEditing(_ sender: Any?) {
        guard editing, !saving else { return }
        Task {
            if isDirty {
                let alert = NSAlert()
                alert.messageText = LNf("Discard your changes to “%@”?", noteTitle)
                alert.informativeText = LN("The note stays as it was saved.")
                // Keep Editing is the cancel button: Escape chooses it.
                let keep = alert.addButton(withTitle: LN("Keep Editing"))
                keep.keyEquivalent = "\u{1b}"
                let discard = alert.addButton(withTitle: LN("Discard Changes"))
                discard.hasDestructiveAction = true
                guard Alerts.index(await Alerts.run(alert, in: view.window)) == 1 else { return }
            }
            endEditing()
            DebugBridge.log("note editing cancelled path=\(path.debugDescription)")
        }
    }

    /// Leaves edit mode and shows the document as the workspace has it.
    private func endEditing() {
        editing = false
        reapplied = false
        discardDraft()
        base = nil
        original = ""
        if let latest = workspace?.core.document(path: path) { document = latest }
        showReading()
        onStateChange?()
    }

    /// The workspace was read again. A tab that is not editing shows the
    /// note as it is now; a tab that is editing keeps the person's text.
    func workspaceReplaced() {
        guard let workspace else { return }
        guard !editing else {
            updateBar()
            return
        }
        guard let latest = workspace.core.document(path: path) else {
            onGone?()
            return
        }
        // Links resolve against the whole workspace, so they can change
        // while the note's own text does not.
        let latestLinks = isNote ? (workspace.core.noteLinks(note: path) ?? []) : []
        if latest != document || latestLinks != links {
            document = latest
            showReading()
        } else {
            updateBar()
        }
    }

    // MARK: Saving

    /// What a save ended with.
    enum SaveOutcome: Equatable {
        /// The text is on disk: in the note, or in a copy of it.
        case saved
        /// The person chose to discard their changes.
        case discarded
        /// Nothing was saved, and the text is still in the editor.
        case notSaved
    }

    /// Writes a note in place of `NoteWrites`. Tests set it to make a save
    /// slow, or fail.
    var writer: ((OpenWorkspace, _ path: String, _ text: String, _ base: String?, _ accept: Bool) async -> NoteSaveResult)?

    private func write(_ core: OpenWorkspace, path: String, text: String, base: String?, accept: Bool) async -> NoteSaveResult {
        if let writer { return await writer(core, path, text, base, accept) }
        if isProcedure { return await NoteWrites.shared.saveProcedureText(core, path: path, text: text, base: base, accept: accept) }
        return await NoteWrites.shared.save(core, path: path, text: text, base: base, accept: accept)
    }

    /// The version that the editor's text is based on, while editing.
    var baseVersion: String? { base }

    private var saveWaiters: [CheckedContinuation<Void, Never>] = []

    /// Returns when no save is running.
    func waitForSave() async {
        guard saving else { return }
        await withCheckedContinuation { saveWaiters.append($0) }
    }

    @objc func saveNote(_ sender: Any?) {
        Task { _ = await save() }
    }

    /// Saves the text. The editor takes no typing while the save runs. If
    /// the text in the editor still differs from what was saved, it stays in
    /// edit mode, based on the version that was written.
    @discardableResult
    func save() async -> SaveOutcome {
        guard editing, !saving, let editor, let workspace else { return .notSaved }
        let text = editor.string
        saving = true
        editor.isEditable = false
        updateBar()
        defer {
            saving = false
            self.editor?.isEditable = true
            updateBar()
            let waiters = saveWaiters
            saveWaiters = []
            for waiter in waiters { waiter.resume() }
        }
        var accept = false
        while true {
            switch await write(workspace.core, path: path, text: text, base: base, accept: accept) {
            case let .saved(_, version, read):
                saved(text: text, version: version, read: read)
                return .saved
            case let .failed(.SuspectedSecrets(found)):
                guard await confirmSecrets(found) else {
                    select(line: found.first?.line ?? 1)
                    return .notSaved
                }
                accept = true
            case let .failed(.Conflict(kind, current, other, otherIsFolder, kept, written)):
                DebugBridge.log("note conflict path=\(path.debugDescription) kind=\(kind) written=\(written) current=\(current ?? "-")")
                if written {
                    // The text is at the note's path; the other version was
                    // kept in a file. Say so, and show the note on disk.
                    await tell(NoteText.conflict(kind: kind, title: noteTitle, name: fileName, other: other, otherIsFolder: otherIsFolder, kept: kept, written: true))
                    editing = false
                    _ = await WorkspaceStore.shared.reload(workspaceID)
                    endEditing()
                    return .saved
                }
                switch await resolve(kind: kind, other: other, otherIsFolder: otherIsFolder, kept: kept) {
                case .saveAgain:
                    // The note is gone: save the text again at the same
                    // path, as a new note, which never replaces a file that
                    // is there by then.
                    base = nil
                case .saveCopy:
                    return await saveCopy(text: text, accepted: accept) ? .saved : .notSaved
                case .reload:
                    editing = false
                    _ = await WorkspaceStore.shared.reload(workspaceID)
                    endEditing()
                    if workspace.core.document(path: path) == nil { onGone?() }
                    DebugBridge.log("note reloaded path=\(path.debugDescription)")
                    return .discarded
                case .keepEditing:
                    return .notSaved
                }
            case let .failed(error):
                DebugBridge.log("note not saved path=\(path.debugDescription) error=\(error)")
                await fail(error)
                return .notSaved
            case let .fileFailed(failure):
                return await fileFailed(failure)
            }
        }
    }

    /// A `.leyline` file could not be saved in place. The person saved a
    /// copy, reloads, or reapplies: the file is opened again as it is on
    /// disk and the text stays in the editor, based on the version it was
    /// based on, for the person to check and save (ADR 0015, Conflicts).
    private func fileFailed(_ failure: FileFailure) async -> SaveOutcome {
        guard let workspace else { return .notSaved }
        switch await FileSaveFlow.resolve(failure, in: workspace, window: view.window) {
        case .copied:
            // The text is in the copy; this tab shows the note as it is.
            editing = false
            endEditing()
            return .saved
        case .written:
            editing = false
            _ = await WorkspaceStore.shared.reload(workspaceID)
            endEditing()
            return .saved
        case .reload:
            editing = false
            _ = await WorkspaceStore.shared.reload(workspaceID)
            endEditing()
            if self.workspace?.core.document(path: path) == nil { onGone?() }
            DebugBridge.log("note reloaded path=\(path.debugDescription)")
            return .discarded
        case let .reapply(conflicts):
            _ = await WorkspaceStore.shared.reload(workspaceID)
            reapplied = true
            reappliedSections = FileText.reappliedSections(conflicts, path: path)
            updateBar()
            DebugBridge.log("note reapplied path=\(path.debugDescription)")
            return .notSaved
        case .keepEditing:
            return .notSaved
        }
    }

    /// Asks, then removes the note from a `.leyline` file for good: a file
    /// has no Trash (ADR 0015). The core checks the version first, so a
    /// note that changed in the meantime is not removed.
    private func removeFromFile(_ workspace: LoadedWorkspace, version: String) async -> Bool {
        let alert = NSAlert()
        alert.messageText = LFf("Delete “%@” for good?", noteTitle)
        alert.informativeText = LFf("A .leyline file has no Trash, so the note cannot be put back from the Finder. Only the last %lld backups of the file on this computer keep it, until newer saves replace them.", Int64(FilePlace.backups))
            + " " + FileText.audience
        // Deleting for good, which nothing in the app can undo: destructive,
        // and no default, so Return does not delete (HIG, Alerts).
        let delete = alert.addButton(withTitle: LF("Delete"))
        delete.hasDestructiveAction = true
        delete.keyEquivalent = ""
        let cancel = alert.addButton(withTitle: LN("Cancel"))
        cancel.keyEquivalent = "\u{1b}"
        guard Alerts.index(await Alerts.run(alert, in: view.window)) == 0 else { return false }
        saving = true
        updateBar()
        defer {
            saving = false
            updateBar()
        }
        switch await NoteWrites.shared.trash(workspace.core, path: path, version: version) {
        case let .removed(read):
            discardDraft()
            DebugBridge.log("note deleted from file path=\(path.debugDescription)")
            WorkspaceStore.shared.replace(workspaceID, with: read)
            return true
        case let .fileFailed(failure):
            switch await FileSaveFlow.resolve(failure, in: workspace, window: view.window) {
            case .copied, .keepEditing: return false
            case .written:
                _ = await WorkspaceStore.shared.reload(workspaceID)
                return true
            case .reload, .reapply:
                // Delete Note… can be chosen again on the note as it is now.
                _ = await WorkspaceStore.shared.reload(workspaceID)
                return false
            }
        case let .failed(error, _):
            DebugBridge.log("note not deleted path=\(path.debugDescription) error=\(error)")
            let info: String = if case .Conflict = error {
                LF("The note changed after you read it, so it was not deleted. Nothing was deleted.")
            } else {
                NoteText.reason(error)
            }
            await tell(NoteText.Conflict(title: LF("The note was not deleted"), info: info, primary: "", destructive: ""))
            if case .Conflict = error { _ = await WorkspaceStore.shared.reload(workspaceID) }
            return false
        case .trashed, .notMoved:
            return false
        }
    }

    /// After a save: the workspace read again replaces the open one. If the
    /// editor's text changed meanwhile, editing goes on from the version
    /// that was written; otherwise the tab shows the saved note.
    private func saved(text: String, version: String, read: ReadWorkspace) {
        reapplied = false
        let current = editor?.string ?? text
        if current != text {
            original = text
            base = version
            recoveredAt = nil
            WorkspaceStore.shared.replace(workspaceID, with: read)
            scheduleDraft()
            onStateChange?()
            DebugBridge.log("note saved path=\(path.debugDescription) version=\(version) newer text stays in the editor")
            return
        }
        original = text
        editing = false
        discardDraft()
        base = nil
        // Every tab of the workspace, this one too, shows the workspace read
        // again.
        WorkspaceStore.shared.replace(workspaceID, with: read)
        workspaceReplaced()
        onStateChange?()
        DebugBridge.log("note saved path=\(path.debugDescription) version=\(version)")
    }

    /// Asks whether to save text that looks like it holds secrets. Keep
    /// Editing is the default; saving is never the default (ADR 0018).
    private func confirmSecrets(_ found: [SuspectedSecret]) async -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = isProcedure ? ProcedureText.secretTitle : LN("This note may contain a secret")
        alert.informativeText = NoteText.secrets(found) + "\n\n"
            + (isProcedure ? ProcedureText.secretInfo
                : LN("Notes are not for secrets: everyone with access to the workspace can read them, and a saved secret can stay in copies and history. Remove it and refer to a vault item instead, or save anyway if this is a false alarm."))
        alert.addButton(withTitle: LN("Keep Editing"))
        let anyway = alert.addButton(withTitle: LN("Save Anyway"))
        anyway.hasDestructiveAction = true
        anyway.keyEquivalent = ""
        return Alerts.index(await Alerts.run(alert, in: view.window)) == 1
    }

    /// Selects a line of the editor, from 1.
    private func select(line: UInt32) {
        guard let editor else { return }
        let text = editor.string as NSString
        var location = 0
        var current: UInt32 = 1
        while current < line, location < text.length {
            let range = text.lineRange(for: NSRange(location: location, length: 0))
            location = NSMaxRange(range)
            current += 1
        }
        let range = text.lineRange(for: NSRange(location: min(location, text.length), length: 0))
        editor.setSelectedRange(range)
        editor.scrollRangeToVisible(range)
        view.window?.makeFirstResponder(editor)
    }

    private func fail(_ error: NoteWriteError) async {
        let (title, info) = NoteText.failure(error)
        await tell(NoteText.Conflict(title: title, info: info, primary: "", destructive: ""))
    }

    /// An alert with only OK.
    private func tell(_ text: NoteText.Conflict) async {
        let alert = NSAlert()
        alert.messageText = text.title
        alert.informativeText = text.info
        alert.addButton(withTitle: LN("OK"))
        _ = await Alerts.run(alert, in: view.window)
    }

    private enum Resolution { case saveAgain, saveCopy, reload, keepEditing }

    /// The note on disk is not what editing started from. Nothing was saved
    /// or overwritten; the person chooses what to do with their text.
    private func resolve(kind: ConflictKind, other: String?, otherIsFolder: Bool, kept: String?) async -> Resolution {
        let text = NoteText.conflict(kind: kind, title: noteTitle, name: fileName, other: other, otherIsFolder: otherIsFolder, kept: kept, written: false)
        let alert = NSAlert()
        alert.messageText = text.title
        alert.informativeText = text.info
        alert.addButton(withTitle: text.primary)
        // Keep Editing is the cancel button: Escape chooses it.
        let keep = alert.addButton(withTitle: LN("Keep Editing"))
        keep.keyEquivalent = "\u{1b}"
        let reload = alert.addButton(withTitle: text.destructive)
        reload.hasDestructiveAction = true
        switch Alerts.index(await Alerts.run(alert, in: view.window)) {
        case 0: return kind == .removed ? .saveAgain : .saveCopy
        case 2: return .reload
        default: return .keepEditing
        }
    }

    /// Saves the person's text as a new note next to this one, and shows the
    /// note on disk here.
    private func saveCopy(text: String, accepted: Bool) async -> Bool {
        if isProcedure { return await saveProcedureCopy(text: text, accepted: accepted) }
        guard let workspace,
              let copy = workspace.core.suggestNotePath(folder: NoteText.folder(of: path), title: NoteText.copyTitle(document.reference.title))
        else {
            await fail(.Other(message: LN("No name for a copy was found.")))
            return false
        }
        var accept = accepted
        while true {
            switch await write(workspace.core, path: copy, text: text, base: nil, accept: accept) {
            case let .saved(path, _, read):
                WorkspaceStore.shared.replace(workspaceID, with: read)
                editing = false
                endEditing()
                actions.openDocument(path)
                DebugBridge.log("note copy saved path=\(path.debugDescription)")
                return true
            case let .failed(.SuspectedSecrets(found)):
                guard await confirmSecrets(found) else { return false }
                accept = true
            case let .failed(error):
                if case .Conflict = error {
                    await fail(.Other(message: LN("A file with the name of the copy appeared on disk. Try again.")))
                } else {
                    await fail(error)
                }
                return false
            case let .fileFailed(failure):
                // The copy of the note is a change of the file too.
                return await fileFailed(failure) == .saved
            }
        }
    }

    /// Saves the person's text as a new procedure next to this one, with a
    /// copy of its front matter and a new id, and shows the procedure on
    /// disk here.
    private func saveProcedureCopy(text: String, accepted: Bool) async -> Bool {
        guard let workspace, let info = document.procedure else { return false }
        let title = ProcedureText.copyTitle(document.reference.title)
        guard let copy = workspace.core.suggestProcedurePath(space: document.reference.space, title: title) else {
            await fail(.Other(message: LN("No name for a copy was found.")))
            return false
        }
        let form = ProcedureForm(title: title, effect: info.effect, owner: info.owner, platforms: info.platforms, resources: info.resources.map(\.id))
        var accept = accepted
        while true {
            switch await NoteWrites.shared.saveProcedure(workspace.core, path: copy, form: form, text: text, base: nil, accept: accept) {
            case let .saved(path, _, _, read):
                WorkspaceStore.shared.replace(workspaceID, with: read)
                editing = false
                endEditing()
                actions.openDocument(path)
                DebugBridge.log("procedure copy saved path=\(path.debugDescription)")
                return true
            case let .failed(.SuspectedSecretsInText(found)):
                guard await confirmSecrets(found) else { return false }
                accept = true
            case .failed(.SuspectedSecrets):
                // The fields are a copy of the procedure's; a secret in them
                // is not copied without the person fixing it first.
                await fail(.Other(message: LP("Fields of this procedure look like they hold a secret, so no copy was saved. Fix them in Edit Details… first.")))
                return false
            case let .failed(error):
                await fail(.Other(message: ProcedureText.reason(error)))
                return false
            case let .fileFailed(failure):
                return await fileFailed(failure) == .saved
            }
        }
    }

    // MARK: Closing

    /// Asks what to do with unsaved changes before the tab closes. Returns
    /// whether it may close. A save that is running is waited for first,
    /// and a choice to discard the changes after a conflict lets it close.
    func mayClose() async -> Bool {
        await waitForSave()
        guard isDirty else { return true }
        let alert = NSAlert()
        alert.messageText = LNf("Do you want to save the changes to “%@”?", noteTitle)
        alert.informativeText = LN("Your changes are lost if you don’t save them.")
        alert.addButton(withTitle: LN("Save"))
        alert.addButton(withTitle: LN("Cancel"))
        let discard = alert.addButton(withTitle: LN("Don’t Save"))
        discard.hasDestructiveAction = true
        discard.keyEquivalent = "d"
        discard.keyEquivalentModifierMask = [.command]
        switch Alerts.index(await Alerts.run(alert, in: view.window)) {
        case 0: return await save() != .notSaved
        case 2:
            await discardDraft().value
            return true
        default: return false
        }
    }

    // MARK: Debug

    /// Replaces the editor's text as typing would, with undo.
    func debugSetText(_ text: String, append: Bool) {
        guard let editor else { return }
        let length = (editor.string as NSString).length
        let range = append ? NSRange(location: length, length: 0) : NSRange(location: 0, length: length)
        if editor.shouldChangeText(in: range, replacementString: text) {
            editor.replaceCharacters(in: range, with: text)
            editor.didChangeText()
        }
    }

    /// The warning above the note, as shown.
    var debugWarning: String { warningRow.isHidden ? "" : warningLabel.stringValue }

    /// The hint above a procedure's text while it is edited, as shown.
    var debugHint: String { hintRow.isHidden ? "" : hintLabel.stringValue }

    var debugState: String {
        "path=\(path.debugDescription) editable=\(document.editable) editing=\(editing) dirty=\(isDirty) recovered=\(recoveredAt != nil) reapplied=\(reapplied) copies=\(document.conflictCopies.count) version=\(document.version)"
    }
}
