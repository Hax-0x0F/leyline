import AppKit
import SwiftUI

/// The right panel at the window's edge. AppKit holds the switch between Info
/// and Claude, the drag handle and the placement menu; the panels themselves
/// are SwiftUI views in hosting views.
@MainActor
final class RightPanelViewController: NSViewController {
    private let segments = NSSegmentedControl()
    private let handle = PanelDragHandle()
    private let menuButton = NSPopUpButton(frame: .zero, pullsDown: true)
    private let container = NSView()
    private let placeholder = PanelElsewhereView()
    private(set) var selectedKind: PanelKind = .info

    override func loadView() {
        let v = NSView()
        segments.segmentCount = PanelKind.allCases.count
        segments.trackingMode = .selectOne
        for (i, kind) in PanelKind.allCases.enumerated() {
            segments.setLabel(L(kind.titleKey), forSegment: i)
            segments.setToolTip(kind == .info ? L("Info (⌥⌘1)") : L("Claude (⌥⌘2)"), forSegment: i)
            segments.setWidth(0, forSegment: i)
        }
        segments.selectedSegment = 0
        segments.target = self
        segments.action = #selector(segmentChanged)
        segments.segmentDistribution = .fillEqually
        segments.setAccessibilityLabel(L("Right panel"))
        segments.translatesAutoresizingMaskIntoConstraints = false

        handle.panelProvider = { [weak self] in self?.selectedKind ?? .info }
        handle.translatesAutoresizingMaskIntoConstraints = false

        menuButton.bezelStyle = .accessoryBarAction
        menuButton.isBordered = false
        (menuButton.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
        menuButton.translatesAutoresizingMaskIntoConstraints = false
        menuButton.setAccessibilityLabel(L("Panel Placement"))
        menuButton.toolTip = L("Panel Placement")
        let menu = NSMenu()
        let header = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        header.image = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: L("Panel Placement"))
        menu.addItem(header)
        menu.add(L("Open as Tab"), #selector(openAsTab), target: self, symbol: "rectangle.stack")
        menu.add(L("Open in New Window"), #selector(openInWindow), target: self, symbol: "macwindow.badge.plus")
        menuButton.menu = menu

        container.translatesAutoresizingMaskIntoConstraints = false
        placeholder.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(placeholder)
        pin(placeholder, to: container)

        let top = UI.hstack([handle, segments, menuButton], spacing: 4)
        for sub in [top, UI.separator(), container] as [NSView] { v.addSubview(sub) }
        let sep = v.subviews[1]
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: v.safeAreaLayoutGuide.topAnchor, constant: 6),
            top.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 8),
            top.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -8),
            menuButton.widthAnchor.constraint(equalToConstant: 30),
            sep.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 6),
            sep.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            sep.trailingAnchor.constraint(equalTo: v.trailingAnchor),
            container.topAnchor.constraint(equalTo: sep.bottomAnchor),
            container.leadingAnchor.constraint(equalTo: v.leadingAnchor),
            container.trailingAnchor.constraint(equalTo: v.trailingAnchor),
            container.bottomAnchor.constraint(equalTo: v.bottomAnchor),
        ])
        view = v
        refresh()
    }

    func select(_ kind: PanelKind) {
        selectedKind = kind
        segments.selectedSegment = PanelKind.allCases.firstIndex(of: kind) ?? 0
        refresh()
    }

    @objc private func segmentChanged() {
        select(PanelKind.allCases[max(0, segments.selectedSegment)])
    }

    @objc private func openAsTab() { AppState.shared.panels.openAsTab(selectedKind) }
    @objc private func openInWindow() { AppState.shared.panels.openInNewWindow(selectedKind) }

    /// Shows the selected panel here, or says where it is.
    func refresh() {
        guard isViewLoaded else { return }
        let panels = AppState.shared.panels
        for kind in PanelKind.allCases where kind != selectedKind {
            let other = panels.controller(kind)
            if other.parent === self { other.view.removeFromSuperview(); other.removeFromParent() }
        }
        let placement = panels.placement(selectedKind)
        menuButton.isEnabled = placement == .edge
        handle.isEnabled = placement == .edge
        if placement == .edge {
            let vc = panels.controller(selectedKind)
            if vc.parent !== self {
                vc.view.removeFromSuperview()
                vc.removeFromParent()
                addChild(vc)
                container.addSubview(vc.view)
                pin(vc.view, to: container)
            }
            placeholder.isHidden = true
        } else {
            placeholder.configure(kind: selectedKind, inWindow: placement == .window)
            placeholder.isHidden = false
        }
    }
}

