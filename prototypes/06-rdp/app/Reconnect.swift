// The app's side of reconnection, as decided on 2026-12-08: the app holds
// the password for this session only, opens each new connection itself
// (the helper has no network), and passes the password again only after
// the helper reported that the server's certificate matched the confirmed
// identity in this attempt. The helper enforces the same rule on its side
// (session.rs); this is the second check. The password is dropped when the
// session ends.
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
    private var identityMatched = false
    /// The app's copy of the session's current socket, so that a check can
    /// cut the link (`cutLink`). Closed when a new one replaces it.
    private var current: Int32 = -1
    private(set) var socketsGiven = 0
    private(set) var socketsFailed = 0
    private(set) var passwordsGiven = 0
    private(set) var passwordsRefused = 0
    /// Set once the session's helper exists.
    var helper: Helper?

    init(host: String, port: UInt16, password: [UInt8]?) {
        self.host = host
        self.port = port
        self.password = password
    }

    deinit { drop() }

    var holdsPassword: Bool { lock.lock(); defer { lock.unlock() }; return password != nil }

    /// Keeps a copy of the first socket, for `cutLink`.
    func adopt(socket fd: Int32) {
        lock.lock(); defer { lock.unlock() }
        if current >= 0 { close(current) }
        current = dup(fd)
    }

    /// Called with each helper event. Requests are answered on a queue of
    /// their own, so a slow connection never holds up the helper's events.
    func handle(_ ev: HelperEvent) {
        guard let helper else { return }
        switch ev.name {
        case "certificate":
            lock.lock(); identityMatched = ev.json["result"] as? String == "matched"; lock.unlock()
        case "socket_needed":
            lock.lock(); identityMatched = false; lock.unlock()
            let tag = UInt32(ev.json["tag"] as? Int ?? 0)
            queue.async { [self] in giveSocket(tag, helper) }
        case "password_needed":
            let tag = UInt32(ev.json["tag"] as? Int ?? 0)
            queue.async { [self] in givePassword(tag, helper) }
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

    private func givePassword(_ tag: UInt32, _ helper: Helper) {
        lock.lock()
        let pw = identityMatched ? password : nil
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
        return current >= 0 && shutdown(current, SHUT_RDWR) == 0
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
        if current >= 0 { close(current); current = -1 }
    }
}
