import AppKit
import LeylineFFI
import LeylineKit

/// The Debug bridge's actions for git workspaces (scripts/ui-git.sh).
/// Release builds contain none of it. The log names paths, counts and
/// hosts, never a commit message; only `git-merge-side` writes a file's
/// text, so the loop can compare the synthetic versions. Never open a real
/// workspace in the Debug app.
@MainActor
enum GitDebug {
    #if DEBUG
    static func handle(_ action: String, _ info: [String: String], request id: String, main: MainWindowController) -> Bool {
        guard action.hasPrefix("git-") else { return false }
        func log(_ message: String) { DebugBridge.log(message, request: id) }
        let value = info["value"] ?? ""
        let value2 = info["value2"] ?? ""
        guard let workspace = main.currentWorkspace else {
            log("error no workspace")
            return true
        }
        let model = GitModels.shared.model(workspace.id)
        switch action {
        case "git-menu":
            // The Sync menu's words, as the menu bar has them.
            let title = LG("Sync")
            guard let menu = NSApp.mainMenu?.items.compactMap(\.submenu).first(where: { $0.title == title }) else {
                log("error no menu \(title)")
                return true
            }
            log("git menu \(title): " + menu.items.filter { !$0.isSeparatorItem }.map(\.title).joined(separator: " | "))
        case "git-window":
            GitWindows.shared.show(workspace)
            log("git window asked")
        case "git-state":
            log("git state availability=\(code(model.availability)) busy=\(model.busy.map { "\($0)" } ?? "-") "
                + "cancelling=\(model.cancelling) \(model.debugStatus) notice=\(model.notice != nil)")
        case "git-refresh":
            Task {
                await model.refresh()
                log("git refreshed \(model.debugStatus)")
            }
        case "git-line":
            // The sidebar's line as a code, never its text; the text is in
            // the row's accessibility label.
            log(lineState(workspace.id))
        case "git-auto":
            log("git auto \(GitAutos.shared.existing(workspace.id)?.debugState ?? "none")")
        case "git-sync":
            // The fetch by itself, now. It obeys the pause as the timer does.
            let auto = GitAutos.shared.auto(workspace.id)
            Task {
                await auto.syncOnce()
                log("git sync done \(auto.debugState) \(lineState(workspace.id))")
            }
        case "git-line-click":
            // The button of the line, with the same code as a click.
            let line = GitLine.of(.live(workspace.id))
            guard let action = line.action else { log("error the line has no button \(lineState(workspace.id))"); return true }
            if !value.isEmpty, value != "\(action)" { log("error the line offers \(action), not \(value)"); return true }
            GitLineActions.perform(action, in: workspace.id, host: main.window)
            log("git line click \(action)")
        case "git-fetch": Task { await model.fetch() }; log("git fetch asked")
        case "git-pull": Task { await model.pull() }; log("git pull asked")
        case "git-commit": Task { await model.commit() }; log("git commit asked")
        case "git-push": Task { await model.push() }; log("git push asked")
        case "git-cancel":
            model.cancel()
            log("git cancel busy=\(model.busy.map { "\($0)" } ?? "-")")
        case "git-commit-state":
            guard let sheet = GitOpenSheets.commit else { log("error no commit sheet"); return true }
            log("git commit state \(sheet.debugState)")
        case "git-commit-check":
            guard let sheet = GitOpenSheets.commit else { log("error no commit sheet"); return true }
            log(sheet.setChecked(value, value2 == "on") ? "git commit checked \(value)=\(value2)" : "error no such file \(value)")
        case "git-commit-message":
            guard let sheet = GitOpenSheets.commit else { log("error no commit sheet"); return true }
            sheet.message = value
            log("git commit message set lines=\(value.split(separator: "\n").count)")
        case "git-commit-author":
            guard let sheet = GitOpenSheets.commit else { log("error no commit sheet"); return true }
            sheet.name = value
            sheet.email = value2
            log("git commit author set")
        case "git-commit-confirm":
            guard let sheet = GitOpenSheets.commit else { log("error no commit sheet"); return true }
            guard sheet.canCommit else { log("error the sheet cannot commit \(sheet.debugState)"); return true }
            sheet.commit()
            log("git commit confirmed")
        case "git-commit-cancel":
            guard let sheet = GitOpenSheets.commit else { log("error no commit sheet"); return true }
            sheet.cancel()
            log("git commit sheet cancelled")
        case "git-push-state":
            guard let sheet = GitOpenSheets.push else { log("error no push sheet"); return true }
            log("git push state \(sheet.debugState)")
        case "git-push-confirm":
            guard let sheet = GitOpenSheets.push else { log("error no push sheet"); return true }
            sheet.push()
            log("git push confirmed on the sheet")
        case "git-push-cancel":
            guard let sheet = GitOpenSheets.push else { log("error no push sheet"); return true }
            sheet.cancel()
            log("git push sheet cancelled")
        case "git-key-next":
            // Stands in for the open panel at the next key choice.
            GitWorkspaceModel.debugKeyFile = value
            log("git key next set")
        case "git-key-bind":
            guard let url = model.remote?.url else { log("error the remote's URL is not known"); return true }
            GitWorkspaceModel.debugKeyFile = value
            Task {
                let bound = await model.chooseKey(for: url)
                log("git key bind \(bound ? "done" : "refused") key=\(model.remote?.keyFingerprint ?? "-")")
            }
        case "git-key-remove":
            Task {
                await model.unbindKey()
                log("git key removed key=\(model.remote?.keyFingerprint ?? "-")")
            }
        case "git-audience":
            Task {
                await model.setAudience(value)
                log("git audience done set=\(model.remote?.audience != nil)")
            }
        case "git-author":
            if let fields = GitWorkspaceModel.debugAuthorFields {
                fields.name.stringValue = value
                fields.email.stringValue = value2
                // Setting a value sends no change to the delegate.
                fields.update()
                log("git author fields filled")
            } else {
                Task {
                    let kept = await model.setAuthor(name: value, email: value2)
                    log("git author \(kept ? "set" : "refused")")
                }
            }
        case "git-merge-open":
            Task {
                await GitMergeSheets.shared.show(model)
                log("git merge open \(GitMergeSheets.shared.model(workspace.id)?.debugState ?? "-")")
            }
        case "git-merge-state":
            guard let merge = GitMergeSheets.shared.model(workspace.id) else { log("error no merge sheet"); return true }
            log("git merge state \(merge.debugState) \(merge.byHand.map { $0.debugState } ?? "")")
        case "git-merge-pick":
            // The radio buttons of one choice, as a click: `value` is the
            // choice's id, `value2` mine or theirs.
            guard let merge = GitMergeSheets.shared.model(workspace.id), let id = UInt32(value),
                  merge.state?.choices.contains(where: { $0.id == id }) == true else {
                log("error no such choice")
                return true
            }
            merge.pick(id, value2 == "theirs" ? .theirs : .mine)
            log("git merge pick \(id)=\(value2)")
        case "git-merge-later":
            guard let merge = GitMergeSheets.shared.model(workspace.id) else { log("error no merge sheet"); return true }
            merge.close()
            log("git merge later")
        case "git-merge-finish", "git-merge-abort", "git-merge-by-hand", "git-merge-back":
            guard let merge = GitMergeSheets.shared.model(workspace.id) else { log("error no merge sheet"); return true }
            if action == "git-merge-back" {
                if let byHand = merge.byHand { merge.backFromHand(byHand) }
                log("git merge step done \(action) \(merge.debugState)")
                return true
            }
            Task {
                switch action {
                case "git-merge-finish": await merge.finish()
                case "git-merge-abort": await merge.abort()
                default: await merge.chooseByHand()
                }
                log("git merge step done \(action) \(merge.debugState)")
            }
        case "git-merge-side":
            // The text of one version of the selected file, for the loop to
            // compare with what each side wrote. Synthetic data only.
            guard let file = GitMergeSheets.shared.model(workspace.id)?.byHand?.file else { log("error no file selected"); return true }
            let side: ConflictText? = switch value {
            case "base": file.base
            case "ours": file.ours
            case "theirs": file.theirs
            default: file.working
            }
            log("git merge side \(value) text=\((side?.text ?? "-").debugDescription)")
        case "git-merge-select":
            guard let merge = GitMergeSheets.shared.model(workspace.id)?.byHand, merge.files.contains(where: { $0.path == value }) else {
                log("error no such unmerged file")
                return true
            }
            merge.selected = value
            log("git merge selected \(value)")
        case "git-merge-choose":
            guard let merge = GitMergeSheets.shared.model(workspace.id)?.byHand, let index = Int(value) else { log("error no file view"); return true }
            let choice: ConflictMarkers.Choice = value2 == "ours" ? .ours : value2 == "theirs" ? .theirs : .both
            merge.choose(index, choice)
            log("git merge chose \(index)=\(value2) \(merge.debugState)")
        case "git-merge-save", "git-merge-delete":
            guard let merge = GitMergeSheets.shared.model(workspace.id)?.byHand else { log("error no file view"); return true }
            Task {
                await merge.save(delete: action == "git-merge-delete")
                log("git merge step done \(action) \(merge.debugState)")
            }
        case "git-renames":
            guard let document = main.selectedDocument, let index = Int(value), document.links.indices.contains(index),
                  case let .broken(_, plain) = document.links[index].state else {
                log("error no such broken link in the selected note")
                return true
            }
            let link = document.links[index]
            Task {
                let found = await GitRenames.suggestions(note: document.path, link: link, plain: plain, in: workspace)
                log("git renames \(index) paths=\(found.paths) fromGit=\(found.fromGit ?? "-") titles=\(found.paths.map { GitRenames.title($0, in: found) })")
            }
        default:
            log("error unknown action \(action)")
        }
        return true
    }

    /// The line's state and counts, for the log.
    static func lineState(_ id: UUID) -> String {
        let facts = GitLineFacts.live(id)
        let line = GitLine.of(facts)
        return "git line state=\(facts.state.code) action=\(line.action.map { "\($0)" } ?? "-") "
            + "notPushed=\(facts.status?.notPushedCount ?? 0) notPulled=\(facts.status?.notPulledCount ?? 0) "
            + "queued=\(facts.queued) lacksFix=\(facts.lacksFix)"
    }

    static func code(_ availability: GitWorkspaceModel.Availability) -> String {
        switch availability {
        case let .refused(failure): "refused:\(GitWorkspaceModel.code(failure))"
        default: "\(availability)"
        }
    }
    #endif
}
