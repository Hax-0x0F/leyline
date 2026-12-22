// One RDP session: the app's side of the helper (platform/macos/docs/rdp.md).
// A tab creates one, calls start(), shows the surfaces it reports and calls
// end(). Nothing here draws or asks the person anything.
import Darwin
import Foundation
import IOSurface

/// Where to connect, from the resource's address.
public struct RDPTarget: Sendable, Equatable {
    public var host: String
    public var port: UInt16
    /// `user`, `DOMAIN\user` or `user@domain`.
    public var user: String
    public var domain: String?

    public init(host: String, port: UInt16 = 3389, user: String, domain: String? = nil) {
        self.host = host
        self.port = port
        self.user = user
        self.domain = domain
    }
}

/// The server's identity as the person confirmed it.
public enum RDPIdentity: Sendable, Equatable {
    /// Nothing confirmed yet: the session only reports the fingerprints
    /// (`RDPSessionEvent.firstUse`) and ends. No password is asked for.
    case firstUse
    /// The SHA-256 of the certificate or of its public key, in hex.
    case confirmed(String)
}

/// Writes the session's password into `pipe`, the write end of the pipe
/// that the helper reads it from, and returns whether it did. `attempt` is 0
/// for the first connection, then one more for each new socket that the
/// session gave (a reconnection, or a redirection to the same server).
/// `matched` holds the fingerprints that the helper reported with
/// `certificate matched` in that attempt: what the server presented, not
/// what the person confirmed, so the writer's own check of the key can
/// fail. Called only for a confirmed identity, only after the helper
/// reported that match, and once per attempt: a wrong identity never calls
/// it. The session closes `pipe` afterwards and holds no password. It runs
/// on a queue of its own, never on the helper's event thread, and must not
/// wait for a person. The app's writer asks the core
/// (`Logins.handRdpPassword`), which compares the matched key with the one
/// the login was chosen for, so the bytes never pass through the app.
public typealias RDPPasswordWriter = @Sendable (_ pipe: Int32, _ attempt: UInt32, _ matched: RDPFingerprints) -> Bool

/// How the session draws and what it redirects.
public struct RDPOptions: Sendable, Equatable {
    public var width = 1024
    public var height = 768
    /// The desktop scale in percent (100, 125, 150, 175, 200...).
    public var scale = 100
    /// FreeRDP's graphics pipeline: "auto", "none", "avc420", "avc444",
    /// "progressive" or "rfx".
    public var graphics = "auto"
    /// The display control channel, which `resize` needs.
    public var displayControl = true
    public var clipboard = true
    /// One folder shared with the server, or nil.
    public var sharedFolder: String?
    /// A Windows keyboard layout id, such as 0x415 for Polish.
    public var keyboardLayout: UInt32?
    /// Up to five attempts after a lost link, with the held password.
    public var reconnect = true
    /// After a lost link, the helper waits, with no deadline, until the app
    /// answers `RDPSessionEvent.reconnectQuestion` with `answerReconnect`.
    public var askBeforeReconnecting = false

    public init() {}
}

/// The SHA-256 fingerprints of a server's certificate: 64 lowercase hex
/// digits each. `RDPIdentity.confirmed` takes either.
public struct RDPFingerprints: Sendable, Equatable {
    public let certificateSHA256: String
    public let publicKeySHA256: String

    public init(certificateSHA256: String, publicKeySHA256: String) {
        self.certificateSHA256 = certificateSHA256
        self.publicKeySHA256 = publicKeySHA256
    }
}

/// Why a session ended, as the helper names it.
public enum RDPOutcome: String, Sendable {
    case disconnected
    case firstUse = "first_use"
    case identityMismatch = "identity_mismatch"
    case logonFailed = "logon_failed"
    case accountLocked = "account_locked"
    case accountDisabled = "account_disabled"
    case accountExpired = "account_expired"
    case accountRestricted = "account_restricted"
    case passwordExpired = "password_expired"
    case passwordMustChange = "password_must_change"
    case ntlmBlocked = "ntlm_blocked"
    case noCredentials = "no_credentials"
    case network
    case secondConnectionRefused = "second_connection_refused"
    case reconnectFailed = "reconnect_failed"
    case gatewayFirstUse = "gateway_first_use"
    case gatewayIdentityMismatch = "gateway_identity_mismatch"
    case gatewayLogonFailed = "gateway_logon_failed"
    case gatewayDenied = "gateway_denied"
    case other

