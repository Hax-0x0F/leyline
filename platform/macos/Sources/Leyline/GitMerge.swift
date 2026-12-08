import AppKit
import LeylineFFI
import LeylineKit
import SwiftUI

/// A merge that waits for its conflicts (ADR 0025, section 6): each unmerged
/// file with the common base, this computer's and the remote's version,
/// read from the index, and the person's resolution. Saving a resolution is
/// the only write allowed during the merge. Finish commits the merge; Abort
/// returns to the state before the pull, after a confirmation.
@MainActor
@Observable
final class GitMergeModel {
    let git: GitWorkspaceModel
    private(set) var files: [ConflictFileInfo] = []
    var selected: String?
    /// The resolution being edited, by path.
    var texts: [String: String] = [:]
    private(set) var loaded = false
    weak var window: NSWindow?

    init(git: GitWorkspaceModel) { self.git = git }

    var file: ConflictFileInfo? { files.first { $0.path == selected } }

    var text: String {
        get { selected.flatMap { texts[$0] } ?? "" }
        set { if let selected { texts[selected] = newValue } }
    }

    var parts: [ConflictPart] { ConflictMarkers.parse(text) }
    var conflictCount: Int { ConflictMarkers.count(text) }
    var markersRemain: Bool { ConflictMarkers.hasMarkers(text) }

    /// Reads the unmerged files again. A resolution being edited is kept.
    func load() async {
        let result = await git.perform(.merge, warn: false, in: window) { repo, _ in try repo.conflicts() }
        loaded = true
        switch result {
        case let .success(found):
            files = found
            for file in found where texts[file.path] == nil {
                texts[file.path] = file.working?.text ?? ""
            }
            if selected == nil || !found.contains(where: { $0.path == selected }) { selected = found.first?.path }
            DebugBridge.log("git merge files=\(found.map(\.path))")
        case .failure(.NotMerging):
            files = []
            DebugBridge.log("git merge none")
        case let .failure(failure):
            await git.tell(LG("The conflicts cannot be read"), GitText.failure(failure), in: window)
        case nil:
            break
        }
    }

    func choose(_ index: Int, _ choice: ConflictMarkers.Choice) {
        text = ConflictMarkers.resolve(text, conflict: index, with: choice)
    }

    /// Saves the selected file's resolution: its text, or `delete` to
    /// remove the file. Refused while markers remain.
    func save(delete: Bool = false) async {
        guard let file else { return }
        let path = file.path
        let version = file.workingVersion
        let text: String? = delete ? nil : self.text
        if let text, ConflictMarkers.hasMarkers(text) {
            await git.tell(LG("Conflict markers remain"), LG("Choose a side for each part, or edit the text, until no conflict marker is left."), in: window)
            return
        }
        if delete {
            let alert = NSAlert()
            alert.messageText = LGf("Resolve %@ by removing it?", D(path))
            alert.informativeText = LG("The merge then removes this file. You can still abort the merge.")
            alert.addButton(withTitle: LG("Cancel"))
            alert.addButton(withTitle: LG("Remove File")).keyEquivalent = ""
            guard Alerts.index(await Alerts.run(alert, in: window)) == 1 else { return }
        }
        let result = await git.perform(.merge, warn: false, in: window) { repo, _ in
            try repo.saveResolution(path: path, workingVersion: version, text: text)
        }
        switch result {
        case .success:
            DebugBridge.log("git resolution saved path=\(path) delete=\(delete)")
            texts[path] = nil
            _ = await WorkspaceStore.shared.reload(git.workspaceID)
            await load()
            await git.refresh()
        case let .failure(failure):
            await git.tell(LG("The resolution was not saved"), GitText.failure(failure), in: window)
        case nil:
            break
        }
    }

