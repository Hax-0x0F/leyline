import AppKit
import IOSurface
import LeylineFFI
import LeylineKit
import LeylineRDP

/// One RDP session in a tab: the connection bar, which always says the state
/// in words and what is shared, and the remote desktop. The logic is in
/// `RDPConnection`; this draws it and asks the person.
///
/// HIG applied (local copy, release 2026-09-27): *Alerts* (Cancel is the
/// default on the trust question, a stop offers only OK, the reconnect
/// prompt names its action), *Toggles* (checkboxes for the two switches, off
/// by default, labelled with what they share), *Layout* (the desktop follows
/// the window; the bar wraps instead of cutting text).
@MainActor
final class RDPTabController: NSViewController, RDPPrompts {
    let resourceName: String
    let accessName: String
    let connection: RDPConnection
    /// Called when the state changes, so the tab's symbol can follow.
    var onStateChange: (() -> Void)?

    private(set) lazy var bar = ConnectionBar(buttons: [disconnectButton, logInAsButton, actionButton])
    private(set) var desktopView: RDPSessionView!
    private let clipboardSwitch = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let folderSwitch = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    /// What is shared, in the system font, and the switches under it: a
    /// strip of its own, so the bar's state keeps its room.
    private let sharingLabel = NSTextField(wrappingLabelWithString: "")
    private let sharingStrip = NSStackView()
    private let stopSharingButton = NSButton(title: "", target: nil, action: nil)
    private let actionButton = NSButton(title: "", target: nil, action: nil)
    private let logInAsButton = NSButton(title: "", target: nil, action: nil)
    private let disconnectButton = NSButton(title: "", target: nil, action: nil)
    private var surfaces: [IOSurface] = []
    private var pendingFrame: Int?
    private var resizeTask: Task<Void, Never>?
    private var clipboardTimer: Timer?
    private var pasteboardCount = RDPLocal.pasteboard.changeCount
    /// The reconnect prompt while it is open.
    private var reconnectPrompt: NSAlert?
    /// What the tab shows while no session is on screen, and while it
    /// connects (ADR 0033, section 2).
    let overlay = SessionOverlayHost()
    private let clock = SessionClock()

