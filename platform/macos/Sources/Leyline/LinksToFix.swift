import AppKit
import LeylineFFI
import LeylineKit
import SwiftUI

extension Notification.Name {
    /// A workspace was read again after a write; `object` is its id.
    static let workspaceReplaced = Notification.Name("LeylineWorkspaceReplaced")
}

/// Every link in the workspace's notes that needs a fix: broken, or with an
/// out-of-date path. It reads the open workspace again whenever it is
/// replaced, so a fix takes its rows away.
@MainActor
@Observable
final class LinksToFixModel {
    /// One row. Its identity names the note, the line and the link, so a row
    /// under one note can never be taken for the row at the same place under
    /// another (F-LINK1: reused cells showed one item under every note).
    struct Row: Identifiable, Equatable {
        let id: String
        let item: LinkToFix
    }

    struct Note: Identifiable, Equatable {
        let path: String
        let rows: [Row]
        var id: String { path }
    }

    let workspaceID: UUID
    private let load: () -> [LinkToFix]
    private(set) var items: [LinkToFix] = []
    /// Counts the readings. The list is rebuilt for each, so no cell outlives
    /// the data it was drawn from.
    private(set) var revision = 0

    /// `load` reads the core's list; tests give their own.
    init(workspaceID: UUID, load: (() -> [LinkToFix])? = nil) {
        self.workspaceID = workspaceID
        self.load = load ?? { [workspaceID] in WorkspaceStore.shared.workspace(workspaceID)?.core.linksToFix() ?? [] }
        reload()
    }

    func reload() {
        items = load()
        revision += 1
    }

    /// The notes with links to fix, in the core's order.
    var notes: [Note] {
        var order: [String] = []
        var by: [String: [LinkToFix]] = [:]
        for item in items {
            if by[item.note] == nil { order.append(item.note) }
            by[item.note, default: []].append(item)
        }
        return order.map { path in
            let rows = (by[path] ?? []).enumerated().map { index, item in
                Row(id: "\(path)\u{1F}\(index)\u{1F}\(item.link.line)\u{1F}\(item.link.summary)", item: item)
            }
            return Note(path: path, rows: rows)
        }
    }
}

/// The list of links to fix, in a window of its own like the check report.
/// It is not part of the report: the core's check does not read note links,
/// and the report is fixed while this list changes with every fix.
struct LinksToFixView: View {
    let model: LinksToFixModel
    let workspaceName: String
    let show: (String) -> Void
    let fixPaths: (String) -> Void
    let pointTo: (_ note: String, _ link: NoteLink, _ target: String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(LNf("Links to fix in %@", workspaceName)).font(.headline)
                Text(LN("A link with an out-of-date path still opens its object. A broken link leads nowhere. Leyline shows each change and saves it only after you confirm."))
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(16)
            Divider()
            if model.items.isEmpty {
                ContentUnavailableView(LN("No links to fix"), systemImage: "checkmark.circle", description: Text(LN("Every link to an object or a note in the notes of this workspace leads where it should.")))
            } else {
                List {
                    ForEach(model.notes) { note in
                        Section {
                            ForEach(note.rows) { row in
                                self.row(row.item)
                            }
                        } header: {
                            HStack {
                                Text(D(note.path)).font(.body.monospaced())
                                Spacer()
                                if note.rows.contains(where: { LinkMark($0.item.link) == .outOfDate }) {
                                    Button(LN("Fix Paths…")) { fixPaths(note.path) }
                                        .accessibilityLabel(LNf("Fix paths in %@", D(note.path)))
                                }
                                Button(LN("Show Note")) { show(note.path) }
                                    .accessibilityLabel(LNf("Show %@", D(note.path)))
                            }
                        }
                    }
                }
                .id(model.revision)
                .accessibilityIdentifier("links.list")
            }
        }
        .frame(minWidth: 520, minHeight: 320)
        .onReceive(NotificationCenter.default.publisher(for: .workspaceReplaced)) { note in
            if let id = note.object as? UUID, id == model.workspaceID { model.reload() }
        }
    }

    @ViewBuilder
    private func row(_ item: LinkToFix) -> some View {
        let mark = LinkMark(item.link)
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: mark == .broken ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(mark == .broken ? Color.red : Color.orange)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("\(NoteLinkText.markWords(mark).capitalizedFirst): \(item.link.summary)")
                    .fixedSize(horizontal: false, vertical: true)
                Text(LNf("Line %lld", Int64(item.link.line))).font(.caption).foregroundStyle(.secondary)
                if case let .broken(reason, suggestions) = item.link.state {
                    Text(NoteLinkText.why(reason)).font(.callout).foregroundStyle(.secondary)
                    if !suggestions.isEmpty {
                        Menu(LN("Point to…")) {
                            ForEach(suggestions, id: \.self) { path in
                                Button(D(path)) { pointTo(item.note, item.link, path) }
                            }
                        }
                        .fixedSize()
                    }
                }
                if case let .object(_, _, stale?, _) = item.link.state {
                    Text(LNf("The path should be %@.", D(stale))).font(.callout).foregroundStyle(.secondary)
                }
            }
            .textSelection(.enabled)
        }
        .accessibilityElement(children: .contain)
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

/// One window per workspace, like the check report.
@MainActor
final class LinksToFixWindows {
    static let shared = LinksToFixWindows()
    private var windows: [UUID: NSWindow] = [:]
    private var models: [UUID: LinksToFixModel] = [:]

    func show(_ workspace: LoadedWorkspace, main: MainWindowController) {
        if let window = windows[workspace.id] {
            models[workspace.id]?.reload()
            window.makeKeyAndOrderFront(nil)
            return
        }
        let id = workspace.id
        let model = LinksToFixModel(workspaceID: id)
        let view = LinksToFixView(
            model: model,
            workspaceName: workspace.name,
            show: { [weak main] note in
                guard let main, let w = WorkspaceStore.shared.workspace(id) else { return }
                _ = main.openFile(note, in: w)
            },
            fixPaths: { [weak main] note in
                guard let main, let w = WorkspaceStore.shared.workspace(id) else { return }
                Task { await NoteLinkActions.fixOutOfDate(note: note, in: w, window: main.window) }
            },
            pointTo: { [weak main] note, link, target in
                guard let main, let w = WorkspaceStore.shared.workspace(id) else { return }
                Task { await NoteLinkActions.fixBroken(note: note, link: link, to: target, in: w, window: main.window) }
            }
        )
        // The window keeps the size set below: a hosting controller that
        // sizes the window from the list's first, empty layout drew it blank.
        let host = NSHostingController(rootView: view)
        host.sizingOptions = []
        let window = NSWindow(contentViewController: host)
        window.title = LNf("Links to Fix — %@", workspace.name)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.setContentSize(NSSize(width: 680, height: 460))
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("LinksToFix")
        window.identifier = NSUserInterfaceItemIdentifier("links.window")
        windows[id] = window
        models[id] = model
        window.makeKeyAndOrderFront(nil)
    }

    func close(_ id: UUID) {
        windows[id]?.close()
        windows[id] = nil
        models[id] = nil
    }
}
