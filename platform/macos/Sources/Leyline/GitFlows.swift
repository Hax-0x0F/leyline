import AppKit
import LeylineFFI
import LeylineKit

/// The sheets open now, for the Debug bridge.
@MainActor
enum GitOpenSheets {
    static var commit: CommitSheetModel?
    static var push: PushSheetModel?
}

/// Commit, fetch, pull and push (ADR 0025, sections 4 to 6). Each starts
/// from a person's click, in the git window.
extension GitWorkspaceModel {
    // MARK: Commit

    /// Shows the commit sheet, then commits exactly the checked files.
    func commit() async {
        await refresh()
        guard availability == .ready, let status else {
            await tell(LG("Leyline runs no git operations here"), refusal ?? notice ?? "")
            return
        }
        if status.merging {
            await tell(LG("A merge waits for its conflicts"), LG("Resolve the conflicts and finish the merge first: Finish commits the merge."))
            return
        }
        guard status.changes.contains(where: { $0.kind != .unmerged }) else {
            await tell(LG("Nothing to commit"), LG("No file in this workspace has a change."))
            return
        }
        let model = CommitSheetModel(status: status, local: local, workspaceName: workspaceName)
        GitOpenSheets.commit = model
        DebugBridge.log("git commit sheet shown \(model.debugState)")
        await GitSheet.run({ close in
            model.close = close
            return CommitSheetView(model: model)
        }, title: LG("Commit"), identifier: "git.commit", size: NSSize(width: 580, height: 560), on: sheetWindow)
        GitOpenSheets.commit = nil
        guard model.committed else {
            DebugBridge.log("git commit cancelled")
            return
        }
        if model.needsAuthor {
            guard await setAuthor(name: model.name.trimmingCharacters(in: .whitespaces),
                                  email: model.email.trimmingCharacters(in: .whitespaces)) else { return }
        }
        let paths = model.checked
        let message = model.message
        let result = await perform(.commit, warn: true) { repo, logins -> (String, ReadWorkspace) in
            let done = try repo.commit(paths: paths, message: message, logins: logins)
            return (done.commit, ReadWorkspace(done.workspace))
        }
        switch result {
        case let .success((commit, read)):
            replace(with: read)
            setNotice(LGf("Committed %@. It stays on this computer until you push it.", String(commit.prefix(10))))
            GitAutos.shared.existing(workspaceID)?.manualCommitted()
            DebugBridge.log("git committed \(commit) paths=\(paths)")
            await refresh()
        case let .failure(failure):
            await tell(LG("Nothing was committed"), GitText.failure(failure))
            await refresh()
        case nil:
            break
        }
    }

    // MARK: Fetch

    /// Fetches the remote: nothing here changes; the commits not pulled
    /// are listed.
    func fetch() async {
        let result = await perform(.fetch, warn: true) { repo, logins in try repo.fetch(logins: logins) }
        switch result {
        case .success:
            setNotice(LG("Fetched. The list of commits not pulled is up to date."))
            GitAutos.shared.existing(workspaceID)?.manualSucceeded(fetched: true)
            DebugBridge.log("git fetched")
        case let .failure(failure):
            await tell(LG("The fetch did not finish"), GitText.failure(failure))
        case nil:
            break
        }
        await refresh()
    }

    // MARK: Pull

    /// Fetch, then a fast-forward or a merge. Refused while tracked files
    /// have uncommitted changes, with an offer to commit them first.
    func pull() async {
        let result = await perform(.pull, warn: true) { repo, logins -> (PullOutcome, ReadWorkspace) in
            let done = try repo.pull(logins: logins)
            return (done.outcome, ReadWorkspace(done.workspace))
        }
        switch result {
        case let .success((outcome, read)):
            replace(with: read)
            GitAutos.shared.existing(workspaceID)?.manualSucceeded(fetched: true)
            switch outcome {
            case .nothingNew: setNotice(LG("Nothing new on the remote."))
            case let .fastForward(head): setNotice(LGf("Pulled: moved forward to %@.", String(head.prefix(10))))
            case let .merged(head): setNotice(LGf("Pulled and merged: %@.", String(head.prefix(10))))
            case let .conflicts(paths):
                setNotice(LGf("The pull stopped at merge conflicts in %@.", GitText.list(paths)))
            }
            DebugBridge.log("git pulled \(Self.outcomeCode(outcome))")
            await refresh()
            if case .conflicts = outcome { await GitMergeWindows.shared.show(self) }
        case let .failure(.Uncommitted(paths)):
            await refresh()
            await offerCommitFirst(paths)
        case let .failure(failure):
            await tell(LG("The pull did not finish"), GitText.failure(failure))
            await refresh()
        case nil:
            await refresh()
        }
    }

    private func offerCommitFirst(_ paths: [String]) async {
        let alert = NSAlert()
        alert.messageText = LG("Commit your changes first")
        alert.informativeText = LGf("These files have changes that are not committed: %@. Leyline pulls only into a workspace without them, and never puts changes aside by itself.", GitText.list(paths))
        alert.addButton(withTitle: LG("Commit…"))
        alert.addButton(withTitle: LG("Cancel")).keyEquivalent = "\u{1b}"
        if Alerts.index(await Alerts.run(alert, in: sheetWindow)) == 0 { await commit() }
    }