    init(connection: RDPConnection, resourceName: String, accessName: String) {
        self.connection = connection
        self.resourceName = resourceName
        self.accessName = accessName
        super.init(nibName: nil, bundle: nil)
        connection.prompts = self
        connection.onStateChange = { [weak self] in self?.stateChanged() }
        connection.onSurfaces = { [weak self] list in self?.show(surfaces: list) }
        connection.onFrame = { [weak self] index in self?.show(frame: index) }
        connection.onRemoteClipboard = { [weak self] kinds in self?.remoteClipboard(kinds) }
        connection.onClipboardData = { [weak self] kind, data in self?.clipboardData(kind, data) }
        connection.onEvent = { DebugBridge.log("rdp event \($0)") }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    var state: RDPState { connection.state }

    // MARK: View

    override func loadView() {
        let root = NSView()
        desktopView = RDPSessionView()
        desktopView.translatesAutoresizingMaskIntoConstraints = false
        desktopView.setAccessibilityLabel(LRf("Remote desktop, %@", resourceName))
        desktopView.setAccessibilityIdentifier("rdp.desktop")
        desktopView.input = { [weak self] input in self?.connection.send(input) }
        desktopView.onResize = { [weak self] in self?.desktopResized() }

        clipboardSwitch.title = LR("Share clipboard")
        clipboardSwitch.target = self
        clipboardSwitch.action = #selector(toggleClipboard(_:))
        clipboardSwitch.setAccessibilityIdentifier("rdp.shareClipboard")
        folderSwitch.title = LR("Share a folder…")
        folderSwitch.target = self
        folderSwitch.action = #selector(toggleFolder(_:))
        folderSwitch.setAccessibilityIdentifier("rdp.shareFolder")
        stopSharingButton.title = LR("Stop Sharing")
        stopSharingButton.target = self
        stopSharingButton.action = #selector(stopSharing(_:))
        stopSharingButton.setAccessibilityIdentifier("rdp.stopSharing")
        actionButton.target = self
        actionButton.action = #selector(connectAgain(_:))
        actionButton.setAccessibilityIdentifier("rdp.connect")
        logInAsButton.title = LL("Log In As…")
        logInAsButton.target = self
        logInAsButton.action = #selector(logInAs(_:))
        logInAsButton.setAccessibilityIdentifier("rdp.logInAs")
        disconnectButton.title = LS("Disconnect")
        disconnectButton.target = self
        disconnectButton.action = #selector(disconnect(_:))
        disconnectButton.setAccessibilityIdentifier("rdp.disconnect")
        for button in [clipboardSwitch, folderSwitch, stopSharingButton, actionButton, logInAsButton, disconnectButton] {
            button.controlSize = .small
            if button !== clipboardSwitch && button !== folderSwitch { button.bezelStyle = .push }
        }
        // Connect is the action a person most likely takes (HIG, Buttons).
        ContentBar.makePrimary(actionButton)
        sharingLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        sharingLabel.textColor = .secondaryLabelColor
        sharingLabel.isSelectable = true
        sharingLabel.drawsBackground = false
        sharingLabel.lineBreakMode = .byWordWrapping
        sharingLabel.setAccessibilityIdentifier("rdp.sharing")
        let controls = NSStackView(views: [clipboardSwitch, folderSwitch, stopSharingButton])
        controls.orientation = .horizontal
        controls.spacing = 12
        sharingStrip.orientation = .vertical
        sharingStrip.alignment = .leading
        sharingStrip.spacing = 4
        sharingStrip.edgeInsets = NSEdgeInsets(top: 6, left: ConnectionBar.insets.left, bottom: 6, right: ConnectionBar.insets.right)
        sharingStrip.setViews([sharingLabel, controls], in: .top)
        sharingStrip.translatesAutoresizingMaskIntoConstraints = false
        sharingLabel.widthAnchor.constraint(equalTo: sharingStrip.widthAnchor,
                                            constant: -(ConnectionBar.insets.left + ConnectionBar.insets.right)).isActive = true
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.setAccessibilityElement(true)
        bar.setAccessibilityRole(.group)
        bar.setAccessibilityLabel(LS("Connection"))
        bar.setAccessibilityIdentifier("rdp.bar")
        bar.stateLabel.setAccessibilityIdentifier("rdp.state")
        bar.targetLabel.setAccessibilityIdentifier("rdp.target")
        let line = NSBox()
        line.boxType = .separator
        line.translatesAutoresizingMaskIntoConstraints = false
        // The sharing line is under the desktop, not between the bar and
        // it: the bar above is then as high as the SSH tab's (issue #89).
        let sharingLine = NSBox()
        sharingLine.boxType = .separator
        sharingLine.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(bar)
        root.addSubview(line)
        root.addSubview(desktopView)
        root.addSubview(sharingLine)
        root.addSubview(sharingStrip)
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: root.topAnchor),
            bar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            line.topAnchor.constraint(equalTo: bar.bottomAnchor),
            line.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            desktopView.topAnchor.constraint(equalTo: line.bottomAnchor),
            desktopView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            desktopView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            desktopView.bottomAnchor.constraint(equalTo: sharingLine.topAnchor),
            sharingLine.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            sharingLine.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            sharingLine.bottomAnchor.constraint(equalTo: sharingStrip.topAnchor),
            sharingStrip.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            sharingStrip.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            sharingStrip.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            desktopView.heightAnchor.constraint(greaterThanOrEqualToConstant: 120),
        ])
        overlay.install(in: root, over: desktopView)
        overlay.model.logInAs = { [weak self] in self?.logInAs(nil) }
        overlay.model.connect = { [weak self] in self?.connect() }
        overlay.model.cancel = { [weak self] in self?.connection.disconnect() }
        overlay.model.close = { [weak self] in
            guard let self else { return }
            NSApp.sendAction(#selector(MainWindowController.closeTab(_:)), to: nil, from: self)
        }
        view = root
        stateChanged()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        // A wrapping label's height follows its width: tell it the width.
        let width = view.bounds.width - ConnectionBar.insets.left - ConnectionBar.insets.right
        if abs(sharingLabel.preferredMaxLayoutWidth - width) > 0.5 {
            sharingLabel.preferredMaxLayoutWidth = width
            sharingLabel.invalidateIntrinsicContentSize()
        }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        if state == .connected { view.window?.makeFirstResponder(desktopView) }
    }

    /// The symbol for the tab.
    var symbol: String {
        if case .stopped(_, true) = state { return "exclamationmark.octagon" }
        return Format.protocolSymbol(.rdp)
    }

    /// The overlay for a tab with no session on screen, and the step and
    /// Cancel while it connects.
    private func updateOverlay(_ text: String) {
        let model = overlay.model
        model.name = resourceName
        model.address = barTarget.components(separatedBy: "\n").first ?? ""
        switch state {
        case .checkingIdentity, .choosingLogin, .connecting:
            model.phase = .connecting
            model.step = text
        case .connected, .connectionLost, .reconnecting:
            model.phase = .hidden
        case .idle:
            model.phase = .notConnected
            model.message = nil
            model.connectTitle = L("Connect")
        case .ended, .stopped:
            model.phase = .notConnected
            model.message = text
            if case .ended(.loginRefused) = state { model.connectTitle = LS("Log In Again…") } else { model.connectTitle = L("Reconnect") }
        }
        model.canConnect = connection.canConnect
        // After a refusal, Log In Again… opens the picker already.
        if case .ended(.loginRefused) = state { model.canLogInAs = false } else { model.canLogInAs = connection.canConnect }
        overlay.update()
    }

    /// The status line. While the overlay stands over a session that is not
    /// connected, it says the state only: the overlay has the error and the
    /// buttons (ADR 0033, section 3).
    private func updateLine(_ text: String) {
        if overlay.model.phase == .hidden {
            bar.set(state: text, target: barTarget)
            styleTarget()
            return
        }
        for button in [actionButton, logInAsButton, disconnectButton] { button.isHidden = true }
        let word = switch state {
        case .checkingIdentity, .choosingLogin, .connecting: LS("Connecting…")
        default: LS("Not connected")
        }
        bar.set(state: word, target: "")
    }

    private func stateChanged() {
        guard isViewLoaded else { return }
        let (text, symbolName, tint) = Self.describe(state)
        bar.icon.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)
        bar.icon.contentTintColor = tint
        disconnectButton.isHidden = !state.isRunning
        actionButton.title = switch state {
        case .idle: LS("Connect…")
        case .ended(.loginRefused): LS("Log In Again…")
        default: LS("Reconnect…")
        }
        actionButton.isHidden = !connection.canConnect
        logInAsButton.isHidden = !connection.canConnect
        // The switches choose what the next connection shares, so they are
        // only there while no session runs; during one the line says what is
        // shared, and Stop Sharing ends it (HIG, Layout: show a control only
        // where it does something).
        let running = state.isRunning
        let shown = running ? connection.sharedNow : connection.sharing
        clipboardSwitch.state = shown.clipboard ? .on : .off
        folderSwitch.state = shown.folder != nil ? .on : .off
        clipboardSwitch.isHidden = running
        folderSwitch.isHidden = running
        stopSharingButton.isHidden = !(running && connection.sharedNow.isOn)
        sharingLabel.stringValue = sharingText
        sharingLabel.setAccessibilityValue(sharingText)
        updateOverlay(text)
        clock.update(connected: state == .connected) { [weak self] in self?.updateLine(text) }
        updateLine(text)
        desktopView.acceptsInput = state == .connected
        desktopView.dimmed = state != .connected
        view.setAccessibilityLabel(text)
        updateClipboardTimer()
        if state == .connected, view.window?.firstResponder !== desktopView, view.window?.isKeyWindow == true {
            view.window?.makeFirstResponder(desktopView)
        }
        onStateChange?()
        DebugBridge.log("rdp state \(connection.debugState)")
    }

    /// The line after the state: the time connected, the address, the route
    /// and the encryption. Only the address (`barAddress`) is monospaced.
    var barTarget: String {
        SessionLine.text(connectedAt: clock.connectedAt, address: barAddress, encryption: LS("Encrypted (TLS)"))
    }
    /// Only the address is in monospace; the access entry after it is prose in
    /// the system font (HIG, Typography). The label belongs to the shared bar,
    /// so the styling is applied here, after `set`.
    private func styleTarget() {
        let label = bar.targetLabel
        let text = NSMutableAttributedString(string: label.stringValue, attributes: [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize), .foregroundColor: NSColor.secondaryLabelColor,
        ])
        let address = (label.stringValue as NSString).range(of: barAddress)
        if address.location != NSNotFound {
            text.addAttribute(.font, value: NSFont.monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular),
                              range: address)
        }
        label.attributedStringValue = text
        bar.invalidateLayoutForContent()
    }

    var barAddress: String { (connection.user.map { D($0) + "@" } ?? "") + connection.addressText }

    var sharingText: String {
        let shown = state.isRunning ? connection.sharedNow : connection.sharing
        let folder = shown.folder.map { D(($0 as NSString).lastPathComponent) }
        // One wording for what is shared and what will be: the switches say
        // which one it is. The folder's name is quoted, as it can be any word.
        switch (shown.clipboard, folder) {
        case (false, nil): return LR("Sharing with the server: nothing")
        case (true, nil): return LR("Sharing with the server: the clipboard")
        case let (false, f?): return LRf("Sharing with the server: the folder “%@”", f)
        case let (true, f?): return LRf("Sharing with the server: the clipboard and the folder “%@”", f)
        }
    }

    static func describe(_ state: RDPState) -> (String, String, NSColor) {
        switch state {
        case .idle: (LS("Not connected"), "circle", .secondaryLabelColor)
        case .checkingIdentity: (LR("Checking the server’s identity…"), "hourglass", .secondaryLabelColor)
        case .choosingLogin: (LL("Choosing the login…"), "hourglass", .secondaryLabelColor)
        case .connecting: (LR("Connecting… Leyline tries this one login once."), "hourglass", .secondaryLabelColor)
        case .connected: (LS("Connected"), "circle.fill", .systemGreen)
        case .connectionLost: (LR("The connection was lost"), "exclamationmark.triangle.fill", .systemOrange)
        case let .reconnecting(attempt, of): (LRf("Reconnecting (attempt %lld of %lld)…", Int64(attempt), Int64(of)), "arrow.clockwise",
                                              .systemOrange)
        case let .ended(outcome): describe(outcome)
        case let .stopped(reason, hard): (reason, hard ? "xmark.octagon.fill" : SSHTabController.failedSymbol, .systemRed)
        }
    }

    static func describe(_ outcome: RDPTabOutcome) -> (String, String, NSColor) {
        switch outcome {
        case .disconnected: (LS("Disconnected"), "circle", .secondaryLabelColor)
        case .endedByServer: (LR("The server ended the session"), "circle", .secondaryLabelColor)
        case let .loginRefused(reason): (loginRefusedText(reason), "xmark.circle.fill", .systemRed)
        // A connection that failed shows what the SSH tab shows: a red
        // xmark.circle.fill (issue #89; HIG, Color: one meaning for a colour).
        case .unreachable: (LR("The connection could not be made. Check that the computer is on and that the network or VPN to it works, then reconnect."),
                            SSHTabController.failedSymbol, .systemRed)
        case .lost: (LR("The connection was lost, and Leyline did not reconnect."), SSHTabController.failedSymbol, .systemRed)
        case .helperFailed: (LR("The RDP session stopped unexpectedly"), SSHTabController.failedSymbol, .systemRed)
        case let .noPassword(text): (text, SSHTabController.failedSymbol, .systemRed)
        // One short line, as for a changed identity; the sheet has the rest.
        case let .elsewhere(address): (LRf("Stopped: the server tried to move the session to %@", address),
                                       "xmark.octagon.fill", .systemRed)
        case .other: (LR("The connection ended"), "circle", .secondaryLabelColor)
        }
    }

    static func loginRefusedText(_ reason: RDPOutcome) -> String {
        switch reason {
        case .accountLocked: LR("The server refused the login: the account is locked. Leyline stopped after one attempt.")
        case .accountDisabled: LR("The server refused the login: the account is disabled. Leyline stopped after one attempt.")
        case .accountExpired: LR("The server refused the login: the account has expired. Leyline stopped after one attempt.")
        case .accountRestricted: LR("The server refused the login: the account may not log in now or from here. Leyline stopped after one attempt.")
        case .passwordExpired, .passwordMustChange:
            LR("The server refused the login: the password must be changed first. Leyline stopped after one attempt.")
        case .ntlmBlocked: LR("The server refused the login method: it does not accept NTLM. Leyline stopped after one attempt.")
        default: LS("The server rejected the login. Leyline stopped after one attempt and will not try again by itself.")
        }
    }

    // MARK: Connecting

    /// Names this tab in the Debug bridge's list of open alerts.
    var alertOwner: String { "\(resourceName) / \(accessName)" }

    var canConnect: Bool { connection.canConnect }
    var canLogInAs: Bool { connection.canConnect }

    func connect(logInAs: Bool = false) {
        guard connection.canConnect else { return }
        ReachabilityCenter.shared.personConnects(to: connection.target.host)
        connection.desktop = currentDesktopSize()
        surfaces = []
        desktopView.show(nil)
        _ = Alerts.task(owner: alertOwner) { [self] in
            await connection.connect(logInAs: logInAs)
        }
    }

    @objc func connectAgain(_ sender: Any?) { connect() }
    @objc func logInAs(_ sender: Any?) { connect(logInAs: true) }
    @objc func disconnect(_ sender: Any?) { connection.disconnect() }
    @objc func stopSharing(_ sender: Any?) { connection.stopSharing() }

    @objc func toggleClipboard(_ sender: Any?) {
        connection.sharing.clipboard = clipboardSwitch.state == .on
    }

    /// On: the person chooses the folder in an open panel. Off: none.
    @objc func toggleFolder(_ sender: Any?) {
        guard folderSwitch.state == .on else {
            connection.sharing.folder = nil
            return
        }
        folderSwitch.state = .off
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = LR("Share")
        panel.message = LR("Choose the folder that the server may read and change for the next connection.")
        guard let window = view.window else { return }
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            self.connection.sharing.folder = url.path
        }
    }

    /// Before the tab closes: asks while a session runs.
    func mayClose() async -> Bool {
        guard state.isRunning else { return true }
        return await SSHTabController.confirmEnding([self], reason: .tab, window: view.window)
    }

    /// The tab is gone: the session ends, and a connection still checking
    /// the identity or choosing the login stops. The session removes its
    /// own folder and drops the password when its helper has ended.
    func tabClosed() {
        clipboardTimer?.invalidate()
        connection.close()
    }

    /// The app quits now and cannot wait: the helpers end, killed if they
    /// do not, and their folders are gone when this returns.
    func quitting() {
        clipboardTimer?.invalidate()
        connection.quitting()
    }

    // MARK: The desktop

    private func currentDesktopSize() -> RDPDesktopSize {
        let size = desktopView.bounds.size
        let scale = view.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        guard size.width > 0, size.height > 0 else { return connection.desktop }
        return RDPDesktopSize.fit(points: size.width, size.height, backingScale: scale)
    }

    /// The desktop follows the tab's size, after the window stops changing.
    private func desktopResized() {
        resizeTask?.cancel()
        resizeTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard let self, !Task.isCancelled else { return }
            let size = self.currentDesktopSize()
            if self.state.isRunning { self.connection.resize(size) } else { self.connection.desktop = size }
        }
    }

    private func show(surfaces list: [IOSurface]) {
        surfaces = list
        if let index = pendingFrame {
            pendingFrame = nil
            show(frame: index)
        }
    }

    private func show(frame index: Int) {
        guard index < surfaces.count else {
            // A frame can name a surface just before the surfaces arrive.
            pendingFrame = index
            return
        }
        desktopView.show(surfaces[index])
    }

    // MARK: The clipboard

    /// While the clipboard is shared and the session runs, a change on the
    /// Mac's clipboard is offered to the server.
    private func updateClipboardTimer() {
        let wanted = state == .connected && connection.sharedNow.clipboard
        if wanted, clipboardTimer == nil {
            pasteboardCount = RDPLocal.pasteboard.changeCount
            connection.clipboardChanged()
            clipboardTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let count = RDPLocal.pasteboard.changeCount
                    if count != self.pasteboardCount {
                        self.pasteboardCount = count
                        self.connection.clipboardChanged()
                    }
                }
            }
        } else if !wanted {
            clipboardTimer?.invalidate()
            clipboardTimer = nil
        }
    }

    /// The server's clipboard changed: text, HTML or a picture comes to the
    /// Mac's. Files need a person's paste and are not taken by themselves.
    private func remoteClipboard(_ kinds: [RDPClipboardKind]) {
        if let kind = [RDPClipboardKind.text, .html, .dib].first(where: kinds.contains) { connection.paste(kind) }
    }

    private func clipboardData(_ kind: RDPClipboardKind, _ data: Data) {
        RDPPasteboard.put(kind, data, on: RDPLocal.pasteboard)
        pasteboardCount = RDPLocal.pasteboard.changeCount
    }

    // MARK: RDPPrompts

    func trustFirstUse(_ fp: RDPFingerprints, matchesExpected: Bool?) async -> Bool {
        let alert = Self.firstUseAlert(fp, matchesExpected: matchesExpected, resourceName: resourceName,
                                       address: connection.addressText)
        return Alerts.index(await Alerts.run(alert, in: view.window)) == 1
    }

    /// The first-use question, as the SSH tab's: the first sentence, then
    /// the fingerprints in the accessory view, never hyphenated. Cancel is
    /// the default, so the key is trusted only by a deliberate click.
    static func firstUseAlert(_ fp: RDPFingerprints, matchesExpected: Bool?, resourceName: String, address: String) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = LRf("Trust the certificate of %@?", resourceName)
        alert.informativeText = LRf("This is the first connection to %@ from this computer. Compare the fingerprints with the server itself before you trust it.",
                                    address)
        var facts = fingerprintFacts(fp)
        switch matchesExpected {
        case true?: facts.append(.text(LR("Its key is one of the keys that the workspace expects. That alone does not prove which computer answers.")))
        case false?, nil: facts.append(.text(LR("The workspace lists no expected key for this access entry.")))
        }
        facts.append(.text(LR("Leyline keeps the key on this computer, for this access entry only, and stops if it ever changes. No password is sent before you trust it.")))
        alert.accessoryView = AlertFacts.view(facts)
        alert.addButton(withTitle: LS("Cancel"))
        alert.addButton(withTitle: LS("Trust and Connect"))
        return alert
    }

    /// The key's fingerprint, which Leyline keeps, and the certificate's,
    /// as a certificate viewer on the server shows it.
    static func fingerprintFacts(_ fp: RDPFingerprints, offered: Bool = false) -> [AlertFacts.Line] {
        let key = RDPFingerprintText.spki(hex: fp.publicKeySHA256) ?? fp.publicKeySHA256
        return [
            .text(offered ? LR("Key that the server presents (SHA-256):") : LR("Key (SHA-256):")),
            .exact(key, label: offered ? LR("Fingerprint of the presented key") : LR("Fingerprint of the key")),
            .text(offered ? LR("Certificate that the server presents (SHA-256):") : LR("Certificate (SHA-256):")),
            .exact(RDPFingerprintText.colonLines(hex: fp.certificateSHA256),
                   label: offered ? LR("Fingerprint of the presented certificate") : LR("Fingerprint of the certificate")),
        ]
    }

    func identityChanged(confirmed: String, offered: RDPFingerprints) async {
        await SSHHostKeyAlerts.stop(title: LR("The server’s certificate changed"),
                                    text: LR("Leyline stopped: the server presents a certificate with another key than the one you confirmed. Another device may be answering at this address. Nothing was sent, and this version offers no way to accept the new key."),
                                    facts: Self.changedFacts(confirmed: confirmed, offered: offered), window: view.window)
    }

    static func changedFacts(confirmed: String, offered: RDPFingerprints) -> [AlertFacts.Line] {
        [.text(LR("Key that you confirmed (SHA-256):")), .exact(confirmed, label: LR("Fingerprint of the confirmed key"))]
            + fingerprintFacts(offered, offered: true)
    }

    func notExpected(key: String, expected: [String], confirmedBefore: Bool) async {
        let facts: [AlertFacts.Line] = [
            .text(confirmedBefore ? LR("Key that you confirmed (SHA-256):") : LR("Key that the server presents (SHA-256):")),
            .exact(key, label: confirmedBefore ? LR("Fingerprint of the confirmed key") : LR("Fingerprint of the presented key")),
            .text(LR("Keys that the workspace expects:")),
        ] + expected.map { .exact(D($0), label: LR("Expected key")) }
        await SSHHostKeyAlerts.stop(title: LR("The certificate is not the expected one"),
                                    text: confirmedBefore
                                        ? LR("Leyline stopped: the key that you confirmed for this server is not one that the workspace expects now. Another device may be answering at this address. Nothing was sent.")
                                        : LR("Leyline stopped: the server presents a certificate whose key is not one that the workspace expects. Nothing was sent."),
                                    facts: facts, window: view.window)
    }

    func redirectRefused(address: String) async {
        await SSHHostKeyAlerts.stop(title: LR("The server tried to move the session"),
                                    text: LRf("Leyline stopped: the server tried to move the session to another server, %@. Leyline connects only to this entry’s address, so it did not connect there and sent nothing to it.", address),
                                    window: view.window)
    }

    func askReconnect() async -> Bool {
        let alert = Self.reconnectAlert(resourceName: resourceName)
        reconnectPrompt = alert
        defer { if reconnectPrompt === alert { reconnectPrompt = nil } }
        return Alerts.index(await Alerts.run(alert, in: view.window)) == 0
    }

    func reconnectQuestionGone() {
        guard let alert = reconnectPrompt else { return }
        reconnectPrompt = nil
        // The session is over: the prompt closes as if Disconnect was chosen.
        if let parent = alert.window.sheetParent {
            parent.endSheet(alert.window, returnCode: .alertSecondButtonReturn)
        }
    }

    /// The reconnect prompt: Leyline never reconnects by itself after the
    /// first seconds (ADR 0004). Reconnect is the default; the identity is
    /// checked again before the password goes.
    static func reconnectAlert(resourceName: String) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = LRf("The connection to %@ was lost", resourceName)
        alert.informativeText = LR("Reconnect now? Leyline checks the server’s identity again before it sends the password. The server may still keep your session open.")
        // The same width as the sheets with fingerprints, in both languages
        // (HIG, Alerts: keep the layout of related alerts the same).
        let spacer = NSView(frame: NSRect(x: 0, y: 0, width: AlertFacts.width + AlertFacts.leadingInset, height: 1))
        alert.accessoryView = spacer
        alert.addButton(withTitle: LR("Reconnect"))
        alert.addButton(withTitle: LS("Disconnect"))
        return alert
    }

    var debugState: String { connection.debugState }
}