    /// The server refused the account or its password: trying the same
    /// password again would not help.
    public var isLoginRefused: Bool {
        switch self {
        case .logonFailed, .accountLocked, .accountDisabled, .accountExpired, .accountRestricted,
             .passwordExpired, .passwordMustChange, .ntlmBlocked, .noCredentials, .gatewayLogonFailed:
            return true
        default:
            return false
        }
    }
}

/// How the session ended.
public struct RDPEnd: Sendable, Equatable {
    public let outcome: RDPOutcome
    /// The reconnection attempts stopped: the person decides whether to
    /// connect again.
    public let needsPerson: Bool
    /// The app ended it with `end()`.
    public let byApp: Bool
    /// How the helper process ended. A signal means it crashed or was killed.
    public let helperExit: RDPHelperExit
}

/// What a session reports, on the queue given to it, in order.
public enum RDPSessionEvent {
    /// First use: compare these with the server, then start again with a
    /// confirmed identity.
    case firstUse(RDPFingerprints)
    /// The certificate did not match the confirmed identity. Nothing was sent.
    case identityMismatch(RDPFingerprints)
    case connected
    /// Two IOSurfaces that the helper draws into in turn; new ones at each
    /// size change, before the first frame drawn into them.
    case surfaces([IOSurface])
    /// Surface `index` holds a new picture.
    case frame(index: Int)
    case loginRefused(RDPOutcome)
    case connectionLost
    case reconnecting(attempt: Int, of: Int)
    /// With `askBeforeReconnecting`: the link was lost, and the helper
    /// waits for `answerReconnect`, with no socket open. Asked once for
    /// each lost link.
    case reconnectQuestion
    case reconnected
    /// The formats that the server's clipboard offers now.
    case remoteClipboard([RDPClipboardKind])
    /// What `paste` asked for.
    case clipboardData(RDPClipboardKind, Data)
    /// Files from `paste(.files)`: "complete", or why they stopped. Only
    /// whole files are left in the folder.
    case filesReceived(result: String, folder: String)
    /// The redirection switch took effect: no clipboard or shared folder
    /// for the rest of the session.
    case redirectionOff
    /// The server sent the session on to another host or port (server
    /// redirection), and the helper asked for a socket there. It got none,
    /// so no password went there either, and the session ends: Leyline
    /// connects only to the approved target. `port` is nil when the helper
    /// named none.
    case elsewhereRefused(host: String, port: UInt16?)
    /// Always the last event.
    case ended(RDPEnd)
}

/// Input from the person.
public enum RDPInput: Sendable, Equatable {
    case move(x: Int, y: Int)
    case click(x: Int, y: Int)
    /// Unicode text, typed as Unicode key events.
    case text(String)
    /// A scan code, with 0x100 for an extended key, down or up.
    case scan(code: UInt16, down: Bool)
}

public enum RDPSessionError: Error, Equatable {
    case alreadyStarted
    case noHelper(String)
    case cannotConnect(String)
    case cannotStart(String)
}

public final class RDPSession: @unchecked Sendable {
    public let target: RDPTarget
    public let identity: RDPIdentity
    public let options: RDPOptions
    private let helperPath: String
    private let passwordSource: RDPPasswordWriter?
    /// Where the first password is written: off the event thread, so a slow
    /// vault never holds up the helper's events.
    private let passwordQueue = DispatchQueue(label: "leyline.rdp.password")
    private let clipboard: RDPLocalClipboard?
    private let deliver: DispatchQueue
    private let onEvent: (RDPSessionEvent) -> Void
    /// How long a first connection may take.
    public var connectTimeout: Double = 10

