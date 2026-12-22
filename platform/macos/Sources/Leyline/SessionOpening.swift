import AppKit
import LeylineFFI
import LeylineKit

// Opening a resource (ADR 0020, issue #99): a single click only selects it
// and shows its details. Double-click or Return opens the access entry
// opened last for it on this computer (local state), and the first time its
// first entry. A button for each entry at the row's trailing edge, on hover
// and on the selected row, opens that entry, and the context menu's Connect
// With lists every entry for the keyboard and VoiceOver. SSH, SFTP, Telnet,
// RDP and web entries open in a tab, and VNC entries in Screen Sharing, in
// this version.

/// The sidebar's outline, which also opens a row with Return, gives each
/// row its own context menu and knows the row under the pointer.
final class SidebarOutlineView: NSOutlineView {
    /// Return, with whether Option was down (Open in New Tab).
    var onReturn: ((Bool) -> Void)?
    var menuForRow: ((Int) -> NSMenu?)?
    /// The row under the pointer while this window is key, or -1.
    var hoveredRow = -1 {
        didSet { if hoveredRow != oldValue { onHoverChange?() } }
    }
    var onHoverChange: (() -> Void)?
    private var hoverArea: NSTrackingArea?
    /// Set by the Debug bridge, which never moves the pointer: the hovered
    /// row stays until the bridge clears it.
    var hoverPinned = false

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
        updateHover()
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        hoverPinned = false
        hoveredRow = row(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        hoveredRow = -1
    }

    /// Scrolling moves rows under a pointer that stands still.
    override func scrollWheel(with event: NSEvent) {
        super.scrollWheel(with: event)
        updateHover()
    }

    override func reloadData() {
        super.reloadData()
        updateHover()
    }

    /// The row under the pointer, from where it is now.
    func updateHover() {
        if hoverPinned { return }
        guard let window, window.isKeyWindow else {
            hoveredRow = -1
            return
        }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        hoveredRow = visibleRect.contains(point) ? row(at: point) : -1
    }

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

    /// Double-click opens the entry opened last; with Option, in a new tab.
    @objc func openClickedRow() {
        guard let outline = outlineView, let (w, r) = resourceRow(outline.clickedRow) else { return }
        onOpenResource?(w, r, nil, NSApp.currentEvent?.modifierFlags.contains(.option) ?? false)
    }

    func openSelectedRow(newTab: Bool = false) {
        guard let outline = outlineView, let (w, r) = resourceRow(outline.selectedRow) else { return }
        onOpenResource?(w, r, nil, newTab)
    }

