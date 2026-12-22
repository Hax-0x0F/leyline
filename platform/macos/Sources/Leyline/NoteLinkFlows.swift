import AppKit
import LeylineFFI
import LeylineKit

// Links in notes: what is said about them, and the flows that change files
// (ADR 0018, decided on 2026-12-04). Every change is shown before it is
// saved, and only the person's confirmation saves it. The core writes; this
// file asks and reports.

// MARK: - Words

enum NoteLinkText {
    /// A tooltip for a link that Leyline opens itself.
    static func tooltip(_ link: NoteLink) -> String {
        switch link.state {
        case .broken:
            return LNf("Broken link: nothing is at %@. Click to see what Leyline suggests.", link.summary)
        case .object:
            let base = LNf("Opens %@ in Leyline. It never connects.", link.summary)
            return LinkMark(link) == .outOfDate ? base + " " + LN("The path is out of date.") : base
        case .note:
            return LNf("Opens the note %@.", link.summary)
        case .notResolved:
            return link.summary
        }
    }

    /// The words after a link that needs a fix, so that colour is not the
    /// only sign.
    static func markWords(_ mark: LinkMark) -> String {
        switch mark {
        case .broken: LN("broken link")
        case .outOfDate: LN("path out of date")
        case .plain: ""
        }
    }

    static func why(_ reason: BrokenLink) -> String {
        switch reason {
        case .outsideWorkspace: LN("The path leaves the workspace.")
        case .noObject: LN("No object in the workspace has the id in this link.")
        case .severalObjects: LN("Several objects in the workspace have the id in this link.")
        case .noFile: LN("There is no note at this path.")
        }
    }

