import Darwin
import Foundation

/// A child process on a pseudo-terminal, read on a background queue. This is
/// the part of the terminal that Leyline's shell owns (ADR 0008): the
/// adapter that starts a program, such as the system's OpenSSH client. The
/// core never starts programs (ADR 0001).
///
/// Nothing here records what is written or read: typed text, including a
/// password that a person types at a prompt, goes straight to the child.
public final class PTYProcess: @unchecked Sendable {
    public let pid: pid_t
    private let master: Int32
    private let source: DispatchSourceRead
    private let writeLock = NSLock()
    private let stateLock = NSLock()
    private var exitStatus: Int32?

    /// Starts `program` with exactly `arguments` and `environment`, nothing
    /// inherited, on a new PTY of the given size. `onData` runs on `queue`
    /// with each chunk that the child writes; `onExit` runs once on `queue`,
    /// with the status from `waitpid`.
    public init(
        program: String, arguments: [String], environment: [String: String],
        cols: UInt16, rows: UInt16, queue: DispatchQueue,
        onData: @escaping @Sendable ([UInt8]) -> Void,
        onExit: @escaping @Sendable (Int32) -> Void
    ) throws {
        // Every C string and value is made before fork: the child may only
        // make async-signal-safe calls before execve.
        let argv = ([program] + arguments).map { strdup($0) } + [nil]
        let envp = environment.sorted { $0.key < $1.key }.map { strdup("\($0.key)=\($0.value)") } + [nil]
        let path = strdup(program)
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
            free(path)
        }
        let highestFD = Int32(min(getdtablesize(), 65_536))
        var size = winsize(ws_row: rows, ws_col: cols, ws_xpixel: 0, ws_ypixel: 0)
        var fd: Int32 = -1
        let child = forkpty(&fd, nil, nil, &size)
        if child < 0 {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        if child == 0 {
            // Only the PTY (0, 1, 2) reaches the program: no other file,
            // socket or pipe of the app.
            var other: Int32 = 3
            while other < highestFD {
                close(other)
                other += 1
            }
            signal(SIGPIPE, SIG_DFL)
            argv.withUnsafeBufferPointer { a in
                envp.withUnsafeBufferPointer { e in
                    _ = execve(path, a.baseAddress, e.baseAddress)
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
            var buffer = [UInt8](repeating: 0, count: 32 * 1024)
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
            while waitpid(self.pid, &status, 0) < 0 && errno == EINTR {}
            close(self.master)
            self.stateLock.lock()
            self.exitStatus = status
            self.stateLock.unlock()
            onExit(status)
        }
        source.resume()
    }

    /// Whether the child has ended and its status was read.
    public var hasExited: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return exitStatus != nil
    }

    /// Writes all bytes to the child, retrying short writes. Typed text,
    /// pasted text and the terminal's replies reach the child only here.
    public func write(_ bytes: [UInt8]) {
        guard !bytes.isEmpty, !hasExited else { return }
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

    /// Tells the child the new size (SIGWINCH).
    public func resize(cols: UInt16, rows: UInt16) {
        guard !hasExited else { return }
        var size = winsize(ws_row: rows, ws_col: cols, ws_xpixel: 0, ws_ypixel: 0)
        _ = ioctl(master, TIOCSWINSZ, &size)
    }

    /// Hangs up, as closing a terminal does. The child's exit then arrives
    /// through `onExit`.
    public func hangUp() {
        guard !hasExited else { return }
        kill(pid, SIGHUP)
    }

    /// The exit code of a child that ended normally, or `nil`.
    public static func exitCode(_ status: Int32) -> Int32? {
        (status & 0x7f) == 0 ? (status >> 8) & 0xff : nil
    }
}