extension RDPTabController: RunningSessionTab {
    var sessionIsRunning: Bool { state.isRunning }
}

/// The remote desktop: the helper's surfaces as the layer's contents, with
/// keyboard and mouse input. Characters go as Unicode text; keys that type
/// none, and Control combinations, go as scan codes. Command stays with the
/// Mac's menus (⌘W, ⌘R and the others).
@MainActor
final class RDPSessionView: NSView {
    var input: ((RDPInput) -> Void)?
    var onResize: (() -> Void)?
    var acceptsInput = false
    var dimmed = true { didSet { layer?.opacity = dimmed ? 0.45 : 1 } }
    private var shown: IOSurface?
    private var tracking: NSTrackingArea?
    /// Scan codes held down with the modifiers pressed for them.
    private var held: [UInt16: [UInt16]] = [:]

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.contentsGravity = .resize
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    /// The size of the picture shown, in the desktop's pixels.
    var shownSize: (Int, Int)? { shown.map { ($0.width, $0.height) } }

    func show(_ surface: IOSurface?) {
        // The same surface again is a new picture in it: clear first so the
        // layer draws it again.
        if surface === shown { layer?.contents = nil }
        shown = surface
        layer?.contents = surface
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        onResize?()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    /// A point in the view, in the desktop's pixels.
    private func desktopPoint(_ event: NSEvent) -> (Int, Int)? {
        guard let shown, bounds.width > 0, bounds.height > 0 else { return nil }
        let p = convert(event.locationInWindow, from: nil)
        let x = Int((p.x / bounds.width * CGFloat(shown.width)).rounded(.down))
        let y = Int((p.y / bounds.height * CGFloat(shown.height)).rounded(.down))
        return (min(max(x, 0), shown.width - 1), min(max(y, 0), shown.height - 1))
    }

    override func mouseMoved(with event: NSEvent) {
        guard acceptsInput, let (x, y) = desktopPoint(event) else { return }
        input?(.move(x: x, y: y))
    }

    override func mouseDragged(with event: NSEvent) { mouseMoved(with: event) }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard acceptsInput, let (x, y) = desktopPoint(event) else { return }
        input?(.click(x: x, y: y))
    }

