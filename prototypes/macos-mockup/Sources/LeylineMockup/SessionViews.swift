import AppKit
import SwiftUI

/// One session tab: the session itself and, for SSH and RouterOS, the status
/// strip. Nothing connects anywhere: the terminal is fixed text and the web and
/// remote desktop views are placeholders. The window title already names the
/// resource and its place, and Ask Claude is in the toolbar and the Session
/// menu, so the session has no header of its own.
@MainActor
final class SessionViewController: NSViewController {
    let tab: SessionTab
    let resource: Resource
    let access: Access
    private var textView: NSTextView?

    init(tab: SessionTab) {
        self.tab = tab
        resource = tab.resource!
        access = tab.access!
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let v = NSView()
        let body: NSView
        switch access.proto {
        case .ssh: body = makeTerminal()
        case .web: body = PlaceholderView(symbol: "globe", title: L(access.titleKey), detail: L("No web engine in this mock-up."), address: access.url)
        default: body = PlaceholderView(symbol: "display", title: L("Remote desktop"), detail: L("No remote desktop client in this mock-up."), address: nil)
        }
        var views: [NSView] = [body]
        let showsStrip = access.proto == .ssh || (access.proto == .web && resource.platform == "RouterOS")
        if showsStrip, let data = resource.strip {
            let strip = NSHostingView(rootView: StatusStrip(data: data, resource: resource, access: access))
            strip.sizingOptions = [.intrinsicContentSize]
            views.append(strip)
        }
        for sub in views { sub.translatesAutoresizingMaskIntoConstraints = false; v.addSubview(sub) }
        var previous: NSView?
        for sub in views {
            NSLayoutConstraint.activate([
                sub.leadingAnchor.constraint(equalTo: v.leadingAnchor),
                sub.trailingAnchor.constraint(equalTo: v.trailingAnchor),
                sub.topAnchor.constraint(equalTo: previous?.bottomAnchor ?? v.topAnchor),
            ])
            previous = sub
        }
        previous?.bottomAnchor.constraint(equalTo: v.bottomAnchor).isActive = true
        body.setContentHuggingPriority(.init(1), for: .vertical)
        view = v
    }

    private func makeTerminal() -> NSView {
        let scroll = NSTextView.scrollableTextView()
        let tv = scroll.documentView as! NSTextView
        tv.isEditable = false
        tv.isSelectable = true
        tv.isRichText = false
        tv.usesFindBar = true
        tv.isIncrementalSearchingEnabled = true
        tv.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        tv.textColor = .textColor
        tv.backgroundColor = .textBackgroundColor
        tv.textContainerInset = NSSize(width: 10, height: 10)
        tv.string = MockData.terminalText(for: resource, access: access)
        tv.setAccessibilityLabel(Lf("Terminal for %@ (fixed text in this mock-up)", resource.name))
        textView = tv
        return scroll
    }

    /// Puts exactly this text after the prompt, without Return.
    func insert(_ command: String) {
        guard let tv = textView else { return }
        let start = (tv.string as NSString).length
        tv.textStorage?.append(NSAttributedString(string: command, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
            .foregroundColor: NSColor.textColor,
        ]))
        tv.setSelectedRange(NSRange(location: start, length: (command as NSString).length))
        tv.scrollToEndOfDocument(nil)
        view.window?.makeFirstResponder(tv)
        NSAccessibility.post(element: tv, notification: .announcementRequested, userInfo: [
            .announcement: Lf("Inserted into %@. Press Return yourself to run it.", tab.title),
        ])
    }
}

extension ResourceStatus {
    var isRouteProblem: Bool { if case .routeProblem = self { return true }; return false }
}