    /// The changes of some notes as plain text: the note, then each line with
    /// the destination before and after.
    static func changes(_ edits: [(path: String, changes: [LinkChange])], limit: Int = 40) -> String {
        var lines: [String] = []
        var shown = 0
        var more = 0
        for edit in edits {
            lines.append(SafeText.line(edit.path))
            for change in edit.changes {
                if shown >= limit { more += 1; continue }
                shown += 1
                lines.append("  " + LNf("Line %lld: %@  →  %@", Int64(change.line), SafeText.line(change.before), SafeText.line(change.after)))
            }
        }
        if more > 0 { lines.append(LNf("and %lld more", Int64(more))) }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Saving, off the main thread

extension NoteWrites {
    /// Saves the link fixes that the person confirmed, one save at a time like
    /// every note write. The workspace read again is made here, off the main
    /// thread.
    func saveLinkEdits(_ core: OpenWorkspace, edits: [LinkEdit], accept: Bool) -> LinkSaveStep {
        step { try core.saveLinkEdits(edits: edits, acceptSuspectedSecrets: accept) }
    }

    func moveNote(_ core: OpenWorkspace, proposal: NoteMoveProposal, accept: Bool) -> LinkSaveStep {
        step { try core.moveNote(proposal: proposal, acceptSuspectedSecrets: accept) }
    }

    private func step(_ save: () throws -> LinksSaved) -> LinkSaveStep {
        do {
            let saved = try save()
            return .saved(LinkSaveReport(saved: saved.saved, failed: saved.failed, prepared: ReadWorkspace(saved.workspace)))
        } catch let failure as LinkSaveFailure {
            switch failure {
            case let .SuspectedSecrets(notes): return .suspected(notes)
            case let .Write(error): return .refused(error)
            }
        } catch {
            return .refused(.Other(message: error.localizedDescription))
        }
    }
}

// MARK: - Alerts

/// The questions of a link flow, as alerts on a window.
@MainActor
struct AlertLinkPrompts: MovePrompts {
    let window: NSWindow?
    let workspace: LoadedWorkspace
    /// Notes that are open with unsaved changes, for a move's warning.
    var unsaved: Set<String> = []
    /// What the move asks about: the note's title.
    var title = ""

    func confirmChanges(_ edits: [LinkEdit]) async -> Bool {
        let alert = NSAlert()
        alert.messageText = LN("Fix these links?")
        alert.informativeText = LN("Only the destination of each link changes. Everything else in the notes stays as it is.") + " " + NoteText.audience(workspace)
        alert.accessoryView = Self.list(NoteLinkText.changes(edits.map { ($0.path, $0.changes) }))
        alert.addButton(withTitle: LN("Fix Links"))
        let cancel = alert.addButton(withTitle: LN("Cancel"))
        cancel.keyEquivalent = "\u{1b}"
        return Alerts.index(await Alerts.run(alert, in: window)) == 0
    }

    func confirmSecrets(_ notes: [NoteSuspectedSecrets]) async -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = LN("A note may contain a secret")
        let text = notes.map { SafeText.line($0.path) + "\n" + NoteText.secrets($0.found) }.joined(separator: "\n\n")
        alert.informativeText = LN("Notes are not for secrets: everyone with access to the workspace can read them, and a saved secret can stay in copies and history. Nothing was changed. Save anyway only if this is a false alarm.")
        alert.accessoryView = Self.list(text)
        // Not saving is the default (ADR 0018).
        alert.addButton(withTitle: LN("Cancel"))
        let anyway = alert.addButton(withTitle: LN("Save Anyway"))
        anyway.hasDestructiveAction = true
        anyway.keyEquivalent = ""
        return Alerts.index(await Alerts.run(alert, in: window)) == 1
    }

    func refused(_ error: NoteWriteError) async {
        let alert = NSAlert()
        alert.messageText = LN("The links were not changed")
        alert.informativeText = NoteText.reason(error)
        alert.addButton(withTitle: LN("OK"))
        _ = await Alerts.run(alert, in: window)
    }

    func choose(_ sheet: NoteMoveSheet) async -> MoveChoice {
        let proposal = sheet.proposal
        let alert = NSAlert()
        let name = NoteText.fileName(of: proposal.to)
        let folder = NoteText.folder(of: proposal.to)
        let target = folder == NoteText.folder(of: proposal.from) ? name : NoteText.folderLabel(folder, in: workspace) + " › " + name
        alert.messageText = LNf("Move “%@” to “%@”?", SafeText.line(title), SafeText.line(target))
        var info: [String] = []
        if sheet.rows.isEmpty, sheet.own.isEmpty, sheet.unfixed.isEmpty {
            info.append(LN("No other note links to it, and its own links need no change."))
        } else {
            info.append(LN("Links to this note, and its own links, can be fixed in the same save. With Move Only they are left as they are, so some links break, and they are listed under Links to Fix."))
        }
        info.append(NoteText.audience(workspace))
        alert.informativeText = info.joined(separator: " ")
        var detail: [String] = []
        if !sheet.own.isEmpty {
            detail.append(LN("Links in this note") + "\n" + NoteLinkText.changes([(proposal.to, sheet.own)]))
        }
        if !sheet.rows.isEmpty {
            detail.append(LN("Notes that link to it") + "\n" + NoteLinkText.changes(sheet.rows.map { ($0.path, $0.changes) }))
        }
        if !sheet.unfixed.isEmpty {
            detail.append(LN("Leyline does not change procedures. Their links to this note will break:") + "\n" + sheet.unfixed.map { SafeText.line($0) }.joined(separator: "\n"))
        }
        let open = sheet.affected(amongUnsaved: unsaved)
        if !open.isEmpty {
            detail.append(LN("These notes have unsaved changes in another tab. Saving them afterwards will report a conflict:") + "\n" + open.map { SafeText.line($0) }.joined(separator: "\n"))
        }
        if !detail.isEmpty { alert.accessoryView = Self.list(detail.joined(separator: "\n\n")) }
        let hasFixes = sheet.fixableCount > 0
        alert.addButton(withTitle: hasFixes ? LN("Move and Fix Links") : LN("Move"))
        if hasFixes { alert.addButton(withTitle: LN("Move Only")) }
        let cancel = alert.addButton(withTitle: LN("Cancel"))
        cancel.keyEquivalent = "\u{1b}"
        let index = Alerts.index(await Alerts.run(alert, in: window))
        switch (hasFixes, index) {
        case (_, 0): return hasFixes ? .moveAndFix : .moveOnly
        case (true, 1): return .moveOnly
        default: return .cancel
        }
    }

    /// A read-only, selectable text in a box that scrolls, for a list that
    /// can be long.
    static func list(_ text: String) -> NSView {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 460, height: 160))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let view = NSTextView(frame: scroll.bounds)
        view.isEditable = false
        view.isSelectable = true
        view.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        view.textContainerInset = NSSize(width: 6, height: 6)
        view.string = text
        view.autoresizingMask = [.width]
        view.isVerticallyResizable = true
        view.textContainer?.widthTracksTextView = true
        view.setAccessibilityLabel(LN("Changes"))
        view.setAccessibilityIdentifier("links.changes")
        scroll.documentView = view
        return scroll
    }
}

