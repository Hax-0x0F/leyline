import Foundation
import IOSurface
import LeylineFFI
import LeylineKit
import LeylineRDP

/// The state of an RDP tab's connection, shown as text in its bar.
enum RDPState: Equatable {
    /// Not connected: nothing started yet, or the person cancelled.
    case idle
    /// A first connection reads the server's identity, without a login.
    case checkingIdentity
    /// The identity is confirmed; the login is being chosen (ADR 0004).
    case choosingLogin
    /// The helper runs and the login is not accepted yet.
    case connecting
    case connected
    /// The link was lost: the reconnect prompt asks, or the attempts start.
    case connectionLost
    case reconnecting(attempt: Int, of: Int)
    case ended(RDPTabOutcome)
    /// Leyline did not connect, and says why. `hard` stops have no way
    /// around them in this version.
    case stopped(String, hard: Bool)

    /// A session runs: Disconnect ends it, closing the tab asks first.
    var isRunning: Bool {
        switch self {
        case .connecting, .connected, .connectionLost, .reconnecting: true
        default: false
        }
    }
}

/// How a session ended, for the bar.
enum RDPTabOutcome: Equatable {
    /// The person disconnected.
    case disconnected
    /// The server ended the session, such as a logoff.
    case endedByServer
    /// The server refused the login or the account.
    case loginRefused(RDPOutcome)
    /// The server could not be reached, or the connection failed before the
    /// login.
    case unreachable
    /// The link was lost and no attempt brought it back, or the person did
    /// not reconnect.
    case lost
    /// The helper crashed or was killed.
    case helperFailed
    /// The password could not be read from its vault; nothing was sent.
    case noPassword(String)
    /// The server sent the session on to another host or port, which
    /// Leyline does not connect to; nothing went there. The text names it.
    case elsewhere(String)
    case other
}

/// The questions and stops that a person answers, in the native UI.
@MainActor
protocol RDPPrompts: AnyObject {
    /// First use: trust this key? `matchesExpected` is nil when the
    /// workspace lists no key.
    func trustFirstUse(_ fingerprints: RDPFingerprints, matchesExpected: Bool?) async -> Bool
    /// A hard stop: the server presents another key than the confirmed one.
    func identityChanged(confirmed: String, offered: RDPFingerprints) async
    /// A hard stop: the key is not one that the workspace expects.
    func notExpected(key: String, expected: [String], confirmedBefore: Bool) async
    /// A stop: the server tried to move the session to another server.
    /// The bar shows one short line; this holds the full reason.
    func redirectRefused(address: String) async
    /// The reconnect prompt after a lost link.
    func askReconnect() async -> Bool
    /// The session ended while the reconnect prompt was open: close it.
    func reconnectQuestionGone()
}

/// One login for one connection, chosen before the session starts. Its
/// password writer is called by the session only after the server's
/// certificate matched, once per matched attempt; until then no vault is
/// read. The core writes the password into the session's pipe, so the app
/// never holds it.
final class RDPPreparedLogin: @unchecked Sendable {
    let user: String
    let emergency: Bool
    let password: RDPPasswordWriter
    private let lock = NSLock()
    private var taken = false
    private var failure: RDPPasswordFailure?

    /// `hand` writes the password into the pipe for session attempt
    /// `attempt`, or says in words why it cannot. `matchedKey` is the key
    /// (`sha256/…`) that the helper reported the server presented when the
    /// certificate matched, or "" when it named none: the core compares it
    /// with the key the login was chosen for and gives nothing for another.
    init(user: String, emergency: Bool,
         hand: @escaping @Sendable (_ pipe: Int32, _ attempt: UInt32, _ matchedKey: String) -> RDPPasswordFailure?) {
        self.user = user
        self.emergency = emergency
        let box = Box()
        password = { pipe, attempt, matched in
            let failure = hand(pipe, attempt, RDPFingerprintText.spki(hex: matched.publicKeySHA256) ?? "")
            box.record(failure)
            return failure == nil
        }
        box.owner = self
    }

    /// Whether the session asked for the password (a vault was read).
    var passwordTaken: Bool { lock.lock(); defer { lock.unlock() }; return taken }
    /// Why the password could not be given, in words.
    var passwordFailure: RDPPasswordFailure? { lock.lock(); defer { lock.unlock() }; return failure }

    fileprivate func record(_ result: RDPPasswordFailure?) {
        lock.lock()
        taken = true
        if let result { failure = result }
        lock.unlock()
    }