/// A web panel or remote desktop placeholder.
final class PlaceholderView: NSView {
    init(symbol: String, title: String, detail: String, address: String?) {
        super.init(frame: .zero)
        var top: [NSView] = []
        if let address {
            let lock = UI.symbol("lock.fill", label: L("HTTPS"), color: .tertiaryLabelColor, pointSize: 10)
            let field = UI.label(address, font: .systemFont(ofSize: NSFont.smallSystemFontSize), color: .secondaryLabelColor)
            field.isSelectable = true
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let line = UI.hstack([lock, field], spacing: 5)
            line.edgeInsets = NSEdgeInsets(top: 10, left: 14, bottom: 4, right: 14)
            top = [line]
        }
        let icon = UI.symbol(symbol, label: nil, color: .quaternaryLabelColor, pointSize: 40, weight: .ultraLight)
        let t = UI.wrapping(title, font: .systemFont(ofSize: 15, weight: .semibold), color: .secondaryLabelColor)
        t.alignment = .center
        let d = UI.wrapping(detail, font: .systemFont(ofSize: NSFont.smallSystemFontSize), color: .tertiaryLabelColor)
        d.alignment = .center
        let center = UI.vstack([icon, t, d], spacing: 6, alignment: .centerX)
        let middle = NSView()
        middle.translatesAutoresizingMaskIntoConstraints = false
        middle.addSubview(center)
        NSLayoutConstraint.activate([
            center.centerXAnchor.constraint(equalTo: middle.centerXAnchor),
            center.centerYAnchor.constraint(equalTo: middle.centerYAnchor),
            center.widthAnchor.constraint(lessThanOrEqualTo: middle.widthAnchor, constant: -40),
            t.widthAnchor.constraint(lessThanOrEqualToConstant: 320),
            d.widthAnchor.constraint(lessThanOrEqualToConstant: 320),
        ])
        middle.setContentHuggingPriority(.init(1), for: .vertical)
        let stack = UI.vstack(top + [middle], spacing: 0, alignment: .leading)
        addSubview(stack)
        pin(stack, to: self)
        for v in stack.arrangedSubviews { v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("\(title). \(detail)")
    }

    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = NSColor.textBackgroundColor.cgColor }
}

// MARK: - Status strip (SwiftUI)

/// One short line under the session: a warning if there is one, otherwise one or
/// two values, and the time of the reading. Every reading is in the tooltip and
/// in a popover on click. Problems with the route or the reading stay visible
/// as text, because they matter for safety.
struct StatusStrip: View {
    let data: StatusStripData
    let resource: Resource
    let access: Access
    @State private var showAll = false

    private static let symbols = ["CPU": "cpu", "Load": "gauge.with.dots.needle.33percent", "Memory free": "memorychip", "Memory available": "memorychip", "Disk": "internaldrive", "Uptime": "power"]

    private var routeOK: Bool { !resource.status.isRouteProblem }
    private var warnings: [Reading] { data.readings.filter { $0.warningKey != nil } }
    private var summary: [Reading] {
        if !warnings.isEmpty { return warnings }
        return data.readings.filter { $0.labelKey == "CPU" || $0.labelKey == "Load" || $0.labelKey == "Disk" }
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: routeOK ? "checkmark.shield" : "exclamationmark.shield.fill")
                .foregroundStyle(routeOK ? AnyShapeStyle(.secondary) : AnyShapeStyle(.red))
                .help(trustText)
                .accessibilityLabel(trustText)
            if !routeOK {
                Text(L("Route not confirmed")).foregroundStyle(.red).fixedSize()
            }
            if access.emergency {
                Label(L("Emergency access"), systemImage: "exclamationmark.octagon.fill")
                    .foregroundStyle(.red)
                    .fixedSize()
            }
            if data.unsupported {
                Text(L("No statistics for this device type")).foregroundStyle(.secondary)
            } else if data.readings.isEmpty {
                Text(L("No reviewed read for this device yet")).foregroundStyle(.secondary)
            } else {
                Button { showAll.toggle() } label: {
                    HStack(spacing: 12) {
                        ForEach(summary, id: \.labelKey) { reading($0) }
                    }
                }
                .buttonStyle(.plain)
                .help(allReadingsText)
                .accessibilityHint(L("Shows every reading"))
                .popover(isPresented: $showAll, arrowEdge: .top) { allReadings }
            }
            Spacer(minLength: 8)
            if let f = data.failureKey {
                Text(L(f)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail).help(L(f))
            }
            if !data.unsupported && !data.readings.isEmpty {
                Text(clockTime(minutesAgo: data.minutesAgo))
                    .foregroundStyle(data.stale ? .tertiary : .secondary)
                    .monospacedDigit()
                    .fixedSize()
                    .accessibilityLabel(data.stale ? Lf("Last reading %@", clockTime(minutesAgo: data.minutesAgo)) : Lf("Read at %@", clockTime(minutesAgo: data.minutesAgo)))
            }
        }
        .lineLimit(1)
        .font(.callout)
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("Status"))
    }

    private func reading(_ r: Reading) -> some View {
        HStack(spacing: 4) {
            Image(systemName: r.warningKey != nil ? "exclamationmark.triangle.fill" : (Self.symbols[r.labelKey] ?? "circle"))
                .symbolRenderingMode(r.warningKey != nil ? .multicolor : .monochrome)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(r.value).monospacedDigit()
                .foregroundStyle(r.stale ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.primary))
            if let w = r.warningKey {
                Text(L(w))
            }
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text(r))
    }

    private var allReadings: some View {
        VStack(alignment: .leading, spacing: 10) {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                ForEach(data.readings, id: \.labelKey) { r in
                    GridRow {
                        Label(L(r.labelKey), systemImage: Self.symbols[r.labelKey] ?? "circle")
                            .foregroundStyle(.secondary)
                        HStack(spacing: 6) {
                            Text(r.value).monospacedDigit()
                                .foregroundStyle(r.stale ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.primary))
                            if let w = r.warningKey {
                                Label(L(w), systemImage: "exclamationmark.triangle.fill").symbolRenderingMode(.multicolor)
                            }
                        }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(text(r))
                }
            }
            Text(data.stale ? Lf("Last reading %@", clockTime(minutesAgo: data.minutesAgo)) : Lf("Read at %@", clockTime(minutesAgo: data.minutesAgo)))
                .foregroundStyle(.secondary)
            Text(L("Read by Leyline over its own connection, every 5 minutes while the session is open. The server sees a second login."))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(width: 300)
    }

    private func text(_ r: Reading) -> String {
        var s = "\(L(r.labelKey)) \(r.value)"
        if let w = r.warningKey { s += ", " + Lf("warning: %@", L(w)) }
        if r.stale { s += ", " + Lf("old value from %@", clockTime(minutesAgo: data.minutesAgo)) }
        return s
    }

    private var allReadingsText: String { data.readings.map(text).joined(separator: "\n") }

    private var trustText: String {
        let identity = access.proto == .web ? L("TLS identity confirmed") : L("Host key confirmed")
        return routeOK ? "\(Lf("Route: %@", resource.routeName)) · \(L("Route and peer confirmed")) · \(identity)" : L("Route not confirmed")
    }
}

