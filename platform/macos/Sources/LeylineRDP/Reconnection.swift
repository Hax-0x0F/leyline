// The app's side of reconnection, as decided on 2026-12-08 (prototype 6,
// third-slice.md#reconnection): the app opens each new connection itself
// (the helper has no network), and asks the password writer again only
// after the helper reported that the server's certificate matched the
// confirmed identity in this attempt. The helper enforces the same rule on
// its side (session.rs); this is the second check, and the core's
// `hand_rdp_password` the third (once per matched attempt). The app holds
// no password: the writer puts it into a new pipe each time.
//
// With `askFirst`, the first new connection after a lost link waits until
// the app answers (the tab's reconnect prompt): no socket is opened before
// a yes, and a no refuses it, which ends the session.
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
    /// Whether the server's certificate matched in this attempt.
    private var matched = false
    /// The reconnection attempt now running, as the helper numbers it.
    private var attempt: UInt32 = 0
    private(set) var socketsGiven = 0
    private(set) var passwordsGiven = 0
    private(set) var passwordsRefused = 0
    private let askFirst: Bool
    private let ask: () -> Void
    /// The app said yes for this lost link: its next attempts go without
    /// asking again.
    private var allowed = false
    /// A socket request that waits for the app's answer.
    private var waiting: (tag: UInt32, helper: HelperProcess)?

    init(host: String, port: UInt16, password: RDPPasswordWriter? = nil, askFirst: Bool = false,
         ask: @escaping () -> Void = {}) {
        self.host = host
        self.port = port
        self.password = password
        self.askFirst = askFirst
        self.ask = ask
    }

    /// The app's answer to the question about a lost link.
    func answer(_ yes: Bool) {
        lock.lock()
        let w = waiting
        waiting = nil
        if w != nil { allowed = yes }
        lock.unlock()
        guard let w else { return }
        if yes {
            queue.async { [self] in giveSocket(w.tag, w.helper) }
        } else {
            w.helper.sendFd(w.tag, nil)
        }
    }


    /// Called with each helper event. Requests are answered on a queue of
    /// their own, so a slow connection never holds up the helper's events.
    func handle(_ ev: HelperEvent, _ helper: HelperProcess) {
        switch ev.name {
        case "certificate":
            guard ev.string("peer") ?? "server" == "server" else { return }
            lock.lock(); matched = ev.string("result") == "matched"; lock.unlock()
        case "reconnect_attempt":
            lock.lock(); attempt = UInt32(ev.int("n") ?? 0); lock.unlock()
        case "connection_lost", "reconnected":
            // Each lost link is asked about again.
            lock.lock(); allowed = false; lock.unlock()
        case "socket_needed":
            // A new attempt checks the identity again.
            let tag = UInt32(ev.int("tag") ?? 0)
            lock.lock()
            matched = false
            let mustAsk = askFirst && !allowed
            if mustAsk { waiting = (tag, helper) }
            lock.unlock()
            if mustAsk {
                ask()
                return
            }
            queue.async { [self] in giveSocket(tag, helper) }
        case "password_needed":
            let tag = UInt32(ev.int("tag") ?? 0)
            let peer = ev.string("peer") ?? "server"
            queue.async { [self] in givePassword(tag, peer, helper) }
        case "ended":
            lock.lock(); waiting = nil; lock.unlock()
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
        let writer = (peer == "server" && matched) ? password : nil
        let n = attempt
        // One password for each matched attempt.
        if writer != nil { matched = false }
        lock.unlock()
        var wrote = false
        var readEnd: Int32?
        if let writer, let (r, w) = try? emptyPipe() {
            readEnd = r
            wrote = writer(w, n)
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
        lock.lock(); waiting = nil; lock.unlock()
    }
}