    /// Passes a call of the password writer to its login, without a cycle.
    private final class Box: @unchecked Sendable {
        weak var owner: RDPPreparedLogin?
        func record(_ result: RDPPasswordFailure?) { owner?.record(result) }
    }

    // What the core records about the attempt, once, when the session
    // ends: a reconnection needs the attempt until then, so the core can
    // write the password again (`hand_rdp_password`). Set by the login's
    // maker. Call `finish` or `finishNow`, which run one of them once.
    var onEnded: @MainActor (_ result: LoginResult?) async -> Void = { _ in }
    /// The same record, made before it returns, for an app that quits: a
    /// task started then never runs. No reminder after emergency access.
    var onEndedNow: @MainActor (_ result: LoginResult?) -> Void = { _ in }
    private var finished = false

    /// Whether this is the first end of the attempt.
    private func claimEnd() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if finished { return false }
        finished = true
        return true
    }

    /// Records `result` with the core, once (`onEnded`); nil drops the
    /// attempt with nothing recorded. Later calls do nothing.
    @MainActor func finish(_ result: LoginResult?) async {
        guard claimEnd() else { return }
        await onEnded(result)
    }

    /// `finish` before it returns (`onEndedNow`), for an app that quits.
    @MainActor func finishNow(_ result: LoginResult?) {
        guard claimEnd() else { return }
        onEndedNow(result)
    }
}

/// Why no password could be given. Nothing was sent.
struct RDPPasswordFailure: Error, Sendable {
    /// The core's refusal, or nil when no pipe could be made for it.
    let hand: HandFailure?

    @MainActor var text: String {
        hand.map(SSHLoginFlow.handText) ?? LR("Leyline could not pass the password to the RDP session. Nothing was sent.")
    }
}

/// How the tab chooses a login: the core's steps in the native UI.
@MainActor
protocol RDPLoginSource: AnyObject {
    /// `key` is the server's confirmed key (`sha256/…`): the core gives an
    /// RDP password only to a session that matched it.
    func prepare(logInAs: Bool, key: String) async -> RDPLoginPreparation
}

enum RDPLoginPreparation {
    case ready(RDPPreparedLogin)
    case cancelled
    case refused(String)
}

/// What the switches share with the server. Off by default: the person
/// turns each on for the next connection (glossary: Redirection).
struct RDPSharing: Equatable {
    var clipboard = false
    /// One folder of this Mac, or nil.
    var folder: String?

    var isOn: Bool { clipboard || folder != nil }
}

/// The logic of one RDP tab without its view: the server's identity first,
/// then the login, then the session, its events and its end. Every
/// connection starts with a person's click (ADR 0004).
@MainActor
final class RDPConnection {
    struct Target {
        let workspaceDataID: String
        let resourceID: String
        let accessID: String
        let host: String
        let port: UInt16
        /// The workspace's expected keys (`tls_spki`), compared on every
        /// connection, never trusted by themselves.
        let expected: [String]
        let emergency: Bool
    }

    let target: Target
    let helperPath: String
    let store: CertificateKeyStore
    weak var prompts: RDPPrompts?
    let logins: RDPLoginSource

    private(set) var state: RDPState = .idle { didSet { onStateChange?() } }
    /// The user of the running or last session, for the bar.
    private(set) var user: String?
    /// What the next connection shares, and what the running one shares.
    var sharing = RDPSharing() { didSet { onStateChange?() } }
    private(set) var sharedNow = RDPSharing()
    /// The desktop's size for the next connection, and on resize.
    var desktop = RDPDesktopSize(width: 1024, height: 768, scale: 100)
    /// The local clipboard, when the clipboard is shared.
    var makeClipboard: () -> RDPLocalClipboard? = { RDPPasteboard(pasteboard: RDPLocal.pasteboard) }

    var onStateChange: (() -> Void)?
    var onSurfaces: (([IOSurface]) -> Void)?
    var onFrame: ((Int) -> Void)?
    var onRemoteClipboard: (([RDPClipboardKind]) -> Void)?
    var onClipboardData: ((RDPClipboardKind, Data) -> Void)?
    /// Every event as it arrives, for tests and the Debug bridge's log.
    var onEvent: ((String) -> Void)?
    /// The clock, which tests move forward.
    var now: () -> Date = { Date() }

