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

/// One SSH session in a tab: the connection bar, which always says the
/// state in words, and the terminal. It starts the system's OpenSSH client
/// in a pseudo-terminal (the shell's adapter; ADR 0001), with the options of
/// prototype 5 and a strict host key check against Leyline's own known_hosts.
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
    private let statusIcon = NSImageView()
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let targetLabel = NSTextField(labelWithString: "")
    private let actionButton = NSButton(title: "", target: nil, action: nil)
    private let disconnectButton = NSButton(title: "", target: nil, action: nil)

    /// The running OpenSSH, behind a lock: the terminal's replies to
    /// queries reach it from the PTY queue.
    private let slot = PTYProcessSlot()
    private var process: PTYProcess? {
        get { slot.process }
        set { slot.process = newValue }
    }
    private var folder: URL?
    private var logFile: URL?
    private var record: SessionRecord?
    private var pollTask: Task<Void, Never>?
    private let ptyQueue = DispatchQueue(label: "leyline.ssh.pty", qos: .userInitiated)

    init(workspace: LoadedWorkspace, file: String, target: SshTarget, resourceName: String, accessName: String) {
        workspaceID = workspace.id
        workspaceDataID = workspace.tree.workspace.id ?? workspace.url.path
        self.file = file
        self.target = target
        self.resourceName = resourceName
        self.accessName = accessName
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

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
        terminal.setAccessibilityLabel(LSf("Terminal, %@", resourceName))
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
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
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
        disconnectButton.bezelStyle = .push
        disconnectButton.controlSize = .small
        disconnectButton.title = LS("Disconnect")
        disconnectButton.target = self
        disconnectButton.action = #selector(disconnect(_:))
        disconnectButton.setAccessibilityIdentifier("ssh.disconnect")

        let texts = NSStackView(views: [statusLabel, targetLabel])
        texts.orientation = .vertical
        texts.alignment = .leading
        texts.spacing = 1
        let bar = NSStackView(views: [statusIcon, texts, NSView(), disconnectButton, actionButton])
        bar.orientation = .horizontal
        bar.alignment = .centerY
        bar.spacing = 8
        bar.edgeInsets = NSEdgeInsets(top: 6, left: 12, bottom: 6, right: 12)
        bar.translatesAutoresizingMaskIntoConstraints = false
        // The bar keeps the height of its contents; the terminal takes the rest.
        // Without this the vertical layout is ambiguous and the terminal can
        // end up with no height at all.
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

    override func viewDidAppear() {
        super.viewDidAppear()
        if state.isRunning { view.window?.makeFirstResponder(terminal) }
    }

    /// The symbol for the tab.
    var symbol: String {
        switch state {
        case .connected: "terminal"
        case .connecting, .checkingHostKey: "terminal"
        case .stopped(_, true): "exclamationmark.octagon"
        default: "terminal"
        }
    }

    private func stateChanged() {
        guard isViewLoaded else { return }
        let (text, symbolName, tint): (String, String, NSColor) = switch state {
        case .idle: (LS("Not connected"), "circle", .secondaryLabelColor)
        case .checkingHostKey: (LS("Checking the host key…"), "hourglass", .secondaryLabelColor)
        case .connecting: (LS("Connecting… Leyline tries this one login once."), "hourglass", .secondaryLabelColor)
        case .connected: (LS("Connected"), "circle.fill", .systemGreen)
        case let .ended(outcome): Self.describe(outcome)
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
        actionButton.isHidden = state.isRunning || state == .checkingHostKey || {
            if case .stopped(_, true) = state { return true }
            return false
        }()
        terminal.acceptsInput = state.isRunning
        view.setAccessibilityLabel(text)
        onStateChange?()
        DebugBridge.log("ssh state \(debugState)")
    }

    /// The text for an ended connection, its symbol and colour.
    static func describe(_ outcome: SSHOutcome) -> (String, String, NSColor) {
        switch outcome {
        case .authenticated: (LS("Disconnected"), "circle", .secondaryLabelColor)
        case .rejected: (LS("The server rejected the login. Leyline stopped after one attempt and will not try again by itself."), "xmark.circle.fill", .systemRed)
        case .hostKeyRefused: (LS("OpenSSH refused the host key: it is not the one you confirmed. Nothing was sent."), "xmark.octagon.fill", .systemRed)
        case let .unreachable(reason): (LSf("The connection could not be made (%@).", reason), "exclamationmark.triangle.fill", .systemOrange)
        case let .other(code): (code.map { LSf("The connection ended (OpenSSH exit code %d).", $0) } ?? LS("The connection ended."), "circle", .secondaryLabelColor)
        }
    }

    // MARK: Connecting

    /// Asks for the login, checks the host key, and connects. Every
    /// connection, including a reconnection, starts here with a person's
    /// choice (ADR 0004: nothing is tried again by itself).
    func connect() {
        guard !state.isRunning, state != .checkingHostKey else { return }
        if case .stopped(_, true) = state { return }
        Task {
            guard let choice = await SSHLoginForm.ask(target: target, resourceName: resourceName, accessName: accessName,
                                                      previous: lastChoice, window: view.window) else {
                DebugBridge.log("ssh login cancelled")
                return
            }
            lastChoice = choice
            await checkHostKeyAndStart(choice)
        }
    }

    @objc func connectAgain(_ sender: Any?) { connect() }

    private func checkHostKeyAndStart(_ choice: SSHLoginChoice) async {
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
            start(choice, alias: alias, key: key)
        case let .firstUse(key, matches, addressChanged):
            guard await SSHHostKeyAlerts.confirmFirstUse(key: key, matchesExpected: matches, addressChanged: addressChanged,
                                                         resourceName: resourceName, target: targetText, window: view.window) else {
                state = .idle
                return
            }
            do {
                try SSHLocal.knownHosts.confirm(key, for: alias, entry: entry)
            } catch {
                state = .stopped(LS("Leyline could not save the confirmed host key, so it did not connect."), hard: false)
                return
            }
            DebugBridge.log("ssh host key confirmed \(key.fingerprint)")
            start(choice, alias: alias, key: key)
        case let .notExpected(key, expected, confirmedBefore):
            let text = confirmedBefore
                ? LSf("Leyline stopped: the host key that you confirmed earlier, %@, is not one that the workspace expects now (%@). The key you confirmed may belong to another device that answered at this address. Nothing was sent.",
                      key.fingerprint, expected.map(D).joined(separator: ", "))
                : LSf("Leyline stopped: the device offers host key %@, which is not one that the workspace expects (%@). Nothing was sent.",
                      key.fingerprint, expected.map(D).joined(separator: ", "))
            state = .stopped(text, hard: true)
            await SSHHostKeyAlerts.stop(title: LS("The host key is not the expected one"), text: text, window: view.window)
        case let .changed(confirmedKey, offeredKey):
            let text = LSf("Leyline stopped: the host key changed. You confirmed %@; the device now offers %@. Another device may be answering at this address. Nothing was sent, and this version offers no way to accept the new key.",
                           confirmedKey.fingerprint, offeredKey.fingerprint)
            state = .stopped(text, hard: true)
            await SSHHostKeyAlerts.stop(title: LS("The host key changed"), text: text, window: view.window)
        case .unreachable:
            // No answer is not a changed key: a soft stop, and Reconnect
            // works once the device answers again.
            state = .stopped(LSf("%@ cannot be reached: Leyline could not read its host key, so it did not connect. Check that the device is on and that the network or VPN to it works, then reconnect.",
                                 targetText), hard: false)
        }
    }

    private func start(_ choice: SSHLoginChoice, alias: String, key: SSHPublicKey) {
        let folder: URL
        do {
            folder = try SSHLocal.makeConnectionFolder()
            try SSHLocal.writePrivate(KnownHostsStore.line(alias: alias, key: key) + "\n", to: folder.appendingPathComponent("known_hosts"))
        } catch {
            state = .stopped(LS("Leyline could not prepare the connection."), hard: false)
            return
        }
        let method: SSHLoginMethod
        var fingerprint: String?
        switch choice.method {
        case .password:
            method = .password
        case let .agentKey(agentKey):
            guard let socket = SSHLocal.agentSocket else {
                cleanUp(folder)
                state = .stopped(LS("No SSH agent is available, so the key cannot be used."), hard: false)
                return
            }
            let pub = folder.appendingPathComponent("key.pub")
            do { try SSHLocal.writePrivate(agentKey.publicKeyLine + "\n", to: pub) } catch {
                cleanUp(folder)
                state = .stopped(LS("Leyline could not prepare the connection."), hard: false)
                return
            }
            method = .agentKey(publicKeyFile: pub.path, agentSocket: socket)
            fingerprint = agentKey.fingerprint
        }
        let log = folder.appendingPathComponent("ssh.log")
        let input = SSHCommandInput(host: target.host, port: target.port, user: choice.user, method: method, hostKeyAlias: alias,
                                    hostKeyAlgorithms: key.hostKeyAlgorithms,
                                    knownHostsFile: folder.appendingPathComponent("known_hosts").path,
                                    logFile: log.path, home: folder.path)
        let arguments: [String]
        do { arguments = try SSHCommand.arguments(input) } catch {
            cleanUp(folder)
            state = .stopped(LS("Leyline refused these connection values."), hard: false)
            return
        }
        // A fresh screen for each connection.
        terminal.receive(Array("\u{1b}[2J\u{1b}[H".utf8))
        let size = terminal.gridSize
        let view = terminal!
        let rec = SessionRecord(id: UUID(), start: Date(), workspaceID: workspaceDataID, resourceID: target.resourceId,
                                accessID: target.accessId, account: choice.user,
                                method: fingerprint == nil ? .password : .agentKey, keyFingerprint: fingerprint,
                                emergency: target.emergency)
        do {
            let p = try PTYProcess(
                program: SSHCommand.program, arguments: arguments,
                environment: SSHCommand.environment(home: folder.path, language: "en_US.UTF-8"),
                cols: UInt16(size.cols), rows: UInt16(size.rows), queue: ptyQueue,
                onData: { bytes in view.receive(bytes) },
                onExit: { [weak self] status in
                    // The folder and the record are ended here, not by the
                    // tab, so they are also ended when the tab is gone.
                    Task { @MainActor in
                        let outcome = Self.finish(status: status, folder: folder, log: log, record: rec.id)
                        self?.processEnded(outcome)
                    }
                })
            process = p
        } catch {
            cleanUp(folder)
            state = .stopped(LS("OpenSSH could not be started."), hard: false)
            return
        }
        self.folder = folder
        logFile = log
        record = rec
        SSHLocal.sessionLog.started(rec)
        DebugBridge.log("ssh started folder=\(folder.lastPathComponent)")
        state = .connecting
        self.view.window?.makeFirstResponder(terminal)
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                guard let self, self.state == .connecting, let log = self.logFile else { return }
                let text = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
                if SSHOutcome.read(log: text, exitCode: nil) == .authenticated {
                    self.state = .connected
                    return
                }
            }
        }
    }

    /// After OpenSSH ended: reads the outcome, removes the connection's
    /// folder and ends the session record. Needs no tab.
    static func finish(status: Int32, folder: URL, log: URL, record: UUID) -> SSHOutcome {
        let text = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        let outcome = SSHOutcome.read(log: text, exitCode: PTYProcess.exitCode(status)) ?? .other(code: nil)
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
        record = nil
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
            case .tab: LS("Closing the tab ends the SSH session.")
            case .workspace: LS("Closing the workspace ends the SSH session, and any command still running in it.")
            case .quit: LS("Quitting Leyline ends the SSH session, and any command still running in it.")
            }
        } else {
            alert.messageText = LSf("Disconnect all SSH sessions (%lld)?", Int64(sessions.count))
            alert.informativeText = reason == .quit
                ? LS("Quitting Leyline ends these SSH sessions, and any command still running in them.")
                : LS("Closing the workspace ends these SSH sessions, and any command still running in them.")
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
        process?.terminate()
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
        case .connecting: "connecting"
        case .connected: "connected"
        case let .ended(o): "ended:\(Self.resultName(o))"
        case let .stopped(_, hard): hard ? "stopped-hard" : "stopped"
        }
        return "state=\(name) target=\(targetText.debugDescription)"
    }
}
