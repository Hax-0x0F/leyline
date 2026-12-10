import Darwin
import Foundation
import IOSurface
@testable import LeylineRDP

/// Waits up to `seconds` for `condition`.
func eventually(_ seconds: Double = 10, _ condition: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        if condition() { return true }
        usleep(20_000)
    }
    return condition()
}

/// The stand-in helper that SwiftPM built next to the test bundle.
func testHelperPath() -> String {
    let dirs = Bundle.allBundles.map(\.bundlePath).filter { $0.hasSuffix(".xctest") }
        .map { ($0 as NSString).deletingLastPathComponent }
    for d in dirs where FileManager.default.isExecutableFile(atPath: "\(d)/LeylineRDPTestHelper") {
        return "\(d)/LeylineRDPTestHelper"
    }
    // swift test keeps the products in .build/debug.
    let pkg = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()
    return pkg.appendingPathComponent(".build/debug/LeylineRDPTestHelper").path
}

/// A listener on 127.0.0.1 that accepts connections and holds them open.
final class Listener: @unchecked Sendable {
    let port: UInt16
    private let fd: Int32
    private let lock = NSLock()
    private var accepted: [Int32] = []
    var count: Int { lock.lock(); defer { lock.unlock() }; return accepted.count }

    init() {
        fd = socket(AF_INET, SOCK_STREAM, 0)
        var a = sockaddr_in()
        a.sin_family = sa_family_t(AF_INET)
        a.sin_addr.s_addr = inet_addr("127.0.0.1")
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let sfd = fd
        _ = withUnsafeMutablePointer(to: &a) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(sfd, $0, len) == 0 && listen(sfd, 8) == 0 && getsockname(sfd, $0, &len) == 0
            }
        }
        port = UInt16(bigEndian: a.sin_port)
        Thread.detachNewThread { [self] in
            while true {
                let c = accept(sfd, nil, nil)
                if c < 0 { return }
                // So that a check of the session's descriptors sees only its own.
                _ = fcntl(c, F_SETFD, FD_CLOEXEC)
                lock.lock(); accepted.append(c); lock.unlock()
            }
        }
    }

    func stop() {
        close(fd)
        lock.lock(); accepted.forEach { close($0) }; accepted = []; lock.unlock()
    }
}

/// A port on 127.0.0.1 that refuses every connection, for as long as the
/// tests run. Not the port of a closed listener: the system hands a freed
/// port out again, to a listener of another test. Not a socket bound
/// without `listen` either: macOS drops a connection to one, and the
/// connect waits for its timeout. It is the port of one connection that
/// stays open after its listener closed: nothing listens there, and the
/// open socket keeps the port from being handed out again. Both ends close
/// on exec, so no helper inherits them.
func closedPort() -> UInt16 {
    let lfd = socket(AF_INET, SOCK_STREAM, 0)
    var a = sockaddr_in()
    a.sin_family = sa_family_t(AF_INET)
    a.sin_addr.s_addr = inet_addr("127.0.0.1")
    var len = socklen_t(MemoryLayout<sockaddr_in>.size)
    let client = socket(AF_INET, SOCK_STREAM, 0)
    let ok = withUnsafeMutablePointer(to: &a) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            bind(lfd, $0, len) == 0 && listen(lfd, 1) == 0 && getsockname(lfd, $0, &len) == 0
                && connect(client, $0, len) == 0
        }
    }
    let server = ok ? accept(lfd, nil, nil) : -1
    precondition(server >= 0, "closedPort: no connection to hold the port")
    close(lfd)
    for fd in [client, server] { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
    heldPorts.keep([client, server])
    return UInt16(bigEndian: a.sin_port)
}

/// The connections that hold the ports of `closedPort`, never closed.
private let heldPorts = HeldDescriptors()

private final class HeldDescriptors: @unchecked Sendable {
    private let lock = NSLock()
    private var fds: [Int32] = []
    func keep(_ more: [Int32]) { lock.lock(); fds += more; lock.unlock() }
}

/// Collects a session's events in order.
final class Recorder: @unchecked Sendable {
    let queue = DispatchQueue(label: "leyline.rdp.tests")
    private let lock = NSLock()
    private var list: [RDPSessionEvent] = []

    func add(_ e: RDPSessionEvent) { lock.lock(); list.append(e); lock.unlock() }
    var events: [RDPSessionEvent] { lock.lock(); defer { lock.unlock() }; return list }

    var end: RDPEnd? {
        for e in events { if case .ended(let x) = e { return x } }
        return nil
    }

    func waitEnd(_ seconds: Double = 10) -> RDPEnd? {
        _ = eventually(seconds) { end != nil }
        return end
    }

    func first<T>(_ pick: (RDPSessionEvent) -> T?) -> T? {
        for e in events { if let v = pick(e) { return v } }
        return nil
    }

    func all<T>(_ pick: (RDPSessionEvent) -> T?) -> [T] { events.compactMap(pick) }