    private let lock = NSLock()
    /// Held while `order` changes and its events are posted: two threads of
    /// the helper feed it, the events' and the surfaces'.
    private let orderLock = NSLock()
    private var order = SurfaceOrder()
    private var process: HelperProcess?
    private var reconnection: Reconnection?
    private var bridge: ClipboardBridge?
    private var started = false
    private var endedByApp = false
    private var lastOutcome: RDPOutcome?
    private var needsPerson = false
    private var workDir: String?
    /// The write end of the helper's password pipe, until the certificate
    /// matched (then it gets the password) or the session cannot use it.
    private var passwordWriter: Int32?
    /// The helper asked `reconnect_question` and waits for the answer.
    private var questionOpen = false
    /// Stop Sharing was pressed, or the helper reported the switch.
    private var sharingStopped = false

    /// `helper` is the helper's executable, `Contents/Helpers/leyline-rdp-helper`
    /// in the app. `downloads` receives files pasted from the server.
    public init(helper: String, target: RDPTarget, identity: RDPIdentity,
                password: RDPPasswordWriter?, options: RDPOptions = RDPOptions(),
                clipboard: RDPLocalClipboard? = nil, downloads: String? = nil,
                queue: DispatchQueue = .main,
                onEvent: @escaping (RDPSessionEvent) -> Void) {
        self.helperPath = helper
        self.target = target
        self.identity = identity
        self.passwordSource = password
        self.options = options
        self.clipboard = clipboard
        self.downloadsPath = downloads
        self.deliver = queue
        self.onEvent = onEvent
    }

    private let downloadsPath: String?

    /// The helper's process id once it runs, for checks.
    public var helperPID: pid_t? { lock.lock(); defer { lock.unlock() }; return process?.pid }

    /// The last lines of FreeRDP's log.
    public var log: [String] { lock.lock(); let p = process; lock.unlock(); return p?.logLines ?? [] }

    /// The helper's own folder while the session runs: its HOME and TMPDIR.
    /// Removed when the session ends.
    public var helperFolder: String? { lock.lock(); defer { lock.unlock() }; return workDir.map { "\($0)/helper" } }

    /// Connects and starts the helper, off the caller's thread. Errors are
    /// thrown before anything runs; later failures end the session with
    /// `.ended`.
    public func start() throws {
        lock.lock()
        defer { lock.unlock() }
        guard !started else { throw RDPSessionError.alreadyStarted }
        guard access(helperPath, X_OK) == 0 else { throw RDPSessionError.noHelper(helperPath) }
        started = true
        DispatchQueue.global(qos: .userInitiated).async { self.launch() }
    }

    private func launch() {
        do {
            try launchOrThrow()
        } catch {
            cleanUp()
            post(.ended(RDPEnd(outcome: .network, needsPerson: false, byApp: false,
                               helperExit: RDPHelperExit(code: nil, signal: nil))))
        }
    }