    override func keyDown(with event: NSEvent) {
        guard acceptsInput else { return super.keyDown(with: event) }
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if mods.contains(.command) { return super.keyDown(with: event) }
        let code = event.keyCode
        if mods.contains(.control) || RDPKeyMap.nonText.contains(code), let scan = RDPKeyMap.scanCode(keyCode: code) {
            var modifiers: [UInt16] = []
            if mods.contains(.control) { modifiers.append(RDPKeyMap.leftControl) }
            if mods.contains(.shift) { modifiers.append(RDPKeyMap.leftShift) }
            if mods.contains(.option) { modifiers.append(RDPKeyMap.leftAlt) }
            if held[code] == nil {
                for m in modifiers { input?(.scan(code: m, down: true)) }
                held[code] = modifiers
            }
            input?(.scan(code: scan, down: true))
            return
        }
        guard let text = event.characters, !text.isEmpty,
              !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return }
        input?(.text(text))
    }

    override func keyUp(with event: NSEvent) {
        guard let modifiers = held.removeValue(forKey: event.keyCode) else { return }
        if let scan = RDPKeyMap.scanCode(keyCode: event.keyCode) { input?(.scan(code: scan, down: false)) }
        for m in modifiers.reversed() { input?(.scan(code: m, down: false)) }
    }

    override func resignFirstResponder() -> Bool {
        // Nothing stays pressed on the server when focus leaves.
        for (code, modifiers) in held {
            if let scan = RDPKeyMap.scanCode(keyCode: code) { input?(.scan(code: scan, down: false)) }
            for m in modifiers.reversed() { input?(.scan(code: m, down: false)) }
        }
        held = [:]
        return super.resignFirstResponder()
    }
}