    private(set) var session: RDPSession?
    private var login: RDPPreparedLogin?
    private var connectedAt: Date?
    private var reconnected = false
    /// The reconnect prompt is open; the helper waits for its answer.
    private(set) var askingReconnect = false
    /// The person answered the reconnect prompt with Disconnect.
    private var declinedReconnect = false
    /// The server sent the session to this other host or port, which got
    /// no socket; the session ends because of it.
    private var refusedElsewhere: String?
    /// The first-use session's report.
    private var firstUse: CheckedContinuation<RDPFirstUseResult, Never>?
    /// The first-use session, so that closing the tab ends it.
    private var firstUseSession: RDPSession?
    /// Each connect gets its own number; events of an older one are dropped.
    private var generation = 0
    /// The tab closed or the app quits: nothing connects any more.
    private(set) var closed = false

    init(target: Target, helperPath: String, store: CertificateKeyStore, logins: RDPLoginSource, prompts: RDPPrompts?) {
        self.target = target
        self.helperPath = helperPath
        self.store = store
        self.logins = logins
        self.prompts = prompts
    }

    var alias: String {
        RDPIdentityAlias.make(workspace: target.workspaceDataID, resource: target.resourceID, access: target.accessID,
                              host: target.host, port: target.port)
    }

    /// Whether a person can connect now: not while running or choosing, and
    /// not after a hard stop.
    var canConnect: Bool {
        if closed { return false }
        if case .stopped(_, true) = state { return false }
        return !state.isRunning && state != .checkingIdentity && state != .choosingLogin
    }

    // MARK: Connecting

    /// The identity first, then the login, then the session. A tab closed
    /// meanwhile stops the steps after each wait (`stillMine`).
    func connect(logInAs: Bool = false) async {
        guard canConnect else { return }
        generation += 1
        let mine = generation
        user = nil
        connectedAt = nil
        reconnected = false
        refusedElsewhere = nil
        guard let key = await confirmedKey(mine), stillMine(mine) else { return }
        state = .choosingLogin
        let prepared = await logins.prepare(logInAs: logInAs, key: key)
        guard stillMine(mine) else {
            // The login was chosen for a tab that is gone: no session, and
            // nothing was read.
            if case let .ready(login) = prepared { await login.finish(nil) }
            return
        }
        switch prepared {
        case .cancelled:
            state = .idle
        case let .refused(text):
            state = .stopped(text, hard: false)
        case let .ready(login):
            guard RDPAddressRule.userIsValid(login.user) else {
                await login.finish(nil)
                state = .stopped(LR("Leyline refused this user name: it is empty, has control characters or starts with a hyphen. Nothing was sent."),
                                 hard: false)
                return
            }
            start(key: key, login: login)
        }
    }

    /// Whether the connect numbered `mine` may go on: the tab is open and no
    /// newer connect started.
    private func stillMine(_ mine: Int) -> Bool { !closed && mine == generation }

    /// The confirmed key, after asking on first use; nil after a stop, a
    /// cancel, a failure or a closed tab, with the state set.
    private func confirmedKey(_ mine: Int) async -> String? {
        state = .checkingIdentity
        if let key = store.key(for: alias) {
            if !target.expected.isEmpty && !target.expected.contains(key) {
                stop(hard: true, LR("Stopped: the certificate is not the expected one"))
                await prompts?.notExpected(key: key, expected: target.expected, confirmedBefore: true)
                return nil
            }
            return key
        }
        let read = await readFirstUse()
        guard stillMine(mine) else { return nil }
        switch read {
        case let .fingerprints(fp):
            guard let key = RDPFingerprintText.spki(hex: fp.publicKeySHA256) else {
                stop(hard: false, LR("Leyline could not read the server’s certificate, so it did not connect."))
                return nil
            }
            // RDP has no system trust: no certificate was trusted before.
            switch CertificateDecision.decide(systemTrusted: false, offered: key, confirmed: nil, expected: target.expected,
                                              systemTrustedBefore: false) {
            case let .notExpected(key, expected, _):
                stop(hard: true, LR("Stopped: the certificate is not the expected one"))
                await prompts?.notExpected(key: key, expected: expected, confirmedBefore: false)
                return nil
            case let .firstUse(_, matches):
                let trusted = await prompts?.trustFirstUse(fp, matchesExpected: matches) == true
                // A tab closed while the question was open keeps nothing.
                guard stillMine(mine) else { return nil }
                guard trusted else {
                    state = .idle
                    onEvent?("first-use declined")
                    return nil
                }
                do {
                    try store.confirm(key, for: alias)
                } catch {
                    stop(hard: false, LR("Leyline could not save the confirmed key, so it did not connect."))
                    return nil
                }
                onEvent?("identity confirmed")
                return key
            default:
                stop(hard: false, LR("Leyline could not read the server’s certificate, so it did not connect."))
                return nil
            }
        case .unreachable:
            stop(hard: false, LRf("%@ cannot be reached: Leyline could not read the server’s certificate, so it did not connect. Check that the computer is on and that the network or VPN to it works, then reconnect.",
                                  addressText))
            return nil
        case let .failed(text):
            stop(hard: false, text)
            return nil
        }
    }