    private func launchOrThrow() throws {
        // A private folder of the session's: the helper's HOME, its
        // FreeRDP folder, and the links of files offered from the Mac
        // (`clipboard`). Removed when the session ends.
        let base = realPath(NSTemporaryDirectory()) ?? NSTemporaryDirectory()
        let work = "\(base)/leyline-rdp-\(UUID().uuidString)"
        let helperDir = "\(work)/helper"
        try FileManager.default.createDirectory(atPath: helperDir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: work)
        lock.lock(); workDir = work; lock.unlock()

        let sock: Int32
        do {
            sock = try tcpConnect(host: target.host, port: target.port, timeout: connectTimeout)
        } catch {
            throw RDPSessionError.cannotConnect("\(error)")
        }
        defer { close(sock) }
        // The app quit or the tab closed while the server was reached: no
        // helper starts, and `launch` removes the folder.
        lock.lock(); let endedEarly = endedByApp; lock.unlock()
        if endedEarly { throw RDPSessionError.cannotStart("ended before the helper started") }

        // The helper reads the password only after the identity matched,
        // and the app asks for it only then too (`givePassword`): the pipe
        // starts empty.
        var passwordFd: Int32?
        if case .confirmed = identity {
            let (readEnd, writeEnd) = try emptyPipe()
            passwordFd = readEnd
            lock.lock(); passwordWriter = writeEnd; lock.unlock()
        }
        defer { if let p = passwordFd { close(p) } }

        var tokenFd: Int32?
        var args = try arguments(helperDir: helperDir)
        if let folder = options.sharedFolder {
            guard let real = realPath(folder), let token = issueDriveExtension(real) else {
                throw RDPSessionError.cannotStart("no Seatbelt extension for the shared folder")
            }
            tokenFd = try filledPipe(Array(token.utf8))
            args += ["--drive", real, "--drive-token-fd", "6"]
        }
        defer { if let t = tokenFd { close(t) } }

        let reconnection = Reconnection(host: target.host, port: target.port,
                                        password: options.reconnect ? passwordSource : nil,
                                        onElsewhere: { [weak self] host, port in
                                            guard let self else { return }
                                            post(.elsewhereRefused(host: host, port: port))
                                            end()
                                        })
        let bridge = clipboard.map {
            ClipboardBridge(board: $0, downloads: downloadsPath ?? "\(work)/downloads",
                            staging: "\(work)/clipboard")
        }
        lock.lock(); self.reconnection = reconnection; self.bridge = bridge; let stopped = sharingStopped; lock.unlock()
        // Stop Sharing pressed while the server was reached.
        if stopped { bridge?.stop() }

        let spawn = HelperSpawn(executable: helperPath, arguments: args, configDir: helperDir,
                                socketFd: sock, passwordFd: passwordFd, fdSocket: true,
                                driveTokenFd: tokenFd, toApp: true)
        let p: HelperProcess
        do {
            // The session lives while its helper runs, even if the tab let
            // it go, so the end still drops the password and the folder.
            p = try HelperProcess(spawn,
                                  onEvent: { ev in self.handle(ev) },
                                  onSurfaces: { g, list in self.inOrder { $0.receive(g, list) } },
                                  onEnd: { exit in self.helperEnded(exit) })
        } catch {
            reconnection.drop()
            throw RDPSessionError.cannotStart("\(error)")
        }
        lock.lock(); process = p; lock.unlock()
        // An end asked for before the helper existed.
        lock.lock(); let early = endedByApp; lock.unlock()
        if early { p.send("quit") }
    }

    /// The helper's arguments. No secret is among them.
    func arguments(helperDir: String) throws -> [String] {
        var a = ["--host", target.host, "--port", String(target.port), "--user", target.user,
                 "--config-dir", helperDir, "--fd-socket", "5",
                 "--size", "\(options.width)x\(options.height)", "--scale", String(options.scale),
                 "--gfx", options.graphics]
        if let d = target.domain, !target.user.contains("\\") { a += ["--domain", d] }
        switch identity {
        case .firstUse: a.append("--first-use")
        case .confirmed(let f): a += ["--fingerprint", f]
        }
        if options.displayControl { a.append("--disp") }
        if options.clipboard && clipboard != nil { a.append("--clipboard") }
        if let k = options.keyboardLayout { a += ["--keyboard-layout", String(format: "0x%x", k)] }
        if options.reconnect {
            a.append("--reconnect")
            if options.askBeforeReconnecting { a.append("--ask-reconnect") }
        }
        return a
    }

    private func post(_ ev: RDPSessionEvent) {
        deliver.async { [onEvent] in onEvent(ev) }
    }

    private func inOrder(_ change: (inout SurfaceOrder) -> [RDPSessionEvent]) {
        orderLock.lock()
        defer { orderLock.unlock() }
        for event in change(&order) { post(event) }
    }