// MARK: - The flows

/// Fixing links and moving notes for one workspace: asks, saves off the main
/// thread, and replaces the open workspace with the one read again.
@MainActor
enum NoteLinkActions {
    /// Shows every change and saves only after the person confirms. Returns
    /// whether something was saved.
    @discardableResult
    static func fix(_ edits: [LinkEdit], in workspace: LoadedWorkspace, window: NSWindow?) async -> Bool {
        // Links are fixed with the folder's calls, which a `.leyline` file
        // does not take yet: say so before anything is shown.
        guard !workspace.isFile else {
            await FileSaveFlow.tell(LF("The links were not fixed"), NoteText.refusal(.archive), window: window)
            return false
        }
        let core = workspace.core
        let prompts = AlertLinkPrompts(window: window, workspace: workspace)
        let outcome = await LinkFlow.fix(edits, prompts: prompts) { edits, accept in
            return await NoteWrites.shared.saveLinkEdits(core, edits: edits, accept: accept)
        }
        guard case let .saved(report) = outcome else { return false }
        await finish(report, in: workspace, window: window)
        DebugBridge.log("links fixed notes=\(report.saved.map(\.path)) failed=\(report.failed.map(\.path))")
        return true
    }

    /// The out-of-date paths of one note.
    static func fixOutOfDate(note: String, in workspace: LoadedWorkspace, window: NSWindow?) async {
        guard let edit = workspace.core.proposeStaleFixes(note: note) else { return }
        await fix([edit], in: workspace, window: window)
    }

    /// A broken link pointed at a note that the core suggested.
    static func fixBroken(note: String, link: NoteLink, to target: String, in workspace: LoadedWorkspace, window: NSWindow?) async {
        guard let edit = workspace.core.proposeLinkFix(note: note, destinationStart: link.destinationStart, to: target) else { return }
        await fix([edit], in: workspace, window: window)
    }

    /// Replaces the workspace and says which notes were not saved.
    static func finish(_ report: LinkSaveReport, in workspace: LoadedWorkspace, window: NSWindow?, beforeReplace: (ReadWorkspace?) -> Void = { _ in }) async {
        let read = report.prepared as? ReadWorkspace
        beforeReplace(read)
        if let read {
            WorkspaceStore.shared.replace(workspace.id, with: read)
        } else {
            _ = await WorkspaceStore.shared.reload(workspace.id)
        }
        guard !report.failed.isEmpty else { return }
        let alert = NSAlert()
        alert.messageText = LN("Some notes were not changed")
        let lines = report.failed.map { failed -> String in
            let reason = failed.error.conflictChangedOnDisk ? LN("It changed on disk after Leyline read it.") : NoteText.reason(failed.error)
            return "• " + SafeText.line(failed.path) + (reason.isEmpty ? "" : ": " + reason)
        }
        alert.informativeText = LN("These notes were not saved, so their links are still listed under Links to Fix.") + "\n\n" + lines.joined(separator: "\n")
        alert.addButton(withTitle: LN("OK"))
        _ = await Alerts.run(alert, in: window)
    }
}

private extension NoteWriteError {
    /// A conflict, which `NoteText.reason` leaves empty.
    var conflictChangedOnDisk: Bool {
        if case .Conflict = self { return true }
        return false
    }
}
