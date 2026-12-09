import AppKit
import LeylineFFI
import LeylineKit

// Opening a resource (ADR 0020): a single click only selects it and shows
// its details. Double-click or Return opens its only access entry, or a
// menu of its entries with the one opened last on this computer preselected.
// The context menu always lists each entry. SSH, SFTP, Telnet and web
// entries open in a tab, and VNC entries in Screen Sharing, in this version.

/// The sidebar's outline, which also opens a row with Return and gives each
/// row its own context menu.
final class SidebarOutlineView: NSOutlineView {
    /// Return, with whether Option was down (Open in New Tab).
    var onReturn: ((Bool) -> Void)?
    var menuForRow: ((Int) -> NSMenu?)?

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if (event.keyCode == 36 || event.keyCode == 76), mods.isEmpty || mods == .option {
            onReturn?(mods == .option)
            return
        }
        super.keyDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        guard row >= 0 else { return nil }
        return menuForRow?(row)
    }
}

extension SidebarViewController {
    private var outlineView: SidebarOutlineView? {
        view.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? SidebarOutlineView }.first
    }

    private func resourceRow(_ row: Int) -> (LoadedWorkspace, ResourceNode)? {
        guard let node = outlineView?.item(atRow: row) as? SidebarNode, case let .resource(w, r) = node.kind else { return nil }
        return (w, r)
    }

    /// Double-click opens; with Option, in a new tab.
    @objc func openClickedRow() {
        guard let outline = outlineView, let (w, r) = resourceRow(outline.clickedRow) else { return }
        onOpenResource?(w, r, nil, NSApp.currentEvent?.modifierFlags.contains(.option) ?? false)
    }

    func openSelectedRow(newTab: Bool = false) {
        guard let outline = outlineView, let (w, r) = resourceRow(outline.selectedRow) else { return }
        onOpenResource?(w, r, nil, newTab)
    }

    /// The selected row's view and frame, to show the access menu there.
    func selectedRowAnchor() -> (NSView, NSRect)? {
        guard let outline = outlineView, outline.selectedRow >= 0 else { return nil }
        return (outline, outline.rect(ofRow: outline.selectedRow))
    }

    /// The resource row's context menu: one item per access entry. With
    /// Option, an entry that opens in a tab opens in a new tab (Session ›
    /// Open in New Tab is the visible way). Then Log In As… for SSH and SFTP
    /// entries.
    func accessMenu(row: Int) -> NSMenu? {
        guard let (w, r) = resourceRow(row), let entries = SessionOpening.entries(w, r.file), !entries.isEmpty else { return nil }
        let menu = NSMenu()
        for entry in entries {
            let item = SessionOpening.menuItem(entry) { [weak self] in self?.onOpenResource?(w, r, entry.id, false) }
            menu.addItem(item)
            if SessionOpening.opensInTab(entry.protocol) {
                let alternate = SessionOpening.menuItem(entry) { [weak self] in self?.onOpenResource?(w, r, entry.id, true) }
                alternate.title = LSf("%@ in New Tab", alternate.title)
                alternate.keyEquivalentModifierMask = .option
                alternate.isAlternate = true
                alternate.setAccessibilityIdentifier("access.\(entry.id).newTab")
                menu.addItem(alternate)
            }
        }
        SessionOpening.addLogInAs(to: menu, entries: entries) { [weak self] entry in self?.onLogInAs?(w, r, entry.id) }
        return menu
    }
}

/// A menu item that runs a closure.
final class ClosureMenuItem: NSMenuItem {
    private let run: () -> Void

    init(title: String, run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func fire() { run() }
}

/// The host and port of an `rdp` entry, or why it cannot be opened.
enum RDPAddressOutcome: Equatable {
    case ready(host: String, port: UInt16)
    case refused(SshRefusal)
}

/// A tab whose session may run: closing it, its workspace or the app asks
/// first.
@MainActor
protocol RunningSessionTab: AnyObject {
    var resourceName: String { get }
    var sessionIsRunning: Bool { get }
}

@MainActor
enum SessionOpening {
    /// The access entries of the resource in `file`, in file order, or `nil`
    /// if they cannot be read.
    static func entries(_ workspace: LoadedWorkspace, _ file: String) -> [AccessDetails]? {
        guard let details = workspace.core.resource(file: file), case let .resolved(_, _, access, _) = details.inheritance else { return nil }
        return access
    }