    static func outcomeCode(_ outcome: PullOutcome) -> String {
        switch outcome {
        case .nothingNew: "nothingNew"
        case .fastForward: "fastForward"
        case .merged: "merged"
        case let .conflicts(paths): "conflicts \(paths)"
        }
    }

    // MARK: Push

    /// A fetch, then the push sheet, a second confirmation for a remote URL
    /// never pushed to from this workspace, then the push of exactly what
    /// the sheet showed. Never automatic. The fetch comes first (ADR 0029,
    /// section 2): if the server has commits that this computer lacks, the
    /// offer is a merge, not a push that the server would refuse.
    func push() async {
        switch await perform(.fetch, warn: true, { repo, logins in try repo.fetch(logins: logins) }) {
        case .success:
            GitAutos.shared.existing(workspaceID)?.manualSucceeded(fetched: true)
        case let .failure(failure):
            await tell(LG("The fetch did not finish"), GitText.failure(failure))
            await refresh()
            return
        case nil:
            await refresh()
            return
        }
        await refresh()
        if let status, status.notPulledCount > 0 {
            await offerMergeFirst()
            return
        }
        var warn = false
        while true {
            let info = await perform(.reading, warn: warn) { repo, logins in try repo.pushInfo(logins: logins) }
            warn = false
            guard let info else { return }
            let sheet: PushSheet
            switch info {
            case let .success(value): sheet = value
            case let .failure(failure):
                await tell(LG("Nothing can be pushed now"), GitText.failure(failure))
                return
            }
            guard sheet.commitCount > 0 else {
                await tell(LG("Nothing to push"), LG("Every commit of this branch is already on the remote."))
                return
            }
            let model = PushSheetModel(sheet: sheet, remoteName: sheet.remote)
            GitOpenSheets.push = model
            DebugBridge.log("git push sheet shown \(model.debugState)")
            await GitSheet.run({ close in
                model.close = close
                return PushSheetView(model: model)
            }, title: LG("Push"), identifier: "git.push", size: NSSize(width: 600, height: 620), on: sheetWindow)
            GitOpenSheets.push = nil
            guard model.approved else {
                DebugBridge.log("git push cancelled")
                return
            }
            var confirmed = false
            if !sheet.pushedBefore {
                guard await confirmNewRemote(sheet) else {
                    DebugBridge.log("git push cancelled at the second confirmation")
                    return
                }
                confirmed = true
            }
            let approval = PushApprovalValue(url: sheet.url, remoteBranch: sheet.remoteBranch, head: sheet.head,
                                             newRemoteConfirmed: confirmed)
            let result = await perform(.push, warn: false) { repo, logins in try repo.push(approval: approval, logins: logins) }
            switch result {
            case .success:
                GitAutos.shared.existing(workspaceID)?.manualSucceeded(fetched: false)
                setNotice(LGf("Pushed %lld commits to %@.", Int64(sheet.commitCount), model.hostLine))
                DebugBridge.log("git pushed \(sheet.head) host=\(sheet.host)")
                await refresh()
                return
            case .failure(.SheetOutOfDate):
                await tell(LG("The branch changed"), LG("The branch changed since the sheet was shown. Leyline shows it again with what would leave now."))
                continue
            case let .failure(.PushRejected(reason)):
                await refresh()
                await offerPull(reason)
                return
            case let .failure(failure):
                await tell(LG("The push did not finish"), GitText.failure(failure))
                await refresh()
                return
            case nil:
                await refresh()
                return
            }
        }
    }

    /// The second confirmation, naming the host. Cancel is the default.
    private func confirmNewRemote(_ sheet: PushSheet) async -> Bool {
        let host = sheet.port.map { "\(D(sheet.host)):\($0)" } ?? D(sheet.host)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = LGf("Push to %@ for the first time?", host)
        alert.informativeText = LGf("This workspace never pushed to %@ from this computer. Check the host: everyone who can read the repository there may get these changes.", D(sheet.shownUrl))
        alert.addButton(withTitle: LG("Cancel"))
        alert.addButton(withTitle: LGf("Push to %@", host)).keyEquivalent = ""
        return Alerts.index(await Alerts.run(alert, in: sheetWindow)) == 1
    }

    /// The server has commits that this computer lacks: they come first.
    private func offerMergeFirst() async {
        let alert = NSAlert()
        alert.messageText = LG("The server has changes")
        alert.informativeText = LG("The server has commits that this computer does not have. Bring them in first, then send yours.")
        alert.addButton(withTitle: LG("Merge…"))
        alert.addButton(withTitle: LG("Cancel")).keyEquivalent = "\u{1b}"
        if Alerts.index(await Alerts.run(alert, in: sheetWindow)) == 0 { await pull() }
    }

    /// After a rejected push, the only offer is a pull (ADR 0025, section 7).
    private func offerPull(_ reason: String) async {
        let alert = NSAlert()
        alert.messageText = LG("The remote refused the push")
        alert.informativeText = LGf("The remote has commits that this computer does not have (%@). Pull them first, then push again.", D(reason))
        alert.addButton(withTitle: LG("Pull"))
        alert.addButton(withTitle: LG("Cancel")).keyEquivalent = "\u{1b}"
        if Alerts.index(await Alerts.run(alert, in: sheetWindow)) == 0 { await pull() }
    }
}