    enum RDPFirstUseResult {
        case fingerprints(RDPFingerprints)
        case unreachable
        case failed(String)
    }

    /// A session with no identity: the helper reports the certificate's
    /// fingerprints and ends. No login, no password.
    private func readFirstUse() async -> RDPFirstUseResult {
        var options = RDPOptions()
        options.clipboard = false
        options.reconnect = false
        options.displayControl = false
        var seen: RDPFingerprints?
        return await withCheckedContinuation { continuation in
            firstUse = continuation
            let s = RDPSession(helper: helperPath, target: RDPTarget(host: target.host, port: target.port, user: "leyline"),
                               identity: .firstUse, password: nil, options: options) { [weak self] event in
                guard let self else { return }
                switch event {
                case let .firstUse(fp): seen = fp
                case let .ended(end):
                    self.firstUseSession = nil
                    let result: RDPFirstUseResult = if let seen {
                        .fingerprints(seen)
                    } else if end.outcome == .network {
                        .unreachable
                    } else {
                        .failed(LR("Leyline could not read the server’s certificate, so it did not connect."))
                    }
                    self.firstUse?.resume(returning: result)
                    self.firstUse = nil
                default: break
                }
            }
            do {
                try s.start()
                firstUseSession = s
            } catch {
                firstUse = nil
                continuation.resume(returning: .failed(Self.startFailure(error)))
            }
        }
    }

    static func startFailure(_ error: Error) -> String {
        if case RDPSessionError.noHelper = error {
            return LR("Leyline’s RDP helper is missing from the app, so it cannot connect.")
        }
        return LR("Leyline could not start the RDP session.")
    }

    var addressText: String {
        let host = target.host.contains(":") ? "[\(D(target.host))]" : D(target.host)
        return target.port == RDPAddressRule.defaultPort ? host : "\(host):\(target.port)"
    }

    private func stop(hard: Bool, _ text: String) {
        state = .stopped(text, hard: hard)
    }

    /// Starts the session with the confirmed key and the chosen login.
    private func start(key: String, login: RDPPreparedLogin) {
        guard let hex = RDPFingerprintText.hex(spki: key) else {
            stop(hard: false, LR("Leyline could not read the confirmed key, so it did not connect."))
            return
        }
        var options = RDPOptions()
        options.width = desktop.width
        options.height = desktop.height
        options.scale = desktop.scale
        options.clipboard = sharing.clipboard
        options.sharedFolder = sharing.folder
        options.askBeforeReconnecting = true
        let (domain, name) = Self.split(user: login.user)
        let clipboard = sharing.clipboard ? makeClipboard() : nil
        let mine = generation
        let s = RDPSession(helper: helperPath, target: RDPTarget(host: target.host, port: target.port, user: name, domain: domain),
                           identity: .confirmed(hex), password: login.password, options: options,
                           clipboard: clipboard, downloads: nil) { [weak self] event in
            guard let self, mine == self.generation else { return }
            self.handle(event)
        }
        do {
            try s.start()
        } catch {
            Task { await login.finish(nil) }
            stop(hard: false, Self.startFailure(error))
            return
        }
        session = s
        self.login = login
        user = login.user
        sharedNow = sharing
        state = .connecting
        onEvent?("started user=\(login.user)")
    }

    /// A host and port as the bar shows them: the port only when it is not
    /// the session's, an IPv6 address in brackets then. The server chose
    /// the host, so it is cut to a DNS name's length and its control and
    /// reordering characters are made visible (`SafeText`).
    nonisolated static func address(host: String, port: UInt16?, usual: UInt16) -> String {
        let name = host.isEmpty ? "?" : D(String(host.prefix(255)))
        guard let port, port != usual else { return name }
        return name.contains(":") ? "[\(name)]:\(port)" : "\(name):\(port)"
    }