    /// An entry's name for people: its label, or its protocol and id.
    static func name(_ entry: AccessDetails) -> String {
        if let label = entry.label { return D(label) }
        return "\(Format.accessProtocol(entry.protocol)) (\(D(entry.id)))"
    }

    static func menuItem(_ entry: AccessDetails, run: @escaping () -> Void) -> NSMenuItem {
        let item = ClosureMenuItem(title: name(entry), run: run)
        item.image = NSImage(systemSymbolName: Format.protocolSymbol(entry.protocol), accessibilityDescription: Format.accessProtocol(entry.protocol))
        if entry.emergency { item.title += " — " + LS("Emergency access") }
        if !opens(entry.protocol) { item.toolTip = LS("This kind of access entry does not open in this version.") }
        if entry.protocol == .vnc { item.toolTip = LS("Opens in Screen Sharing, outside Leyline.") }
        item.setAccessibilityIdentifier("access.\(entry.id)")
        return item
    }

    /// Log In As… for each SSH, SFTP and RDP entry, after the entries: the
    /// picker on request, the way to choose an emergency login (ADR 0004).
    /// One entry gives one item; more give one item each, named.
    static func addLogInAs(to menu: NSMenu, entries: [AccessDetails], run: @escaping (AccessDetails) -> Void) {
        let usable = entries.filter { $0.protocol == .ssh || $0.protocol == .sftp || $0.protocol == .rdp }
        guard !usable.isEmpty else { return }
        menu.addItem(.separator())
        for entry in usable {
            let title = usable.count == 1 ? LL("Log In As…") : LLf("Log In As… · %@", name(entry))
            let item = ClosureMenuItem(title: title) { run(entry) }
            item.setAccessibilityIdentifier("access.\(entry.id).logInAs")
            menu.addItem(item)
        }
    }

    /// Whether entries of this protocol open in a tab of Leyline's own, so
    /// that Open in New Tab can give them another one. VNC opens in Screen
    /// Sharing.
    nonisolated static func opensInTab(_ p: AccessProtocol) -> Bool {
        switch p {
        case .ssh, .sftp, .telnet, .web, .rdp: true
        case .vnc, .winbox, .mcp: false
        }
    }

    /// Whether entries of this protocol open in this version.
    nonisolated static func opens(_ p: AccessProtocol) -> Bool {
        switch p {
        case .ssh, .sftp, .telnet, .vnc, .web, .rdp: true
        case .winbox, .mcp: false
        }
    }

    /// The host and port of an `rdp` entry, or why it cannot be opened, as
    /// the core says it for SSH entries.
    nonisolated static func rdpAddress(_ entry: AccessDetails) -> RDPAddressOutcome {
        switch entry.route {
        case let .set(value, _): return .refused(.routeNeeded(route: value))
        case let .unknown(level): return .refused(.routeUnknown(level: level))
        case .notSet: break
        }
        let host: String
        switch entry.host {
        case let .set(value, _): host = value
        case .notSet: return .refused(.hostNotSet)
        case let .unknown(level): return .refused(.hostUnknown(level: level))
        }
        guard RDPAddressRule.hostIsValid(host) else { return .refused(.hostInvalid) }
        switch entry.port {
        case .set(0, _): return .refused(.portInvalid)
        case let .set(value, _): return .ready(host: host, port: value)
        case .notSet: return .ready(host: host, port: RDPAddressRule.defaultPort)
        case let .unknown(level): return .refused(.portUnknown(level: level))
        }
    }

