import AppKit
import LeylineFFI
import LeylineKit
import SwiftUI

// MARK: - Following a link

/// Links in notes (ADR 0018, decided on 2026-12-04). A click opens a tab or
/// explains why it cannot, and never connects: nothing here reaches a
/// session or the login code.
extension MainWindowController {
    func followLink(_ link: NoteLink, in note: String, workspace: LoadedWorkspace, anchor: LinkAnchor?) {
        let click = LinkClick(link)
        DebugBridge.log("link click note=\(note.debugDescription) line=\(link.line) click=\(click)")
        switch click {
        case let .object(target, access, notice):
            openObject(target, access: access, notice: notice, from: note, in: workspace)
        case let .note(path):
            show(.document(workspace: workspace.id, path: path))
        case let .broken(reason, suggestions):
            // A git workspace adds the rename that git recorded (#54),
            // read off the main thread before the menu opens.
            Task {
                let found = await GitRenames.suggestions(note: note, link: link, plain: suggestions, in: workspace)
                showBrokenMenu(link, reason: reason, suggestions: found, note: note, workspace: workspace, anchor: anchor)
            }
        case .none:
            break
        }
    }

    /// Opens the object's own view, with the access entry selected if the
    /// link names one that exists, and a notice if its path is out of date.
    private func openObject(_ target: ObjectTarget, access: String?, notice: LinkNotice?, from note: String, in workspace: LoadedWorkspace) {
        let content: TabContent
        switch target {
        case let .resource(file): content = .resource(workspace: workspace.id, file: file)
        case let .document(path): content = .document(workspace: workspace.id, path: path)
        case let .overview(space, locationFile): content = .overview(workspace: workspace.id, space: space, locationFile: locationFile)
        case let .noView(kind, path):
            Task { await tellNoView(kind: kind, path: path) }
            return
        }
        guard show(content), let tab = tabs.first(where: { $0.content == content }) else { return }
        let model = notice.map { noticeModel($0, note: note, workspace: workspace) }
        switch tab.controller {
        case let host as NSHostingController<ResourceView>:
            host.rootView.notice = model
            host.rootView.linkedAccess = access
        case let host as NSHostingController<OverviewView>:
            host.rootView.notice = model
        case let object as ObjectTabController:
            object.setNotice(model, access: access)
        case let document as DocumentTabController:
            document.setNotice(model)
        default:
            break
        }
    }

    private func noticeModel(_ notice: LinkNotice, note: String, workspace: LoadedWorkspace) -> LinkNoticeModel {
        let title = D(workspace.core.document(path: note)?.reference.title ?? note)
        switch notice {
        case .outOfDate:
            return LinkNoticeModel(
                text: LNf("A link in “%@” reaches this by an out-of-date path.", title),
                fixTitle: LN("Fix Path…"),
                fix: { [weak self] in
                    guard let self else { return }
                    Task { await NoteLinkActions.fixOutOfDate(note: note, in: workspace, window: self.window) }
                }
            )
        case let .accessMissing(access):
            return LinkNoticeModel(text: LNf("A link in “%@” names the access entry “%@”, which this resource no longer has. The resource opened instead.", title, D(access)))
        }
    }

    private func tellNoView(kind: String?, path: String) async {
        let alert = NSAlert()
        alert.messageText = LN("This object has no view yet")
        alert.informativeText = LNf("The link leads to %@. Leyline does not show this kind of object on its own in this version, so nothing was opened.", D(path))
        alert.addButton(withTitle: LN("OK"))
        _ = await Alerts.run(alert, in: window)
    }

