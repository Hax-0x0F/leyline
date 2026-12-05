import AppKit
import LeylineFFI
import LeylineKit

/// A borderless panel that can still take keyboard input.
final class PalettePanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// Open Quickly (⌘K): finds resources, overviews, procedures and notes in
/// every open workspace through the core's search, and opens one. Each
/// resource found is followed by its access entries, so "pve ssh" opens the
/// SSH entry directly (ADR 0020). It never runs a command.
@MainActor
final class OpenQuickly: NSObject, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    static let shared = OpenQuickly()
    weak var main: MainWindowController?

    private struct Row {
        let workspace: LoadedWorkspace
        let item: PaletteItem
        /// Set for a row that opens one of the resource's access entries.
        var access: AccessDetails? = nil
        var score: Int { access == nil ? item.score : accessScore }
        var accessScore = 0
    }

    /// Open Quickly asked to choose something to link to, instead of opening
    /// it: only this workspace, and only what a link can name.
    struct PickRequest {
        let workspaceID: UUID
        /// The note being edited, which is not offered.
        let note: String
        let handler: (LinkPick) -> Void
    }

    private var pickRequest: PickRequest?

    private var panel: NSPanel?
    private let field = NSTextField()
    private let table = NSTableView()
    private let status = NSTextField(labelWithString: "")
    private var rows: [Row] = []
    private var generation = 0
    /// The search in progress, cancelled when the query changes.
    private var running: Task<Void, Never>?
    nonisolated static let limit: UInt32 = 500
    /// At most this many resources found get rows for their access entries.
    nonisolated static let accessLimit = 50

    var isVisible: Bool { panel?.isVisible ?? false }

    func toggle() {
        if isVisible { close() } else { show(query: nil) }
    }

    /// Asks for a resource, an access entry or a note in `workspace` to link
    /// to. The handler runs after the panel closes, and not at all if it
    /// closes without a choice.
    func pick(in workspace: LoadedWorkspace, from note: String, handler: @escaping (LinkPick) -> Void) {
        pickRequest = PickRequest(workspaceID: workspace.id, note: note, handler: handler)
        show(query: nil)
    }

    func show(query: String?) {
        let p = panel ?? makePanel()
        field.placeholderString = pickRequest == nil ? L("Find a resource, space, procedure or note") : LN("Find a resource, access entry or note to link to")
        field.setAccessibilityLabel(pickRequest == nil ? L("Open Quickly") : LN("Insert Link"))
        panel = p
        field.stringValue = query ?? ""
        update()
        if let parent = main?.window {
            let f = parent.frame
            p.setFrameTopLeftPoint(NSPoint(x: f.midX - p.frame.width / 2, y: f.maxY - 90))
        } else {
            p.center()
        }
        p.makeKeyAndOrderFront(nil)
        p.makeFirstResponder(field)
        field.currentEditor()?.selectedRange = NSRange(location: field.stringValue.utf16.count, length: 0)
    }

    func close() {
        pickRequest = nil
        panel?.orderOut(nil)
    }

    var resultTitles: [String] { rows.map { title(of: $0) } }

    private func makePanel() -> NSPanel {
        let p = PalettePanel(contentRect: NSRect(x: 0, y: 0, width: 600, height: 380), styleMask: [.borderless], backing: .buffered, defer: false)
        p.title = L("Open Quickly")
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.hidesOnDeactivate = true
        p.isReleasedWhenClosed = false
        p.level = .floating
        p.delegate = self
        p.setAccessibilitySubrole(.dialog)
        p.identifier = NSUserInterfaceItemIdentifier("palette.window")

        // A floating control with no standard element, so it gets the
        // system's glass itself, as the mock-up did.
        let glass = NSGlassEffectView()
        glass.cornerRadius = 24
        let content = NSView()
        glass.contentView = content
        p.contentView = glass

        field.placeholderString = L("Find a resource, space, procedure or note")
        field.font = .systemFont(ofSize: 18)
        field.controlSize = .large
        field.isBordered = false
        field.focusRingType = .none
        field.drawsBackground = false
        field.delegate = self
        field.setAccessibilityLabel(L("Open Quickly"))
        field.setAccessibilityIdentifier("palette.field")
        field.translatesAutoresizingMaskIntoConstraints = false

        table.addTableColumn(NSTableColumn(identifier: .init("item")))
        table.headerView = nil
        table.style = .inset
        table.rowHeight = 38
        table.backgroundColor = .clear
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(openSelected)
        table.setAccessibilityLabel(L("Results"))
        table.setAccessibilityIdentifier("palette.results")
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.translatesAutoresizingMaskIntoConstraints = false

        status.textColor = .secondaryLabelColor
        status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        status.translatesAutoresizingMaskIntoConstraints = false

        for v in [field, scroll, status] as [NSView] { content.addSubview(v) }
        NSLayoutConstraint.activate([
            field.topAnchor.constraint(equalTo: content.topAnchor, constant: 18),
            field.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 18),
            field.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -18),
            scroll.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 10),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 6),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -6),
            status.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 4),
            status.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 18),
            status.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -18),
            status.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -10),
        ])
        return p
    }

    func controlTextDidChange(_ obj: Notification) { update() }

    /// Searches off the main thread. Only the newest query's results are shown.
    private func update() {
        generation += 1
        let current = generation
        let query = field.stringValue
        let request = pickRequest
        let workspaces = WorkspaceStore.shared.workspaces.filter { request == nil || $0.id == request?.workspaceID }
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else {
            rows = []
            table.reloadData()
            status.stringValue = workspaces.isEmpty ? L("Open a workspace first.") : L("Type a name, address, id or words from a note.")
            return
        }
        let handles = workspaces.map { ($0.id, $0.core) }
        running?.cancel()
        running = Task {
            let search = Task.detached(priority: .userInitiated) { () -> [(UUID, SearchOutcome, [String: [AccessDetails]])] in
                var found: [(UUID, SearchOutcome, [String: [AccessDetails]])] = []
                for (id, core) in handles {
                    if Task.isCancelled { break }
                    let outcome = core.search(query: PaletteRanking.searchTerm(query), limit: Self.limit)
                    // The access entries of the resources found, read here,
                    // off the main thread.
                    var entries: [String: [AccessDetails]] = [:]
                    for hit in outcome.hits {
                        guard entries.count < Self.accessLimit, case let .resource(file) = hit.target, entries[file] == nil else { continue }
                        if let details = core.resource(file: file), case let .resolved(_, _, access, _) = details.inheritance {
                            entries[file] = access
                        } else {
                            entries[file] = []
                        }
                    }
                    found.append((id, outcome, entries))
                }
                return found
            }
            let found = await withTaskCancellationHandler { await search.value } onCancel: { search.cancel() }
            guard !Task.isCancelled, current == self.generation else { return }
            var all: [Row] = []
            var truncated = false
            let tooMany = found.contains { $0.1.tooManyWords }
            for (id, outcome, entries) in found {
                guard let w = WorkspaceStore.shared.workspace(id) else { continue }
                truncated = truncated || outcome.truncated
                for item in PaletteRanking.rank(outcome.hits, query: query) {
                    // Linking: only what a link can name, and not the note itself.
                    if let request {
                        switch item.target {
                        case .resource: break
                        case let .document(path): guard item.hit.kind == .note, path != request.note else { continue }
                        default: continue
                        }
                    }
                    all.append(Row(workspace: w, item: item))
                    guard case let .resource(file) = item.target else { continue }
                    for entry in entries[file] ?? [] {
                        let score = PaletteRanking.accessScore(resource: item.score, id: entry.id, label: entry.label,
                                                               protocolName: Self.protocolName(entry.protocol), query: query)
                        all.append(Row(workspace: w, item: item, access: entry, accessScore: score))
                    }
                }
            }
            self.rows = all.enumerated().sorted { a, b in
                a.element.score != b.element.score ? a.element.score > b.element.score : a.offset < b.offset
            }.map(\.element)
            self.table.reloadData()
            if !self.rows.isEmpty { self.table.selectRowIndexes([0], byExtendingSelection: false) }
            var text = tooMany ? Lf("Too many words: use at most %lld", Int(maxSearchWords()))
                : self.rows.isEmpty ? L("Nothing found.") : Lf("%lld results", self.rows.count)
            if truncated { text += " " + L("Only the first matches are shown; type more to narrow them.") }
            self.status.stringValue = text
            DebugBridge.log("palette query=\(query.debugDescription) results=\(self.rows.count)")
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch sel {
        case #selector(NSResponder.moveDown(_:)): move(1); return true
        case #selector(NSResponder.moveUp(_:)): move(-1); return true
        case #selector(NSResponder.insertNewline(_:)): openSelected(); return true
        // Option-Return opens an access entry in a new tab.
        case #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)): openChosen(newTab: true); return true
        case #selector(NSResponder.cancelOperation(_:)): close(); return true
        default: return false
        }
    }

    private func move(_ d: Int) {
        guard !rows.isEmpty else { return }
        let row = max(0, min(rows.count - 1, table.selectedRow + d))
        table.selectRowIndexes([row], byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    @objc func openSelected() {
        openChosen(newTab: NSApp.currentEvent?.modifierFlags.contains(.option) ?? false)
    }

    func openChosen(newTab: Bool) {
        let row = table.selectedRow
        guard row >= 0, row < rows.count else { return }
        let chosen = rows[row]
        let request = pickRequest
        close()
        if let request {
            if let pick = linkPick(chosen) { request.handler(pick) }
            return
        }
        if let entry = chosen.access, case let .resource(file) = chosen.item.target {
            main?.openAccess(chosen.workspace, file: file, accessID: entry.id, newTab: newTab)
        } else {
            main?.open(chosen.item.target, in: chosen.workspace)
        }
    }

    /// What a row names for a link: a resource or its access entry, with the
    /// id from the core, or a note.
    private func linkPick(_ row: Row) -> LinkPick? {
        switch row.item.target {
        case let .resource(file):
            guard let details = row.workspace.core.resource(file: file), let fields = details.fields else { return nil }
            let name = D(details.name)
            return row.access.map { .access(id: fields.id, name: name, access: $0.id) } ?? .resource(id: fields.id, name: name)
        case let .document(path):
            return .note(path: path, title: D(row.item.hit.kind == .note ? (row.item.hit.name ?? Format.stem(path)) : Format.stem(path)))
        default:
            return nil
        }
    }

    func windowDidResignKey(_ notification: Notification) { close() }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    /// The protocol's name as written in a workspace, which a person types.
    nonisolated static func protocolName(_ p: AccessProtocol) -> String {
        switch p {
        case .web: "web"
        case .ssh: "ssh"
        case .rdp: "rdp"
        case .winbox: "winbox"
        case .sftp: "sftp"
        case .telnet: "telnet"
        case .vnc: "vnc"
        case .mcp: "mcp"
        }
    }

    private func title(of row: Row) -> String {
        let name = D(row.item.hit.name ?? Format.stem(row.item.hit.file))
        guard let entry = row.access else { return name }
        return LSf("%@ › %@", name, SessionOpening.name(entry))
    }

    private func detail(of row: Row) -> String {
        let hit = row.item.hit
        if let entry = row.access {
            var parts = [LS("Access entry")]
            if entry.emergency { parts.append(LS("Emergency access")) }
            if !SessionOpening.opens(entry.protocol) { parts.append(LS("This kind of access entry does not open in this version.")) }
            if entry.protocol == .vnc { parts.append(LS("Opens in Screen Sharing, outside Leyline.")) }
            if let space = hit.space { parts.append(row.workspace.spaceName(space)) }
            if WorkspaceStore.shared.workspaces.count > 1 { parts.append(row.workspace.name) }
            return parts.joined(separator: " · ")
        }
        var parts = [Format.foundKind(hit.kind)]
        if let space = hit.space { parts.append(row.workspace.spaceName(space)) }
        if WorkspaceStore.shared.workspaces.count > 1 { parts.append(row.workspace.name) }
        if hit.field != "name" && hit.field != "title" {
            parts.append(hit.field == "text" ? D(hit.text) : "\(D(hit.field)): \(D(hit.text))")
        }
        return parts.joined(separator: " · ")
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let item = rows[row]
        let cell = NSTableCellView()
        let symbol = item.access.map { Format.protocolSymbol($0.protocol) } ?? Format.foundSymbol(item.item.hit.kind)
        let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = .secondaryLabelColor
        icon.setContentHuggingPriority(.required, for: .horizontal)
        let title = NSTextField(labelWithString: title(of: item))
        title.lineBreakMode = .byTruncatingTail
        let detail = NSTextField(labelWithString: detail(of: item))
        detail.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        detail.textColor = .secondaryLabelColor
        detail.lineBreakMode = .byTruncatingTail
        detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let texts = NSStackView(views: [title, detail])
        texts.orientation = .vertical
        texts.alignment = .leading
        texts.spacing = 1
        let stack = NSStackView(views: [icon, texts])
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(stack)
        cell.textField = title
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 20),
            stack.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -6),
            stack.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        cell.setAccessibilityLabel("\(title.stringValue), \(detail.stringValue)")
        return cell
    }
}
