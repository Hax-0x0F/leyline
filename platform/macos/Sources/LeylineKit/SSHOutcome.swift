import Foundation

/// How a run of the OpenSSH client went, read from the messages that it
/// writes to its own log (`-E`, `LogLevel=VERBOSE`) and its exit status.
/// The log holds OpenSSH's messages, never a typed password.
public enum SSHOutcome: Equatable, Sendable {
    /// The server accepted the login. Still running, or ended normally.
    case authenticated
    /// The server rejected the one login attempt. Nothing is tried again
    /// until a person chooses (ADR 0004).
    case rejected
    /// OpenSSH refused the host key: it changed, or is not the confirmed one.
    case hostKeyRefused
    /// The connection could not be made: refused, timed out, no route, or a
    /// name that does not resolve.
    case unreachable(String)
    /// The reason of `unreachable` for a name that does not resolve, from
    /// OpenSSH and from Leyline's Telnet client.
    public static let unresolvedName = "Could not resolve hostname"
    /// The reason of `unreachable` when the device answered and refused.
    public static let refusedConnection = "Connection refused"
    /// The reason of `unreachable` when macOS keeps Leyline off the local
    /// network (Privacy & Security). Only the Telnet client can tell: for
    /// SSH the system's `ssh` makes the connection.
    public static let localNetworkDenied = "Local Network access is off"
    /// Neither of the above is known, for example the person ended it
    /// before the login, or the connection dropped. `code` is OpenSSH's exit
    /// code, if it exited.
    case other(code: Int32?)

    /// Reads the log. `exitCode` is `nil` while OpenSSH runs.
    public static func read(log: String, exitCode: Int32?) -> SSHOutcome? {
        let lines = log.split(whereSeparator: \.isNewline).map(String.init)
        if lines.contains(where: { $0.contains("Authenticated to ") }) { return .authenticated }
        if lines.contains(where: {
            $0.contains("Host key verification failed") || $0.contains("REMOTE HOST IDENTIFICATION HAS CHANGED")
                || $0.contains("host key is known for") || $0.contains("Host key for ")
        }) {
            return .hostKeyRefused
        }
        if lines.contains(where: { $0.contains("Permission denied") || $0.contains("Too many authentication failures") }) {
            return .rejected
        }
        let unreachable = [refusedConnection, "Connection timed out", "Operation timed out", "No route to host",
                           unresolvedName, "Network is unreachable", "Host is down"]
        if let line = lines.first(where: { line in unreachable.contains { line.contains($0) } }),
           let reason = unreachable.first(where: { line.contains($0) }) {
            return .unreachable(reason)
        }
        guard let exitCode else { return nil }
        return .other(code: exitCode)
    }

    /// Reads the output of the system's `sftp`, which has no log of its own
    /// (`SSHCommand.sftpArguments`): `sftp` says "Connected to" once the
    /// login is accepted, and OpenSSH's errors are the same as in its log.
    /// **Only for the bar's words:** a server's banner, shown before the
    /// login, could contain the same text. The host key check and the one
    /// login attempt do not depend on it. `output` must hold only what was
    /// shown before the login was accepted.
    public static func readSFTP(output: String, exitCode: Int32?) -> SSHOutcome? {
        let lines = output.split(whereSeparator: \.isNewline).map(String.init)
        if lines.contains(where: { $0.hasPrefix("Connected to ") }) { return .authenticated }
        let others = lines.filter { !$0.contains("Authenticated to ") }.joined(separator: "\n")
        return read(log: others, exitCode: exitCode)
    }
}

/// Why the server refused a login, read after `SSHOutcome.rejected` from
/// OpenSSH's last message, `user@host: Permission denied (<methods>).`,
/// which lists the methods that the server still accepts (OpenSSH 10.5p1,
/// `sshconnect2.c`, seen against key-only and keyboard-interactive servers
/// on 2026-12-14). OpenSSH tries only a method that the server lists, so a
/// list without the offered method means that nothing was offered.
public enum SSHRefusal: Equatable, Sendable {
    /// What one run of OpenSSH offered.
    public enum Offered: Equatable, Sendable {
        case password
        case keyboardInteractive
        case key
    }

    /// The server refused what was sent: a wrong password, or a key that it
    /// does not accept for this account. Also when the list cannot be read.
    case refused(Offered)
    /// A password was to go, but the server accepts only keys. OpenSSH
    /// never asked for it.
    case keysOnly
    /// A key was to go, but the server lists no key method.
    case noKeys
    /// The server lists none of the methods Leyline uses, such as only
    /// GSSAPI or host-based. Its list, as the server sent it.
    case noMethodInCommon([String])
    /// A password was to go, and the server takes it only through
    /// keyboard-interactive. Nothing was sent: the shell connects once more
    /// with that method and the same password.
    case keyboardInteractiveOnly
    /// Keyboard-interactive: the server asked something other than the
    /// password, such as a one-time code, which `leyline-askpass` does not
    /// answer. Nothing was sent.
    case notAPasswordPrompt
    /// Keyboard-interactive: the server asked more than one question, such
    /// as a code after the password. The password went to this server; the
    /// rest got an empty answer.
    case moreThanOneQuestion

    /// The methods in OpenSSH's last `Permission denied (…)` line, or `nil`
    /// if there is none. The names come from the server: shown only after
    /// `SafeText`.
    public static func serverMethods(log: String) -> [String]? {
        guard let line = log.split(whereSeparator: \.isNewline).last(where: { $0.contains("Permission denied (") }),
              let open = line.range(of: "Permission denied ("),
              let close = line[open.upperBound...].firstIndex(of: ")") else { return nil }
        let names = line[open.upperBound..<close].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        return names.isEmpty || names.contains(where: \.isEmpty) ? nil : names
    }