/// Shown at the edge when a panel is a tab or in its own window.
final class PanelElsewhereView: NSView {
    private let text = UI.wrapping("", color: .secondaryLabelColor)
    private var kind: PanelKind = .info

    init() {
        super.init(frame: .zero)
        let show = UI.button(L("Show"), target: nil, action: nil)
        show.target = self
        show.action = #selector(showPanel)
        let back = UI.button(L("Move Back Here"), target: nil, action: nil)
        back.target = self
        back.action = #selector(moveBack)
        text.alignment = .center
        let stack = UI.vstack([text, UI.hstack([show, back], spacing: 8)], spacing: 10, alignment: .centerX)
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -24),
            text.widthAnchor.constraint(lessThanOrEqualToConstant: 240),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(kind: PanelKind, inWindow: Bool) {
        self.kind = kind
        text.stringValue = inWindow ? Lf("%@ is open in its own window.", L(kind.titleKey)) : Lf("%@ is open as a tab.", L(kind.titleKey))
    }

    @objc private func showPanel() { AppState.shared.panels.show(kind) }
    @objc private func moveBack() { AppState.shared.panels.moveToEdge(kind) }
}

/// Dragging this handle moves the panel to a tab, or out to its own window.
final class PanelDragHandle: NSView, NSDraggingSource {
    var panelProvider: (() -> PanelKind)?
    var isEnabled = true { didSet { image.alphaValue = isEnabled ? 1 : 0.3 } }
    private let image = UI.symbol("line.3.horizontal", label: nil, color: .secondaryLabelColor, pointSize: 12)
    private var start: NSPoint?

    init() {
        super.init(frame: .zero)
        addSubview(image)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 18),
            heightAnchor.constraint(equalToConstant: 22),
            image.centerXAnchor.constraint(equalTo: centerXAnchor),
            image.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        toolTip = L("Drag to move this panel to a tab or a new window")
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(L("Move panel"))
        setAccessibilityHelp(L("Drag to move this panel to a tab or a new window"))
    }

    required init?(coder: NSCoder) { fatalError() }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

    override func mouseDown(with event: NSEvent) { start = event.locationInWindow }

    override func mouseDragged(with event: NSEvent) {
        guard isEnabled, let s = start, let kind = panelProvider?() else { return }
        let p = event.locationInWindow
        guard hypot(p.x - s.x, p.y - s.y) > 3 else { return }
        start = nil
        let item = NSPasteboardItem()
        item.setString(kind.rawValue, forType: .leylinePanel)
        let drag = NSDraggingItem(pasteboardWriter: item)
        let label = UI.label(L(kind.titleKey), font: .systemFont(ofSize: 12, weight: .medium))
        label.sizeToFit()
        let img = NSImage(size: NSSize(width: label.frame.width + 20, height: 24), flipped: false) { r in
            NSColor.controlBackgroundColor.setFill()
            NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5).fill()
            (L(kind.titleKey) as NSString).draw(at: NSPoint(x: 10, y: 5), withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.labelColor])
            return true
        }
        drag.setDraggingFrame(NSRect(origin: .zero, size: img.size), contents: img)
        beginDraggingSession(with: [drag], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        guard operation.isEmpty, let kind = panelProvider?() else { return }
        let overWindow = NSApp.windows.contains { $0.isVisible && $0.frame.contains(screenPoint) }
        guard !overWindow else { return }
        let tab = AppState.shared.panels.makeTab(kind)
        let wc = DetachedWindowController(tab: tab, at: screenPoint)
        AppState.shared.detached.append(wc)
        wc.showWindow(nil)
        AppState.shared.main?.collapseInspectorIfEmpty()
    }

    override func accessibilityPerformPress() -> Bool {
        if let kind = panelProvider?() { AppState.shared.panels.openInNewWindow(kind) }
        return true
    }
}

// MARK: - Info panel (SwiftUI)

@MainActor @Observable
final class InfoModel {
    var resource: Resource? = MockData.resourceNamed("router01")
}

@MainActor
final class InfoPanelViewController: NSViewController {
    let model = InfoModel()

    override func loadView() {
        let host = NSHostingView(rootView: InfoPanelView(model: model))
        host.sizingOptions = []
        view = host
    }
}

