import AppKit
import LeylineFFI
import LeylineKit
import LeylineTerminal

/// The login that a person chose for one connection (ADR 0004, manual
/// entry). One method, so OpenSSH makes one attempt.
struct SSHLoginChoice: Equatable {
    enum Method: Equatable {
        /// Typed at OpenSSH's prompt in the terminal.
        case password
        /// One key from the agent.
        case agentKey(SSHPublicKey)
    }

    var user: String
    var method: Method
}

/// The state of one SSH tab's connection, shown as text in its bar.
enum SSHState: Equatable {
    /// Not connected yet: the login form was cancelled.
    case idle
    /// Reading the host key that the server offers.
    case checkingHostKey
    /// The host key is confirmed; the login is being chosen (ADR 0004).
    case choosingLogin
    /// OpenSSH runs and the login is not accepted yet.
    case connecting
    /// The server accepted the login.
    case connected
    /// OpenSSH ended.
    case ended(SSHOutcome)
    /// Leyline did not connect, and says why. `hard` stops have no way
    /// around them in this version.
    case stopped(String, hard: Bool)

    var isRunning: Bool { self == .connecting || self == .connected }
}

/// One terminal session in a tab: the connection bar, which always says the
/// state in words, and the terminal. For `ssh` and `sftp` it starts the
/// system's OpenSSH client (`ssh` or `sftp`) in a pseudo-terminal (the
/// shell's adapter; ADR 0001), with the options of prototype 5 and a strict
/// host key check against Leyline's own known_hosts; both follow the same
/// rules. For `telnet` it opens Leyline's own Telnet client
/// (`TelnetChannel`), after the person agrees to a connection in plain text.
@MainActor
final class SSHTabController: NSViewController {
    let workspaceID: UUID
    let workspaceDataID: String
    let file: String
    let target: SshTarget
    let resourceName: String
    let accessName: String
    let sessionID = UUID()

    private(set) var state: SSHState = .idle { didSet { stateChanged() } }
    private(set) var lastChoice: SSHLoginChoice?
    /// Called when the state changes, so the tab's symbol can follow.
    var onStateChange: (() -> Void)?

    let engine = TerminalEngine(cols: 80, rows: 24)
    private(set) var terminal: TerminalView!
    /// The bar gives way to the buttons first: the state's text resists
    /// shrinking more than they do (they keep their label's start and shrink
    /// below the bar's width).
    static let statusResistance = NSLayoutConstraint.Priority(760)
    static let buttonResistance = NSLayoutConstraint.Priority(740)
    private let statusIcon = NSImageView()
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private var bar: NSStackView?
    private let targetLabel = NSTextField(labelWithString: "")
    private let actionButton = NSButton(title: "", target: nil, action: nil)
    /// Log In As…: the picker on request, beside Connect, Reconnect and Log
    /// In Again (not for Telnet, which gets no login from Leyline).
    private let logInAsButton = NSButton(title: "", target: nil, action: nil)
    private let disconnectButton = NSButton(title: "", target: nil, action: nil)

    /// The running OpenSSH, behind a lock: the terminal's replies to
    /// queries reach it from the PTY queue.
    private let slot = PTYProcessSlot()
    private var process: (any TerminalChannel)? {
        get { slot.process }
        set { slot.process = newValue }
    }
    private var folder: URL?
    private var logFile: URL?
    /// What `sftp` showed before the login was accepted, to read the
    /// outcome (`SSHOutcome.readSFTP`): it has no log of its own.
    private var sftpOutput: SFTPOutput?
    private var record: SessionRecord?
    /// The core's attempt of the running connection, to record the
    /// server's answer once (`Logins.finishAttempt`).
    private var attempt: PendingAttempt?
    private var pollTask: Task<Void, Never>?
    private let ptyQueue = DispatchQueue(label: "leyline.ssh.pty", qos: .userInitiated)

    /// The workspace, for its `Logins`.
    private weak var workspace: LoadedWorkspace?