    /// What a broken link offers: why, the notes with the same file name,
    /// and the list of all links to fix. Every fix is confirmed before it is
    /// saved.
    private func showBrokenMenu(_ link: NoteLink, reason: BrokenLink, suggestions found: NoteSuggestions, note: String, workspace: LoadedWorkspace, anchor: LinkAnchor?) {
        let suggestions = found.paths
        let menu = NSMenu(title: LN("Broken link"))
        menu.autoenablesItems = false
        let why = NSMenuItem(title: LN("Broken link") + ": " + NoteLinkText.why(reason), action: nil, keyEquivalent: "")
        why.isEnabled = false
        menu.addItem(why)
        menu.addItem(.separator())
        if suggestions.isEmpty {
            let none = NSMenuItem(title: GitWorkspaceModel.isGitWorkspace(workspace) && GitPlace.git != nil
                ? LG("Leyline found no note with the same file name, and the history shows no rename.")
                : LN("Leyline found no note with the same file name."), action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        } else {
            let head = NSMenuItem(title: LN("Point the link to:"), action: nil, keyEquivalent: "")
            head.isEnabled = false
            menu.addItem(head)
            for path in suggestions {
                menu.addItem(ClosureMenuItem(title: "  " + GitRenames.title(path, in: found) + "…") { [weak self] in
                    guard let self else { return }
                    Task { await NoteLinkActions.fixBroken(note: note, link: link, to: path, in: workspace, window: self.window) }
                })
            }
        }
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: LN("Links to Fix…")) { [weak self] in
            guard let self else { return }
            LinksToFixWindows.shared.show(workspace, main: self)
        })
        if let anchor {
            menu.popUp(positioning: nil, at: anchor.point, in: anchor.view)
        } else if let view = window?.contentView {
            menu.popUp(positioning: nil, at: NSPoint(x: view.bounds.midX, y: view.bounds.midY), in: view)
        }
    }

    // MARK: Renaming or moving a note

    /// Asks for a new name and folder, shows what the move does to links,
    /// and moves the note after a confirmation. Not while the note is being
    /// edited, as for the Trash.
    func moveNote(_ path: String, in workspace: LoadedWorkspace) async {
        let content = TabContent.document(workspace: workspace.id, path: path)
        guard workspace.writing.refusal == nil, !workspace.isFile,
              let tab = tabs.first(where: { $0.content == content }),
              let controller = tab.controller as? DocumentTabController,
              controller.canMove,
              let target = await askNewPath(for: path, title: controller.noteTitle, in: workspace),
              target != path
        else { return }
        let core = workspace.core
        let proposal: Result<NoteMoveProposal, NoteWriteError> = await Task.detached(priority: .userInitiated) {
            do { return .success(try core.proposeNoteMove(from: path, to: target)) } catch let error as NoteWriteError { return .failure(error) } catch { return .failure(.Other(message: error.localizedDescription)) }
        }.value
        switch proposal {
        case let .failure(error):
            await tellMoveRefused(error, title: controller.noteTitle)
        case let .success(proposal):
            let unsaved = Set(unsavedTabs(in: workspace.id).compactMap { ($0.controller as? DocumentTabController)?.path })
            var prompts = AlertLinkPrompts(window: window, workspace: workspace, unsaved: unsaved)
            prompts.title = controller.noteTitle
            let outcome = await LinkFlow.move(NoteMoveSheet(proposal), prompts: prompts) { proposal, accept in
                return await NoteWrites.shared.moveNote(core, proposal: proposal, accept: accept)
            }
            guard case let .moved(report, fixed) = outcome else { return }
            DebugBridge.log("note moved from=\(path.debugDescription) to=\(target.debugDescription) fixed=\(fixed) saved=\(report.saved.map(\.path)) failed=\(report.failed.map(\.path))")
            if let drafts = workspace.drafts { await DraftWrites.shared.move(drafts, from: path, to: target) }
            await NoteLinkActions.finish(report, in: workspace, window: window) { read in
                // The tab follows the note before the workspace read again
                // replaces the old one, so it is not closed as gone.
                guard let read else { return }
                tab.content = .document(workspace: workspace.id, path: target)
                controller.moved(to: target, in: read)
            }
        }
    }

    /// The new path, from a name and a folder that the person chooses.
    private func askNewPath(for path: String, title: String, in workspace: LoadedWorkspace) async -> String? {
        let current = NoteText.folder(of: path)
        var folders: Set<String> = [current]
        for space in workspace.tree.spaces {
            folders.insert("spaces/\(space.folder)/notes")
            for note in workspace.core.overview(space: space.folder, locationFile: nil, eventLimit: 0)?.notes ?? [] {
                folders.insert(NoteText.folder(of: note.path))
            }
        }
        let sorted = folders.sorted()
        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        // menu.addItem keeps two folders with one name; addItem(withTitle:) would merge them.
        for folder in sorted {
            popup.menu?.addItem(NSMenuItem(title: SafeText.line(NoteText.folderLabel(folder, in: workspace)), action: nil, keyEquivalent: ""))
        }
        popup.selectItem(at: sorted.firstIndex(of: current) ?? 0)
        popup.setAccessibilityIdentifier("moveNote.folder")
        popup.setAccessibilityLabel(LN("Folder"))
        let field = NSTextField(string: NoteText.fileName(of: path))
        field.setAccessibilityIdentifier("moveNote.name")
        field.setAccessibilityLabel(LN("Name"))
        field.widthAnchor.constraint(greaterThanOrEqualToConstant: 300).isActive = true
        // The file's name, which is not the title that the person reads: a
        // note's title is its first heading.
        let grid = NSGridView(views: [[NSTextField(labelWithString: LN("File name:")), field], [NSTextField(labelWithString: LN("Folder:")), popup]])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.frame = NSRect(x: 0, y: 0, width: 400, height: 56)
        let alert = NSAlert()
        alert.messageText = LNf("Rename or move “%@”", SafeText.line(title))
        alert.informativeText = LN("Only the file name and folder change, so a note with a heading keeps that title. The next step shows what happens to links before anything is saved.")
        alert.accessoryView = grid
        alert.addButton(withTitle: LN("Continue"))
        alert.addButton(withTitle: LN("Cancel"))
        alert.window.initialFirstResponder = field
        guard Alerts.index(await Alerts.run(alert, in: window)) == 0 else { return nil }
        var typed = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else { return nil }
        if !typed.lowercased().hasSuffix(".md") { typed += ".md" }
        let folder = sorted[max(0, popup.indexOfSelectedItem)]
        return folder.isEmpty ? typed : folder + "/" + typed
    }

    private func tellMoveRefused(_ error: NoteWriteError, title: String) async {
        let alert = NSAlert()
        alert.messageText = LNf("“%@” cannot be moved there", SafeText.line(title))
        if case .Conflict = error {
            alert.informativeText = LN("A file or a note with this name, or one that differs only in case or accents, is already there. Choose another name.")
        } else {
            alert.informativeText = NoteText.reason(error)
        }
        alert.addButton(withTitle: LN("OK"))
        _ = await Alerts.run(alert, in: window)
    }
}

extension DraftWrites {
    /// A draft of a note that moved follows it.
    func move(_ drafts: NoteDrafts, from: String, to: String) {
        guard let draft = drafts.load(note: from) else { return }
        if (try? drafts.save(note: to, baseVersion: draft.baseVersion, text: draft.text)) != nil {
            try? drafts.remove(note: from)
        }
    }
}