    private func handle(_ ev: HelperEvent) {
        lock.lock(); let p = process, r = reconnection, b = bridge; lock.unlock()
        if let p, let r { r.handle(ev, p) }
        if let p, let b {
            b.handle(ev, p) { news in
                switch news {
                case .remoteFormats(let k): post(.remoteClipboard(k))
                case .data(let k, let d): post(.clipboardData(k, d))
                case .files(let result, let folder): post(.filesReceived(result: result, folder: folder))
                }
            }
        }
        switch ev.name {
        case "certificate" where (ev.string("peer") ?? "server") == "server":
            switch ev.string("result") {
            case "matched": givePassword(ev.fingerprints)
            case "first_use": closePasswordWriter(); post(.firstUse(ev.fingerprints))
            case "mismatch": closePasswordWriter(); post(.identityMismatch(ev.fingerprints))
            default: closePasswordWriter()
            }
        case "connected": post(.connected)
        case "surfaces": inOrder { $0.announce(UInt32(clamping: ev.int("generation") ?? 0)) }
        case "frame": inOrder { $0.frame(ev.int("surface") ?? 0) }
        case "connection_lost": post(.connectionLost)
        case "reconnect_question":
            lock.lock(); questionOpen = true; lock.unlock()
            post(.reconnectQuestion)
        case "reconnect_attempt": post(.reconnecting(attempt: ev.int("n") ?? 0, of: ev.int("of") ?? 0))
        case "reconnected": post(.reconnected)
        case "redirection_off":
            stopSharing()
            post(.redirectionOff)
        case "channel" where ev.string("name") == "cliprdr" && ev.bool("connected"):
            // The helper announces the offer on Monitor Ready.
            if let p, let b { b.offer { p.send($0) } }
        case "ended":
            let outcome = RDPOutcome(rawValue: ev.string("outcome") ?? "") ?? .other
            lock.lock(); lastOutcome = outcome; needsPerson = ev.bool("needs_person"); lock.unlock()
            if outcome.isLoginRefused { post(.loginRefused(outcome)) }
        default: break
        }
    }

    private func helperEnded(_ exit: RDPHelperExit) {
        lock.lock()
        let byApp = endedByApp
        // A crash replaces any reason that came before it.
        let outcome = exit.signal != nil ? .other : (lastOutcome ?? .other)
        let person = needsPerson
        lock.unlock()
        cleanUp()
        // The surfaces' thread may still hold a message: nothing after the end.
        inOrder { $0.end(); return [] }
        post(.ended(RDPEnd(outcome: outcome, needsPerson: person, byApp: byApp, helperExit: exit)))
    }

    /// The certificate matched the confirmed identity: the writer puts the
    /// password, once, into the pipe that the helper is waiting on, and the
    /// pipe closes. `matched` is what the helper reported it matched. A
    /// reconnection asks the writer again (`Reconnection`).
    private func givePassword(_ matched: RDPFingerprints) {
        lock.lock()
        let writer = passwordWriter
        passwordWriter = nil
        lock.unlock()
        guard let writer else { return }
        let source = passwordSource
        passwordQueue.async {
            defer { close(writer) }
            _ = source?(writer, 0, matched)
        }
    }

    /// No password goes to the helper in this session: its read ends empty.
    private func closePasswordWriter() {
        lock.lock()
        let writer = passwordWriter
        passwordWriter = nil
        lock.unlock()
        if let writer { close(writer) }
    }

    /// Drops the password, removes partial downloads and the session's folder.
    private func cleanUp() {
        closePasswordWriter()
        lock.lock()
        let r = reconnection, b = bridge, work = workDir
        reconnection = nil
        lock.unlock()
        r?.drop()
        b?.removePartials()
        if let work { try? FileManager.default.removeItem(atPath: work) }
    }

    private func command(_ line: String) {
        lock.lock(); let p = process; lock.unlock()
        p?.send(line)
    }

    /// The window's new size, with the display control channel.
    public func resize(width: Int, height: Int, scale: Int = 100) {
        command("resize \(width) \(height) \(scale)")
    }

    public func send(_ input: RDPInput) {
        switch input {
        case .move(let x, let y): command("move \(x) \(y)")
        case .click(let x, let y): command("click \(x) \(y)")
        case .text(let t):
            // One line per command: a newline would start another.
            let clean = t.replacingOccurrences(of: "\n", with: "\r")
            command("text \(clean)")
        case .scan(let code, let down): command("scan \(String(format: "0x%x", code)) \(down ? "down" : "up")")
        }
    }

