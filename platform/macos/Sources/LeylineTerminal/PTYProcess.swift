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
    private let stateLock = NSLock()
    private var exitStatus: Int32?

    // Writes never wait for the child: the master is non-blocking, and
    // what the child has not taken yet waits in `pending`, which a write
    // source drains off the main thread. A host that does not read would
    // otherwise freeze the app on a large paste
    // (docs/findings/terminal.md#a-blocking-pty-write-froze-the-app).
    // The write side has its own descriptor, a dup of the master, so that
    // it is closed only in the write source's cancel handler, after the
    // last write on it.
    private let writer: Int32
    private let writeSource: DispatchSourceWrite
    private let pendingLock = NSLock()
    private var pending: [UInt8] = []
    private var pendingStart = 0
    private var writeSourceRunning = false
    private var writesClosed = false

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
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        writer = fcntl(fd, F_DUPFD_CLOEXEC, 0)
        if writer < 0 {
            let code = POSIXErrorCode(rawValue: errno) ?? .EMFILE
            kill(child, SIGKILL)
            var status: Int32 = 0
            while waitpid(child, &status, 0) < 0 && errno == EINTR {}
            close(fd)
            throw POSIXError(code)
        }
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        writeSource = DispatchSource.makeWriteSource(
            fileDescriptor: writer, queue: DispatchQueue(label: "leyline.pty.write", qos: .userInitiated))
        writeSource.setEventHandler { [self] in drainPending() }
        writeSource.setCancelHandler { [writer] in close(writer) }
        // The handlers hold the process strongly, so it lives until the
        // child has ended and was reaped, also when its owner (a closed tab)
        // is gone: no zombie and no open PTY. Dispatch releases both
        // handlers once the cancel handler has run, which ends the cycle.
        source.setEventHandler { [self] in
            var buffer = [UInt8](repeating: 0, count: 32 * 1024)
            let n = read(master, &buffer, buffer.count)
            if n > 0 {
                onData(Array(buffer[0..<n]))
            } else if n == 0 || (errno != EAGAIN && errno != EINTR) {
                source.cancel()
            }
        }
        source.setCancelHandler { [self] in
            // Wait without reaping, so the pid cannot be reused while
            // `send(signal:)` may still send to it; then reap under the lock.
            var info = siginfo_t()
            while waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT) < 0 && errno == EINTR {}
            var status: Int32 = 0
            stateLock.lock()
            while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
            exitStatus = status
            stateLock.unlock()
            closeWrites()
            close(master)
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

    /// Queues all bytes for the child and returns without waiting for it.
    /// Typed text, pasted text and the terminal's replies reach the child
    /// only here. Bytes keep the order of the calls, and the bytes of one
    /// call are never split by another call's, so bracketed paste markers
    /// stay around their paste.
    public func write(_ bytes: [UInt8]) {
        guard !bytes.isEmpty else { return }
        pendingLock.lock()
        defer { pendingLock.unlock() }
        guard !writesClosed else { return }
        var offset = 0
        // Write at once only when nothing waits, so nothing overtakes it.
        if pendingStart == pending.count {
            guard let taken = writeNow(bytes) else { return }
            offset = taken
        }
        guard offset < bytes.count else { return }
        pending += bytes[offset...]
        if !writeSourceRunning {
            writeSourceRunning = true
            writeSource.resume()
        }
    }

    /// Writes as much of `bytes` as the child takes now. Returns how many
    /// bytes it took, or nil after an error, such as a hung-up child.
    private func writeNow(_ bytes: ArraySlice<UInt8>) -> Int? {
        var offset = bytes.startIndex
        while offset < bytes.endIndex {
            let n = bytes[offset...].withUnsafeBufferPointer { Darwin.write(writer, $0.baseAddress, $0.count) }
            if n > 0 {
                offset += n
            } else if n < 0 && errno == EINTR {
                continue
            } else if n < 0 && errno == EAGAIN {
                break
            } else {
                return nil
            }
        }
        return offset - bytes.startIndex
    }

    private func writeNow(_ bytes: [UInt8]) -> Int? { writeNow(bytes[...]) }

    /// Runs on the write queue when the child can take more.
    private func drainPending() {
        pendingLock.lock()
        defer { pendingLock.unlock() }
        guard !writesClosed else { return }
        if let taken = writeNow(pending[pendingStart...]) {
            pendingStart += taken
        } else {
            pendingStart = pending.count
        }
        if pendingStart == pending.count {
            pending = []
            pendingStart = 0
            writeSourceRunning = false
            writeSource.suspend()
        } else if pendingStart >= 64 * 1024 {
            pending.removeFirst(pendingStart)
            pendingStart = 0
        }
    }

    /// Drops what was not written and ends the write side, once the child
    /// has ended. A suspended source must be resumed to run its cancel
    /// handler, which closes the write descriptor.
    private func closeWrites() {
        pendingLock.lock()
        defer { pendingLock.unlock() }
        guard !writesClosed else { return }
        writesClosed = true
        pending = []
        pendingStart = 0
        writeSource.cancel()
        if !writeSourceRunning {
            writeSourceRunning = true
            writeSource.resume()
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
        send(signal: SIGHUP)
    }

    /// Ends the child: hangs up, then kills it if it has not ended after
    /// `grace`. The process stays alive until the child is reaped, so the
    /// caller can drop it at once.
    public func terminate(grace: DispatchTimeInterval = .seconds(3)) {
        send(signal: SIGHUP)
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + grace) { [self] in
            send(signal: SIGKILL)
        }
    }

    /// Sends a signal while the child is not reaped yet, never after, so a
    /// reused pid is never signalled.
    private func send(signal number: Int32) {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard exitStatus == nil else { return }
        kill(pid, number)
    }

    /// The exit code of a child that ended normally, or `nil`.
    public static func exitCode(_ status: Int32) -> Int32? {
        (status & 0x7f) == 0 ? (status >> 8) & 0xff : nil
    }
}

/// What a terminal tab talks to: a child process on a PTY (OpenSSH, sftp),
/// or a network connection (Telnet). Every method may be called from any
/// thread.
public protocol TerminalChannel: AnyObject, Sendable {
    /// Typed or pasted text, and the terminal's replies to queries.
    func write(_ bytes: [UInt8])
    /// The terminal's new size.
    func resize(cols: UInt16, rows: UInt16)
    /// Hangs up, as closing a terminal does: the person's Disconnect.
    func hangUp()
    /// Ends it for good, because its tab is gone.
    func end()
}

extension PTYProcess: TerminalChannel {
    public func end() { terminate() }
}

/// The channel of one terminal, behind a lock: the terminal's replies to
/// queries arrive on the PTY queue while the main thread starts and ends
/// connections, so the reference is never read and written unsynchronised.
public final class PTYProcessSlot: @unchecked Sendable {
    private let lock = NSLock()
    private var current: (any TerminalChannel)?

    public init() {}

    public var process: (any TerminalChannel)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return current
        }
        set {
            lock.lock()
            current = newValue
            lock.unlock()
        }
    }

    /// Writes to the current channel, if any.
    public func write(_ bytes: [UInt8]) { process?.write(bytes) }
}
