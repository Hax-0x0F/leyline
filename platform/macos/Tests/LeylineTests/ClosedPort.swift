import Foundation

/// A port on 127.0.0.1 that refuses every connection: TCP port 1, below
/// the ephemeral range (49152 to 65535), so the system never hands it out
/// to a listener of a test running in parallel. A port that was free, or
/// one held open after its listener closed, is not safe: on macOS 27 a
/// dual-stack `::` bind to port 0 got a held port, and a bind with
/// `SO_REUSEADDR` always does (#84). Not a socket bound without `listen`
/// either: macOS drops a connection to one, and the connect waits for its
/// timeout. The check fails the test at once if something listens there.
func closedPort() -> UInt16 {
    let port: UInt16 = 1
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    defer { close(fd) }
    var a = sockaddr_in()
    a.sin_family = sa_family_t(AF_INET)
    a.sin_port = port.bigEndian
    a.sin_addr.s_addr = inet_addr("127.0.0.1")
    let result = withUnsafePointer(to: &a) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }
    let error = errno
    precondition(result != 0 && error == ECONNREFUSED,
                 "closedPort: 127.0.0.1:1 does not refuse a connection (errno \(error)); something listens there")
    return port
}