    func wait<T>(_ seconds: Double = 10, _ pick: @escaping (RDPSessionEvent) -> T?) -> T? {
        var found: T?
        _ = eventually(seconds) {
            found = first(pick)
            return found != nil
        }
        return found
    }

    var names: [String] {
        events.map { e in
            switch e {
            case .firstUse: "firstUse"
            case .identityMismatch: "identityMismatch"
            case .connected: "connected"
            case .surfaces: "surfaces"
            case .frame: "frame"
            case .loginRefused: "loginRefused"
            case .connectionLost: "connectionLost"
            case .reconnecting: "reconnecting"
            case .reconnectQuestion: "reconnectQuestion"
            case .reconnected: "reconnected"
            case .remoteClipboard: "remoteClipboard"
            case .clipboardData: "clipboardData"
            case .filesReceived: "filesReceived"
            case .redirectionOff: "redirectionOff"
            case .elsewhereRefused: "elsewhereRefused"
            case .ended: "ended"
            }
        }
    }
}

/// The pipes and sockets open in this process.
func openPipesAndSockets() -> Set<Int32> {
    Set((0..<getdtablesize()).filter { fd in
        var st = stat()
        guard fstat(fd, &st) == 0 else { return false }
        let kind = st.st_mode & S_IFMT
        return kind == S_IFIFO || kind == S_IFSOCK
    })
}

func closesOnExec(_ fd: Int32) -> Bool { fcntl(fd, F_GETFD) & FD_CLOEXEC != 0 }

/// The lines the stand-in wrote about what it saw ("seen ...").
func seen(_ s: RDPSession) -> [String] {
    s.log.filter { $0.hasPrefix("seen ") }.map { String($0.dropFirst(5)) }
}

/// A private temporary folder, by its real path.
func tempFolder(_ name: String) -> String {
    let d = "\(NSTemporaryDirectory())leyline-rdp-test-\(name)-\(UUID().uuidString)"
    try? FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true,
                                             attributes: [.posixPermissions: 0o700])
    return realPath(d) ?? d
}

/// The arguments and environment of a running process, as the kernel keeps
/// them (KERN_PROCARGS2).
func processArgsAndEnv(_ pid: pid_t) -> [UInt8]? {
    var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
    var size = 0
    guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return nil }
    var buf = [UInt8](repeating: 0, count: size)
    guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0 else { return nil }
    return Array(buf[0..<size])
}

/// The variable names in KERN_PROCARGS2's buffer: argc, the executable's
/// path, padding, argc arguments, then the environment.
func environmentNames(_ raw: [UInt8]) -> [String] {
    guard raw.count > 4 else { return [] }
    let argc = Int(raw.withUnsafeBytes { $0.load(as: Int32.self) })
    var i = 4
    func string() -> String? {
        guard i < raw.count else { return nil }
        let start = i
        while i < raw.count && raw[i] != 0 { i += 1 }
        let s = String(decoding: raw[start..<i], as: UTF8.self)
        while i < raw.count && raw[i] == 0 { i += 1 }
        return s
    }
    _ = string()  // the executable's path
    for _ in 0..<argc { _ = string() }
    var names: [String] = []
    while let s = string(), !s.isEmpty, let eq = s.firstIndex(of: "=") {
        if s.hasPrefix("ptr_munge=") || s.hasPrefix("executable_path=") || s.hasPrefix("main_stack=") { break }
        names.append(String(s[..<eq]))
    }
    return names.sorted()
}

func contains(_ hay: [UInt8], _ needle: [UInt8]) -> Bool {
    guard !needle.isEmpty, hay.count >= needle.count else { return false }
    for i in 0...(hay.count - needle.count) where hay[i] == needle[0] {
        if Array(hay[i..<(i + needle.count)]) == needle { return true }
    }
    return false
}

/// Reads one BGRA pixel of a surface.
func pixel(_ s: IOSurface, x: Int, y: Int) -> [UInt8] {
    s.lock(options: .readOnly, seed: nil)
    defer { s.unlock(options: .readOnly, seed: nil) }
    let p = s.baseAddress.advanced(by: y * s.bytesPerRow + x * 4).assumingMemoryBound(to: UInt8.self)
    return [p[0], p[1], p[2], p[3]]
}

/// A password source that counts its calls.
final class CountingPassword: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    private var numbers: [UInt32] = []
    private var keys: [String] = []
    let bytes: [UInt8]
    init(_ s: String) { bytes = Array(s.utf8) }
    var calls: Int { lock.lock(); defer { lock.unlock() }; return n }
    /// The session attempt of each call, in order.
    var attempts: [UInt32] { lock.lock(); defer { lock.unlock() }; return numbers }
    /// The public key that the helper matched, for each call in order.
    var matchedKeys: [String] { lock.lock(); defer { lock.unlock() }; return keys }
    /// Writes the password into the session's pipe, as the core does.
    var source: RDPPasswordWriter {
        { [self] pipe, attempt, matched in
            lock.lock(); n += 1; numbers.append(attempt); keys.append(matched.publicKeySHA256); lock.unlock()
            writeAll(pipe, bytes)
            return true
        }
    }
}
