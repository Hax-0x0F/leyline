import AppKit

/// Open Quickly (⌘K): find and open resources, sessions, procedures and notes.
@MainActor
final class CommandPalette: NSObject, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    static let shared = CommandPalette()

    private struct Item {
        let title: String
        let detail: String
        let symbol: String
        let content: TabContent
    }

    private var panel: NSPanel?
    private let field = NSSearchField()
    private let table = NSTableView()
    private var results: [Item] = []

    private lazy var allItems: [Item] = {
        var items: [Item] = []
        for r in MockData.resources {
            let p = MockData.path(of: r.id)
            for a in r.accesses where a.proto.opensAsTab {
                items.append(Item(title: "\(r.name) — \(L(a.titleKey))", detail: "\(p.space) · \(r.address)", symbol: a.proto.symbol, content: .session(resourceID: r.id, accessID: a.id)))
            }
        }
        for d in MockData.docs {
            let kind = d.kind == .procedure ? L("Procedure") : L("Note")
            items.append(Item(title: d.title, detail: kind, symbol: d.kind == .procedure ? "list.number" : "note.text", content: .document(d.id)))
        }
        return items
    }()

    func toggle() {
        if let panel, panel.isVisible { close(); return }
        show()
    }

    func show() {
        let p = panel ?? makePanel()
        panel = p
        field.stringValue = ""
        update()
        if let parent = NSApp.mainWindow ?? AppState.shared.main?.window {
            let f = parent.frame
            p.setFrameTopLeftPoint(NSPoint(x: f.midX - p.frame.width / 2, y: f.maxY - 90))
        } else {
            p.center()
        }
        p.makeKeyAndOrderFront(nil)
        p.makeFirstResponder(field)
    }

    private func close() { panel?.orderOut(nil) }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 560, height: 380), styleMask: [.titled, .fullSizeContentView, .closable], backing: .buffered, defer: false)
        p.title = L("Open Quickly")
        p.titlebarAppearsTransparent = true
        p.titleVisibility = .hidden
        p.standardWindowButton(.closeButton)?.isHidden = true
        p.standardWindowButton(.miniaturizeButton)?.isHidden = true
        p.standardWindowButton(.zoomButton)?.isHidden = true
        p.isMovableByWindowBackground = true
        p.hidesOnDeactivate = true
        p.isReleasedWhenClosed = false
        p.level = .floating
        p.delegate = self

        let effect = NSVisualEffectView()
        effect.material = .menu
        effect.state = .active
        p.contentView = effect

        field.placeholderString = L("Find a resource, procedure or note")
        field.font = .systemFont(ofSize: 18)
        field.controlSize = .large
        field.focusRingType = .none
        field.delegate = self
        field.sendsSearchStringImmediately = true
        field.target = self
        field.action = #selector(searchChanged)
        field.setAccessibilityLabel(L("Open Quickly"))
        field.translatesAutoresizingMaskIntoConstraints = false

        table.addTableColumn(NSTableColumn(identifier: .init("item")))
        table.headerView = nil
        table.style = .inset
        table.rowHeight = 36
        table.backgroundColor = .clear
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(openSelected)
        table.setAccessibilityLabel(L("Results"))
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let hint = UI.secondary(L("↩ Open   ⌥↩ Open Beside   ⌘↩ Open in New Window   esc Close"))
        for v in [field, scroll, hint] as [NSView] { effect.addSubview(v) }
        NSLayoutConstraint.activate([
            field.topAnchor.constraint(equalTo: effect.topAnchor, constant: 18),
            field.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: 14),
            field.trailingAnchor.constraint(equalTo: effect.trailingAnchor, constant: -14),
            scroll.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 10),
            scroll.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            hint.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 6),
            hint.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: 16),
            hint.trailingAnchor.constraint(lessThanOrEqualTo: effect.trailingAnchor, constant: -16),
            hint.bottomAnchor.constraint(equalTo: effect.bottomAnchor, constant: -8),
        ])
        return p
    }

    @objc private func searchChanged() { update() }

    /// A simple fuzzy match: every typed character in order. Earlier and
    /// tighter matches rank higher.
    private func score(_ query: String, _ text: String) -> Int? {
        let q = Array(query.lowercased()), t = Array(text.lowercased())
        guard !q.isEmpty else { return 0 }
        var qi = 0, score = 0, last = -1
        for (i, c) in t.enumerated() where qi < q.count && c == q[qi] {
            score += (last == i - 1 ? 5 : 1) + (i == 0 ? 3 : 0)
            last = i
            qi += 1
        }
        return qi == q.count ? score : nil
    }

    private func update() {
        let q = field.stringValue.trimmingCharacters(in: .whitespaces)
        results = allItems
            .compactMap { item in score(q, item.title + " " + item.detail).map { (item, $0) } }
            .sorted { $0.1 > $1.1 }
            .map(\.0)
        table.reloadData()
        if !results.isEmpty { table.selectRowIndexes([0], byExtendingSelection: false) }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch sel {
        case #selector(NSResponder.moveDown(_:)): move(1); return true
        case #selector(NSResponder.moveUp(_:)): move(-1); return true
        case #selector(NSResponder.insertNewline(_:)):
            let flags = NSApp.currentEvent?.modifierFlags ?? []
            open(beside: flags.contains(.option), newWindow: flags.contains(.command))
            return true
        case #selector(NSResponder.cancelOperation(_:)): close(); return true
        default: return false
        }
    }

    private func move(_ d: Int) {
        guard !results.isEmpty else { return }
        let row = max(0, min(results.count - 1, table.selectedRow + d))
        table.selectRowIndexes([row], byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    @objc private func openSelected() { open(beside: false, newWindow: false) }

    private func open(beside: Bool, newWindow: Bool) {
        let row = table.selectedRow
        guard row >= 0, row < results.count else { return }
        let item = results[row]
        close()
        AppState.shared.open(item.content, beside: beside, newWindow: newWindow)
    }

    func windowDidResignKey(_ notification: Notification) { close() }

    func numberOfRows(in tableView: NSTableView) -> Int { results.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let item = results[row]
        let cell = NSTableCellView()
        let icon = UI.symbol(item.symbol, label: nil, color: .secondaryLabelColor, pointSize: 14)
        let title = UI.label(item.title)
        let detail = UI.secondary(item.detail)
        detail.setContentCompressionResistancePriority(.defaultLow - 1, for: .horizontal)
        let stack = UI.hstack([icon, title, UI.spacer(), detail], spacing: 8)
        cell.addSubview(stack)
        cell.textField = title
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 20),
            stack.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
            stack.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
            stack.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        cell.setAccessibilityLabel("\(item.title), \(item.detail)")
        return cell
    }
}
