// The app's side of reconnection, as decided on 2026-12-08: the app holds
// the password for this session only, opens each new connection itself
// (the helper has no network), and passes the password again only after
// the helper reported that the server's certificate matched the confirmed
// identity in this attempt. The helper enforces the same rule on its side
// (session.rs); this is the second check. The password is dropped when the
// session ends.
//
// With RD Gateway, every socket goes to the gateway, and the gateway and the
// server each have their own identity: a password goes to a side only after
// that side's certificate matched in this attempt. The gateway's password
// is its own, or the session's when the person chose the same account.
import Darwin
import Foundation

final class Reconnector: @unchecked Sendable {
    let host: String
    let port: UInt16
    /// How long one new connection may take.
    var connectTimeout: Double = 5
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "reconnector")
    private var password: [UInt8]?
    /// The gateway's own password; nil when it takes the session's.
    private var gatewayPassword: [UInt8]?
    /// Which side's certificate matched in this attempt: "server", "gateway".
    private var matched: Set<String> = []
    /// The sockets of one connection: 1 without a gateway or with its
    /// WebSocket transport, 2 with HTTP or RPC.
    let perAttempt: Int
    /// The app's copies of the session's current sockets, so that a check
    /// can cut the link (`cutLink`) and count bytes. The oldest is closed
    /// when a new one would exceed `perAttempt`.
    private var current: [Int32] = []
    private(set) var socketsGiven = 0
    private(set) var socketsFailed = 0
    private(set) var passwordsGiven = 0
    private(set) var passwordsRefused = 0
    /// Set once the session's helper exists.
    var helper: Helper?

    init(host: String, port: UInt16, password: [UInt8]?, gatewayPassword: [UInt8]? = nil,
         perAttempt: Int = 1) {
        self.host = host
        self.port = port
        self.password = password
        self.gatewayPassword = gatewayPassword
        self.perAttempt = perAttempt
    }

    deinit { drop() }

    var holdsPassword: Bool { lock.lock(); defer { lock.unlock() }; return password != nil }

    /// Keeps a copy of a socket of the session, for `cutLink` and `bytes`.
    func adopt(socket fd: Int32) {
        lock.lock(); defer { lock.unlock() }
        current.append(dup(fd))
        while current.count > perAttempt { close(current.removeFirst()) }
    }

    /// Bytes sent and received on the session's current sockets, from the
    /// kernel's TCP counters (TCP_CONNECTION_INFO).
    func bytes() -> (tx: UInt64, rx: UInt64) {
        lock.lock(); defer { lock.unlock() }
        var tx: UInt64 = 0, rx: UInt64 = 0
        for fd in current {
            var info = tcp_connection_info()
            var len = socklen_t(MemoryLayout<tcp_connection_info>.size)
            if getsockopt(fd, IPPROTO_TCP, TCP_CONNECTION_INFO, &info, &len) == 0 {
                tx += info.tcpi_txbytes
                rx += info.tcpi_rxbytes
            }
        }
        return (tx, rx)
    }

    /// Called with each helper event. Requests are answered on a queue of
    /// their own, so a slow connection never holds up the helper's events.
    func handle(_ ev: HelperEvent) {
        guard let helper else { return }
        switch ev.name {
        case "certificate":
            let peer = ev.json["peer"] as? String ?? "server"
            lock.lock()
            if ev.json["result"] as? String == "matched" { matched.insert(peer) } else { matched.remove(peer) }
            lock.unlock()
        case "socket_needed":
            // A new attempt checks every identity again. The gateway's second
            // socket of the same attempt comes before any certificate.
            lock.lock(); matched = []; lock.unlock()
            let tag = UInt32(ev.json["tag"] as? Int ?? 0)
            queue.async { [self] in giveSocket(tag, helper) }
        case "password_needed":
            let tag = UInt32(ev.json["tag"] as? Int ?? 0)
            let peer = ev.json["peer"] as? String ?? "server"
            queue.async { [self] in givePassword(tag, peer, helper) }
        case "ended":
            drop()
        default: break
        }
    }

    private func giveSocket(_ tag: UInt32, _ helper: Helper) {
        guard let fd = try? tcpConnect(host: host, port: port, timeout: connectTimeout) else {
            lock.lock(); socketsFailed += 1; lock.unlock()
            helper.sendFd(tag, nil)
            return
        }
        helper.sendFd(tag, fd)
        lock.lock(); socketsGiven += 1; lock.unlock()
        adopt(socket: fd)
        close(fd)
    }

    private func givePassword(_ tag: UInt32, _ peer: String, _ helper: Helper) {
        lock.lock()
        let held = peer == "gateway" ? (gatewayPassword ?? password) : password
        let pw = matched.contains(peer) ? held : nil
        lock.unlock()
        guard let pw, !pw.isEmpty, let pipe = try? SecretPipe(pw) else {
            lock.lock(); passwordsRefused += 1; lock.unlock()
            helper.sendFd(tag, nil)
            return
        }
        helper.sendFd(tag, pipe.readFd)
        pipe.closeAll()
        lock.lock(); passwordsGiven += 1; lock.unlock()
    }

    /// Cuts the session's link as an outage would look to the client: the
    /// socket is shut down under the helper, which sees the connection end.
    @discardableResult
    func cutLink() -> Bool {
        lock.lock(); defer { lock.unlock() }
        return !current.isEmpty && current.allSatisfy { shutdown($0, SHUT_RDWR) == 0 }
    }

    /// Holds another password from now on (the live check of a refused
    /// login on reconnection). The old one is zeroed.
    func replacePassword(with new: [UInt8]) {
        lock.lock(); defer { lock.unlock() }
        if password != nil {
            password!.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
        }
        password = new
    }

    /// The same for the gateway's own password.
    func replaceGatewayPassword(with new: [UInt8]) {
        lock.lock(); defer { lock.unlock() }
        if gatewayPassword != nil {
            gatewayPassword!.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
        }
        gatewayPassword = new
    }

    /// Forgets the password (zeroed) and the socket. Called when the session
    /// ends, in any way.
    func drop() {
        lock.lock(); defer { lock.unlock() }
        // In place, so that the array's own buffer is zeroed. Best effort:
        // a copy that Swift made earlier (copy on write) is not reached.
        if password != nil {
            password!.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
            password = nil
        }
        if gatewayPassword != nil {
            gatewayPassword!.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
            gatewayPassword = nil
        }
        current.forEach { close($0) }
        current = []
    }
}