    /// Why an entry cannot be opened, in words.
    static func refusalText(_ reason: SshRefusal) -> String {
        switch reason {
        case .noResource: LS("The resource’s file has errors or its id is not unique, so its access entries cannot be read.")
        case .noAccess: LS("The resource has no such access entry.")
        case .wrongProtocol: LS("This kind of access entry does not open in this version.")
        case .hostNotSet: LS("This access entry has no host, and the resource has no address.")
        case let .hostUnknown(level): LSf("The host cannot be read: a level that could set it cannot be read (%@).", Format.level(level))
        case .hostInvalid: LS("The host is not a plain host name or address.")
        case let .portUnknown(level): LSf("The port cannot be read: a level that could set it cannot be read (%@).", Format.level(level))
        case .portInvalid: LS("Port 0 is not a port.")
        case let .routeNeeded(route):
            LSf("This access entry uses the route “%@”. Routes are not available yet, so Leyline does not connect through it.", D(route.name ?? route.id))
        case let .routeUnknown(level): LSf("Whether this access entry needs a route cannot be read: a level that could set it cannot be read (%@). Leyline does not connect.", Format.level(level))
        }
    }

    /// Why a web entry cannot be opened, in words.
    static func refusalText(_ reason: WebRefusal) -> String {
        switch reason {
        case .noResource: refusalText(SshRefusal.noResource)
        case .noAccess: refusalText(SshRefusal.noAccess)
        case .notWeb: LW("This is not a web access entry.")
        case .urlNotSet: LW("This web access entry has no URL.")
        case .urlInvalid: LW("The URL is not one that Leyline opens: it must be http or https, with a plain host name or address, and without a user name or password.")
        case .loopback: LW("The URL points to this computer (such as 127.0.0.1 or localhost). Web tabs never open addresses on this computer, because another program’s local service could answer there.")
        case let .routeNeeded(route): refusalText(SshRefusal.routeNeeded(route: route))
        case let .routeUnknown(level): refusalText(SshRefusal.routeUnknown(level: level))
        }
    }

    static func debugName(_ reason: WebRefusal) -> String {
        switch reason {
        case .noResource: "no-resource"
        case .noAccess: "no-access"
        case .notWeb: "not-web"
        case .urlNotSet: "url-not-set"
        case .urlInvalid: "url-invalid"
        case .loopback: "loopback"
        case .routeNeeded: "route-needed"
        case .routeUnknown: "route-unknown"
        }
    }