    /// Commits the merge when every file is resolved and every merged
    /// object passes Leyline's check.
    func finish() async {
        let result = await git.perform(.merge, warn: true, in: window) { repo, logins -> (String, ReadWorkspace) in
            let done = try repo.finishMerge(logins: logins)
            return (done.commit, ReadWorkspace(done.workspace))
        }
        switch result {
        case let .success((commit, read)):
            git.replace(with: read)
            git.setNotice(LGf("Merged: %@. Push it to share it.", String(commit.prefix(10))))
            DebugBridge.log("git merge finished \(commit)")
            await git.refresh()
            GitMergeWindows.shared.close(git.workspaceID)
        case let .failure(.CheckFailed(problems)):
            DebugBridge.log("git merge check failed count=\(problems.count)")
            await git.tell(LG("The merge cannot finish yet"), GitText.failure(.CheckFailed(problems: problems)), in: window)
        case let .failure(failure):
            await git.tell(LG("The merge cannot finish yet"), GitText.failure(failure), in: window)
            await load()
        case nil:
            break
        }
    }

    /// `git merge --abort` after a confirmation: resolved text is lost, no
    /// commit is. Abort is destructive and never the default.
    func abort() async {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = LG("Abort the merge?")
        alert.informativeText = LG("The workspace goes back to how it was before the pull. Text you resolved is lost. No commit is lost: the remote’s commits stay fetched, and you can pull again.")
        alert.addButton(withTitle: LG("Cancel")).keyEquivalent = "\u{1b}"
        let abort = alert.addButton(withTitle: LG("Abort Merge"))
        abort.keyEquivalent = ""
        abort.hasDestructiveAction = true
        guard Alerts.index(await Alerts.run(alert, in: window)) == 1 else { return }
        let result = await git.perform(.merge, warn: true, in: window) { repo, _ in ReadWorkspace(try repo.abortMerge()) }
        switch result {
        case let .success(read):
            git.replace(with: read)
            git.setNotice(LG("The merge was aborted. The workspace is as it was before the pull."))
            DebugBridge.log("git merge aborted")
            await git.refresh()
            GitMergeWindows.shared.close(git.workspaceID)
        case let .failure(failure):
            await git.tell(LG("The merge was not aborted"), GitText.failure(failure), in: window)
        case nil:
            break
        }
    }

    var debugState: String {
        "files=\(files.map(\.path)) selected=\(selected ?? "-") conflicts=\(conflictCount) markers=\(markersRemain) "
            + "base=\(file?.base?.text != nil) ours=\(file?.ours?.text != nil) theirs=\(file?.theirs?.text != nil)"
    }
}