    init(workspace: LoadedWorkspace, file: String, target: SshTarget, resourceName: String, accessName: String) {
        self.workspace = workspace
        workspaceID = workspace.id
        workspaceDataID = workspace.dataID
        self.file = file
        self.target = target
        self.resourceName = resourceName
        self.accessName = accessName
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    var kind: TerminalKind { target.kind }

    /// `user@host:port`, for people. Workspace text is made safe.
    var targetText: String {
        let port = target.port.map { ":\($0)" } ?? ""
        let user = lastChoice.map { D($0.user) + "@" } ?? ""
        return "\(user)\(D(target.host))\(port)"
    }

    // MARK: View

    override func loadView() {
        let root = NSView()
        terminal = TerminalView(engine: engine)
        terminal.acceptsInput = false
        terminal.translatesAutoresizingMaskIntoConstraints = false
        terminal.setAccessibilityLabel(kind == .sftp ? LSf("SFTP, %@", resourceName) : LSf("Terminal, %@", resourceName))
        terminal.setAccessibilityIdentifier("ssh.terminal")
        terminal.onResize = { [slot] cols, rows in
            slot.process?.resize(cols: UInt16(cols), rows: UInt16(rows))
        }
        // Called on the main thread for typed text and on the PTY queue for
        // replies to terminal queries: only the locked slot is touched.
        terminal.output = { [slot] bytes in slot.write(bytes) }

        statusIcon.setContentHuggingPriority(.required, for: .horizontal)
        statusIcon.setAccessibilityElement(false)
        statusLabel.font = .systemFont(ofSize: NSFont.systemFontSize)
        statusLabel.setAccessibilityIdentifier("ssh.state")
        // The state keeps its width before the buttons do, and wraps inside
        // the room the bar has (see `viewDidLayout`), so a long sentence
        // (the Telnet warning, a stopped connection) is never cut.
        statusLabel.setContentCompressionResistancePriority(Self.statusResistance, for: .horizontal)
        targetLabel.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        targetLabel.textColor = .secondaryLabelColor
        targetLabel.lineBreakMode = .byTruncatingMiddle
        targetLabel.setAccessibilityIdentifier("ssh.target")
        targetLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        actionButton.bezelStyle = .push
        actionButton.controlSize = .small
        actionButton.target = self
        actionButton.action = #selector(connectAgain(_:))
        actionButton.setAccessibilityIdentifier("ssh.connect")
        logInAsButton.bezelStyle = .push
        logInAsButton.controlSize = .small
        logInAsButton.title = LL("Log In As…")
        logInAsButton.target = self
        logInAsButton.action = #selector(logInAs(_:))
        logInAsButton.setAccessibilityIdentifier("ssh.logInAs")
        disconnectButton.bezelStyle = .push
        disconnectButton.controlSize = .small
        disconnectButton.title = LS("Disconnect")
        disconnectButton.target = self
        disconnectButton.action = #selector(disconnect(_:))
        disconnectButton.setAccessibilityIdentifier("ssh.disconnect")
        for button in [disconnectButton, logInAsButton, actionButton] {
            button.setContentCompressionResistancePriority(Self.buttonResistance, for: .horizontal)
        }

        let texts = NSStackView(views: [statusLabel, targetLabel])
        texts.orientation = .vertical
        texts.alignment = .leading
        texts.spacing = 1
        let bar = NSStackView(views: [statusIcon, texts, NSView(), disconnectButton, logInAsButton, actionButton])
        bar.orientation = .horizontal
        bar.alignment = .centerY
        bar.spacing = 8
        bar.edgeInsets = NSEdgeInsets(top: 6, left: 12, bottom: 6, right: 12)
        bar.translatesAutoresizingMaskIntoConstraints = false
        // The bar keeps the height of its contents; the terminal takes the rest.
        // Without this the vertical layout is ambiguous and the terminal can
        // end up with no height at all.
        self.bar = bar
        bar.setHuggingPriority(.defaultHigh, for: .vertical)
        bar.setClippingResistancePriority(.required, for: .vertical)
        bar.setAccessibilityElement(true)
        bar.setAccessibilityRole(.group)
        bar.setAccessibilityLabel(LS("Connection"))
        bar.setAccessibilityIdentifier("ssh.bar")
        let line = NSBox()
        line.boxType = .separator
        line.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(bar)
        root.addSubview(line)
        root.addSubview(terminal)
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: root.topAnchor),
            bar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            line.topAnchor.constraint(equalTo: bar.bottomAnchor),
            line.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            terminal.topAnchor.constraint(equalTo: line.bottomAnchor, constant: 4),
            terminal.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 6),
            terminal.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -6),
            terminal.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -4),
            terminal.heightAnchor.constraint(greaterThanOrEqualToConstant: terminal.cellSize.height * 2),
        ])
        view = root
        stateChanged()
    }

    /// Room for the state: the bar's width less the icon, the buttons that
    /// show and the gaps, never below `minimum`.
    static func statusWidth(bar: CGFloat, fixed: [CGFloat], spacing: CGFloat, insets: CGFloat, minimum: CGFloat = 120) -> CGFloat {
        let gaps = spacing * CGFloat(fixed.count + 1)
        return max(minimum, bar - insets - gaps - fixed.reduce(0, +))
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        guard let bar else { return }
        // A wrapping label's height follows its preferred width: without
        // this it kept the one-line height and clipped a second line, and
        // its intrinsic width let the buttons take the room.
        let buttons = [disconnectButton, logInAsButton, actionButton].filter { !$0.isHidden }
        let fixed = [statusIcon.fittingSize.width] + buttons.map { $0.fittingSize.width }
        let width = Self.statusWidth(bar: bar.bounds.width, fixed: fixed, spacing: bar.spacing,
                                     insets: bar.edgeInsets.left + bar.edgeInsets.right)
        if abs(statusLabel.preferredMaxLayoutWidth - width) > 0.5 {
            statusLabel.preferredMaxLayoutWidth = width
            statusLabel.invalidateIntrinsicContentSize()
            view.needsLayout = true
        }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        if state.isRunning { view.window?.makeFirstResponder(terminal) }
    }

    /// The symbol for the tab.
    var symbol: String {
        switch state {
        case .stopped(_, true): "exclamationmark.octagon"
        default: Self.symbol(kind)
        }
    }

    static func symbol(_ kind: TerminalKind) -> String {
        switch kind {
        case .ssh: Format.protocolSymbol(.ssh)
        case .sftp: Format.protocolSymbol(.sftp)
        case .telnet: Format.protocolSymbol(.telnet)
        }
    }

    private func stateChanged() {
        guard isViewLoaded else { return }
        let (text, symbolName, tint): (String, String, NSColor) = switch state {
        case .idle: (LS("Not connected"), "circle", .secondaryLabelColor)
        case .checkingHostKey: (LS("Checking the host key…"), "hourglass", .secondaryLabelColor)
        case .choosingLogin: (LL("Choosing the login…"), "hourglass", .secondaryLabelColor)
        case .connecting where kind == .telnet: (LS("Connecting without encryption…"), "hourglass", .secondaryLabelColor)
        case .connecting: (LS("Connecting… Leyline tries this one login once."), "hourglass", .secondaryLabelColor)
        case .connected where kind == .telnet:
            (LS("Connected without encryption: what you type, including any password, can be read on the network."), "lock.open.fill", .systemOrange)
        case .connected: (LS("Connected"), "circle.fill", .systemGreen)
        case let .ended(outcome): Self.describe(outcome, kind: kind)
        case let .stopped(reason, hard): (reason, hard ? "xmark.octagon.fill" : "exclamationmark.triangle.fill", hard ? .systemRed : .systemOrange)
        }
        statusLabel.stringValue = text
        statusIcon.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)
        statusIcon.contentTintColor = tint
        targetLabel.stringValue = LSf("%@ · %@", targetText, accessName)
        targetLabel.isHidden = false
        disconnectButton.isHidden = !state.isRunning
        switch state {
        case .idle: actionButton.title = LS("Connect…")
        case .ended(.rejected): actionButton.title = LS("Log In Again…")
        default: actionButton.title = LS("Reconnect…")
        }
        actionButton.isHidden = !canConnect
        logInAsButton.isHidden = !canLogInAs
        terminal.acceptsInput = state.isRunning
        view.setAccessibilityLabel(text)
        onStateChange?()
        DebugBridge.log("ssh state \(debugState)")
    }

    /// The text for an ended connection, its symbol and colour.
    static func describe(_ outcome: SSHOutcome, kind: TerminalKind = .ssh) -> (String, String, NSColor) {
        switch outcome {
        case let .other(code) where kind != .ssh:
            (code.map { LSf("The connection ended (exit code %d).", $0) } ?? LS("The connection ended."), "circle", .secondaryLabelColor)
        case .authenticated: (LS("Disconnected"), "circle", .secondaryLabelColor)
        case .rejected: (LS("The server rejected the login. Leyline stopped after one attempt and will not try again by itself."), "xmark.circle.fill", .systemRed)
        case .hostKeyRefused: (LS("OpenSSH refused the host key: it is not the one you confirmed. Nothing was sent."), "xmark.octagon.fill", .systemRed)
        case let .unreachable(reason): (LSf("The connection could not be made (%@).", reason), "exclamationmark.triangle.fill", .systemOrange)
        case let .other(code): (code.map { LSf("The connection ended (OpenSSH exit code %d).", $0) } ?? LS("The connection ended."), "circle", .secondaryLabelColor)
        }
    }

    // MARK: Connecting

    /// Whether a person can connect now: Connect…, Reconnect… or Log In
    /// Again…. Not while running or choosing, and not after a hard stop.
    var canConnect: Bool {
        if case .stopped(_, true) = state { return false }
        return !state.isRunning && state != .checkingHostKey && state != .choosingLogin
    }

    /// Whether Log In As… is offered: as connecting, for SSH and SFTP.
    var canLogInAs: Bool { kind != .telnet && canConnect }

    /// Log In As…: connects with the picker opened on the person's request
    /// (ADR 0004), the way to choose an emergency login.
    @objc func logInAs(_ sender: Any?) { connect(logInAs: true) }

    /// Checks the host key, chooses the login through the core, and
    /// connects. Every connection, including a reconnection, starts here
    /// with a person's click (ADR 0004: nothing is tried again by itself).
    /// The host key comes first: a password never goes out before it is
    /// confirmed for this connection (decided on 2026-12-02).
    func connect(logInAs: Bool = false) {
        guard canConnect else { return }
        if kind == .telnet {
            Task {
                guard await confirmPlainText() else {
                    DebugBridge.log("telnet consent cancelled")
                    return
                }
                startTelnet()
            }
            return
        }
        Task {
            guard let (alias, key) = await checkHostKey() else { return }
            guard let workspace else { return }
            switch await LoginsHub.shared.logins(for: workspace) {
            case let .success(logins):
                await chooseAndStart(logins: logins, alias: alias, key: key, logInAs: logInAs)
            case let .failure(error):
                // Without the core's logins (no workspace id, or local
                // state that cannot be read), only what needs no secret
                // from Leyline is offered: the manual form, as before.
                DebugBridge.log("logins unavailable \(error)")
                guard let choice = await SSHLoginForm.ask(target: target, resourceName: resourceName, accessName: accessName,
                                                          previous: lastChoice, window: view.window,
                                                          note: LL("Logins from vaults cannot be used for this workspace on this computer. Type the login.")) else {
                    state = .idle
                    DebugBridge.log("ssh login cancelled")
                    return
                }
                lastChoice = choice
                start(user: choice.user, launch: launch(choice.method), alias: alias, key: key)
            }
        }
    }

    private func launch(_ method: SSHLoginChoice.Method) -> Launch {
        switch method {
        case .password: .typedInTerminal
        case let .agentKey(key): .agentKey(key)
        }
    }

    /// How OpenSSH gets the login.
    enum Launch {
        /// Typed by the person at OpenSSH's prompt; Leyline never holds it.
        case typedInTerminal
        /// One key from the agent.
        case agentKey(SSHPublicKey)
        /// A password that Leyline hands to the askpass helper.
        case handedPassword(socket: String)
    }

    /// Follows the core's steps for this connection, then starts OpenSSH
    /// with the one attempt.
    private func chooseAndStart(logins: Logins, alias: String, key: SSHPublicKey, logInAs: Bool) async {
        state = .choosingLogin
        let connection = LoginsHub.shared.newConnection()
        let socket = SSHLocal.agentSocket
        let usable = socket.map(SSHCommand.agentSocketIsUsable) ?? true
        let agentKeys = if let socket, usable { await SSHLocal.agentKeys(socket: socket) } else { [SSHPublicKey]() }
        let host = target.host
        let port = LoginRules.port(target.port)
        let fingerprint = key.fingerprint
        await offMain { logins.hostKeyConfirmed(connection: connection, address: host, port: port, fingerprint: fingerprint) }
        let request = LoginRequest(logins: logins, resourceFile: file, access: target.accessId, connection: connection,
                                   target: TargetCheck(address: host, port: port, agentKeys: agentKeys.map(\.fingerprint)))
        let result = await SSHLoginFlow.run(request, resourceName: resourceName, accessName: accessName,
                                            agentKeys: agentKeys, logInAs: logInAs, window: view.window)
        switch result {
        case .cancelled, .pickerNeeded:
            await offMain { logins.disconnect(connection: connection) }
            DebugBridge.log("ssh login cancelled")
            state = .idle
        case let .refused(text):
            await offMain { logins.disconnect(connection: connection) }
            state = .stopped(text, hard: false)
        case let .typedInTerminal(user):
            await offMain { logins.disconnect(connection: connection) }
            lastChoice = SSHLoginChoice(user: user, method: .password)
            start(user: user, launch: .typedInTerminal, alias: alias, key: key)
        case let .ready(token, info):
            let pending = PendingAttempt(logins: logins, token: token, connection: connection, emergency: info.emergency)
            let launch: Launch
            if info.deliversPassword {
                switch await offMain({ Result { try logins.handPassword(token: token) } }) {
                case let .success(path):
                    launch = .handedPassword(socket: path)
                case let .failure(error):
                    await offMain { logins.disconnect(connection: connection) }
                    state = .stopped((error as? HandFailure).map(SSHLoginFlow.handText)
                        ?? LL("The password cannot be reached now. Nothing was sent."), hard: false)
                    return
                }
            } else if let fingerprint = info.keyFingerprint, let agentKey = agentKeys.first(where: { $0.fingerprint == fingerprint }) {
                launch = .agentKey(agentKey)
            } else {
                await offMain { logins.cancelAttempt(token: token); logins.disconnect(connection: connection) }
                state = .stopped(LL("The key that the login names is not in your SSH agent."), hard: false)
                return
            }
            lastChoice = nil
            start(user: info.user, launch: launch, alias: alias, key: key, attempt: pending)
        }
    }

    @objc func connectAgain(_ sender: Any?) { connect() }

    // MARK: Telnet

    /// Telnet is plain text: a warning and a click before each connection,
    /// as for plain HTTP in a web tab. Cancel is the default.
    private func confirmPlainText() async -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = LSf("Connect to %@ without encryption?", resourceName)
        var text = LS("Telnet sends everything in plain text, including any user name and password that you type. Anyone on the network path can read it, and Leyline cannot confirm which device answers. Leyline fills in nothing: you type the login at the device’s prompt.")
        if target.emergency { text += "\n\n" + LS("This is emergency access.") }
        alert.informativeText = text
        let connect = alert.addButton(withTitle: LS("Connect Anyway"))
        let cancel = alert.addButton(withTitle: LS("Cancel"))
        connect.keyEquivalent = ""
        cancel.keyEquivalent = "\r"
        return Alerts.index(await Alerts.run(alert, in: view.window)) == 0
    }

    private func startTelnet() {
        guard !state.isRunning else { return }
        terminal.receive(Array("\u{1b}[2J\u{1b}[H".utf8))
        let size = terminal.gridSize
        let view = terminal!
        let rec = SessionRecord(id: UUID(), start: Date(), workspaceID: workspaceDataID, resourceID: target.resourceId,
                                accessID: target.accessId, account: "", method: .typed, keyFingerprint: nil,
                                emergency: target.emergency)
        let channel = TelnetChannel(
            host: target.host, port: target.port, cols: UInt16(size.cols), rows: UInt16(size.rows),
            terminalType: SSHCommand.terminalType, queue: ptyQueue,
            onData: { bytes in view.receive(bytes) },
            onReady: { [weak self] in
                Task { @MainActor in
                    guard let self, self.state == .connecting, self.record?.id == rec.id else { return }
                    self.state = .connected
                }
            },
            onEnd: { [weak self] end in
                let outcome: SSHOutcome = switch end {
                case .closed: .authenticated
                case let .unreachable(reason): .unreachable(reason)
                }
                Task { @MainActor in
                    // The record ends here, also when the tab is gone.
                    SSHLocal.sessionLog.ended(rec.id, at: Date(), result: Self.resultName(outcome))
                    DebugBridge.log("telnet ended result=\(Self.resultName(outcome))")
                    guard let self, self.record?.id == rec.id else { return }
                    self.processEnded(outcome)
                }
            })
        process = channel
        record = rec
        SSHLocal.sessionLog.started(rec)
        state = .connecting
        self.view.window?.makeFirstResponder(terminal)
        DebugBridge.log("telnet started")
        channel.start()
    }

    /// Reads the host key and checks it against the confirmed one and the
    /// workspace's expected keys; asks on first use. Returns the alias and
    /// the confirmed key, or `nil` after a stop or a cancel.
    private func checkHostKey() async -> (String, SSHPublicKey)? {
        state = .checkingHostKey
        let alias = HostKeyAlias.make(workspace: workspaceDataID, resource: target.resourceId, access: target.accessId,
                                      host: target.host, port: target.port)
        let entry = HostKeyAlias.entry(workspace: workspaceDataID, resource: target.resourceId, access: target.accessId)
        let offered = await SSHLocal.scanHostKeys(host: target.host, port: target.port)
        let confirmed = SSHLocal.knownHosts.key(for: alias)
        let addressChanged = confirmed == nil && SSHLocal.knownHosts.hasKey(forEntry: entry, otherThan: alias)
        switch HostKeyDecision.decide(confirmed: confirmed, offered: offered, expected: target.expectedHostKeys,
                                      addressChanged: addressChanged) {
        case let .known(key):
            return (alias, key)
        case let .firstUse(key, matches, addressChanged):
            guard await SSHHostKeyAlerts.confirmFirstUse(key: key, matchesExpected: matches, addressChanged: addressChanged,
                                                         resourceName: resourceName, target: targetText, window: view.window) else {
                state = .idle
                return nil
            }
            do {
                try SSHLocal.knownHosts.confirm(key, for: alias, entry: entry)
            } catch {
                state = .stopped(LS("Leyline could not save the confirmed host key, so it did not connect."), hard: false)
                return nil
            }
            DebugBridge.log("ssh host key confirmed \(key.fingerprint)")
            return (alias, key)
        case let .notExpected(key, expected, confirmedBefore):
            let text = confirmedBefore
                ? LSf("Leyline stopped: the host key that you confirmed earlier, %@, is not one that the workspace expects now (%@). The key you confirmed may belong to another device that answered at this address. Nothing was sent.",
                      key.fingerprint, expected.map(D).joined(separator: ", "))
                : LSf("Leyline stopped: the device offers host key %@, which is not one that the workspace expects (%@). Nothing was sent.",
                      key.fingerprint, expected.map(D).joined(separator: ", "))
            state = .stopped(text, hard: true)
            // The alert gives the keys on their own lines, never hyphenated.
            let short = confirmedBefore
                ? LS("Leyline stopped: the host key that you confirmed earlier is not one that the workspace expects now. The key you confirmed may belong to another device that answered at this address. Nothing was sent.")
                : LS("Leyline stopped: the device offers a host key that is not one that the workspace expects. Nothing was sent.")
            await SSHHostKeyAlerts.stop(title: LS("The host key is not the expected one"), text: short,
                                        facts: SSHHostKeyAlerts.notExpectedFacts(key: key, expected: expected,
                                                                                  confirmedBefore: confirmedBefore),
                                        window: view.window)
            return nil
        case let .changed(confirmedKey, offeredKey):
            let text = LSf("Leyline stopped: the host key changed. You confirmed %@; the device now offers %@. Another device may be answering at this address. Nothing was sent, and this version offers no way to accept the new key.",
                           confirmedKey.fingerprint, offeredKey.fingerprint)
            state = .stopped(text, hard: true)
            await SSHHostKeyAlerts.stop(title: LS("The host key changed"),
                                        text: LS("Leyline stopped: the host key changed. Another device may be answering at this address. Nothing was sent, and this version offers no way to accept the new key."),
                                        facts: SSHHostKeyAlerts.changedFacts(confirmed: confirmedKey, offered: offeredKey),
                                        window: view.window)
            return nil
        case .unreachable:
            // No answer is not a changed key: a soft stop, and Reconnect
            // works once the device answers again.
            state = .stopped(LSf("%@ cannot be reached: Leyline could not read its host key, so it did not connect. Check that the device is on and that the network or VPN to it works, then reconnect.",
                                 targetText), hard: false)
            return nil
        }
    }

    private func start(user: String, launch: Launch, alias: String, key: SSHPublicKey, attempt: PendingAttempt? = nil) {
        // Whatever stops before OpenSSH runs: nothing was sent.
        let abandon = { attempt?.abandon() }
        let folder: URL
        do {
            folder = try SSHLocal.makeConnectionFolder()
            try SSHLocal.writePrivate(KnownHostsStore.line(alias: alias, key: key) + "\n", to: folder.appendingPathComponent("known_hosts"))
        } catch {
            abandon()
            state = .stopped(LS("Leyline could not prepare the connection."), hard: false)
            return
        }
        let method: SSHLoginMethod
        var fingerprint: String?
        var askpass: SSHAskpass?
        var recordMethod = SessionRecord.Method.password
        switch launch {
        case .typedInTerminal:
            method = .password
        case let .handedPassword(socket):
            method = .password
            askpass = SSHAskpass(helper: LoginsHub.askpassHelper, socket: socket)
            recordMethod = .deliveredPassword
        case let .agentKey(agentKey):
            recordMethod = .agentKey
            guard let socket = SSHLocal.agentSocket else {
                abandon()
                cleanUp(folder)
                state = .stopped(LS("No SSH agent is available, so the key cannot be used."), hard: false)
                return
            }
            let pub = folder.appendingPathComponent("key.pub")
            do { try SSHLocal.writePrivate(agentKey.publicKeyLine + "\n", to: pub) } catch {
                abandon()
                cleanUp(folder)
                state = .stopped(LS("Leyline could not prepare the connection."), hard: false)
                return
            }
            method = .agentKey(publicKeyFile: pub.path, agentSocket: socket)
            fingerprint = agentKey.fingerprint
        }
        let log = folder.appendingPathComponent("ssh.log")
        let input = SSHCommandInput(host: target.host, port: target.port, user: user, method: method, hostKeyAlias: alias,
                                    hostKeyAlgorithms: key.hostKeyAlgorithms,
                                    knownHostsFile: folder.appendingPathComponent("known_hosts").path,
                                    logFile: log.path, home: folder.path)
        let arguments: [String]
        do { arguments = try kind == .sftp ? SSHCommand.sftpArguments(input) : SSHCommand.arguments(input) } catch {
            abandon()
            cleanUp(folder)
            state = .stopped(LS("Leyline refused these connection values."), hard: false)
            return
        }
        // A fresh screen for each connection.
        terminal.receive(Array("\u{1b}[2J\u{1b}[H".utf8))
        let size = terminal.gridSize
        let view = terminal!
        let rec = SessionRecord(id: UUID(), start: Date(), workspaceID: workspaceDataID, resourceID: target.resourceId,
                                accessID: target.accessId, account: user,
                                method: recordMethod, keyFingerprint: fingerprint,
                                emergency: target.emergency || (attempt?.emergency ?? false))
        let output = kind == .sftp ? SFTPOutput() : nil
        do {
            let p = try PTYProcess(
                program: kind == .sftp ? SSHCommand.sftpProgram : SSHCommand.program, arguments: arguments,
                environment: SSHCommand.environment(home: folder.path, language: "en_US.UTF-8", askpass: askpass),
                cols: UInt16(size.cols), rows: UInt16(size.rows), queue: ptyQueue,
                onData: { bytes in
                    view.receive(bytes)
                    output?.append(bytes)
                },
                onExit: { [weak self] status in
                    // The folder and the record are ended here, not by the
                    // tab, so they are also ended when the tab is gone.
                    Task { @MainActor in
                        let outcome = Self.finish(status: status, folder: folder, log: log, sftpOutput: output, record: rec.id)
                        // The core records the server's answer, also when
                        // the tab is gone.
                        await attempt?.ended(LoginRules.result(outcome))
                        self?.processEnded(outcome)
                    }
                })
            process = p
        } catch {
            abandon()
            cleanUp(folder)
            state = .stopped(LS("OpenSSH could not be started."), hard: false)
            return
        }
        self.folder = folder
        logFile = log
        sftpOutput = output
        record = rec
        self.attempt = attempt
        SSHLocal.sessionLog.started(rec)
        DebugBridge.log("ssh started folder=\(folder.lastPathComponent)")
        state = .connecting
        self.view.window?.makeFirstResponder(terminal)
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                guard let self, self.state == .connecting, let log = self.logFile else { return }
                let outcome = if let output = self.sftpOutput {
                    output.outcome(exitCode: nil)
                } else {
                    SSHOutcome.read(log: (try? String(contentsOf: log, encoding: .utf8)) ?? "", exitCode: nil)
                }
                if outcome == .authenticated {
                    // The outcome is known now; nothing more of sftp's
                    // output is kept.
                    self.sftpOutput?.loginAccepted()
                    self.state = .connected
                    if let attempt = self.attempt, let used = await attempt.finish(.accepted) {
                        await SSHLoginFlow.remindEmergency(used, resourceName: self.resourceName, window: self.view.window)
                    }
                    return
                }
            }
        }
    }

    /// After OpenSSH ended: reads the outcome, removes the connection's
    /// folder and ends the session record. Needs no tab.
    static func finish(status: Int32, folder: URL, log: URL, sftpOutput: SFTPOutput?, record: UUID) -> SSHOutcome {
        let code = PTYProcess.exitCode(status)
        let outcome = if let sftpOutput {
            sftpOutput.outcome(exitCode: code) ?? .other(code: nil)
        } else {
            SSHOutcome.read(log: (try? String(contentsOf: log, encoding: .utf8)) ?? "", exitCode: code) ?? .other(code: nil)
        }
        sftpOutput?.stop()
        try? FileManager.default.removeItem(at: folder)
        SSHLocal.sessionLog.ended(record, at: Date(), result: resultName(outcome))
        DebugBridge.log("ssh ended folder=\(folder.lastPathComponent) result=\(resultName(outcome))")
        return outcome
    }

    private func processEnded(_ outcome: SSHOutcome) {
        pollTask?.cancel()
        pollTask = nil
        process = nil
        folder = nil
        logFile = nil
        sftpOutput = nil
        record = nil
        attempt = nil
        terminal.acceptsInput = false
        state = .ended(outcome)
    }

    static func resultName(_ outcome: SSHOutcome) -> String {
        switch outcome {
        case .authenticated: "ended"
        case .rejected: "rejected"
        case .hostKeyRefused: "host-key-refused"
        case .unreachable: "unreachable"
        case .other: "ended-before-login"
        }
    }

    private func cleanUp(_ folder: URL) {
        try? FileManager.default.removeItem(at: folder)
    }

    /// Hangs up. The person's choice: nothing reconnects by itself.
    @objc func disconnect(_ sender: Any?) {
        process?.hangUp()
    }

    /// Before the tab closes: asks while a session is open, and ends it.
    func mayClose() async -> Bool {
        guard state.isRunning else { return true }
        return await Self.confirmEnding([self], reason: .tab, window: view.window)
    }

    /// What ends the sessions, for the question.
    enum Ending {
        case tab, workspace, quit
    }

    /// Asks before running sessions end: one question for all of them.
    static func confirmEnding(_ sessions: [SSHTabController], reason: Ending, window: NSWindow?) async -> Bool {
        guard let first = sessions.first else { return true }
        let alert = NSAlert()
        if sessions.count == 1 {
            alert.messageText = LSf("Disconnect from %@?", first.resourceName)
            alert.informativeText = switch reason {
            case .tab: LS("Closing the tab ends the session.")
            case .workspace: LS("Closing the workspace ends the session, and any command still running in it.")
            case .quit: LS("Quitting Leyline ends the session, and any command still running in it.")
            }
        } else {
            alert.messageText = LSf("Disconnect all sessions (%lld)?", Int64(sessions.count))
            alert.informativeText = reason == .quit
                ? LS("Quitting Leyline ends these sessions, and any command still running in them.")
                : LS("Closing the workspace ends these sessions, and any command still running in them.")
        }
        alert.addButton(withTitle: LS("Disconnect"))
        alert.addButton(withTitle: LS("Cancel"))
        return Alerts.index(await Alerts.run(alert, in: window)) == 0
    }

    /// The tab is gone: end the session if it still runs. The process
    /// outlives the tab until OpenSSH has ended (killed if it does not end
    /// on the hang-up), and `finish` then removes the connection's folder
    /// and ends the record.
    func tabClosed() {
        pollTask?.cancel()
        pollTask = nil
        process?.end()
    }

    /// The app quits now and cannot wait for OpenSSH: hang up, and remove
    /// the connection's folder and end the record at once.
    func quitting() {
        pollTask?.cancel()
        guard let process else { return }
        process.hangUp()
        if let folder { cleanUp(folder) }
        if let record { SSHLocal.sessionLog.ended(record.id, at: Date(), result: "quit") }
        folder = nil
        record = nil
    }

    var debugState: String {
        let name: String = switch state {
        case .idle: "idle"
        case .checkingHostKey: "checking-host-key"
        case .choosingLogin: "choosing-login"
        case .connecting: "connecting"
        case .connected: "connected"
        case let .ended(o): "ended:\(Self.resultName(o))"
        case let .stopped(_, hard): hard ? "stopped-hard" : "stopped"
        }
        return "state=\(name) target=\(targetText.debugDescription) kind=\(kind)"
    }
}