    static func debugName(_ reason: SshRefusal) -> String {
        switch reason {
        case .noResource: "no-resource"
        case .noAccess: "no-access"
        case .wrongProtocol: "wrong-protocol"
        case .hostNotSet: "host-not-set"
        case .hostUnknown: "host-unknown"
        case .hostInvalid: "host-invalid"
        case .portUnknown: "port-unknown"
        case .portInvalid: "port-invalid"
        case .routeNeeded: "route-needed"
        case .routeUnknown: "route-unknown"
        }
    }
}

/// The Session menu: every session command is in the menu bar (ADR 0020).
@MainActor
enum SessionMenu {
    static func make() -> NSMenu {
        let menu = NSMenu(title: LS("Session"))
        menu.add(LS("Open Access"), #selector(MainWindowController.openAccessOfSelection(_:)), "\r", [.command])
        menu.add(LS("Open in New Tab"), #selector(MainWindowController.openAccessInNewTab(_:)), "\r", [.command, .option])
        menu.separator()
        menu.add(LS("Reconnect…"), #selector(MainWindowController.reconnectSession(_:)), "r", [.command])
        menu.add(LL("Log In As…"), #selector(MainWindowController.logInAsSession(_:)), "", [])
        menu.add(LW("Fill Here"), #selector(MainWindowController.fillHereInSession(_:)), "", [])
        menu.add(LS("Disconnect"), #selector(MainWindowController.disconnectSession(_:)), "d", [.command, .shift])
        menu.separator()
        // The web tab's page commands, as in a browser.
        menu.add(LW("Back"), #selector(MainWindowController.webBack(_:)), "[", [.command])
        menu.add(LW("Forward"), #selector(MainWindowController.webForward(_:)), "]", [.command])
        menu.add(LW("Stop Loading"), #selector(MainWindowController.webStop(_:)), ".", [.command])
        return menu
    }
}

extension MainWindowController {
    /// The SSH session of the selected tab, if it is one.
    var selectedSession: SSHTabController? { selected?.controller as? SSHTabController }

    /// The web session of the selected tab, if it is one.
    var selectedWeb: WebTabController? { selected?.controller as? WebTabController }

    /// The RDP session of the selected tab, if it is one.
    var selectedRDP: RDPTabController? { selected?.controller as? RDPTabController }

    /// Opens a resource: the entry named, the only one, or a menu.
    func openResource(_ workspace: LoadedWorkspace, _ node: ResourceNode, access: String?, newTab: Bool = false) {
        guard let entries = SessionOpening.entries(workspace, node.file) else {
            refuse(name: D(node.name), text: SessionOpening.refusalText(SshRefusal.noResource), debug: "no-resource")
            return
        }
        if let access {
            openAccess(workspace, file: node.file, accessID: access, newTab: newTab)
            return
        }
        let resourceKey = node.id ?? node.file
        let last = SSHLocal.lastUsedAccess(workspace: workspace.url.path, resource: resourceKey)
        switch AccessChoice.choose(entries: entries.map(\.id), lastUsed: last) {
        case .none:
            refuse(name: D(node.name), text: LS("This resource has no access entries."), debug: "no-access")
        case let .only(id):
            openAccess(workspace, file: node.file, accessID: id, newTab: newTab)
        case let .menu(ids, preselected):
            let menu = NSMenu()
            var chosen: NSMenuItem?
            for entry in entries where ids.contains(entry.id) {
                let item = SessionOpening.menuItem(entry) { [weak self] in
                    self?.openAccess(workspace, file: node.file, accessID: entry.id, newTab: newTab)
                }
                menu.addItem(item)
                if entry.id == preselected { chosen = item }
            }
            DebugBridge.log("access menu entries=\(ids) preselected=\(preselected)")
            // At the sidebar's selected row, with the last used entry under
            // the pointer, so Return opens it and the arrows choose another.
            if let (view, rect) = sidebar.selectedRowAnchor() {
                menu.popUp(positioning: chosen, at: NSPoint(x: rect.minX + 24, y: rect.maxY), in: view)
            } else if let window, let content = window.contentView {
                menu.popUp(positioning: chosen, at: content.convert(window.mouseLocationOutsideOfEventStream, from: nil), in: content)
            }
        }
    }

    /// Opens an access entry: an SSH or web session in a new tab, or a
    /// refusal in words. An entry that already has tabs goes to the one that
    /// was active last, in whichever tab group it is, unless `newTab` asks
    /// for another tab (Open in New Tab). Every tab is its own session: a
    /// new SSH, SFTP or Telnet tab has its own connection, login, attempt
    /// and session record (SSHTabController draws a new connection id from
    /// LoginsHub for each connect); a new web tab shares the resource's
    /// store and logins.
    /// `logInAs`: an SSH or SFTP entry connects with the picker opened on
    /// the person's request (Log In As…).
    func openAccess(_ workspace: LoadedWorkspace, file: String, accessID: String, newTab: Bool = false,
                    logInAs: Bool = false) {
        let content = TabContent.session(workspace: workspace.id, file: file, access: accessID)
        guard let details = workspace.core.resource(file: file) else { return }
        let resourceName = D(details.name)
        let entryProtocol = SessionOpening.entries(workspace, file)?.first(where: { $0.id == accessID })?.protocol
        let isWeb = entryProtocol == .web
        if entryProtocol == .vnc {
            openVNC(workspace, file: file, accessID: accessID, details: details)
            return
        }
        let open = tabs.filter { $0.content == content }
        if case let .goTo(id) = SessionOpenRule.decide(existing: open.map(\.id), newTab: newTab,
                                                       mostRecent: layout.mostRecent(among: open.map(\.id))),
           let existing = open.first(where: { $0.id == id }) {
            select(existing)
            if let session = existing.controller as? SSHTabController, !session.state.isRunning {
                session.connect(logInAs: logInAs && session.canLogInAs)
            }
            if let web = existing.controller as? WebTabController, web.state.isStopped { web.open() }
            if let rdp = existing.controller as? RDPTabController, rdp.canConnect, !rdp.state.isRunning {
                rdp.connect(logInAs: logInAs)
            }
            return
        }
        if entryProtocol == .rdp {
            openRDP(workspace, file: file, accessID: accessID, details: details, logInAs: logInAs)
            return
        }
        if isWeb {
            openWeb(workspace, file: file, accessID: accessID, details: details)
            return
        }
        switch workspace.core.sshTarget(file: file, accessId: accessID) {
        case let .refused(reason):
            refuse(name: resourceName, text: SessionOpening.refusalText(reason), debug: SessionOpening.debugName(reason))
        case let .ready(target):
            SSHLocal.setLastUsedAccess(accessID, workspace: workspace.url.path, resource: target.resourceId)
            let entry = SessionOpening.entries(workspace, file)?.first { $0.id == accessID }
            let accessName = entry.map(SessionOpening.name) ?? D(accessID)
            let controller = SSHTabController(workspace: workspace, file: file, target: target, resourceName: resourceName, accessName: accessName)
            let space = workspace.spaceName(details.spaceFolder)
            let tab = Tab(content: content, title: resourceName, subtitle: "\(workspace.name) › \(space) › \(accessName)",
                          symbol: controller.symbol, controller: controller)
            controller.onStateChange = { [weak self, weak tab, weak controller] in
                guard let self, let tab, let controller else { return }
                tab.symbol = controller.symbol
                self.tabChanged()
            }
            addTab(tab)
            DebugBridge.log("ssh tab opened access=\(accessID)")
            controller.connect(logInAs: logInAs && controller.canLogInAs)
        }
    }

    private func openWeb(_ workspace: LoadedWorkspace, file: String, accessID: String, details: ResourceDetails) {
        let resourceName = D(details.name)
        switch workspace.core.webTarget(file: file, accessId: accessID) {
        case let .refused(reason):
            DebugBridge.log("web refused reason=\(SessionOpening.debugName(reason))")
            refuse(name: resourceName, text: SessionOpening.refusalText(reason), debug: SessionOpening.debugName(reason))
        case let .ready(target):
            SSHLocal.setLastUsedAccess(accessID, workspace: workspace.url.path, resource: target.resourceId)
            let entry = SessionOpening.entries(workspace, file)?.first { $0.id == accessID }
            let accessName = entry.map(SessionOpening.name) ?? D(accessID)
            // A tab of this entry where the person already agreed to open
            // it: a new tab beside it does not ask again.
            let content = TabContent.session(workspace: workspace.id, file: file, access: accessID)
            let consented = tabs.contains { $0.content == content && ($0.controller as? WebTabController)?.consentGiven == true }
            let controller = WebTabController(workspace: workspace, file: file, target: target, resourceName: resourceName,
                                              accessName: accessName, consented: consented)
            let space = workspace.spaceName(details.spaceFolder)
            let tab = Tab(content: content, title: resourceName,
                          subtitle: "\(workspace.name) › \(space) › \(accessName)", symbol: "globe", controller: controller)
            controller.onStateChange = { [weak self, weak tab, weak controller] in
                guard let self, let tab, let controller else { return }
                if tab.symbol != controller.symbol {
                    tab.symbol = controller.symbol
                    self.tabChanged()
                }
            }
            addTab(tab)
            DebugBridge.log("web tab opened access=\(accessID)")
            controller.open()
        }
    }

    /// Opens an RDP entry in a tab. The core has no RDP target call yet, so
    /// the resolved entry is checked here with the SSH tab's rules: no route,
    /// a plain host, a port that is not 0 (3389 when none is set).
    private func openRDP(_ workspace: LoadedWorkspace, file: String, accessID: String, details: ResourceDetails,
                         logInAs: Bool) {
        let resourceName = D(details.name)
        guard let entry = SessionOpening.entries(workspace, file)?.first(where: { $0.id == accessID }) else {
            refuse(name: resourceName, text: SessionOpening.refusalText(SshRefusal.noAccess), debug: "no-access")
            return
        }
        let host: String, port: UInt16
        switch SessionOpening.rdpAddress(entry) {
        case let .refused(reason):
            refuse(name: resourceName, text: SessionOpening.refusalText(reason), debug: SessionOpening.debugName(reason))
            return
        case let .ready(h, p):
            (host, port) = (h, p)
        }
        guard let resourceID = details.fields?.id else {
            refuse(name: resourceName, text: SessionOpening.refusalText(SshRefusal.noResource), debug: "no-resource")
            return
        }
        SSHLocal.setLastUsedAccess(accessID, workspace: workspace.url.path, resource: resourceID)
        let accessName = SessionOpening.name(entry)
        let target = RDPConnection.Target(workspaceDataID: workspace.dataID, resourceID: resourceID, accessID: accessID,
                                          host: host, port: port, expected: entry.identity?.tlsSpki ?? [],
                                          emergency: entry.emergency)
        let logins = RDPVaultLogins(workspace: workspace, file: file, accessID: accessID, host: host, port: port,
                                    resourceName: resourceName, accessName: accessName)
        let connection = RDPConnection(target: target, helperPath: RDPLocal.helperPath, store: RDPLocal.identities,
                                       logins: logins, prompts: nil)
        let controller = RDPTabController(connection: connection, resourceName: resourceName, accessName: accessName)
        logins.window = { [weak controller] in controller?.view.window }
        let space = workspace.spaceName(details.spaceFolder)
        let content = TabContent.session(workspace: workspace.id, file: file, access: accessID)
        let tab = Tab(content: content, title: resourceName, subtitle: "\(workspace.name) › \(space) › \(accessName)",
                      symbol: controller.symbol, controller: controller)
        controller.onStateChange = { [weak self, weak tab, weak controller] in
            guard let self, let tab, let controller else { return }
            if tab.symbol != controller.symbol {
                tab.symbol = controller.symbol
                self.tabChanged()
            }
        }
        addTab(tab)
        DebugBridge.log("rdp tab opened access=\(accessID)")
        controller.connect(logInAs: logInAs)
    }

    /// Opens a VNC entry in macOS Screen Sharing, for a person only, after
    /// saying that it opens outside Leyline. No user name or password goes
    /// into the link: Screen Sharing asks for them.
    private func openVNC(_ workspace: LoadedWorkspace, file: String, accessID: String, details: ResourceDetails) {
        let resourceName = D(details.name)
        switch workspace.core.vncTarget(file: file, accessId: accessID) {
        case let .refused(reason):
            refuse(name: resourceName, text: SessionOpening.refusalText(reason), debug: SessionOpening.debugName(reason))
        case let .ready(target):
            guard let url = VNCLink.url(host: target.host, port: target.port) else {
                refuse(name: resourceName, text: SessionOpening.refusalText(SshRefusal.hostInvalid), debug: "host-invalid")
                return
            }
            SSHLocal.setLastUsedAccess(accessID, workspace: workspace.url.path, resource: target.resourceId)
            let workspaceDataID = workspace.dataID
            Task {
                let alert = NSAlert()
                alert.messageText = LSf("Open %@ in Screen Sharing?", resourceName)
                var text = LSf("VNC opens in macOS Screen Sharing, outside Leyline, at %@. Leyline sends no user name or password: Screen Sharing asks for them. Leyline does not confirm which device answers, and Screen Sharing says whether the connection is encrypted.",
                               D(target.host) + (target.port.map { ":\($0)" } ?? ""))
                if target.emergency { text += "\n\n" + LS("This is emergency access.") }
                alert.informativeText = text
                alert.addButton(withTitle: LS("Open in Screen Sharing"))
                alert.addButton(withTitle: LS("Cancel"))
                guard Alerts.index(await Alerts.run(alert, in: window)) == 0 else {
                    DebugBridge.log("vnc cancelled")
                    return
                }
                let record = SessionRecord(start: Date(), workspaceID: workspaceDataID, resourceID: target.resourceId,
                                           accessID: target.accessId, account: "", method: .external, keyFingerprint: nil,
                                           emergency: target.emergency)
                SSHLocal.sessionLog.started(record)
                SSHLocal.sessionLog.ended(record.id, at: Date(), result: "opened-outside-leyline")
                #if DEBUG
                // The UI loop checks the link without opening Screen Sharing.
                if CommandLine.arguments.contains("--no-external-apps") {
                    DebugBridge.log("vnc open url=\(url.absoluteString)")
                    return
                }
                #endif
                DebugBridge.log("vnc open url=\(url.absoluteString)")
                NSWorkspace.shared.open(url)
            }
        }
    }

    private func refuse(name: String, text: String, debug: String) {
        DebugBridge.log("ssh refused reason=\(debug)")
        let alert = NSAlert()
        alert.messageText = LSf("Leyline cannot open %@", name)
        alert.informativeText = text
        alert.addButton(withTitle: LS("OK"))
        Task { _ = await Alerts.run(alert, in: window) }
    }

    // MARK: Session menu

    @objc func openAccessOfSelection(_ sender: Any?) {
        guard case let .resource(id, file)? = selected?.content,
              let workspace = WorkspaceStore.shared.workspace(id), let node = workspace.resourceNode(file) else { return }
        openResource(workspace, node, access: nil)
    }

    /// Session › Open in New Tab: another tab of the selected session's
    /// entry (SSH, SFTP, Telnet or web), or the selected resource's entry in
    /// a new tab.
    @objc func openAccessInNewTab(_ sender: Any?) {
        if selectedWeb != nil || selectedSession != nil || selectedRDP != nil, case let .session(id, file, access)? = selected?.content,
           let workspace = WorkspaceStore.shared.workspace(id) {
            openAccess(workspace, file: file, accessID: access, newTab: true)
            return
        }
        guard case let .resource(id, file)? = selected?.content,
              let workspace = WorkspaceStore.shared.workspace(id), let node = workspace.resourceNode(file) else { return }
        openResource(workspace, node, access: nil, newTab: true)
    }

    @objc func reconnectSession(_ sender: Any?) {
        if let web = selectedWeb { web.reloadPage(sender) } else if let rdp = selectedRDP { rdp.connect() } else { selectedSession?.connect() }
    }

    /// Session › Log In As…: the selected SSH or SFTP tab connects with the
    /// picker opened on request; a web tab fills the chosen login.
    @objc func logInAsSession(_ sender: Any?) {
        if let web = selectedWeb { web.logInAs(sender) } else if let rdp = selectedRDP { rdp.logInAs(sender) } else { selectedSession?.logInAs(sender) }
    }

    /// Session › Fill Here: the selected web tab fills the field that the
    /// person clicked in (ADR 0004).
    @objc func fillHereInSession(_ sender: Any?) { selectedWeb?.fillHere(sender) }

    @objc func webBack(_ sender: Any?) { selectedWeb?.goBack(sender) }
    @objc func webForward(_ sender: Any?) { selectedWeb?.goForward(sender) }
    @objc func webStop(_ sender: Any?) { selectedWeb?.stopLoading(sender) }
    @objc func disconnectSession(_ sender: Any?) {
        if let rdp = selectedRDP { rdp.disconnect(sender) } else { selectedSession?.disconnect(sender) }
    }

    func validateSessionItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(openAccessOfSelection(_:)):
            if case .resource? = selected?.content { return true }
            return false
        case #selector(openAccessInNewTab(_:)):
            if case .resource? = selected?.content { return true }
            return selectedWeb != nil || selectedSession != nil || selectedRDP != nil
        case #selector(disconnectSession(_:)): return selectedRDP?.state.isRunning ?? selectedSession?.state.isRunning ?? false
        case #selector(logInAsSession(_:)):
            if let web = selectedWeb { return web.filler.canLogInAs }
            if let rdp = selectedRDP { return rdp.canLogInAs }
            return selectedSession?.canLogInAs ?? false
        case #selector(fillHereInSession(_:)): return selectedWeb?.filler.canFillHere ?? false
        case #selector(webBack(_:)): return selectedWeb?.canGoBack ?? false
        case #selector(webForward(_:)): return selectedWeb?.canGoForward ?? false
        case #selector(webStop(_:)): return selectedWeb?.isLoading ?? false
        case #selector(reconnectSession(_:)):
            // ⌘R reloads the page in a web tab, as in a browser.
            if let web = selectedWeb {
                item.title = LW("Reload Page")
                return web.canReload
            }
            item.title = LS("Reconnect…")
            if let rdp = selectedRDP { return rdp.canConnect }
            return selectedSession?.canConnect ?? false
        default: return true
        }
    }
}
