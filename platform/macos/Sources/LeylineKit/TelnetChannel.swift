import Foundation
import LeylineFFI
import Network

/// How a Telnet connection ended.
public enum TelnetEnd: Equatable, Sendable {
    /// It was open, and then the server or the person closed it.
    case closed
    /// It never opened: refused, timed out, no route, a name that does not
    /// resolve, or the Local Network permission is missing.
    case unreachable(String)
    /// The person closed it before it opened. Not a failure of the network.
    case cancelled
}

/// One Telnet connection of a terminal tab: the shell's adapter for the
/// core's Telnet protocol (`TelnetClient`, ADR 0001). It opens the TCP
/// connection with Network.framework and passes bytes through the core.
///
/// **Plain text.** The person agrees before each connection and types every
/// login at the device's prompt. Nothing here stores, logs or fills in what
/// is typed or shown.
public final class TelnetChannel: @unchecked Sendable {
    /// Telnet's port, when the entry names none.
    public static let defaultPort: UInt16 = 23
    /// Seconds to wait for the connection to open.
    public static let timeout = 15

    private let connection: NWConnection
    private let client: TelnetClient
    private let queue: DispatchQueue
    private let onData: @Sendable ([UInt8]) -> Void
    private let onReady: @Sendable () -> Void
    private let onEnd: @Sendable (TelnetEnd) -> Void
    private let lock = NSLock()
    private var isReady = false
    private var hasEnded = false
    private var closedByPerson = false

    /// A connection to `host` (checked by the core) on `port`, or 23.
    /// `onData` gets bytes for the terminal, `onReady` runs once when the
    /// connection opens and `onEnd` once when it ends, all on `queue`.
    /// Nothing happens before `start()`.
    public init(host: String, port: UInt16?, cols: UInt16, rows: UInt16, terminalType: String, queue: DispatchQueue,
                onData: @escaping @Sendable ([UInt8]) -> Void,
                onReady: @escaping @Sendable () -> Void,
                onEnd: @escaping @Sendable (TelnetEnd) -> Void) {
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = Self.timeout
        tcp.noDelay = true
        let parameters = NWParameters(tls: nil, tcp: tcp)
        // No proxy: the connection goes where the entry says (routes are
        // refused before this, ADR 0008).
        parameters.preferNoProxies = true
        connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port ?? Self.defaultPort) ?? 23,
                                  using: parameters)
        client = TelnetClient(cols: cols, rows: rows, terminalType: terminalType)
        self.queue = queue
        self.onData = onData
        self.onReady = onReady
        self.onEnd = onEnd
    }

    /// Opens the connection.
    public func start() {
        // The handlers hold the channel until the connection is cancelled,
        // so it ends cleanly also when its tab is gone.
        connection.stateUpdateHandler = { [self] state in
            switch state {
            case .ready:
                lock.lock()
                isReady = true
                lock.unlock()
                send(client.start())
                onReady()
                receive()
            case let .waiting(error):
                // Network.framework would wait for the network to change; a
                // terminal says it cannot connect, and the person tries again.
                finish(.unreachable(Self.reason(error, path: connection.currentPath?.unsatisfiedReason)))
                connection.cancel()
            case let .failed(error):
                finish(readyNow ? .closed : .unreachable(Self.reason(error, path: connection.currentPath?.unsatisfiedReason)))
                connection.cancel()
            case .cancelled:
                finish(Self.endAfterCancel(ready: readyNow, closedByPerson: personClosed))
                connection.stateUpdateHandler = nil
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    /// Typed or pasted text, and the terminal's replies to queries. Shown
    /// here as well when the server does not echo.
    public func write(_ bytes: [UInt8]) {
        guard !bytes.isEmpty, readyNow else { return }
        let sent = client.send(bytes: Data(bytes))
        if !sent.echo.isEmpty {
            let echo = [UInt8](sent.echo)
            queue.async { [onData] in onData(echo) }
        }
        send(sent.wire)
    }

    /// The terminal's new size, sent if the server asked for it (NAWS).
    public func resize(cols: UInt16, rows: UInt16) {
        let bytes = client.resize(cols: cols, rows: rows)
        if readyNow { send(bytes) }
    }

    /// Closes the connection. `onEnd` follows.
    public func close() {
        lock.lock()
        closedByPerson = true
        lock.unlock()
        connection.cancel()
    }

    private var personClosed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return closedByPerson
    }

    /// What a cancelled connection means: once open, a close; before that,
    /// the person's own stop if `close()` asked for it (never "unreachable"
    /// with the system's word for it), otherwise the network's doing.
    static func endAfterCancel(ready: Bool, closedByPerson: Bool) -> TelnetEnd {
        if ready { return .closed }
        return closedByPerson ? .cancelled : .unreachable("Cancelled")
    }

    private var readyNow: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isReady
    }

    private func send(_ bytes: Data) {
        guard !bytes.isEmpty else { return }
        connection.send(content: bytes, completion: .idempotent)
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [self] content, _, isComplete, error in
            if let content, !content.isEmpty {
                let received = client.receive(bytes: content)
                send(received.reply)
                if !received.data.isEmpty { onData([UInt8](received.data)) }
            }
            if isComplete || error != nil {
                connection.cancel()
                return
            }
            receive()
        }
    }

    private func finish(_ end: TelnetEnd) {
        lock.lock()
        let first = !hasEnded
        hasEnded = true
        lock.unlock()
        if first { onEnd(end) }
    }

    /// The reason when the path says why: without the Local Network
    /// permission the error alone reads "Network is unreachable" (TN3179).
    static func reason(_ error: NWError, path: NWPath.UnsatisfiedReason?) -> String {
        path == .localNetworkDenied ? SSHOutcome.localNetworkDenied : reason(error)
    }

    /// A short reason in English, as OpenSSH words them in `SSHOutcome`.
    static func reason(_ error: NWError) -> String {
        switch error {
        case let .posix(code):
            switch code {
            case .ECONNREFUSED: "Connection refused"
            case .ETIMEDOUT: "Connection timed out"
            case .EHOSTUNREACH, .EHOSTDOWN: "No route to host"
            case .ENETUNREACH, .ENETDOWN: "Network is unreachable"
            default: String(describing: code)
            }
        case .dns: "Could not resolve hostname"
        default: String(describing: error)
        }
    }
}
