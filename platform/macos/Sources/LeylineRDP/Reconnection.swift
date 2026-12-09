// The app's side of reconnection, as decided on 2026-12-08 (prototype 6,
// third-slice.md#reconnection): the app opens each new connection itself
// (the helper has no network), and asks the password writer again only
// after the helper reported that the server's certificate matched the
// confirmed identity in this attempt. The helper enforces the same rule on
// its side (session.rs); this is the second check, and the core's
// `hand_rdp_password` the third (once per matched attempt). The app holds
// no password: the writer puts it into a new pipe each time.
//
// The question before reconnecting is the helper's (`--ask-reconnect`): it
// reports `reconnect_question` and asks for no socket until the session
// answers (`RDPSession.answerReconnect`), so a socket request here is
// always answered at once.
//
// Each socket goes only to the approved target: the host and port of the
// session. A server that sends the session on to another host or port
// (server redirection) gets no socket, so no password either, and the
// session reports why (promise 2; a redirection to another server is out
// of scope for v0.3.0). The real helper gives FreeRDP one socket per
// attempt and refuses a second one itself (session.rs, `tcp_connect`), so
// this is the second check.
//
// The app numbers the session attempts itself: 0 is the first connection,
// and each socket given here starts the next one, whether a reconnection
// or a redirection to the same host asked for it. The core gives a
// password once per attempt number and only to a higher one, so the
// helper's own count, which starts at 1 again after each lost link, is
// not used.
//
// RD Gateway is not offered by the session yet, so a request for the
// gateway's password is always refused.
import Darwin
import Foundation

final class Reconnection: @unchecked Sendable {
    let host: String
    let port: UInt16
    /// How long one new connection may take.
    var connectTimeout: Double = 5
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "leyline.rdp.reconnection")
    private let password: RDPPasswordWriter?
    /// Called, on the helper's event thread, with the host and port of a
    /// socket refused because they are not the session's.
    private let onElsewhere: (@Sendable (_ host: String, _ port: UInt16?) -> Void)?
    /// What the helper reported with `certificate matched` in this
    /// attempt, or nil before a match. The writer gets it, so the core
    /// checks the key that the server presented.
    private var matched: RDPFingerprints?
    /// The session attempt now running: 0 for the first connection, then
    /// one more for each socket given.
    private var attempt: UInt32 = 0
    private(set) var socketsGiven = 0
    private(set) var socketsRefused = 0
    private(set) var passwordsGiven = 0
    private(set) var passwordsRefused = 0

    init(host: String, port: UInt16, password: RDPPasswordWriter? = nil,
         onElsewhere: (@Sendable (_ host: String, _ port: UInt16?) -> Void)? = nil) {
        self.host = host
        self.port = port
        self.password = password
        self.onElsewhere = onElsewhere
    }

    /// Whether a socket request names the session's own target. Host names
    /// are compared without case; a request without a host or port is not
    /// the target.
    func isTarget(host other: String?, port otherPort: Int?) -> Bool {
        guard let other, let otherPort else { return false }
        return other.lowercased() == host.lowercased() && otherPort == Int(port)
    }

    /// Called with each helper event. Requests are answered on a queue of
    /// their own, so a slow connection never holds up the helper's events.
    func handle(_ ev: HelperEvent, _ helper: HelperProcess) {
        switch ev.name {
        case "certificate":
            guard ev.string("peer") ?? "server" == "server" else { return }
            lock.lock(); matched = ev.string("result") == "matched" ? ev.fingerprints : nil; lock.unlock()
        case "socket_needed":
            // A new attempt checks the identity again.
            let tag = UInt32(ev.int("tag") ?? 0)
            let asked = ev.string("host"), askedPort = ev.int("port")
            let mine = isTarget(host: asked, port: askedPort)
            lock.lock()
            matched = nil
            if mine { attempt += 1 } else { socketsRefused += 1 }
            lock.unlock()
            guard mine else {
                queue.async { helper.sendFd(tag, nil) }
                onElsewhere?(asked ?? "", askedPort.flatMap { UInt16(exactly: $0) })
                return
            }
            queue.async { [self] in giveSocket(tag, helper) }
        case "password_needed":
            let tag = UInt32(ev.int("tag") ?? 0)
            let peer = ev.string("peer") ?? "server"
            queue.async { [self] in givePassword(tag, peer, helper) }
        default: break
        }
    }

    private func giveSocket(_ tag: UInt32, _ helper: HelperProcess) {
        guard let fd = try? tcpConnect(host: host, port: port, timeout: connectTimeout) else {
            helper.sendFd(tag, nil)
            return
        }
        helper.sendFd(tag, fd)
        close(fd)
        lock.lock(); socketsGiven += 1; lock.unlock()
    }

    private func givePassword(_ tag: UInt32, _ peer: String, _ helper: HelperProcess) {
        lock.lock()
        let fingerprints = peer == "server" ? matched : nil
        let writer = fingerprints != nil ? password : nil
        let n = attempt
        // One password for each matched attempt.
        if writer != nil { matched = nil }
        lock.unlock()
        var wrote = false
        var readEnd: Int32?
        if let writer, let fingerprints, let (r, w) = try? emptyPipe() {
            readEnd = r
            wrote = writer(w, n, fingerprints)
            close(w)
        }
        defer { if let readEnd { close(readEnd) } }
        guard wrote, let readEnd else {
            lock.lock(); passwordsRefused += 1; lock.unlock()
            helper.sendFd(tag, nil)
            return
        }
        helper.sendFd(tag, readEnd)
        lock.lock(); passwordsGiven += 1; lock.unlock()
    }

    /// The session ended: nothing more is given. The app holds no password,
    /// so there is nothing to clear.
    func drop() {
        lock.lock(); matched = nil; lock.unlock()
    }
}