    /// The local clipboard changed: offer its formats to the server.
    public func clipboardChanged() {
        lock.lock(); let b = bridge; lock.unlock()
        // The formats are read on the main thread, whoever calls this.
        b?.offer { [weak self] in self?.command($0) }
    }

    /// Asks the server's clipboard for one format. Nothing after Stop Sharing.
    public func paste(_ kind: RDPClipboardKind) {
        lock.lock(); let stopped = sharingStopped; lock.unlock()
        if !stopped { command("clip paste \(kind.rawValue)") }
    }

    /// Stops a file copy from the server; its partial files are removed.
    public func cancelFileCopy() { command("clip cancel") }

    /// The redirection switch: one way, for the rest of the session. The
    /// app stops sharing the clipboard at once, before the helper answers:
    /// from here on the clipboard bridge refuses every request (`ClipboardBridge.stop`).
    /// The shared folder's extension is released by the helper only, so
    /// the folder stops when the helper does as it is told.
    public func turnRedirectionOff() {
        stopSharing()
        command("redirect off")
    }

    private func stopSharing() {
        lock.lock(); sharingStopped = true; let b = bridge; lock.unlock()
        b?.stop()
    }

    /// The answer to `reconnectQuestion`: `true` makes the attempts, `false`
    /// ends the session as `end()` does. Only the first answer to an open
    /// question counts; any other is ignored.
    public func answerReconnect(_ yes: Bool) {
        lock.lock()
        let open = questionOpen
        questionOpen = false
        lock.unlock()
        guard open else { return }
        if yes { command("reconnect go") } else { end() }
    }

    /// Ends the session: the helper disconnects and exits, or is killed after
    /// `timeout` seconds. `.ended` follows.
    public func end(timeout: Double = 5) {
        lock.lock()
        endedByApp = true
        let p = process
        questionOpen = false
        lock.unlock()
        // An open question ends too: the helper takes `quit` as its answer.
        guard let p else { return }
        p.send("quit")
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
            if p.exited == nil { p.kill(SIGKILL) }
        }
    }

    /// Ends the session before this call returns, for an app that quits and
    /// cannot wait: the helper gets `quit` and `grace` seconds, then it is
    /// killed; the password is dropped and the session's folder removed.
    /// `.ended` may still be posted, but nothing has to receive it.
    public func endNow(grace: Double = 1) {
        lock.lock()
        endedByApp = true
        let p = process
        questionOpen = false
        lock.unlock()
        if let p {
            p.send("quit")
            if !p.waitForExit(timeout: grace) {
                p.kill(SIGKILL)
                _ = p.waitForExit(timeout: 1)
            }
        }
        // Without a process, `launch` may still reach the server; it sees
        // `endedByApp` and starts no helper.
        cleanUp()
    }
}

// The shared folder reaches the sandboxed helper only through a Seatbelt
// extension that the app issues for that folder (ADR 0026: a private API
// that the decision accepted). The helper consumes it after sandbox_init;
// the redirection switch releases it.
@_silgen_name("sandbox_extension_issue_file")
private func sandbox_extension_issue_file(_ cls: UnsafePointer<CChar>, _ path: UnsafePointer<CChar>,
                                          _ flags: UInt32) -> UnsafeMutablePointer<CChar>?

/// The real path, with every link resolved and /private kept: Seatbelt's
/// rules and extensions name real paths. NSString's resolvingSymlinksInPath
/// drops /private, so it is not used here.
func realPath(_ path: String) -> String? {
    guard let r = realpath(path, nil) else { return nil }
    defer { free(r) }
    return String(cString: r)
}

/// The extension class that helper.sb names.
let driveExtensionClass = "leyline.rdp.drive"

func issueDriveExtension(_ path: String) -> String? {
    guard let t = sandbox_extension_issue_file(driveExtensionClass, path, 0) else { return nil }
    defer { free(t) }
    return String(cString: t)
}