// MARK: - Insert a command (SwiftUI, shown in a popover)

/// Confirms where a command goes. Leyline inserts exactly this text and never
/// presses Return.
struct InsertConfirmView: View {
    let command: String
    let preferredResourceID: String?
    let close: () -> Void
    @State private var target: UUID?

    private var terminals: [SessionTab] { TabRegistry.terminals }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("Insert Command")).font(.headline)
            Text(command)
                .font(.system(.body, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel(Lf("Command: %@", command))
            if terminals.isEmpty {
                Text(L("No terminal is open. Open an SSH session first."))
                    .foregroundStyle(.secondary)
                if let rid = preferredResourceID, let r = MockData.resource(rid), let ssh = r.accesses.first(where: { $0.proto == .ssh }) {
                    Button(Lf("Open SSH to %@", r.name)) {
                        close()
                        AppState.shared.openSession(r, access: ssh, beside: true)
                    }
                }
            } else {
                Picker(L("Terminal:"), selection: $target) {
                    ForEach(terminals, id: \.id) { tab in
                        Text(verbatim: "\(tab.title) · \(tab.access?.account ?? "")@\(tab.resource?.address ?? "")").tag(Optional(tab.id))
                    }
                }
                Text(L("Return is not pressed. Leyline cannot see what runs in the terminal, so check the target first."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button(L("Cancel"), role: .cancel) { close() }
                    .keyboardShortcut(.cancelAction)
                Button(L("Insert")) {
                    if let id = target, let tab = TabRegistry.tab(id), let pane = tab.pane {
                        pane.select(tab)
                        pane.area?.activePane = pane
                        tab.window?.makeKeyAndOrderFront(nil)
                        close()
                        tab.sessionController?.insert(command)
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(target == nil)
            }
        }
        .padding(16)
        .frame(width: 380)
        .onAppear {
            target = terminals.first { $0.resource?.id == preferredResourceID }?.id ?? terminals.first?.id
        }
    }
}

@MainActor
enum InsertFlow {
    /// Shows the Insert confirmation in a popover next to an AppKit view.
    static func show(command: String, preferredResourceID: String?, from view: NSView) {
        let popover = NSPopover()
        popover.behavior = .transient
        let host = NSHostingController(rootView: InsertConfirmView(command: command, preferredResourceID: preferredResourceID) { [weak popover] in
            popover?.performClose(nil)
        })
        host.sizingOptions = [.preferredContentSize]
        popover.contentViewController = host
        popover.show(relativeTo: view.bounds, of: view, preferredEdge: .maxY)
    }
}