struct GitMergeView: View {
    @Bindable var model: GitMergeModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(LGf("Merge conflicts in %@", model.git.workspaceName)).font(.headline)
                    Text(LG("For each file, choose a side for each part or edit the text, then save the resolution. While the merge waits, Leyline saves nothing else in this workspace."))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
            }
            .padding(16)
            Divider()
            if model.loaded && model.files.isEmpty {
                ContentUnavailableView(LG("Every file is resolved"), systemImage: "checkmark.circle",
                                       description: Text(LG("Finish commits the merge. Abort returns to the state before the pull.")))
                    .frame(maxHeight: .infinity)
            } else {
                HSplitView {
                    List(model.files, id: \.path, selection: $model.selected) { file in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(D(file.path)).font(.body.monospaced())
                            Text(file.leyline ? LG("Leyline file") : LG("Not a Leyline file")).font(.caption).foregroundStyle(.secondary)
                        }
                        .tag(file.path)
                    }
                    .frame(minWidth: 200, idealWidth: 240)
                    .accessibilityLabel(LG("Unmerged files"))
                    .accessibilityIdentifier("git.merge.files")
                    detail.frame(minWidth: 520)
                }
            }
            Divider()
            HStack {
                Button(LG("Abort Merge…")) { Task { await model.abort() } }
                    .accessibilityIdentifier("git.merge.abort")
                Spacer()
                if !model.files.isEmpty {
                    Text(LGf("%lld files are unmerged", Int64(model.files.count))).foregroundStyle(.secondary)
                }
                Button(LG("Finish Merge")) { Task { await model.finish() } }
                    .disabled(!model.files.isEmpty || model.git.busy != nil)
                    .accessibilityIdentifier("git.merge.finish")
            }
            .padding(12)
        }
        .frame(minWidth: 820, minHeight: 560)
    }

    @ViewBuilder
    private var detail: some View {
        if let file = model.file {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 8) {
                    side(LG("Base"), LG("The version both sides started from"), file.base)
                    side(LG("This Computer"), LG("This computer’s version"), file.ours)
                    side(LG("Remote"), LG("The remote’s version"), file.theirs)
                }
                .frame(minHeight: 160)
                if !file.leyline {
                    Text(LG("Not a Leyline file: Leyline does not check it for secrets or errors."))
                        .font(.callout).foregroundStyle(.secondary)
                }
                Text(LG("Resolution")).font(.subheadline)
                TextEditor(text: $model.text)
                    .font(.body.monospaced())
                    .frame(minHeight: 140)
                    .border(Color(nsColor: .separatorColor))
                    .accessibilityLabel(LGf("Resolution of %@", D(file.path)))
                    .accessibilityIdentifier("git.merge.text")
                parts
                HStack {
                    if model.markersRemain {
                        Label(LGf("%lld conflicts remain", Int64(model.conflictCount)), systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                            .accessibilityIdentifier("git.merge.remaining")
                    }
                    Spacer()
                    if file.ours == nil || file.theirs == nil {
                        Button(LG("Remove File…")) { Task { await model.save(delete: true) } }
                            .accessibilityIdentifier("git.merge.delete")
                    }
                    Button(LG("Save Resolution")) { Task { await model.save() } }
                        .disabled(model.markersRemain || model.git.busy != nil || file.working?.text == nil && model.text.isEmpty)
                        .accessibilityIdentifier("git.merge.save")
                }
            }
            .padding(12)
        } else {
            Text(LG("Choose a file.")).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var parts: some View {
        let conflicts = model.parts.compactMap { part -> (String, String)? in
            if case let .conflict(ours, theirs) = part { return (ours, theirs) }
            return nil
        }
        return VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(conflicts.indices), id: \.self) { index in
                HStack {
                    Text(LGf("Part %lld", Int64(index + 1)))
                    Button(LG("Keep This Computer’s")) { model.choose(index, .ours) }
                        .accessibilityLabel(LGf("Part %lld: keep this computer’s lines", Int64(index + 1)))
                    Button(LG("Keep the Remote’s")) { model.choose(index, .theirs) }
                        .accessibilityLabel(LGf("Part %lld: keep the remote’s lines", Int64(index + 1)))
                    Button(LG("Keep Both")) { model.choose(index, .both) }
                        .accessibilityLabel(LGf("Part %lld: keep both, this computer’s first", Int64(index + 1)))
                }
            }
        }
    }

    private func side(_ title: String, _ label: String, _ text: ConflictText?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline)
            ScrollView {
                Group {
                    if let text {
                        if let value = text.text {
                            Text(value).font(.body.monospaced()).textSelection(.enabled)
                        } else {
                            Text(LGf("No text to show: binary or too large (%lld bytes).", Int64(text.size))).foregroundStyle(.secondary)
                        }
                    } else {
                        Text(LG("This side has no file.")).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(6)
            }
            .background(Color(nsColor: .textBackgroundColor))
            .border(Color(nsColor: .separatorColor))
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(label)
    }
}

/// One merge window per workspace.
@MainActor
final class GitMergeWindows {
    static let shared = GitMergeWindows()
    private var windows: [UUID: NSWindow] = [:]
    private(set) var models: [UUID: GitMergeModel] = [:]

    func show(_ git: GitWorkspaceModel) async {
        let id = git.workspaceID
        if let window = windows[id], let model = models[id] {
            window.makeKeyAndOrderFront(nil)
            await model.load()
            return
        }
        let model = GitMergeModel(git: git)
        let host = NSHostingController(rootView: GitMergeView(model: model))
        host.sizingOptions = []
        let window = NSWindow(contentViewController: host)
        window.title = LGf("Merge Conflicts — %@", git.workspaceName)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.setContentSize(NSSize(width: 980, height: 640))
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("GitMerge")
        window.identifier = NSUserInterfaceItemIdentifier("git.merge.window")
        model.window = window
        windows[id] = window
        models[id] = model
        window.makeKeyAndOrderFront(nil)
        await model.load()
    }

    func model(_ id: UUID) -> GitMergeModel? { models[id] }

    func close(_ id: UUID) {
        windows[id]?.close()
        windows[id] = nil
        models[id] = nil
    }
}
