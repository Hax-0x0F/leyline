import AppKit
import LeylineFFI
import LeylineKit
import SwiftUI

/// The old side by side view, for files of a merge that Leyline does not
/// combine (ADR 0025, section 6; ADR 0033, section 10): each with the common
/// base, this computer's and the server's version, read from the index, and
/// the person's text. It is shown inside the merge sheet, which finishes or
/// stops the merge.
@MainActor
@Observable
final class GitMergeModel {
    let git: GitWorkspaceModel
    /// The files the plan left to resolve by hand.
    let paths: Set<String>
    private(set) var files: [ConflictFileInfo] = []
    var selected: String?
    /// The resolution being edited, by path.
    var texts: [String: String] = [:]
    private(set) var loaded = false
    weak var window: NSWindow?
    /// The merge sheet reads its plan again after a file is saved.
    var saved: () async -> Void = {}

    init(git: GitWorkspaceModel, paths: Set<String>) {
        self.git = git
        self.paths = paths
    }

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
        case let .success(all):
            let found = all.filter { paths.contains($0.path) }
            files = found
            for file in found where texts[file.path] == nil {
                texts[file.path] = file.working?.text ?? ""
            }
            if selected == nil || !found.contains(where: { $0.path == selected }) { selected = found.first?.path }
            DebugBridge.log("git merge by hand files=\(found.map(\.path))")
        case .failure(.NotMerging):
            files = []
        case let .failure(failure):
            await git.tell(LG("The files cannot be read"), GitText.failure(failure), in: window)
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
            await git.tell(LG("Conflict markers remain"), LG("Keep a side for each part, or edit the text, until no conflict marker is left."), in: window)
            return
        }
        if delete {
            let alert = NSAlert()
            alert.messageText = LGf("Remove %@?", D(path))
            alert.informativeText = LG("Finishing then removes this file. You can still stop combining.")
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
            await saved()
        case let .failure(failure):
            await git.tell(LG("The file was not saved"), GitText.failure(failure), in: window)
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
    /// Back to the merge sheet.
    var back: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(LGf("Choose by Hand in %@", model.git.workspaceName)).font(.headline)
                    Text(LG("For each file, keep a side for each part or edit the text, then save it. Until you finish, Leyline saves nothing else in this workspace."))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
            }
            .padding(16)
            Divider()
            if model.loaded && model.files.isEmpty {
                ContentUnavailableView(LG("Every file is saved"), systemImage: "checkmark.circle",
                                       description: Text(LG("Go back to finish combining.")))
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
                    .frame(minWidth: 200, idealWidth: 220)
                    .accessibilityLabel(LG("Files to choose by hand"))
                    .accessibilityIdentifier("git.merge.files")
                    detail.frame(minWidth: 520)
                }
            }
            Divider()
            HStack {
                Spacer()
                Button(LG("Back to Combining")) { back() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("git.merge.back")
            }
            .padding(12)
        }
        .frame(minWidth: 760, minHeight: 540)
    }

    @ViewBuilder
    private var detail: some View {
        if let file = model.file {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 8) {
                    side(LG("Before"), LG("The version both sides started from"), file.base)
                    side(LG("Yours"), LG("Your version"), file.ours)
                    side(LG("From others"), LG("The version from others"), file.theirs)
                }
                .frame(minHeight: 160)
                if !file.leyline {
                    Text(LG("Not a Leyline file: Leyline does not check it for secrets or errors."))
                        .font(.callout).foregroundStyle(.secondary)
                }
                Text(LG("Result")).font(.subheadline)
                TextEditor(text: $model.text)
                    .font(.body.monospaced())
                    .frame(minHeight: 140)
                    .border(Color(nsColor: .separatorColor))
                    .accessibilityLabel(LGf("Result of %@", D(file.path)))
                    .accessibilityIdentifier("git.merge.text")
                parts
                HStack {
                    if model.markersRemain {
                        Label(LGf("%lld parts to choose", Int64(model.conflictCount)), systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                            .accessibilityIdentifier("git.merge.remaining")
                    }
                    Spacer()
                    if file.ours == nil || file.theirs == nil {
                        Button(LG("Remove File…")) { Task { await model.save(delete: true) } }
                            .accessibilityIdentifier("git.merge.delete")
                    }
                    Button(LG("Save File")) { Task { await model.save() } }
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
                    Button(LG("Keep Yours")) { model.choose(index, .ours) }
                        .accessibilityLabel(LGf("Part %lld: keep your lines", Int64(index + 1)))
                    Button(LG("Keep From Others")) { model.choose(index, .theirs) }
                        .accessibilityLabel(LGf("Part %lld: keep the lines from others", Int64(index + 1)))
                    Button(LG("Keep Both")) { model.choose(index, .both) }
                        .accessibilityLabel(LGf("Part %lld: keep both, yours first", Int64(index + 1)))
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
