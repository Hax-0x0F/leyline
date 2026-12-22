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
    /// The network stopped it before OpenSSH ran: no address for the name,
    /// or no answer.
    case unreachable(String)

    var isRunning: Bool { self == .connecting || self == .connected }

    /// The connection failed on the network. Connecting again may work; a
    /// choice of login cannot help.
    var isNetworkFailure: Bool {
        switch self {
        case .unreachable, .ended(.unreachable): true
        default: false
        }
    }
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
    /// The margin around the terminal's text, inside its background.
    static let terminalInset = CGSize(width: 10, height: 6)
    let workspaceID: UUID
    let workspaceDataID: String
    let file: String
    let target: SshTarget
    let resourceName: String
    let accessName: String
    let sessionID = UUID()

    private(set) var state: SSHState = .idle { didSet { stateChanged() } }
    private(set) var lastChoice: SSHLoginChoice?
    /// Why the server refused the last login (`SSHState.ended(.rejected)`),
    /// and whether the core stopped the access entry after it. Set before
    /// the state.
    private(set) var refusal: SSHRefusal?
    private var refusalStopped = false
    /// The key exchange that OpenSSH negotiated for the last SSH connection
    /// (`SSHKeyExchange`), shown under the target. SFTP and Telnet have none.
    private(set) var keyExchange: String?
    /// Called when the state changes, so the tab's symbol can follow.
    var onStateChange: (() -> Void)?

    let engine = TerminalEngine(cols: 80, rows: 24)
    private(set) var terminal: TerminalView!
    private var statusIcon: NSImageView { bar.icon }
    private var statusLabel: NSTextField { bar.stateLabel }
    private var targetLabel: NSTextField { bar.targetLabel }
    private(set) lazy var bar = ConnectionBar(buttons: [disconnectButton, logInAsButton, actionButton])
    private let actionButton = NSButton(title: "", target: nil, action: nil)
    /// Log In As…: the picker on request, beside Connect, Reconnect and Log
    /// In Again (not for Telnet, which gets no login from Leyline).
    private let logInAsButton = NSButton(title: "", target: nil, action: nil)
    private let disconnectButton = NSButton(title: "", target: nil, action: nil)
    /// Over an empty terminal when no session runs, so a failed connection
    /// does not leave a blank terminal that looks ready for typing (issue
    /// #89; HIG, Feedback: tell people the state; the bar says why).
    let placeholder = NSTextField(labelWithString: "")
    /// What the tab shows while no session is on screen, and while it
    /// connects (ADR 0033, section 2).
    let overlay = SessionOverlayHost()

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
        terminal.contentInset = Self.terminalInset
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

        actionButton.bezelStyle = .push
        actionButton.controlSize = .small
        ContentBar.makePrimary(actionButton)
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
        // The bar's height follows its contents at the width it has (see
        // `ConnectionBar`); the terminal takes the rest.
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.setAccessibilityElement(true)
        bar.setAccessibilityRole(.group)
        bar.setAccessibilityLabel(LS("Connection"))
        bar.setAccessibilityIdentifier("ssh.bar")
        let line = NSBox()
        line.boxType = .separator
        line.translatesAutoresizingMaskIntoConstraints = false

        placeholder.translatesAutoresizingMaskIntoConstraints = false
        placeholder.textColor = .secondaryLabelColor
        placeholder.alignment = .center
        placeholder.lineBreakMode = .byWordWrapping
        placeholder.maximumNumberOfLines = 0
        placeholder.setAccessibilityIdentifier("ssh.placeholder")

        root.addSubview(bar)
        root.addSubview(line)
        root.addSubview(terminal)
        root.addSubview(placeholder)
        overlay.install(in: root, over: terminal)
        overlay.model.connect = { [weak self] in self?.connectAgain(nil) }
        overlay.model.cancel = { [weak self] in self?.disconnect(nil) }
        overlay.model.close = { [weak self] in
            guard let self else { return }
            NSApp.sendAction(#selector(MainWindowController.closeTab(_:)), to: nil, from: self)
        }
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: root.topAnchor),
            bar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            line.topAnchor.constraint(equalTo: bar.bottomAnchor),
            line.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            // The terminal's background reaches the tab's edges, and its
            // text keeps a margin inside it (issue #75; HIG, Layout: content
            // needs room from the window's edges).
            terminal.topAnchor.constraint(equalTo: line.bottomAnchor),
            terminal.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            terminal.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            terminal.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            terminal.heightAnchor.constraint(greaterThanOrEqualToConstant: terminal.cellSize.height * 2 + 2 * Self.terminalInset.height),
            placeholder.centerXAnchor.constraint(equalTo: terminal.centerXAnchor),
            placeholder.centerYAnchor.constraint(equalTo: terminal.centerYAnchor),
            placeholder.widthAnchor.constraint(lessThanOrEqualTo: terminal.widthAnchor, constant: -40),
        ])
        view = root
        TerminalSettingsStore.shared.attach(terminal, overlay: placeholder)
        stateChanged()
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
        case .ended(.unreachable(SSHOutcome.unresolvedName)): (Self.unresolvedText(target.host), Self.failedSymbol, .systemRed)
        case .ended(.rejected) where refusal != nil: (Self.refusalText(refusal!, stopped: refusalStopped), Self.failedSymbol, .systemRed)
        case let .ended(outcome): Self.describe(outcome, kind: kind)
        case let .unreachable(reason): (reason, Self.failedSymbol, .systemRed)
        case let .stopped(reason, hard): (reason, hard ? "xmark.octagon.fill" : Self.failedSymbol, .systemRed)
        }
        statusIcon.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)
        statusIcon.contentTintColor = tint
        disconnectButton.isHidden = !state.isRunning
        switch state {
        case .idle: actionButton.title = LS("Connect…")
        case .ended(.rejected): actionButton.title = LS("Log In Again…")
        default: actionButton.title = LS("Reconnect…")
        }
        actionButton.isHidden = !canConnect
        // After a refusal, Log In Again… opens the picker (`connectAgain`):
        // a second button that does the same would only ask which to use
        // (issue #89).
        logInAsButton.isHidden = !canLogInAs || state == .ended(.rejected)
        terminal.showsCursor = state.isRunning
        updatePlaceholder()
        updateOverlay(message: text)
        // After the buttons: the bar's height depends on which of them show.
        bar.set(state: text, target: barTarget)
        terminal.acceptsInput = state.isRunning
        view.setAccessibilityLabel(text)
        onStateChange?()
        DebugBridge.log("ssh state \(debugState)")
    }

    /// The overlay: name, address, what went wrong, and Connect or Reconnect
    /// over an empty terminal with no session; the step and Cancel while it
    /// connects. A session that ended keeps its text and the bar's buttons.
    private func updateOverlay(message: String) {
        let model = overlay.model
        let empty = engine.screenText().allSatisfy(\.isWhitespace)
        model.name = resourceName
        model.address = targetText
        switch state {
        case .checkingHostKey, .choosingLogin, .connecting:
            model.phase = .connecting
            model.step = message
        case .connected:
            model.phase = .hidden
        case .idle:
            model.phase = empty ? .notConnected : .hidden
            model.message = nil
            model.connectTitle = L("Connect")
        case .ended, .unreachable, .stopped:
            model.phase = empty ? .notConnected : .hidden
            model.message = message
            model.connectTitle = state == .ended(.rejected) ? LS("Log In Again…") : L("Reconnect")
        }
        model.canConnect = canConnect
        overlay.update()
    }

    /// Shows the placeholder over an empty terminal while no session runs.
    /// A session that ended keeps its text, and no placeholder covers it.
    private func updatePlaceholder() {
        // The overlay says it now.
        let empty = false
        placeholder.isHidden = !empty
        guard empty else { return }
        placeholder.stringValue = switch state {
        case .idle, .checkingHostKey, .choosingLogin: LS("No session in this tab.")
        default: LS("No session in this tab. The bar above says what happened.")
        }
    }

    /// The bar's second part: the target and access entry, then the key
    /// exchange on a line of its own once it is known.
    var barTarget: String {
        let target = LSf("%@ · %@", targetText, accessName)
        guard let keyExchange else { return target }
        // `ConnectionBar.wrappable` looks at the end of the whole text, so
        // the first line gets it here.
        return ConnectionBar.wrappable(target) + "\n" + LSf("Key exchange: %@", keyExchange)
    }

    /// Every connection that failed shows the same symbol and colour: a
    /// name that does not resolve, a device that does not answer and a
    /// refused login are all errors (issue #89; HIG, Color: use colour
    /// consistently, and never as the only way to tell states apart: the
    /// text says what happened). A hard stop, with no way around it, has the
    /// octagon. A connection without encryption that works is a warning, in
    /// orange.
    static let failedSymbol = "xmark.circle.fill"

    /// The text for an ended connection, its symbol and colour.
    static func describe(_ outcome: SSHOutcome, kind: TerminalKind = .ssh) -> (String, String, NSColor) {
        switch outcome {
        case let .other(code) where kind != .ssh:
            (code.map { LSf("The connection ended (exit code %d).", $0) } ?? LS("The connection ended."), "circle", .secondaryLabelColor)
        case .authenticated: (LS("Disconnected"), "circle", .secondaryLabelColor)
        case .rejected: (LS("The server rejected the login. Leyline stopped after one attempt and will not try again by itself."), failedSymbol, .systemRed)
        case .hostKeyRefused: (LS("OpenSSH refused the host key: it is not the one you confirmed. Nothing was sent."), "xmark.octagon.fill", .systemRed)
        case .unreachable(SSHOutcome.refusedConnection): (LS("The device answered and refused the connection. The port may be wrong, or the service is down."), failedSymbol, .systemRed)
        case let .unreachable(reason): (LSf("The connection could not be made (%@).", reason), failedSymbol, .systemRed)
        case let .other(code): (code.map { LSf("The connection ended (OpenSSH exit code %d).", $0) } ?? LS("The connection ended."), "circle", .secondaryLabelColor)
        }
    }

    /// Why the server refused the login, in words (issue #94): a password
    /// that cannot work on this server is not a wrong password. `stopped`:
    /// the core stopped the access entry, so nothing tries it again until a
    /// person chooses.
    static func refusalText(_ refusal: SSHRefusal, stopped: Bool) -> String {
        let after = stopped ? " " + LS("Leyline stopped after this one attempt and will not try again by itself.") : ""
        return switch refusal {
        case .refused(.key): LS("The server did not accept this key for this account.") + after
        case .refused: LS("The server rejected the password.") + after
        case .keysOnly:
            LS("This server accepts only keys; a password cannot work. Nothing was sent. Add your key to the SSH agent, then log in again with it.")
        case .noKeys: LS("This server does not accept keys for this account; log in with a password. Nothing was sent.")
        case let .noMethodInCommon(methods):
            LSf("This server accepts only %@, which Leyline does not offer. Nothing was sent.",
                D(String(methods.joined(separator: ", ").prefix(120))))
        case .keyboardInteractiveOnly:
            LS("This server takes the password only through keyboard-interactive, which this form does not offer. Nothing was sent.")
        case .notAPasswordPrompt:
            LS("The server asked for something other than the password, such as a one-time code. Leyline answers only a password prompt, so nothing was sent.")
        case .moreThanOneQuestion:
            LS("The server asked more than one question, such as a one-time code after the password. Leyline answers only one password prompt, so this login cannot work here.") + after
        }
    }

    /// A name with no address: neither the device nor its key is the
    /// problem.
    static func unresolvedText(_ host: String) -> String {
        LSf("The host name “%@” was not found. Check how it is spelled in the access entry. A name from a private network may need its VPN.", D(host))
    }

    /// A port that refuses: the device is on and answers, so it is neither
    /// off nor out of reach; the port or the service is the question.
    static func refusedText(_ target: String) -> String {
        LSf("The device at %@ answered and refused the connection. The port may be wrong, or the service is down. Leyline did not connect.", target)
    }

    // MARK: Connecting

    /// Whether a person can connect now: Connect…, Reconnect… or Log In
    /// Again…. Not while running or choosing, and not after a hard stop.
    var canConnect: Bool {
        if case .stopped(_, true) = state { return false }
        return !state.isRunning && state != .checkingHostKey && state != .choosingLogin
    }

    /// Whether Log In As… is offered: as connecting, for SSH and SFTP, but
    /// not after a network failure, where the login is not the problem.
    var canLogInAs: Bool { kind != .telnet && canConnect && !state.isNetworkFailure }

    /// Log In As…: connects with the picker opened on the person's request
    /// (ADR 0004), the way to choose an emergency login.
    @objc func logInAs(_ sender: Any?) { connect(logInAs: true) }

    /// Names this tab in the Debug bridge's list of open alerts.
    var alertOwner: String { "\(resourceName) / \(accessName)" }

    /// Checks the host key, chooses the login through the core, and
    /// connects. Every connection, including a reconnection, starts here
    /// with a person's click (ADR 0004: nothing is tried again by itself).
    /// The host key comes first: a password never goes out before it is
    /// confirmed for this connection (decided on 2026-12-02).
    func connect(logInAs: Bool = false) {
        guard canConnect else { return }
        ReachabilityCenter.shared.personConnects(to: target.host)
        // The last connection's key exchange and refusal say nothing about
        // the next.
        keyExchange = nil
        refusal = nil
        refusalStopped = false
        if kind == .telnet {
            Alerts.task(owner: alertOwner) { [self] in
                guard await confirmPlainText() else {
                    DebugBridge.log("telnet consent cancelled")
                    return
                }
                startTelnet()
            }
            return
        }
        Alerts.task(owner: alertOwner) { [self] in
            guard let key = await checkHostKey() else { return }
            guard let workspace else { return }
            switch await LoginsHub.shared.logins(for: workspace, retry: true) {
            case let .success(logins):
                await chooseAndStart(logins: logins, key: key, logInAs: logInAs)
            case let .failure(error):
                // Without the core's logins (no workspace id, or local
                // state that cannot be read), only what needs no secret
                // from Leyline is offered: the manual form, which says why.
                DebugBridge.log("logins unavailable \(error)")
                // The host key is done: the bar says what happens now.
                state = .choosingLogin
                guard let choice = await SSHLoginForm.ask(target: target, resourceName: resourceName, accessName: accessName,
                                                          previous: lastChoice, window: view.window,
                                                          note: LoginsHub.unavailableText(error)) else {
                    state = .idle
                    DebugBridge.log("ssh login cancelled")
                    return
                }
                lastChoice = choice
                start(user: choice.user, launch: launch(choice.method), key: key)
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
        /// Only from the manual login form, without the core's logins.
        case typedInTerminal
        /// One key from the agent.
        case agentKey(SSHPublicKey)
        /// A password that Leyline hands to the askpass helper, through the
        /// `password` method, or through `keyboard-interactive` for a
        /// server that does not list `password` (issue #94).
        case handedPassword(socket: String, keyboardInteractive: Bool)

        var offered: SSHRefusal.Offered {
            switch self {
            case .typedInTerminal: .password
            case .agentKey: .key
            case let .handedPassword(_, interactive): interactive ? .keyboardInteractive : .password
            }
        }
    }

    /// Follows the core's steps for this connection, then starts OpenSSH
    /// with the one attempt.
    private func chooseAndStart(logins: Logins, key: SSHPublicKey, logInAs: Bool) async {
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
        case let .ready(token, info):
            let pending = PendingAttempt(logins: logins, token: token, connection: connection, emergency: info.emergency)
            let launch: Launch
            if info.deliversPassword {
                switch await offMain({ Result { try logins.handPassword(token: token) } }) {
                case let .success(path):
                    launch = .handedPassword(socket: path, keyboardInteractive: false)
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
            start(user: info.user, launch: launch, key: key, attempt: pending)
        }
    }

    /// Connect…, Reconnect… and Log In Again…. After a refusal that the core
    /// did not record, because nothing was sent (a password for a server
    /// that accepts only keys), auto would choose the same login again: the
    /// picker opens instead. After a recorded one, the core opens it anyway.
    @objc func connectAgain(_ sender: Any?) {
        connect(logInAs: state == .ended(.rejected) && !refusalStopped && kind != .telnet)
    }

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
                // As OpenSSH ended by the person before the login: "The
                // connection ended.", recorded as ended-before-login.
                case .cancelled: .other(code: nil)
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
    /// workspace's expected keys; asks on first use. Returns the confirmed
    /// key, or `nil` after a stop or a cancel. The store keeps it under its
    /// alias; the connection's own known_hosts names the host
    /// (`SSHCommand.knownHostsLine`).
    private func checkHostKey() async -> SSHPublicKey? {
        state = .checkingHostKey
        let alias = HostKeyAlias.make(workspace: workspaceDataID, resource: target.resourceId, access: target.accessId,
                                      host: target.host, port: target.port)
        let entry = HostKeyAlias.entry(workspace: workspaceDataID, resource: target.resourceId, access: target.accessId)
        let (offered, scanFailure) = await SSHLocal.scanHostKeys(host: target.host, port: target.port)
        let confirmed = SSHLocal.knownHosts.key(for: alias)
        let addressChanged = confirmed == nil && SSHLocal.knownHosts.hasKey(forEntry: entry, otherThan: alias)
        switch HostKeyDecision.decide(confirmed: confirmed, offered: offered, expected: target.expectedHostKeys,
                                      addressChanged: addressChanged) {
        case let .known(key):
            return key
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
            return key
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
            // No answer is not a changed key: Reconnect works once the
            // device answers again.
            switch scanFailure {
            case .unresolvedName: state = .unreachable(Self.unresolvedText(target.host))
            case .refused: state = .unreachable(Self.refusedText(targetText))
            case .noAnswer:
                state = .unreachable(LSf("%@ cannot be reached: Leyline could not read its host key, so it did not connect. Check that the device is on and that the network or VPN to it works, then reconnect.",
                                         targetText))
            }
            return nil
        }
    }

    /// Starts OpenSSH with one login. `continuing`: the session record of
    /// a first run that ended before anything was sent, which this run
    /// carries on (keyboard-interactive, `followUp`).
    private func start(user: String, launch: Launch, key: SSHPublicKey, attempt: PendingAttempt? = nil,
                       continuing: SessionRecord? = nil) {
        // Whatever stops before OpenSSH runs: nothing was sent.
        let abandon = { attempt?.abandon() }
        let folder: URL
        do {
            folder = try SSHLocal.makeConnectionFolder()
            try SSHLocal.writePrivate(SSHCommand.knownHostsLine(host: target.host, port: target.port, key: key) + "\n",
                                      to: folder.appendingPathComponent("known_hosts"))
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
        case let .handedPassword(socket, interactive):
            method = interactive ? .keyboardInteractive : .password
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
        let input = SSHCommandInput(host: target.host, port: target.port, user: user, method: method,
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
        let rec = continuing ?? SessionRecord(id: UUID(), start: Date(), workspaceID: workspaceDataID, resourceID: target.resourceId,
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
                        let (outcome, text) = Self.read(status: status, log: log, sftpOutput: output)
                        let refusal = outcome == .rejected
                            ? SSHRefusal.read(log: text, offered: launch.offered, nothingSent: nil) : nil
                        // A server that takes the password only through
                        // keyboard-interactive: OpenSSH never asked for it,
                        // so the same handed password goes once, through
                        // that method, on a second connection.
                        if refusal == .keyboardInteractiveOnly, case let .handedPassword(socket, false) = launch, let self {
                            Self.close(folder: folder, sftpOutput: output)
                            DebugBridge.log("ssh keyboard-interactive only, connecting once more folder=\(folder.lastPathComponent)")
                            self.followUp { self.start(user: user, launch: .handedPassword(socket: socket, keyboardInteractive: true),
                                                      key: key, attempt: attempt, continuing: rec) }
                            return
                        }
                        Self.finish(outcome: outcome, folder: folder, sftpOutput: output, record: rec.id)
                        // The core records the server's answer, also when
                        // the tab is gone.
                        let record = await attempt?.ended(LoginRules.result(outcome))
                        let read = refusal.map { _ in
                            SSHRefusal.read(log: text, offered: launch.offered, nothingSent: record?.nothingSent)
                        }
                        self?.processEnded(outcome, refusal: read, stopped: record?.stopped ?? false)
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
        if continuing == nil { SSHLocal.sessionLog.started(rec) }
        DebugBridge.log("ssh started folder=\(folder.lastPathComponent)")
        state = .connecting
        self.view.window?.makeFirstResponder(terminal)
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                guard let self, self.state == .connecting, let log = self.logFile else { return }
                let text = self.sftpOutput == nil ? (try? String(contentsOf: log, encoding: .utf8)) ?? "" : ""
                let outcome = if let output = self.sftpOutput {
                    output.outcome(exitCode: nil)
                } else {
                    SSHOutcome.read(log: text, exitCode: nil)
                }
                if outcome == .authenticated {
                    // Set before the state, which redraws the bar.
                    if self.kind == .ssh { self.keyExchange = SSHKeyExchange.read(log: text) }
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

    /// After OpenSSH ended: the outcome, and the text it was read from (the
    /// log, or what `sftp` showed), for `SSHRefusal`. The text is only read,
    /// never shown or logged. Needs no tab.
    static func read(status: Int32, log: URL, sftpOutput: SFTPOutput?) -> (SSHOutcome, String) {
        let code = PTYProcess.exitCode(status)
        if let sftpOutput {
            return (sftpOutput.outcome(exitCode: code) ?? .other(code: nil), sftpOutput.text)
        }
        let text = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        return (SSHOutcome.read(log: text, exitCode: code) ?? .other(code: nil), text)
    }

    /// Removes the connection's folder and ends the session record. Needs
    /// no tab.
    static func finish(outcome: SSHOutcome, folder: URL, sftpOutput: SFTPOutput?, record: UUID) {
        close(folder: folder, sftpOutput: sftpOutput)
        SSHLocal.sessionLog.ended(record, at: Date(), result: resultName(outcome))
        DebugBridge.log("ssh ended folder=\(folder.lastPathComponent) result=\(resultName(outcome))")
    }

    /// Removes the folder of one run of OpenSSH, and what `sftp` showed.
    static func close(folder: URL, sftpOutput: SFTPOutput?) {
        sftpOutput?.stop()
        try? FileManager.default.removeItem(at: folder)
    }

    /// Clears the first run's state and starts the second one at once: the
    /// state stays `connecting`, so the bar does not show a refusal between
    /// them.
    private func followUp(_ next: () -> Void) {
        pollTask?.cancel()
        pollTask = nil
        process = nil
        folder = nil
        logFile = nil
        sftpOutput = nil
        record = nil
        attempt = nil
        next()
    }

    private func processEnded(_ outcome: SSHOutcome, refusal: SSHRefusal? = nil, stopped: Bool = false) {
        pollTask?.cancel()
        pollTask = nil
        process = nil
        folder = nil
        logFile = nil
        sftpOutput = nil
        record = nil
        attempt = nil
        terminal.acceptsInput = false
        self.refusal = refusal
        refusalStopped = stopped
        state = .ended(outcome)
        if let refusal { DebugBridge.log("ssh refusal \(refusal.code) stopped=\(stopped)") }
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
    static func confirmEnding(_ sessions: [any RunningSessionTab], reason: Ending, window: NSWindow?) async -> Bool {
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
        case .unreachable: "stopped"
        }
        // What covers the empty terminal: the overlay's message or step.
        let placeholderText = overlay.model.phase == .hidden ? "-" : (overlay.model.message ?? overlay.model.step)
        return "state=\(name) target=\(targetText.debugDescription) kind=\(kind) kex=\(keyExchange ?? "-") "
            + "refusal=\(refusal?.code ?? "-") cursor=\(terminal?.showsCursor ?? false) placeholder=\(placeholderText.debugDescription)"
    }
}

extension SSHTabController: RunningSessionTab {
    var sessionIsRunning: Bool { state.isRunning }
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

    /// What `sftp` showed before the login was accepted, to read a refusal
    /// (`SSHRefusal`). Empty once the login was accepted or `stop()` ran.
    var text: String {
        lock.lock()
        defer { lock.unlock() }
        return String(decoding: bytes, as: UTF8.self)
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
    /// The core's answer, once recorded.
    private(set) var record: AttemptRecord?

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
            self.record = record
            DebugBridge.log("logins recorded result=\(result) stopped=\(record?.stopped ?? false) nothing-sent=\(record?.nothingSent ?? false)")
            used = record?.emergencyUse
        }
        return used
    }

    /// OpenSSH ended: records its answer if not yet, and forgets the
    /// connection's typed password and host key. Returns the core's answer:
    /// whether it stopped the entry, and whether nothing was sent.
    @discardableResult
    func ended(_ result: LoginResult) async -> AttemptRecord? {
        await finish(result)
        let (logins, connection) = (logins, connection)
        await offMain { logins.disconnect(connection: connection) }
        return record
    }

    /// OpenSSH never started: nothing was sent.
    func abandon() {
        guard !done else { return }
        done = true
        let (logins, token, connection) = (logins, token, connection)
        Task.detached { logins.cancelAttempt(token: token); logins.disconnect(connection: connection) }
    }
}
