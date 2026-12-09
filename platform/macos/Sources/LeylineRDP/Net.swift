// Sockets and pipes for the helper. The app, not the helper, opens the
// connection to the server: the helper has no network. From prototype 6
// (prototypes/06-rdp/app/Net.swift).
import Darwin
import Foundation

/// Connects to host:port, resolving the name here, and returns the socket.
func tcpConnect(host: String, port: UInt16, timeout: Double) throws -> Int32 {
    var hints = addrinfo()
    hints.ai_socktype = SOCK_STREAM
    hints.ai_protocol = IPPROTO_TCP
    var res: UnsafeMutablePointer<addrinfo>?
    let rc = getaddrinfo(host, String(port), &hints, &res)
    guard rc == 0, let first = res else {
        throw HelperError("cannot resolve \(host): \(String(cString: gai_strerror(rc)))")
    }
    defer { freeaddrinfo(res) }
    var lastError = "no address"
    var ai: UnsafeMutablePointer<addrinfo>? = first
    while let a = ai {
        let fd = socket(a.pointee.ai_family, a.pointee.ai_socktype, a.pointee.ai_protocol)
        if fd >= 0 {
            closeOnExec([fd])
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
    throw HelperError("cannot connect to \(host):\(port): \(lastError)")
}

/// Marks descriptors of the app's to close on exec, right after they are
/// made. The core starts children of its own (the vault helpers, bw, git)
/// that inherit every descriptor without the flag, and so would anything
/// else the app starts. A child that outlived an app crash would hold the
/// helper's input open: no end of input, and the session would stay
/// connected without the app. macOS has no pipe2 or SOCK_CLOEXEC, so a
/// spawn on another thread between the call that makes a descriptor and
/// this one can still inherit it; the window is a few instructions.
/// The helper's own copies are made by the spawn's dup2, which clears
/// the flag.
func closeOnExec(_ fds: [Int32]) {
    for fd in fds { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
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

/// The read end of a pipe that already holds `bytes` and is closed for
/// writing. A pipe holds 16 KiB before a write would block; a password and
/// a Seatbelt extension token are far shorter.
func filledPipe(_ bytes: [UInt8]) throws -> Int32 {
    var p: [Int32] = [-1, -1]
    guard pipe(&p) == 0 else { throw HelperError("pipe") }
    closeOnExec(p)
    _ = fcntl(p[1], F_SETNOSIGPIPE, 1)  // like every pipe the app writes to
    var off = 0
    while off < bytes.count {
        let n = bytes[off...].withUnsafeBufferPointer { write(p[1], $0.baseAddress, $0.count) }
        if n <= 0 { break }
        off += n
    }
    close(p[1])
    guard off == bytes.count else {
        close(p[0])
        throw HelperError("the pipe did not take every byte")
    }
    return p[0]
}

/// An empty pipe whose ends close on exec, so no other child of the app
/// holds the write end open: the helper sees the end of the password when
/// the session closes it.
func emptyPipe() throws -> (read: Int32, write: Int32) {
    var p: [Int32] = [-1, -1]
    guard pipe(&p) == 0 else { throw HelperError("pipe") }
    closeOnExec(p)
    // A write after the helper closed its end fails with EPIPE instead of
    // ending the app: the core writes the password into this end.
    _ = fcntl(p[1], F_SETNOSIGPIPE, 1)
    return (p[0], p[1])
}

/// Writes every byte, or stops at the first error. A pipe takes 16 KiB
/// without blocking; a password is at most 1024 bytes.
func writeAll(_ fd: Int32, _ bytes: [UInt8]) {
    var off = 0
    while off < bytes.count {
        let n = bytes[off...].withUnsafeBufferPointer { write(fd, $0.baseAddress, $0.count) }
        if n < 0 && errno == EINTR { continue }
        if n <= 0 { return }
        off += n
    }
}

/// Zeroes a buffer in place. Best effort: a copy that Swift made earlier
/// (copy on write) is not reached.
func wipe(_ bytes: inout [UInt8]) {
    bytes.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
}
