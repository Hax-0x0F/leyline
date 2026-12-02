import Darwin
import Foundation

/// A child process on a pseudo-terminal, read on a background queue.
///
/// This is the part that Leyline's shell owns for libghostty-vt. SwiftTerm
/// brings its own (`LocalProcess`), but the hooks below use this one for both
/// candidates, so that the bytes that reach the server are the same code path.
public final class PTYProcess {
    public let pid: pid_t
    public let master: Int32
    private let source: DispatchSourceRead
    private let writeLock = NSLock()
    private var exited = false

    /// Starts `argv[0]` with `env` on a new PTY of the given size. `onData`
    /// runs on `queue` with each chunk the child writes. `onExit` runs once.
    public init(
        argv: [String], env: [String: String], cols: UInt16, rows: UInt16,
        queue: DispatchQueue, onData: @escaping ([UInt8]) -> Void, onExit: @escaping () -> Void
    ) throws {
        // Build every C string before fork: the child may only call execve.
        let cArgs = argv.map { strdup($0) } + [nil]
        let cEnv = env.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            cArgs.forEach { free($0) }
            cEnv.forEach { free($0) }
        }
        var size = winsize(ws_row: rows, ws_col: cols, ws_xpixel: 0, ws_ypixel: 0)
        var fd: Int32 = -1
        let child = forkpty(&fd, nil, nil, &size)
        if child < 0 {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        if child == 0 {
            cArgs.withUnsafeBufferPointer { a in
                cEnv.withUnsafeBufferPointer { e in
                    _ = execve(a[0], a.baseAddress, e.baseAddress)
                }
            }
            _exit(127)
        }
        pid = child
        master = fd
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            var buffer = [UInt8](repeating: 0, count: 64 * 1024)
            let n = read(self.master, &buffer, buffer.count)
            if n > 0 {
                onData(Array(buffer[0..<n]))
            } else if n == 0 || (errno != EAGAIN && errno != EINTR) {
                self.source.cancel()
            }
        }
        source.setCancelHandler { [weak self] in
            guard let self else { return }
            var status: Int32 = 0
            waitpid(self.pid, &status, 0)
            close(self.master)
            self.exited = true
            onExit()
        }
        source.resume()
    }

    /// Writes all bytes to the child, retrying short writes. This is the only
    /// path by which typed text, Insert and the account password reach it.
    public func write(_ bytes: [UInt8]) {
        writeLock.lock()
        defer { writeLock.unlock() }
        var offset = 0
        while offset < bytes.count {
            let n = bytes[offset...].withUnsafeBufferPointer { Darwin.write(master, $0.baseAddress, $0.count) }
            if n > 0 {
                offset += n
            } else if n < 0 && errno != EINTR && errno != EAGAIN {
                return
            }
        }
    }

    public func resize(cols: UInt16, rows: UInt16) {
        var size = winsize(ws_row: rows, ws_col: cols, ws_xpixel: 0, ws_ypixel: 0)
        _ = ioctl(master, TIOCSWINSZ, &size)
    }

    public func terminate() {
        kill(pid, SIGHUP)
    }
}