/// What `sftp` shows until the login is accepted, to read the outcome: at
/// most 64 KiB, and nothing after `loginAccepted()` or `stop()`. The
/// password that a person types is not echoed, so it is not in here; the
/// text is never logged. The outcome is recorded when it is known: once the
/// login was accepted, the output is gone but the outcome stays.
/// Re-reading the emptied output recorded a working session as ended before
/// the login.
final class SFTPOutput: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes: [UInt8] = []
    private var stopped = false
    private var accepted = false

    func append(_ chunk: [UInt8]) {
        lock.lock()
        defer { lock.unlock() }
        guard !stopped else { return }
        bytes += chunk.prefix(max(0, 65_536 - bytes.count))
    }

    /// The outcome: `.authenticated` once the login was accepted, else
    /// read from what `sftp` showed (`SSHOutcome.readSFTP`).
    func outcome(exitCode: Int32?) -> SSHOutcome? {
        lock.lock()
        defer { lock.unlock() }
        if accepted { return .authenticated }
        return SSHOutcome.readSFTP(output: String(decoding: bytes, as: UTF8.self), exitCode: exitCode)
    }

    /// The login was accepted: the outcome is kept, the output dropped.
    func loginAccepted() {
        lock.lock()
        accepted = true
        stopped = true
        bytes = []
        lock.unlock()
    }

    /// Nothing more is kept. A known outcome stays.
    func stop() {
        lock.lock()
        stopped = true
        bytes = []
        lock.unlock()
    }
}