    /// The resource row's context menu items: Connect With, a submenu with
    /// one item per access entry (HIG, Context menus: a submenu groups
    /// related items). With Option, an entry that opens in a tab opens in a
    /// new tab (Session › Open in New Tab is the visible way). Then Log In
    /// As… for SSH, SFTP and RDP entries.
    func connectItems(row: Int) -> [NSMenuItem] {
        guard let (w, r) = resourceRow(row), let entries = SessionOpening.entries(w, r.file), !entries.isEmpty else { return [] }
        let submenu = SessionOpening.connectMenu(entries: entries) { [weak self] access, newTab in self?.onOpenResource?(w, r, access, newTab) }
        let connect = NSMenuItem(title: LO("Connect With"), action: nil, keyEquivalent: "")
        connect.submenu = submenu
        connect.setAccessibilityIdentifier("sidebar.connectWith")
        let menu = NSMenu()
        menu.addItem(connect)
        SessionOpening.addLogInAs(to: menu, entries: entries) { [weak self] entry in self?.onLogInAs?(w, r, entry.id) }
        let items = menu.items
        menu.removeAllItems()
        return items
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

    /// An entry's name for people: its label, or its protocol and id, but
    /// not an id that only repeats the protocol ("SSH", not "SSH (ssh)";
    /// issue #89), as the resource's details name it.
    static func name(_ entry: AccessDetails) -> String {
        if let label = entry.label { return D(label) }
        let proto = Format.accessProtocol(entry.protocol)
        if entry.id.lowercased() == FieldPointer.name(of: entry.protocol) { return proto }
        return "\(proto) (\(D(entry.id)))"
    }

    /// Where an entry connects, for its help tag: a web entry's URL, else
    /// its host, with the port when a level sets one.
    static func place(_ entry: AccessDetails) -> String? {
        if entry.protocol == .web { return entry.url.map(D) }
        guard case let .set(host, _) = entry.host else { return nil }
        if case let .set(port, _) = entry.port { return "\(D(host)):\(port)" }
        return D(host)
    }

    /// The entry that a double click or Return opens: the one opened last
    /// for the resource on this computer, else its first that opens. Read
    /// from local state off the main thread; without logins (no workspace
    /// id, a locked or declined keychain) the first.
    static func entryToOpen(_ workspace: LoadedWorkspace, resourceID: String?, entries: [AccessDetails], log: Bool = true) async -> String? {
        var last: String?
        if let resourceID, case let .success(logins) = await LoginsHub.shared.logins(for: workspace) {
            last = await offMain { logins.lastAccess(resource: resourceID) }
        }
        let chosen = AccessChoice.choose(entries: entries.map(\.id), opening: Set(entries.filter { opens($0.protocol) }.map(\.id)),
                                         lastUsed: last)
        if log { DebugBridge.log("open resource access=\(chosen ?? "-") last=\(last ?? "-")") }
        return chosen
    }

    /// Keeps `access` as the entry opened last for the resource, in local
    /// state (ADR 0020: never workspace data). A failed save is logged and
    /// changes nothing else: the next double click opens the entry before.
    static func remember(_ access: String, workspace: LoadedWorkspace, resourceID: String) {
        Task {
            guard case let .success(logins) = await LoginsHub.shared.logins(for: workspace) else { return }
            let saved = await offMain { (try? logins.setLastAccess(resource: resourceID, access: access)) != nil }
            DebugBridge.log("last access remembered access=\(access) saved=\(saved)")
        }
    }

    /// The entries as menu items: Connect With's submenu, and the menu of the
    /// row's one button when the row is too narrow for one button per entry.
    /// With Option, an entry that opens in a tab opens in a new tab.
    static func connectMenu(entries: [AccessDetails], open: @escaping (_ access: String, _ newTab: Bool) -> Void) -> NSMenu {
        let menu = NSMenu()
        for entry in entries {
            menu.addItem(menuItem(entry) { open(entry.id, false) })
            if opensInTab(entry.protocol) {
                let alternate = menuItem(entry) { open(entry.id, true) }
                alternate.title = LSf("%@ in New Tab", alternate.title)
                alternate.keyEquivalentModifierMask = .option
                alternate.isAlternate = true
                alternate.setAccessibilityIdentifier("access.\(entry.id).newTab")
                menu.addItem(alternate)
            }
        }
        return menu
    }

    /// Hands a link to the system (Screen Sharing). A test replaces it.
    nonisolated(unsafe) static var openExternal: (URL) -> Void = { NSWorkspace.shared.open($0) }

    /// Whether a tab's session is up now: SSH, SFTP or Telnet logged in, a
    /// page shown, an RDP session connected.
    static func isConnected(_ controller: NSViewController?) -> Bool {
        switch controller {
        case let ssh as SSHTabController: ssh.state == .connected
        case let web as WebTabController: web.state == .loaded
        case let rdp as RDPTabController: rdp.state == .connected
        default: false
        }
    }

    /// What a session tab's mark says now.
    static func link(_ controller: NSViewController?) -> TabLink {
        switch controller {
        case let ssh as SSHTabController: link(ssh.state, kind: ssh.kind)
        case let web as WebTabController: link(web.state, notStarted: web.notStarted)
        case let rdp as RDPTabController: link(rdp.state)
        default: .none
        }
    }

    /// A failure is what the status line shows in red.
    static func link(_ state: SSHState, kind: TerminalKind) -> TabLink {
        switch state {
        case .connected: .connected
        case .checkingHostKey, .choosingLogin, .connecting: .connecting
        case .idle: .notConnected
        case let .ended(outcome): SSHTabController.describe(outcome, kind: kind).2 == .systemRed ? .failed : .notConnected
        case .stopped, .unreachable: .failed
        }
    }

    static func link(_ state: RDPState) -> TabLink {
        switch state {
        case .connected: .connected
        case .checkingIdentity, .choosingLogin, .connecting: .connecting
        case .idle, .connectionLost, .reconnecting: .notConnected
        case let .ended(outcome): RDPTabController.describe(outcome).2 == .systemRed ? .failed : .notConnected
        case .stopped: .failed
        }
    }

    /// `notStarted`: a tab restored at launch, which loads nothing until
    /// Connect.
    static func link(_ state: WebState, notStarted: Bool) -> TabLink {
        switch state {
        case .loaded: .connected
        case .preparing, .loading: notStarted ? .notConnected : .connecting
        case .waitingForConsent: .notConnected
        case .stopped: .failed
        }
    }

    /// Keeps an entry as the one opened last, when its tab connects and not
    /// before: a refused or unreachable attempt must not become the entry
    /// that the next double click repeats. The tab's state changes report
    /// here, and each change into connected saves, so a tab that connects
    /// again after another entry was used is the last one again.
    @MainActor
    final class RememberOnConnect {
        private let access: String
        private let workspace: LoadedWorkspace
        private let resourceID: String
        private var wasConnected = false

        init(access: String, workspace: LoadedWorkspace, resourceID: String) {
            self.access = access
            self.workspace = workspace
            self.resourceID = resourceID
        }

        func stateChanged(connected: Bool) {
            defer { wasConnected = connected }
            guard connected, !wasConnected else { return }
            LastConnected.shared.record(workspace.dataID, resource: resourceID)
            SessionOpening.remember(access, workspace: workspace, resourceID: resourceID)
        }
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

    /// Log In As… for the SSH, SFTP and RDP entries, after Connect With: the
    /// picker on request, the way to choose an emergency login (ADR 0004).
    /// One entry gives one item; more give one submenu, as Connect With does
    /// (HIG, Context menus: a submenu groups related items), with one item
    /// for each entry.
    static func addLogInAs(to menu: NSMenu, entries: [AccessDetails], run: @escaping (AccessDetails) -> Void) {
        let usable = entries.filter { $0.protocol == .ssh || $0.protocol == .sftp || $0.protocol == .rdp }
        guard !usable.isEmpty else { return }
        menu.addItem(.separator())
        if usable.count == 1, let entry = usable.first {
            let item = ClosureMenuItem(title: LL("Log In As…")) { run(entry) }
            item.setAccessibilityIdentifier("access.\(entry.id).logInAs")
            menu.addItem(item)
            return
        }
        let submenu = NSMenu()
        for entry in usable {
            let item = ClosureMenuItem(title: name(entry)) { run(entry) }
            item.image = NSImage(systemSymbolName: Format.protocolSymbol(entry.protocol), accessibilityDescription: Format.accessProtocol(entry.protocol))
            item.setAccessibilityIdentifier("access.\(entry.id).logInAs")
            submenu.addItem(item)
        }
        let parent = NSMenuItem(title: LL("Log In As…"), action: nil, keyEquivalent: "")
        parent.submenu = submenu
        parent.setAccessibilityIdentifier("sidebar.logInAs")
        menu.addItem(parent)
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
            // The core lets a direct route through (issue #78); any other
            // route, or one it cannot read, lands here.
            if let problem = route.problem {
                LSf("This access entry uses the route “%@”, which cannot be read (%@). Leyline does not connect.", D(route.name ?? route.id), Format.unresolved(problem))
            } else {
                LSf("This access entry uses the route “%@”. Leyline does not check routes yet, so it connects only through a route of type direct or without a route. Choose one of these for the entry, its location or its space.", D(route.name ?? route.id))
            }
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

    /// Opens a resource: the entry named, or the one opened last on this
    /// computer, else its first (issue #99: no menu in between).
    func openResource(_ workspace: LoadedWorkspace, _ node: ResourceNode, access: String?, newTab: Bool = false) {
        guard let entries = SessionOpening.entries(workspace, node.file) else {
            refuse(name: D(node.name), text: SessionOpening.refusalText(SshRefusal.noResource), debug: "no-resource")
            return
        }
        if let access {
            openAccess(workspace, file: node.file, accessID: access, newTab: newTab)
            return
        }
        guard !entries.isEmpty else {
            refuse(name: D(node.name), text: LS("This resource has no access entries."), debug: "no-access")
            return
        }
        Task {
            guard let id = await SessionOpening.entryToOpen(workspace, resourceID: node.id, entries: entries) else { return }
            openAccess(workspace, file: node.file, accessID: id, newTab: newTab)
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
    /// `connect: false` opens the tab without connecting, as a tab restored at
    /// launch is (ADR 0033, section 2).
    func openAccess(_ workspace: LoadedWorkspace, file: String, accessID: String, newTab: Bool = false,
                    logInAs: Bool = false, connect: Bool = true) {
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
            // Going back to a tab that is connected is choosing its entry
            // too. One that never connected is remembered when it does.
            if SessionOpening.isConnected(existing.controller), let resourceID = workspace.resourceNode(file)?.id {
                SessionOpening.remember(accessID, workspace: workspace, resourceID: resourceID)
            }
            if let session = existing.controller as? SSHTabController, !session.state.isRunning {
                // A person who asks for Log In As… gets the picker, also
                // after a network failure, once the host answers.
                session.connect(logInAs: logInAs && session.kind != .telnet)
            }
            if let web = existing.controller as? WebTabController, web.notStarted || web.state.isStopped { web.open() }
            if let rdp = existing.controller as? RDPTabController, rdp.canConnect, !rdp.state.isRunning {
                rdp.connect(logInAs: logInAs)
            }
            return
        }
        if entryProtocol == .rdp {
            openRDP(workspace, file: file, accessID: accessID, details: details, logInAs: logInAs, connect: connect)
            return
        }
        if isWeb {
            openWeb(workspace, file: file, accessID: accessID, details: details, connect: connect)
            return
        }
        switch workspace.core.sshTarget(file: file, accessId: accessID) {
        case let .refused(reason):
            // A tab restored at launch that cannot open is left out, with
            // no alert before the person has done anything.
            if connect { refuse(name: resourceName, text: SessionOpening.refusalText(reason), debug: SessionOpening.debugName(reason)) }
        case let .ready(target):
            let entry = SessionOpening.entries(workspace, file)?.first { $0.id == accessID }
            let accessName = entry.map(SessionOpening.name) ?? D(accessID)
            let memory = SessionOpening.RememberOnConnect(access: accessID, workspace: workspace, resourceID: target.resourceId)
            let controller = SSHTabController(workspace: workspace, file: file, target: target, resourceName: resourceName, accessName: accessName)
            let space = workspace.spaceName(details.spaceFolder)
            let tab = Tab(content: content, title: resourceName, subtitle: "\(workspace.name) › \(space) › \(accessName)", place: space,
                          symbol: controller.symbol, controller: controller)
            controller.onStateChange = { [weak self, weak tab, weak controller] in
                guard let self, let tab, let controller else { return }
                tab.symbol = controller.symbol
                memory.stateChanged(connected: controller.state == .connected)
                self.tabChanged()
            }
            addTab(tab)
            DebugBridge.log("ssh tab opened access=\(accessID)")
            wireOverlay(controller.overlay.model, workspace: workspace, file: file, details: details)
            if connect { controller.connect(logInAs: logInAs && controller.canLogInAs) }
        }
    }

    /// Gives a session tab's overlay the notes that name its resource and a
    /// way to open them.
    func wireOverlay(_ model: SessionOverlayModel, workspace: LoadedWorkspace, file: String, details: ResourceDetails) {
        model.notes = NoteMention.naming(id: workspace.resourceNode(file)?.id, in: workspace.core)
        let id = workspace.id
        model.openNote = { [weak self] path in self?.show(.document(workspace: id, path: path)) }
    }

    private func openWeb(_ workspace: LoadedWorkspace, file: String, accessID: String, details: ResourceDetails, connect: Bool = true) {
        let resourceName = D(details.name)
        switch workspace.core.webTarget(file: file, accessId: accessID) {
        case let .refused(reason):
            DebugBridge.log("web refused reason=\(SessionOpening.debugName(reason))")
            if connect { refuse(name: resourceName, text: SessionOpening.refusalText(reason), debug: SessionOpening.debugName(reason)) }
        case let .ready(target):
            let entry = SessionOpening.entries(workspace, file)?.first { $0.id == accessID }
            let accessName = entry.map(SessionOpening.name) ?? D(accessID)
            let memory = SessionOpening.RememberOnConnect(access: accessID, workspace: workspace, resourceID: target.resourceId)
            // A tab of this entry where the person already agreed to open
            // it: a new tab beside it does not ask again.
            let content = TabContent.session(workspace: workspace.id, file: file, access: accessID)
            let consented = tabs.contains { $0.content == content && ($0.controller as? WebTabController)?.consentGiven == true }
            let controller = WebTabController(workspace: workspace, file: file, target: target, resourceName: resourceName,
                                              accessName: accessName, consented: consented)
            let space = workspace.spaceName(details.spaceFolder)
            let tab = Tab(content: content, title: resourceName,
                          subtitle: "\(workspace.name) › \(space) › \(accessName)", place: space, symbol: "globe", controller: controller)
            controller.onStateChange = { [weak self, weak tab, weak controller] in
                guard let self, let tab, let controller else { return }
                memory.stateChanged(connected: controller.state == .loaded)
                if tab.symbol != controller.symbol || tab.link != SessionOpening.link(controller) {
                    tab.symbol = controller.symbol
                    self.tabChanged()
                }
            }
            addTab(tab)
            DebugBridge.log("web tab opened access=\(accessID)")
            wireOverlay(controller.overlay.model, workspace: workspace, file: file, details: details)
            if connect { controller.open() } else { controller.restored() }
        }
    }

    /// Opens an RDP entry in a tab, with the core's target (`rdpTarget`): no
    /// route, a plain host, a port that is not 0 (3389 when none is set), and
    /// the expected keys.
    private func openRDP(_ workspace: LoadedWorkspace, file: String, accessID: String, details: ResourceDetails,
                         logInAs: Bool, connect: Bool = true) {
        let resourceName = D(details.name)
        guard let entry = SessionOpening.entries(workspace, file)?.first(where: { $0.id == accessID }) else {
            refuse(name: resourceName, text: SessionOpening.refusalText(SshRefusal.noAccess), debug: "no-access")
            return
        }
        let rdp: RdpTarget
        switch workspace.core.rdpTarget(file: file, accessId: accessID) {
        case let .refused(reason):
            if connect { refuse(name: resourceName, text: SessionOpening.refusalText(reason), debug: SessionOpening.debugName(reason)) }
            return
        case let .ready(target):
            rdp = target
        }
        let (host, port, resourceID) = (rdp.host, rdp.port, rdp.resourceId)
        let memory = SessionOpening.RememberOnConnect(access: accessID, workspace: workspace, resourceID: resourceID)
        let accessName = SessionOpening.name(entry)
        let target = RDPConnection.Target(workspaceDataID: workspace.dataID, resourceID: resourceID, accessID: accessID,
                                          host: host, port: port, expected: rdp.expectedKeys,
                                          emergency: rdp.emergency)
        let logins = RDPVaultLogins(workspace: workspace, file: file, accessID: accessID, host: host, port: port,
                                    resourceName: resourceName, accessName: accessName)
        let connection = RDPConnection(target: target, helperPath: RDPLocal.helperPath, store: RDPLocal.identities,
                                       logins: logins, prompts: nil)
        let controller = RDPTabController(connection: connection, resourceName: resourceName, accessName: accessName)
        logins.window = { [weak controller] in controller?.view.window }
        let space = workspace.spaceName(details.spaceFolder)
        let content = TabContent.session(workspace: workspace.id, file: file, access: accessID)
        let tab = Tab(content: content, title: resourceName, subtitle: "\(workspace.name) › \(space) › \(accessName)", place: space,
                      symbol: controller.symbol, controller: controller)
        controller.onStateChange = { [weak self, weak tab, weak controller] in
            guard let self, let tab, let controller else { return }
            memory.stateChanged(connected: controller.state == .connected)
            if tab.symbol != controller.symbol || tab.link != SessionOpening.link(controller) {
                tab.symbol = controller.symbol
                self.tabChanged()
            }
        }
        addTab(tab)
        DebugBridge.log("rdp tab opened access=\(accessID)")
        wireOverlay(controller.overlay.model, workspace: workspace, file: file, details: details)
        if connect { controller.connect(logInAs: logInAs) }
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
            ReachabilityCenter.shared.personConnects(to: target.host)
            guard let url = VNCLink.url(host: target.host, port: target.port) else {
                refuse(name: resourceName, text: SessionOpening.refusalText(SshRefusal.hostInvalid), debug: "host-invalid")
                return
            }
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
                // Leyline cannot see whether Screen Sharing connects: the
                // person's yes, and the link handed over, is the last it knows.
                LastConnected.shared.record(workspace.dataID, resource: target.resourceId)
                SessionOpening.remember(accessID, workspace: workspace, resourceID: target.resourceId)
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
                SessionOpening.openExternal(url)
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