    /// The number of questions in each keyboard-interactive request that
    /// asked any (`num_prompts N` under `LogVerbose`, `SSHCommand`).
    public static func questions(log: String) -> [Int] {
        log.split(whereSeparator: \.isNewline).compactMap { line -> Int? in
            guard line.contains("input_userauth_info_req"), let r = line.range(of: "num_prompts ") else { return nil }
            return Int(line[r.upperBound...].prefix { $0.isNumber })
        }.filter { $0 > 0 }
    }

    /// Reads a refusal. `nothingSent` is the core's answer for a handed
    /// password (`AttemptRecord.nothingSent`), `nil` when there is none.
    public static func read(log: String, offered: Offered, nothingSent: Bool?) -> SSHRefusal {
        guard let methods = serverMethods(log: log) else { return .refused(offered) }
        let password = methods.contains("password")
        let interactive = methods.contains("keyboard-interactive")
        let keys = methods.contains("publickey")
        switch offered {
        case .key:
            if keys { return .refused(.key) }
            return password || interactive ? .noKeys : .noMethodInCommon(methods)
        case .password where password, .keyboardInteractive where interactive:
            guard offered == .keyboardInteractive else { return .refused(.password) }
            let asked = questions(log: log)
            if asked.reduce(0, +) > 1 { return .moreThanOneQuestion }
            if nothingSent == true, !asked.isEmpty { return .notAPasswordPrompt }
            return .refused(.keyboardInteractive)
        case .password, .keyboardInteractive:
            if interactive, offered == .password { return .keyboardInteractiveOnly }
            if password { return .refused(offered) }
            return keys ? .keysOnly : .noMethodInCommon(methods)
        }
    }

    /// A short code for the Debug bridge's log and the tests.
    public var code: String {
        switch self {
        case let .refused(offered): "refused-\(offered)"
        case .keysOnly: "keys-only"
        case .noKeys: "no-keys"
        case .noMethodInCommon: "no-method-in-common"
        case .keyboardInteractiveOnly: "keyboard-interactive-only"
        case .notAPasswordPrompt: "not-a-password-prompt"
        case .moreThanOneQuestion: "more-than-one-question"
        }
    }
}

/// One session in the local log: when and where, never what was typed or
/// shown, and no secret (ADR 0004: the local log records each use).
public struct SessionRecord: Equatable, Sendable {
    public enum Method: String, Sendable {
        case password
        case agentKey = "agent-key"
        /// A password that Leyline handed to OpenSSH's askpass helper: from
        /// a vault, or typed in Leyline for this connection.
        case deliveredPassword = "delivered-password"
        /// A password from a vault, or typed in Leyline, that Leyline filled
        /// into a web page or its window for HTTP authentication; the person
        /// submitted it.
        case filledPassword = "filled-password"
        /// Telnet: the person types any login at the device's prompt, in
        /// plain text.
        case typed
        /// VNC in the system's viewer, outside Leyline: Leyline sends no
        /// login.
        case external
    }

    public let id: UUID
    public let start: Date
    public var end: Date?
    public let workspaceID: String
    public let resourceID: String
    public let accessID: String
    public let account: String
    public let method: Method
    /// The agent key's fingerprint, for `agentKey`. A public fingerprint.
    public let keyFingerprint: String?
    public let emergency: Bool
    /// How it ended, in words for people: `SSHOutcome` without detail.
    public var result: String?

    public init(id: UUID = UUID(), start: Date, workspaceID: String, resourceID: String, accessID: String,
                account: String, method: Method, keyFingerprint: String?, emergency: Bool) {
        self.id = id
        self.start = start
        self.workspaceID = workspaceID
        self.resourceID = resourceID
        self.accessID = accessID
        self.account = account
        self.method = method
        self.keyFingerprint = keyFingerprint
        self.emergency = emergency
    }
}

/// Where sessions are recorded. **A seam:** the core has no local log yet,
/// so the app keeps records in memory only, for this run. A log in the core
/// replaces it, with the same fields.
public protocol SessionLog: AnyObject, Sendable {
    func started(_ record: SessionRecord)
    func ended(_ id: UUID, at: Date, result: String)
    var records: [SessionRecord] { get }
}

/// Keeps records in memory until the app quits.
public final class MemorySessionLog: SessionLog, @unchecked Sendable {
    private let lock = NSLock()
    private var list: [SessionRecord] = []

    public init() {}

    public func started(_ record: SessionRecord) {
        lock.lock()
        list.append(record)
        lock.unlock()
    }

    public func ended(_ id: UUID, at: Date, result: String) {
        lock.lock()
        if let i = list.firstIndex(where: { $0.id == id }), list[i].end == nil {
            list[i].end = at
            list[i].result = result
        }
        lock.unlock()
    }

    public var records: [SessionRecord] {
        lock.lock()
        defer { lock.unlock() }
        return list
    }
}

/// Which access entry a double click or Return on a resource opens (ADR
/// 0020, issue #99): the one opened last on this computer if the resource
/// still has it, else its first entry that opens in this version, else its
/// first. `nil` for a resource without entries.
public enum AccessChoice {
    /// `entries` in file order; `opening` those that open in this version;
    /// `lastUsed` from local state.
    public static func choose(entries: [String], opening: Set<String>, lastUsed: String?) -> String? {
        if let lastUsed, entries.contains(lastUsed) { return lastUsed }
        return entries.first(where: opening.contains) ?? entries.first
    }
}