extension TelnetChannel: TerminalChannel {
    public func hangUp() { close() }
    public func end() { close() }
}

/// The core's attempt of one running connection. Its answer is recorded
/// once: accepted when the login is seen, else when OpenSSH ends. The
/// connection's typed password and host key are forgotten at the end.
@MainActor
final class PendingAttempt {
    let logins: Logins
    let token: UInt64
    let connection: UInt64
    let emergency: Bool
    private var done = false

    init(logins: Logins, token: UInt64, connection: UInt64, emergency: Bool) {
        self.logins = logins
        self.token = token
        self.connection = connection
        self.emergency = emergency
    }

    /// Records `result` once, and returns a use of emergency access that
    /// worked.
    @discardableResult
    func finish(_ result: LoginResult) async -> EmergencyUseInfo? {
        let (logins, token) = (logins, token)
        var used: EmergencyUseInfo?
        if !done {
            done = true
            let record = await offMain { try? logins.finishAttempt(token: token, result: result) }
            DebugBridge.log("logins recorded result=\(result) stopped=\(record?.stopped ?? false) nothing-sent=\(record?.nothingSent ?? false)")
            used = record?.emergencyUse
        }
        return used
    }

    /// OpenSSH ended: records its answer if not yet, and forgets the
    /// connection's typed password and host key.
    func ended(_ result: LoginResult) async {
        await finish(result)
        let (logins, connection) = (logins, connection)
        await offMain { logins.disconnect(connection: connection) }
    }

    /// OpenSSH never started: nothing was sent.
    func abandon() {
        guard !done else { return }
        done = true
        let (logins, token, connection) = (logins, token, connection)
        Task.detached { logins.cancelAttempt(token: token); logins.disconnect(connection: connection) }
    }
}