    /// `DOMAIN\user` to the domain and the user; any other form as it is.
    nonisolated static func split(user: String) -> (domain: String?, user: String) {
        if let slash = user.firstIndex(of: "\\") {
            let domain = String(user[..<slash])
            let name = String(user[user.index(after: slash)...])
            if !domain.isEmpty && !name.isEmpty { return (domain, name) }
        }
        return (nil, user)
    }

    // MARK: Events

    private func handle(_ event: RDPSessionEvent) {
        switch event {
        case .firstUse:
            // A confirmed session never reports first use.
            break
        case let .identityMismatch(fp):
            onEvent?("identity mismatch")
            // The helper ends by itself too; the app does not wait for it.
            session?.end()
            let confirmed = store.key(for: alias) ?? ""
            stop(hard: true, LR("Stopped: the server’s identity changed"))
            Task { await prompts?.identityChanged(confirmed: confirmed, offered: fp) }
        case .connected:
            connectedAt = now()
            state = .connected
            onEvent?("connected")
        case let .surfaces(list):
            onSurfaces?(list)
        case let .frame(index):
            onFrame?(index)
        case let .loginRefused(outcome):
            onEvent?("login refused \(outcome.rawValue)")
        case .connectionLost:
            state = .connectionLost
            onEvent?("connection lost")
        case .reconnectQuestion:
            // The helper asks once for each lost link and waits; one prompt
            // at a time all the same.
            guard !askingReconnect else { return }
            let since = connectedAt.map { now().timeIntervalSince($0) }
            if RDPReconnectRule.asks(connectedFor: since, reconnectedBefore: reconnected) {
                // No attempt runs while the person decides: the helper
                // opens nothing until it has the answer.
                state = .connectionLost
                askingReconnect = true
                onEvent?("reconnect asked")
                let mine = generation
                let asked = session
                Task {
                    let yes = await prompts?.askReconnect() ?? false
                    guard mine == generation, askingReconnect, let asked, asked === session else { return }
                    askingReconnect = false
                    onEvent?("reconnect answered \(yes)")
                    if !yes { declinedReconnect = true }
                    // No ends the session as Disconnect does.
                    asked.answerReconnect(yes)
                }
            } else {
                onEvent?("reconnect without asking")
                session?.answerReconnect(true)
            }
        case let .reconnecting(attempt, of):
            state = .reconnecting(attempt: attempt, of: of)
        case .reconnected:
            reconnected = true
            state = .connected
            onEvent?("reconnected")
        case let .remoteClipboard(kinds):
            onRemoteClipboard?(kinds)
        case let .clipboardData(kind, data):
            onClipboardData?(kind, data)
        case .filesReceived:
            break
        case .redirectionOff:
            sharedNow = RDPSharing()
            onEvent?("redirection off")
            onStateChange?()
        case let .elsewhereRefused(host, port):
            // The session ends by itself; the bar says why when it has.
            let shown = Self.address(host: host, port: port, usual: target.port)
            refusedElsewhere = shown
            onEvent?("elsewhere refused \(shown)")
        case let .ended(end):
            ended(end)
        }
    }

    private func ended(_ end: RDPEnd) {
        let wasConnected = connectedAt != nil
        let login = self.login
        session = nil
        self.login = nil
        sharedNow = RDPSharing()
        // The switches hold for one connection only (glossary: Redirection).
        sharing = RDPSharing()
        let declined = declinedReconnect
        declinedReconnect = false
        if askingReconnect {
            askingReconnect = false
            prompts?.reconnectQuestionGone()
        }
        onEvent?("ended outcome=\(end.outcome.rawValue) by-app=\(end.byApp) needs-person=\(end.needsPerson)")
        if let login {
            let result = result(of: login, refusal: end.outcome)
            Task { await login.finish(result) }
        }
        if case .stopped(_, true) = state { return }
        if let elsewhere = refusedElsewhere {
            refusedElsewhere = nil
            state = .ended(.elsewhere(elsewhere))
            Task { await prompts?.redirectRefused(address: elsewhere) }
            return
        }
        if let failure = login?.passwordFailure {
            state = .ended(.noPassword(failure.text))
            return
        }
        // Disconnect on the reconnect prompt: the link was lost and the
        // person chose not to reconnect.
        state = .ended(declined ? .lost : Self.outcome(end, wasConnected: wasConnected))
    }