/// Logins for an RDP tab from the core's `Logins`: the same steps as the
/// SSH tab (binding, emergency screen, unlock, picker, typed password), and
/// one attempt. The tab reports the server's confirmed key for the
/// connection first (`tlsIdentityConfirmed`), so the binding names it. The
/// core writes the password into the session's pipe (`handRdpPassword`)
/// only when the session's writer is called, after the certificate matched,
/// once per matched attempt; before that no vault is read, and the app
/// never holds the password.
@MainActor
final class RDPVaultLogins: RDPLoginSource {
    private weak var workspace: LoadedWorkspace?
    let file: String
    let accessID: String
    let host: String
    let port: UInt16
    let resourceName: String
    let accessName: String
    var window: () -> NSWindow? = { nil }

    init(workspace: LoadedWorkspace, file: String, accessID: String, host: String, port: UInt16, resourceName: String,
         accessName: String) {
        self.workspace = workspace
        self.file = file
        self.accessID = accessID
        self.host = host
        self.port = port
        self.resourceName = resourceName
        self.accessName = accessName
    }

    func prepare(logInAs: Bool, key: String) async -> RDPLoginPreparation {
        guard let workspace else { return .cancelled }
        let logins: Logins
        switch await LoginsHub.shared.logins(for: workspace, retry: true) {
        case let .success(opened): logins = opened
        case let .failure(error):
            return .refused(LoginsHub.unavailableText(error) + " " + LR("Leyline cannot give the RDP session a password."))
        }
        let connection = LoginsHub.shared.newConnection()
        let (host, port) = (self.host, self.port)
        await offMain { logins.tlsIdentityConfirmed(connection: connection, address: host, port: port, spki: key) }
        let request = LoginRequest(logins: logins, resourceFile: file, access: accessID, connection: connection,
                                   target: TargetCheck(address: host, port: port, agentKeys: []))
        let result = await SSHLoginFlow.run(request, resourceName: resourceName, accessName: accessName, agentKeys: [],
                                            logInAs: logInAs, rdp: true, window: window())
        let disconnect = { await offMain { logins.disconnect(connection: connection) } }
        switch result {
        case .cancelled, .pickerNeeded:
            await disconnect()
            return .cancelled
        case let .refused(text):
            await disconnect()
            return .refused(text)
        case let .ready(token, info):
            guard info.deliversPassword else {
                await offMain { logins.cancelAttempt(token: token); logins.disconnect(connection: connection) }
                return .refused(LR("RDP logs in with a password only. Choose a login with a password. Nothing was sent."))
            }
            let pending = PendingAttempt(logins: logins, token: token, connection: connection, emergency: info.emergency)
            let login = RDPPreparedLogin(user: info.user, emergency: info.emergency) { pipe, attempt, matchedKey in
                do {
                    // The key the helper saw, not `key`: the core's check
                    // that they are the same is only real this way.
                    try logins.handRdpPassword(token: token, pipe: pipe, matchedKey: matchedKey, sessionAttempt: attempt)
                    return nil
                } catch {
                    return RDPPasswordFailure(hand: (error as? HandFailure) ?? .Pipe)
                }
            }
            let name = resourceName
            let window = window
            // Recorded when the session ends, not when it connects: the
            // core keeps the attempt, and a typed password, for the
            // session's reconnections until `finish_attempt`.
            login.onEnded = { result in
                guard let result else { pending.abandon(); return }
                let used = await pending.finish(result)
                await pending.ended(result)
                if let used {
                    await SSHLoginFlow.remindEmergency(used, resourceName: name, window: window())
                }
            }
            // The app quits: recorded at once, and the connection's typed
            // password and key forgotten (`PendingAttempt.ended` without
            // the wait and the reminder).
            login.onEndedNow = { result in
                if let result {
                    let record = try? logins.finishAttempt(token: token, result: result)
                    DebugBridge.log("logins recorded result=\(result) stopped=\(record?.stopped ?? false) nothing-sent=\(record?.nothingSent ?? false)")
                } else {
                    logins.cancelAttempt(token: token)
                }
                logins.disconnect(connection: connection)
            }
            DebugBridge.log("rdp login ready user=\(info.user) emergency=\(info.emergency)")
            return .ready(login)
        }
    }
}
