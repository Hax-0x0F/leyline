// The app's side of reconnection, as decided on 2026-12-08 (prototype 6,
// third-slice.md#reconnection): the app holds the password for this session
// only, opens each new connection itself (the helper has no network), and
// passes the password again only after the helper reported that the
// server's certificate matched the confirmed identity in this attempt. The
// helper enforces the same rule on its side (session.rs); this is the
// second check. The password is dropped when the session ends.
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
    private var password: [UInt8]?
    /// Whether the server's certificate matched in this attempt.
    private var matched = false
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

    init(host: String, port: UInt16, password: [UInt8]? = nil, askFirst: Bool = false,
         ask: @escaping () -> Void = {}) {
        self.host = host
        self.port = port
        self.password = password
        self.askFirst = askFirst
        self.ask = ask
    }

    /// Keeps the session's password for the attempts after a lost link.
    func hold(_ bytes: [UInt8]) {
        lock.lock(); defer { lock.unlock() }
        if password != nil { wipe(&password!) }
        password = bytes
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

    deinit { drop() }

    var holdsPassword: Bool { lock.lock(); defer { lock.unlock() }; return password != nil }

    /// Called with each helper event. Requests are answered on a queue of
    /// their own, so a slow connection never holds up the helper's events.
    func handle(_ ev: HelperEvent, _ helper: HelperProcess) {
        switch ev.name {
        case "certificate":
            guard ev.string("peer") ?? "server" == "server" else { return }
            lock.lock(); matched = ev.string("result") == "matched"; lock.unlock()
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
            drop()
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
        let pw = (peer == "server" && matched) ? password : nil
        lock.unlock()
        // `pw` shares the held buffer (copy on write), so there is no copy
        // of its own to zero here.
        guard let pw, !pw.isEmpty, let fd = try? filledPipe(pw) else {
            lock.lock(); passwordsRefused += 1; lock.unlock()
            helper.sendFd(tag, nil)
            return
        }
        helper.sendFd(tag, fd)
        close(fd)
        lock.lock(); passwordsGiven += 1; lock.unlock()
    }

    /// Forgets the password (zeroed in place). Called when the session ends,
    /// in any way.
    func drop() {
        lock.lock(); defer { lock.unlock() }
        if password != nil {
            wipe(&password!)
            password = nil
        }
    }
}