    /// What the core records for `login`: nothing when no password was read.
    /// A refusal comes first, also after the session was connected once: a
    /// reconnection whose password the server refused ends the session, and
    /// the core must stop for that entry (ADR 0004). A refusal after the
    /// core gave no password (`passwordFailure`) says nothing about the
    /// entry. `refusal` is the helper's outcome, nil while it runs.
    private func result(of login: RDPPreparedLogin, refusal: RDPOutcome?) -> LoginResult? {
        guard login.passwordTaken else { return nil }
        if let refusal, refusal.isLoginRefused && login.passwordFailure == nil { return .rejected }
        return connectedAt != nil ? .accepted : .unknown
    }

    nonisolated static func outcome(_ end: RDPEnd, wasConnected: Bool) -> RDPTabOutcome {
        if end.helperExit.signal != nil && !end.byApp { return .helperFailed }
        if end.byApp { return .disconnected }
        if end.outcome.isLoginRefused { return .loginRefused(end.outcome) }
        switch end.outcome {
        case .reconnectFailed: return .lost
        case .network: return wasConnected ? .lost : .unreachable
        case .disconnected: return wasConnected ? .endedByServer : .unreachable
        default: return .other
        }
    }

    // MARK: Commands

    /// The person's Disconnect.
    func disconnect() {
        session?.end()
    }

    /// The tab closed: whatever runs ends, and nothing connects any more,
    /// also when a question or the login picker answers later. The login
    /// attempt ends here, with what is known now: the session's `.ended`
    /// reaches only a connection that still exists, and the tab lets go of
    /// this one, so the core would keep the attempt and a typed password
    /// until the idle time. A reconnection asked for meanwhile gets nothing
    /// from the core.
    func close() {
        closed = true
        finishLogin(now: false)
        session?.end()
        endFirstUse()?.end()
    }

    /// The app quits: like `close`, but every session has ended and removed
    /// its folder, and the core has recorded the login, when this returns.
    func quitting() {
        closed = true
        session?.endNow()
        endFirstUse()?.endNow()
        finishLogin(now: true)
    }

    /// Ends the running session's login attempt with the core, once.
    private func finishLogin(now: Bool) {
        guard let login else { return }
        self.login = nil
        let result = result(of: login, refusal: nil)
        if now {
            login.finishNow(result)
        } else {
            Task { await login.finish(result) }
        }
    }

    /// Stops waiting for the first-use session, which then has no use.
    private func endFirstUse() -> RDPSession? {
        let s = firstUseSession
        firstUseSession = nil
        if let waiting = firstUse {
            firstUse = nil
            waiting.resume(returning: .failed(""))
        }
        return s
    }

    /// The window's new size.
    func resize(_ size: RDPDesktopSize) {
        guard size != desktop else { return }
        desktop = size
        session?.resize(width: size.width, height: size.height, scale: size.scale)
    }

    func send(_ input: RDPInput) {
        guard state == .connected else { return }
        session?.send(input)
    }

    /// Stops sharing the clipboard and the folder for the rest of the
    /// session (the helper's one-way switch).
    func stopSharing() {
        guard state.isRunning, sharedNow.isOn else { return }
        session?.turnRedirectionOff()
    }

    func clipboardChanged() {
        guard state == .connected, sharedNow.clipboard else { return }
        session?.clipboardChanged()
    }

    func paste(_ kind: RDPClipboardKind) {
        guard sharedNow.clipboard else { return }
        session?.paste(kind)
    }

    var debugState: String {
        let name: String = switch state {
        case .idle: "idle"
        case .checkingIdentity: "checking-identity"
        case .choosingLogin: "choosing-login"
        case .connecting: "connecting"
        case .connected: "connected"
        case .connectionLost: "connection-lost"
        case let .reconnecting(a, of): "reconnecting:\(a)/\(of)"
        case let .ended(o): "ended:\(Self.outcomeName(o))"
        case let .stopped(_, hard): hard ? "stopped-hard" : "stopped"
        }
        return "state=\(name) user=\(user ?? "-") share-clipboard=\(sharing.clipboard) share-folder=\(sharing.folder != nil) shared-now=\(sharedNow.isOn)"
    }

    nonisolated static func outcomeName(_ o: RDPTabOutcome) -> String {
        switch o {
        case .disconnected: "disconnected"
        case .endedByServer: "ended-by-server"
        case let .loginRefused(r): "login-refused-\(r.rawValue)"
        case .unreachable: "unreachable"
        case .lost: "lost"
        case .helperFailed: "helper-failed"
        case .noPassword: "no-password"
        case .elsewhere: "elsewhere"
        case .other: "other"
        }
    }
}
