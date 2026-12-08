// Sockets, pipes and process checks for the app. The app, not the helper,
// opens the connection to the server: the helper has no network.
import Darwin
import Foundation

/// Connects to host:port (resolving the name here) and returns the socket.
func tcpConnect(host: String, port: UInt16, timeout: Double = 10) throws -> Int32 {
    var hints = addrinfo()
    hints.ai_socktype = SOCK_STREAM
    hints.ai_protocol = IPPROTO_TCP
    var res: UnsafeMutablePointer<addrinfo>?
    let rc = getaddrinfo(host, String(port), &hints, &res)
    guard rc == 0, let first = res else {
        throw ProbeError("cannot resolve \(host): \(String(cString: gai_strerror(rc)))")
    }
    defer { freeaddrinfo(res) }
    var lastError = "no address"
    var ai: UnsafeMutablePointer<addrinfo>? = first
    while let a = ai {
        let fd = socket(a.pointee.ai_family, a.pointee.ai_socktype, a.pointee.ai_protocol)
        if fd >= 0 {
            var one: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            let flags = fcntl(fd, F_GETFL)
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
            var r = connect(fd, a.pointee.ai_addr, a.pointee.ai_addrlen)
            if r != 0 && errno == EINPROGRESS {
                var p = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                if poll(&p, 1, Int32(timeout * 1000)) == 1 {
                    var err: Int32 = 0
                    var len = socklen_t(MemoryLayout<Int32>.size)
                    getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len)
                    r = err == 0 ? 0 : -1
                    errno = err
                } else {
                    errno = ETIMEDOUT
                }
            }
            if r == 0 {
                _ = fcntl(fd, F_SETFL, flags)
                keepAlive(fd)
                return fd
            }
            lastError = String(cString: strerror(errno))
            close(fd)
        }
        ai = a.pointee.ai_next
    }
    throw ProbeError("cannot connect to \(host):\(port): \(lastError)")
}

/// TCP keepalive as FreeRDP sets it on sockets that it opens itself
/// (FreeRDP_TcpKeepAlive: 5 s idle, every 2 s, 3 probes). The helper gets
/// the app's socket, so the app sets it: without it, an idle session notices
/// a silent outage only when it next sends.
func keepAlive(_ fd: Int32) {
    var on: Int32 = 1, idle: Int32 = 5, interval: Int32 = 2, count: Int32 = 3
    let n = socklen_t(MemoryLayout<Int32>.size)
    setsockopt(fd, SOL_SOCKET, SO_KEEPALIVE, &on, n)
    setsockopt(fd, IPPROTO_TCP, TCP_KEEPALIVE, &idle, n)
    setsockopt(fd, IPPROTO_TCP, TCP_KEEPINTVL, &interval, n)
    setsockopt(fd, IPPROTO_TCP, TCP_KEEPCNT, &count, n)
}

/// A pipe that already holds `bytes` and is closed for writing. The app
/// keeps its own copy of the read end, so a test can read what the helper
/// left unread.
struct SecretPipe {
    let readFd: Int32
    let keepFd: Int32

    init(_ bytes: [UInt8]) throws {
        var p: [Int32] = [0, 0]
        guard pipe(&p) == 0 else { throw ProbeError("pipe") }
        var off = 0
        while off < bytes.count {
            let n = bytes[off...].withUnsafeBufferPointer { write(p[1], $0.baseAddress, $0.count) }
            if n <= 0 { break }
            off += n
        }
        close(p[1])
        readFd = p[0]
        keepFd = dup(p[0])
    }

    /// After the helper has ended: the bytes it did not read.
    func unread() -> Int {
        _ = fcntl(keepFd, F_SETFL, O_NONBLOCK)
        var total = 0
        var b = [UInt8](repeating: 0, count: 2048)
        while true {
            let n = read(keepFd, &b, b.count)
            if n <= 0 { break }
            total += n
        }
        memset_s(&b, b.count, 0, b.count)
        return total
    }

    func closeAll() { close(readFd); close(keepFd) }
}

/// A listener on 127.0.0.1 that counts connections; with `echo` it sends
/// back what it reads.
final class Listener: @unchecked Sendable {
    let port: UInt16
    private let fd: Int32
    private let lock = NSLock()
    private var count_ = 0
    var accepted: Int { lock.lock(); defer { lock.unlock() }; return count_ }

    init(echo: Bool) throws {
        let sfd = socket(AF_INET, SOCK_STREAM, 0)
        fd = sfd
        var a = sockaddr_in()
        a.sin_family = sa_family_t(AF_INET)
        a.sin_addr.s_addr = inet_addr("127.0.0.1")
        a.sin_port = 0
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ok = withUnsafeMutablePointer(to: &a) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(sfd, $0, len) == 0 && listen(sfd, 8) == 0 && getsockname(sfd, $0, &len) == 0
            }
        }
        guard ok else { throw ProbeError("listener") }
        port = UInt16(bigEndian: a.sin_port)
        let lfd = fd
        Thread.detachNewThread { [self] in
            while true {
                let c = accept(lfd, nil, nil)
                if c < 0 { return }
                lock.lock(); count_ += 1; lock.unlock()
                if echo {
                    var b = [UInt8](repeating: 0, count: 64)
                    let n = read(c, &b, b.count)
                    if n > 0 { _ = write(c, b, n) }
                }
                close(c)
            }
        }
    }

    func stop() { close(fd) }
}

/// The arguments and environment of a running process, as the kernel keeps
/// them (KERN_PROCARGS2). Used to check that the password is in neither.
func processArgsAndEnv(_ pid: pid_t) -> [UInt8]? {
    var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
    var size = 0
    guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return nil }
    var buf = [UInt8](repeating: 0, count: size)
    guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0 else { return nil }
    return Array(buf[0..<size])
}

func contains(_ hay: [UInt8], _ needle: [UInt8]) -> Bool {
    guard !needle.isEmpty, hay.count >= needle.count else { return false }
    for i in 0...(hay.count - needle.count) where hay[i] == needle[0] {
        if Array(hay[i..<(i + needle.count)]) == needle { return true }
    }
    return false
}
