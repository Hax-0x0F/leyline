import AppKit

/// A procedure, note or documentation page in a tab: a comfortable line length,
/// an outline of sections, related resources that open a session beside it,
/// and Insert next to each command.
@MainActor
final class ReadingViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    let doc: Doc
    private let outlineTable = NSTableView()
    private var outlineScroll: NSScrollView!
    private var outlineWidth: NSLayoutConstraint!
    private var contentScroll: NSScrollView!
    private var headings: [NSView] = []
    private var sectionTitles: [String] = []
    private static let maxTextWidth: CGFloat = 640

    init(doc: Doc) {
        self.doc = doc
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let v = ReadingBackgroundView()

        // Outline of sections
        let column = NSTableColumn(identifier: .init("section"))
        outlineTable.addTableColumn(column)
        outlineTable.headerView = nil
        outlineTable.style = .sourceList
        outlineTable.dataSource = self
        outlineTable.delegate = self
        outlineTable.target = self
        outlineTable.action = #selector(outlineClicked)
        outlineTable.setAccessibilityLabel(L("Sections"))
        outlineScroll = NSScrollView()
        outlineScroll.documentView = outlineTable
        outlineScroll.drawsBackground = false
        outlineScroll.hasVerticalScroller = true
        outlineScroll.autohidesScrollers = true
        outlineScroll.translatesAutoresizingMaskIntoConstraints = false
        let outlineTitle = UI.label(L("Sections"), font: .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold), color: .secondaryLabelColor)
        let outlineBox = UI.vstack([outlineTitle, outlineScroll], spacing: 4)
        outlineBox.edgeInsets = NSEdgeInsets(top: 14, left: 10, bottom: 0, right: 4)
        outlineScroll.widthAnchor.constraint(equalTo: outlineBox.widthAnchor, constant: -14).isActive = true

        // Text column
        let (scroll, column2) = makeScrollingStack(insets: NSEdgeInsets(top: 22, left: 0, bottom: 30, right: 0), spacing: 10)
        contentScroll = scroll
        let doc = scroll.documentView!
        column2.removeFromSuperview()
        let text = UI.vstack(spacing: 10)
        doc.addSubview(text)
        let preferred = text.widthAnchor.constraint(equalTo: doc.widthAnchor, constant: -56)
        preferred.priority = .defaultHigh
        NSLayoutConstraint.activate([
            text.topAnchor.constraint(equalTo: doc.topAnchor, constant: 22),
            text.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -30),
            text.centerXAnchor.constraint(equalTo: doc.centerXAnchor),
            text.widthAnchor.constraint(lessThanOrEqualToConstant: Self.maxTextWidth),
            text.leadingAnchor.constraint(greaterThanOrEqualTo: doc.leadingAnchor, constant: 20),
            preferred,
        ])
        fill(text)

        let sep = NSBox()
        sep.boxType = .separator
        sep.translatesAutoresizingMaskIntoConstraints = false
        for sub in [outlineBox, sep, scroll] as [NSView] { v.addSubview(sub) }
        outlineWidth = outlineBox.widthAnchor.constraint(equalToConstant: 190)
        NSLayoutConstraint.activate([
            outlineBox.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            outlineBox.topAnchor.constraint(equalTo: v.topAnchor),
            outlineBox.bottomAnchor.constraint(equalTo: v.bottomAnchor),
            outlineWidth,
            sep.leadingAnchor.constraint(equalTo: outlineBox.trailingAnchor),
            sep.topAnchor.constraint(equalTo: v.topAnchor),
            sep.bottomAnchor.constraint(equalTo: v.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: sep.trailingAnchor),
            scroll.trailingAnchor.constraint(equalTo: v.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: v.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: v.bottomAnchor),
        ])
        v.onLayout = { [weak self, weak outlineBox, weak sep] width in
            // The outline gives way to the text when the tab is narrow.
            let hide = width < 620
            outlineBox?.isHidden = hide
            sep?.isHidden = hide
            self?.outlineWidth.constant = hide ? 0 : 190
        }
        view = v
    }

    private func fill(_ s: NSStackView) {
        let kindName: String
        switch doc.kind {
        case .procedure: kindName = L("Procedure")
        case .note: kindName = L("Note")
        case .help: kindName = L("Documentation")
        }
        s.addFullWidth(UI.secondary(kindName.uppercased(with: L10n.locale)))
        let title = UI.wrapping(doc.title, font: .systemFont(ofSize: 24, weight: .bold))
        title.setAccessibilityRole(.staticText)
        s.addFullWidth(title)
        s.addFullWidth(UI.wrapping(doc.summary, font: .systemFont(ofSize: 15), color: .secondaryLabelColor))
        if !doc.meta.isEmpty {
            let grid = NSGridView(views: doc.meta.map { [UI.secondary($0.0), UI.secondary($0.1)] })
            grid.rowSpacing = 2
            grid.columnSpacing = 10
            grid.translatesAutoresizingMaskIntoConstraints = false
            s.addArrangedSubview(grid)
        }
        if doc.kind == .note {
            let saved = UI.hstack([
                UI.symbol("person.2", label: nil, color: .secondaryLabelColor, pointSize: 11),
                UI.wrapping(L("Shared with everyone in this workspace."), font: .systemFont(ofSize: NSFont.smallSystemFontSize), color: .secondaryLabelColor),
            ], spacing: 5, alignment: .top)
            s.addFullWidth(saved)
        }

        for section in doc.sections {
            s.setCustomSpacing(18, after: s.arrangedSubviews.last!)
            let h = UI.wrapping(section.heading, font: .systemFont(ofSize: 17, weight: .semibold))
            h.setAccessibilityRole(.staticText)
            h.setAccessibilityLabel(Lf("Heading: %@", section.heading))
            s.addFullWidth(h)
            headings.append(h)
            sectionTitles.append(section.heading)
            var stepNumber = 1
            for block in section.blocks {
                switch block {
                case let .paragraph(text):
                    s.addFullWidth(UI.wrapping(text, font: .systemFont(ofSize: 14), selectable: true))
                case let .steps(items):
                    for item in items {
                        let n = UI.label("\(stepNumber).", font: .monospacedDigitSystemFont(ofSize: 14, weight: .regular), color: .secondaryLabelColor)
                        let t = UI.wrapping(item, font: .systemFont(ofSize: 14), selectable: true)
                        s.addFullWidth(UI.hstack([n, t], spacing: 6, alignment: .firstBaseline))
                        stepNumber += 1
                    }
                case let .command(cmd):
                    s.addFullWidth(commandRow(cmd))
                }
            }
        }

        let related = doc.resourceIDs.compactMap(MockData.resource)
        if !related.isEmpty {
            s.setCustomSpacing(22, after: s.arrangedSubviews.last!)
            s.addFullWidth(UI.separator())
            let h = UI.wrapping(L("Related Resources"), font: .systemFont(ofSize: 17, weight: .semibold))
            s.addFullWidth(h)
            headings.append(h)
            sectionTitles.append(L("Related Resources"))
            for r in related {
                let icon = UI.symbol(r.kind.symbol, label: L(r.kind.nameKey), color: .secondaryLabelColor)
                var row: [NSView] = [icon, UI.label(r.name, font: .systemFont(ofSize: 14, weight: .medium)), UI.secondary(r.address)]
                for a in r.accesses where a.proto.opensAsTab {
                    let b = UI.linkButton(Lf("Open %@ beside", L(a.titleKey)), target: self, action: #selector(openRelated(_:)))
                    b.identifier = .init("\(r.id)|\(a.id)")
                    b.setAccessibilityLabel(Lf("Open %@ for %@ beside this tab", L(a.titleKey), r.name))
                    row.append(b)
                }
                s.addFullWidth(UI.hstack(row + [UI.spacer()], spacing: 8))
            }
        }
    }

    private func commandRow(_ cmd: String) -> NSView {
        let code = UI.code(cmd)
        let insert = UI.button(L("Insert"), target: self, action: #selector(insertCommand(_:)), symbol: "text.insert")
        insert.controlSize = .small
        insert.identifier = .init(cmd)
        insert.toolTip = L("Insert this command in a terminal without pressing Return")
        insert.setAccessibilityLabel(Lf("Insert %@", cmd))
        return UI.hstack([code, insert], spacing: 8, alignment: .top)
    }

    @objc private func insertCommand(_ sender: NSButton) {
        guard let cmd = sender.identifier?.rawValue else { return }
        let paired = pairedTerminalResource()
        InsertFlow.show(command: cmd, preferredResourceID: paired ?? doc.resourceIDs.first, from: sender)
    }

    /// The resource of a terminal shown next to this tab, if there is one.
    private func pairedTerminalResource() -> String? {
        guard let pane = (parent as? PaneViewController), let area = pane.area else { return nil }
        for other in area.panes where other !== pane {
            if let t = other.selected, t.isTerminal { return t.resource?.id }
        }
        return nil
    }

    @objc private func openRelated(_ sender: NSButton) {
        guard let parts = sender.identifier?.rawValue.split(separator: "|"), parts.count == 2,
              let r = MockData.resource(String(parts[0])) else { return }
        AppState.shared.openSession(r, access: r.access(String(parts[1])), beside: true)
    }

    // MARK: Outline

    func numberOfRows(in tableView: NSTableView) -> Int { sectionTitles.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = NSTableCellView()
        let t = UI.label(sectionTitles[row])
        cell.addSubview(t)
        cell.textField = t
        NSLayoutConstraint.activate([
            t.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
            t.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
            t.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) { outlineClicked() }

    @objc private func outlineClicked() {
        let row = outlineTable.selectedRow
        guard row >= 0, row < headings.count, let doc = contentScroll.documentView else { return }
        let frame = headings[row].convert(headings[row].bounds, to: doc)
        let y = max(0, min(frame.minY - 12, doc.frame.height - contentScroll.contentView.bounds.height))
        contentScroll.contentView.scroll(to: NSPoint(x: 0, y: y))
        contentScroll.reflectScrolledClipView(contentScroll.contentView)
    }
}

final class ReadingBackgroundView: NSView {
    var onLayout: ((CGFloat) -> Void)?
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = NSColor.textBackgroundColor.cgColor }
    override func layout() {
        onLayout?(bounds.width)
        super.layout()
    }
}
