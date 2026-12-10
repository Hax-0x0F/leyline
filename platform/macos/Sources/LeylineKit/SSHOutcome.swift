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
        let unreachable = ["Connection refused", "Connection timed out", "Operation timed out", "No route to host",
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

/// Which access entry opening a resource uses (ADR 0020): the only one, or
/// a menu with the one opened last on this computer preselected.
public enum AccessChoice: Equatable, Sendable {
    case none
    case only(String)
    case menu(entries: [String], preselected: String)

    /// `entries` in file order; `lastUsed` from local state.
    public static func choose(entries: [String], lastUsed: String?) -> AccessChoice {
        switch entries.count {
        case 0: return .none
        case 1: return .only(entries[0])
        default:
            let pre = lastUsed.flatMap { last in entries.contains(last) ? last : nil } ?? entries[0]
            return .menu(entries: entries, preselected: pre)
        }
    }
}