struct InfoPanelView: View {
    let model: InfoModel

    var body: some View {
        if let r = model.resource {
            ScrollView {
                InfoContent(resource: r).padding(14)
            }
        } else {
            ContentUnavailableView(L("No Selection"), systemImage: "info.circle", description: Text(L("Choose a resource to see its data.")))
        }
    }
}

private struct InfoContent: View {
    let resource: Resource

    var body: some View {
        let r = resource
        let path = MockData.path(of: r.id)
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: r.kind.symbol).font(.title2).foregroundStyle(.secondary)
                    .accessibilityLabel(L(r.kind.nameKey))
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: r.name).font(.title3.weight(.semibold))
                    Text(verbatim: ([path.space] + [path.location].compactMap { $0 }).joined(separator: " › "))
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            statusLine(r)

            section(L("Data")) {
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 4) {
                    row(L("Type"), L(r.kind.nameKey))
                    row(L("Platform"), r.platform)
                    if let v = r.version { row(L("Version"), v) }
                    row(L("Address"), r.address)
                    row(L("Route"), r.routeName)
                    ForEach(r.facts, id: \.0) { row($0.0, $0.1) }
                }
            }

            section(L("Accesses")) {
                ForEach(r.accesses, id: \.id) { a in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: a.proto.symbol).foregroundStyle(.secondary).frame(width: 18)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 4) {
                                Text(L(a.titleKey)).fontWeight(.medium)
                                if a.emergency {
                                    Label(L("Emergency"), systemImage: "exclamationmark.octagon")
                                        .font(.caption.weight(.semibold)).foregroundStyle(.red)
                                }
                            }
                            Text(verbatim: a.account)
                                .font(.caption).foregroundStyle(.secondary)
                                .help("\(a.account) · \(L(a.accountKindKey)) · \(L(a.methodKey))")
                        }
                        Spacer(minLength: 4)
                        if a.proto != .mcp {
                            Button(L("Open")) { AppState.shared.openSession(r, access: a) }
                                .controlSize(.small)
                                .accessibilityLabel(Lf("Open %@ for %@", L(a.titleKey), r.name))
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }

            docSection(L("Notes"), ids: r.noteIDs, empty: L("No notes yet."))
            docSection(L("Procedures"), ids: r.procedureIDs, empty: L("No procedures match this resource."))

            section(L("History")) {
                if r.events.isEmpty {
                    Text(L("No recorded changes.")).foregroundStyle(.secondary)
                }
                ForEach(r.events, id: \.summaryKey) { e in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(L(e.summaryKey)).fixedSize(horizontal: false, vertical: true)
                        Text(verbatim: "\(e.date) · \(L(e.sourceKey))").font(.caption).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }

            if !r.related.isEmpty {
                section(L("Related")) {
                    ForEach(r.related, id: \.resourceID) { link in
                        if let other = MockData.resource(link.resourceID) {
                            HStack(spacing: 4) {
                                Text(L(link.relationKey)).foregroundStyle(.secondary)
                                Button(other.name) { AppState.shared.main?.showInfo(for: other) }
                                    .buttonStyle(.link)
                            }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func statusLine(_ r: Resource) -> some View {
        switch SidebarViewController.status(of: r) {
        case let .warning(key):
            Label(Lf("Warning: %@", L(key)), systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.primary)
                .symbolRenderingMode(.multicolor)
        case .routeProblem:
            Label(L("Route not confirmed"), systemImage: "xmark.octagon.fill")
                .help(L("192.0.2.0/24 is also in VPN A, and the system would use VPN A."))
                .symbolRenderingMode(.multicolor)
                .fixedSize(horizontal: false, vertical: true)
        case .sessionOpen:
            Label(L("Session open"), systemImage: "bolt.horizontal.circle.fill").foregroundStyle(.secondary)
        case .none:
            EmptyView()
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            content()
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
            Text(verbatim: value).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func docSection(_ title: String, ids: [String], empty: String) -> some View {
        section(title) {
            let docs = ids.compactMap(MockData.doc)
            if docs.isEmpty { Text(empty).foregroundStyle(.secondary) }
            ForEach(docs, id: \.id) { d in
                Button {
                    AppState.shared.open(.document(d.id))
                } label: {
                    Label(d.title, systemImage: d.kind == .procedure ? "list.number" : "note.text")
                        .multilineTextAlignment(.leading)
                }
                .buttonStyle(.link)
            }
        }
    }
}
