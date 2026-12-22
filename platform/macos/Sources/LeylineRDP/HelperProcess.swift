// Starts the RDP helper, reads its events, receives its IOSurfaces, passes
// it descriptors and notices when it ends. One HelperProcess per session.
// From prototype 6 (prototypes/06-rdp/app/Helper.swift).
import Darwin
import Foundation
import IOSurface

/// One event line from the helper: a JSON object with an "event" name.
struct HelperEvent {
    let json: [String: Any]
    var name: String { json["event"] as? String ?? "" }
    func string(_ key: String) -> String? { json[key] as? String }
    func int(_ key: String) -> Int? { json[key] as? Int }
    func bool(_ key: String) -> Bool { json[key] as? Bool ?? false }

    /// The fingerprints of a `certificate` event. The helper prints
    /// "02:6A:...", as a person compares it; the app keeps one form, and an
    /// empty one when the event has none.
    var fingerprints: RDPFingerprints {
        func plain(_ key: String) -> String {
            (string(key) ?? "").filter(\.isHexDigit).lowercased()
        }
        return RDPFingerprints(certificateSHA256: plain("certificate_sha256"),
                               publicKeySHA256: plain("public_key_sha256"))
    }

    /// Parses one line, or nil when it is not an event.
    init?(line: String) {
        guard let json = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
              json["event"] is String
        else { return nil }
        self.json = json
    }
}

/// How the helper process ended, from waitpid.
public struct RDPHelperExit: Sendable, Equatable {
    public let code: Int32?
    public let signal: Int32?
}

struct HelperError: Error, CustomStringConvertible {
    let description: String
    init(_ s: String) { description = s }
}

/// What the helper gets at start. Every descriptor goes to a fixed number in
/// the helper (prototypes/06-rdp/README.md); nothing else of the app's is
/// inherited, and the environment is the helper's own.
struct HelperSpawn {
    var executable: String
    var arguments: [String]
    /// The helper's own folder: its HOME and TMPDIR.
    var configDir: String
    /// The connected socket to the server, as descriptor 4.
    var socketFd: Int32?
    /// The read end of a pipe that holds the password, as descriptor 3.
    var passwordFd: Int32?
    /// A UNIX socket pair: the helper gets one end as descriptor 5.
    var fdSocket = false
    /// The read end of a pipe with the shared folder's extension, as 6.
    var driveTokenFd: Int32?
    /// Whether the helper sends IOSurfaces to the app's Mach port.
    var toApp = true
}

final class HelperProcess: @unchecked Sendable {
    let pid: pid_t
    private let lock = NSLock()
    private let stdinFd: Int32
    /// The app's end of the descriptor socket (fdpass.rs in the helper).
    private let fdSock: Int32?
    private let port: mach_port_t
    private var log: [String] = []
    private var inputClosed = false
    /// Where commands are written to the helper's input, one after the
    /// other (`send`).
    private let input = DispatchQueue(label: "leyline.rdp.helper.input")
    /// The size of each command sent and not yet written, oldest first from
    /// `oldestUnwritten`, and their sum. The oldest is the one being
    /// written, or the next to be.
    private var unwritten: [Int] = []
    private var oldestUnwritten = 0
    private var unwrittenBytes = 0
    /// The helper was ended for leaving too much unread. Each later send
    /// is dropped until the process is reaped, so it is logged and
    /// killed once.
    private var endedForUnread = false

    // The callbacks hold their session until the helper ended; then they
    // are dropped, so neither keeps the other alive.
    private var onEvent: ((HelperEvent) -> Void)?
    private var onSurfaces: ((UInt32, [IOSurface]) -> Void)?
    /// Called once, after standard output reached its end and the process
    /// was reaped, so every event comes before it.
    private var onEnd: ((RDPHelperExit) -> Void)?
    private let ending = DispatchGroup()
    /// Left once the process was reaped, for `waitForExit(timeout:)`.
    private let reaped = DispatchGroup()
    private var exitStatus: RDPHelperExit?

    /// Only one spawn at a time: the registered Mach ports belong to the
    /// whole task, and every child started meanwhile would inherit them.
    private static let spawnLock = NSLock()

    init(_ s: HelperSpawn,
         onEvent: @escaping (HelperEvent) -> Void,
         onSurfaces: @escaping (UInt32, [IOSurface]) -> Void,
         onEnd: @escaping (RDPHelperExit) -> Void) throws {
        self.onEvent = onEvent
        self.onSurfaces = onSurfaces
        self.onEnd = onEnd
        // The port that receives the surfaces.
        var port: mach_port_t = 0
        guard mach_port_allocate(mach_task_self_, MACH_PORT_RIGHT_RECEIVE, &port) == KERN_SUCCESS,
              mach_port_insert_right(mach_task_self_, port, port,
                                     mach_msg_type_name_t(MACH_MSG_TYPE_MAKE_SEND)) == KERN_SUCCESS
        else { throw HelperError("cannot allocate a Mach port") }
        self.port = port

        var inPipe: [Int32] = [-1, -1], outPipe: [Int32] = [-1, -1], errPipe: [Int32] = [-1, -1]
        guard pipe(&inPipe) == 0, pipe(&outPipe) == 0, pipe(&errPipe) == 0 else {
            let error = String(cString: strerror(errno))
            for fd in inPipe + outPipe + errPipe where fd >= 0 { close(fd) }
            mach_port_destruct(mach_task_self_, port, -1, 0)
            throw HelperError("pipe: \(error)")
        }
        // The app's ends close on exec (`closeOnExec`); the helper's are
        // moved by dup2, which clears the flag on the copy it gets.
        closeOnExec(inPipe + outPipe + errPipe)
        // A command written after the helper's read end closed fails with
        // EPIPE instead of raising SIGPIPE, which the app does not ignore and
        // which ends the whole process. The window lasts from the helper's
        // death to `waitForExit` setting `inputClosed`; a helper that closed
        // its input and lives on keeps it open as long as it likes.
        _ = fcntl(inPipe[1], F_SETNOSIGPIPE, 1)
        var pair: [Int32] = [-1, -1]
        if s.fdSocket {
            guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else {
                for fd in inPipe + outPipe + errPipe { close(fd) }
                mach_port_destruct(mach_task_self_, port, -1, 0)
                throw HelperError("socketpair")
            }
            closeOnExec(pair)
            var one: Int32 = 1
            setsockopt(pair[0], SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        }

        var fa: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&fa)
        // Each source goes to a high number first: a source may itself be
        // 0 to 7, and a direct dup2 would overwrite it before it is moved.
        // The high numbers start above every source (prototype 6, W11).
        var targets: [(Int32, Int32)] = [(inPipe[0], 0), (outPipe[1], 1), (errPipe[1], 2)]
        if let p = s.passwordFd { targets.append((p, 3)) }
        if let k = s.socketFd { targets.append((k, 4)) }
        if s.fdSocket { targets.append((pair[1], 5)) }
        if let t = s.driveTokenFd { targets.append((t, 6)) }
        let stage = max(targets.map(\.0).max() ?? 0, 7) + 1
        for (i, t) in targets.enumerated() { posix_spawn_file_actions_adddup2(&fa, t.0, stage + Int32(i)) }
        for (i, t) in targets.enumerated() { posix_spawn_file_actions_adddup2(&fa, stage + Int32(i), t.1) }
        // POSIX_SPAWN_CLOEXEC_DEFAULT below closes only the descriptors that
        // no file action names. The staging numbers are dup2 targets, so
        // they would stay open in the helper: a second copy of the TCP
        // socket, and of each pipe (a scratch posix_spawn test on
        // 2026-12-09: the child had 3, 4, 8 and 9). They are closed here,
        // after the second move: the helper gets 0 to 6 at most and nothing
        // else of the app.
        for i in targets.indices { posix_spawn_file_actions_addclose(&fa, stage + Int32(i)) }
        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        // Signals start at their defaults and unblocked: posix_spawn would
        // otherwise pass on what the app ignores or blocks, and a helper
        // that ignores SIGTERM would outlive its session.
        var all = sigset_t(), none = sigset_t()
        sigfillset(&all)
        sigemptyset(&none)
        posix_spawnattr_setsigdefault(&attr, &all)
        posix_spawnattr_setsigmask(&attr, &none)
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF
                                              | POSIX_SPAWN_SETSIGMASK))

        // An environment of its own: no variable of the app's, no secret.
        let env = ["HOME=\(s.configDir)", "TMPDIR=\(s.configDir)/", "WLOG_LEVEL=WARN"]
        let argv = [s.executable] + s.arguments + (s.toApp ? ["--to-app"] : [])
        var cArgs = argv.map { strdup($0) } + [nil]
        var cEnv = env.map { strdup($0) } + [nil]
        defer {
            cArgs.forEach { free($0) }
            cEnv.forEach { free($0) }
            posix_spawn_file_actions_destroy(&fa)
            posix_spawnattr_destroy(&attr)
        }

        var pid: pid_t = 0
        // The registered ports belong to the whole task, not to this
        // spawn: any process that the app starts while they are registered
        // inherits a send right to the surface port. `spawnLock` keeps
        // other helpers out of the window, but not a git or bw child that
        // the core starts, a terminal's shell or a `Process`. Such a child
        // could send this session surfaces of its own; `surfacePorts`
        // accepts only a well-formed surfaces message, and the window lasts
        // only for the `posix_spawn` call.
        HelperProcess.spawnLock.lock()
        var ports = [port]
        if s.toApp { mach_ports_register(mach_task_self_, &ports, 1) }
        let rc = posix_spawn(&pid, s.executable, &fa, &attr, &cArgs, &cEnv)
        if s.toApp { mach_ports_register(mach_task_self_, nil, 0) }
        HelperProcess.spawnLock.unlock()

        close(inPipe[0]); close(outPipe[1]); close(errPipe[1])
        if s.fdSocket { close(pair[1]) }
        fdSock = s.fdSocket ? pair[0] : nil
        guard rc == 0 else {
            close(inPipe[1]); close(outPipe[0]); close(errPipe[0])
            if let f = fdSock { close(f) }
            mach_port_destruct(mach_task_self_, port, -1, 0)
            throw HelperError("posix_spawn \(s.executable): \(String(cString: strerror(rc)))")
        }
        self.pid = pid
        self.stdinFd = inPipe[1]
        let outFd = outPipe[0], errFd = errPipe[0]

        ending.enter()
        ending.enter()
        reaped.enter()
        Thread.detachNewThread { [self] in readEvents(outFd); ending.leave() }
        Thread.detachNewThread { [self] in readLog(errFd) }
        if s.toApp { Thread.detachNewThread { [self] in receiveSurfaces() } }
        Thread.detachNewThread { [self] in waitForExit(); reaped.leave(); ending.leave() }
        ending.notify(queue: .global()) { [self] in
            lock.lock()
            let e = self.exitStatus, end = self.onEnd
            self.onEvent = nil; self.onSurfaces = nil; self.onEnd = nil
            lock.unlock()
            if let fd = fdSock { close(fd) }
            end?(e ?? RDPHelperExit(code: nil, signal: nil))
        }
    }

    /// The longest line the app reads from the helper. The longest that a
    /// helper sends is a clipboard format in base64; the app takes no
    /// picture larger than `RDPFormats.dibMaxBytes` (48 MiB, 64 MiB in
    /// base64). A helper that sends a longer line is ended, so a hostile
    /// server or helper cannot fill the app's memory with one.
    static let lineLimit = 64 << 20

    /// Calls `each` for every line. Past `lineLimit` without a newline the
    /// helper is killed and reading stops.
    private func lines(_ fd: Int32, _ each: (String) -> Void) {
        let h = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var buf = Data()
        // How much of `buf` holds no newline: each chunk is searched once,
        // not the whole line again, so a long line costs linear time.
        var searched = 0
        while true {
            let d = h.availableData
            if d.isEmpty { break }
            buf.append(d)
            while let nl = buf[(buf.startIndex + searched)...].firstIndex(of: 0x0A) {
                each(String(decoding: buf[buf.startIndex..<nl], as: UTF8.self))
                buf.removeSubrange(buf.startIndex...nl)
                searched = 0
            }
            searched = buf.count
            if buf.count > Self.lineLimit {
                keepLog("leyline: a line from the helper passed \(Self.lineLimit >> 20) MiB; the helper was ended")
                if exited == nil { kill(SIGKILL) }  // not a reaped pid, which may be reused
                return
            }
        }
    }

    private func readEvents(_ fd: Int32) {
        lines(fd) { line in
            if let ev = HelperEvent(line: line) {
                lock.lock(); let f = onEvent; lock.unlock()
                f?(ev)
            } else {
                keepLog(line)
            }
        }
    }

    /// FreeRDP's log, from the helper's standard error. The last lines are
    /// kept for a person who asks why a session ended.
    private func readLog(_ fd: Int32) { lines(fd, keepLog) }

    private func keepLog(_ line: String) {
        lock.lock(); defer { lock.unlock() }
        log.append(line)
        if log.count > 500 { log.removeFirst(log.count - 500) }
    }

    var logLines: [String] { lock.lock(); defer { lock.unlock() }; return log }

    /// The surfaces message (surface.rs in the helper): the header (24
    /// bytes), the descriptor count (4), two port descriptors (12 each),
    /// then the generation, width and height (4 each).
    static let surfacesMessageID: mach_msg_id_t = 0x4C59_0006
    static let surfacesMessageSize = 24 + 4 + 2 * 12 + 3 * 4
    static let surfacesGenerationOffset = 24 + 4 + 2 * 12

    /// The two send rights of a received surfaces message, or nil when the
    /// message is not exactly one: another id, size or descriptor count,
    /// or a descriptor that is not a port descriptor carrying a send right.
    /// `msg` holds at least `surfacesMessageSize` bytes. The size checked is
    /// the header's `msgh_size`, which the kernel sets to the size of the
    /// message it received, trailer not counted.
    static func surfacePorts(_ msg: UnsafeRawPointer) -> [mach_port_t]? {
        let hdr = msg.load(as: mach_msg_header_t.self)
        guard hdr.msgh_id == surfacesMessageID,
              hdr.msgh_bits & MACH_MSGH_BITS_COMPLEX != 0,
              hdr.msgh_size == mach_msg_size_t(surfacesMessageSize),
              msg.load(fromByteOffset: 24, as: UInt32.self) == 2
        else { return nil }
        var names: [mach_port_t] = []
        for i in 0..<2 {
            let d = 28 + 12 * i
            // mach_msg_port_descriptor_t: name, pad1, pad2 (16 bits), then
            // the disposition and the type, one byte each.
            guard msg.load(fromByteOffset: d + 11, as: UInt8.self) == UInt8(MACH_MSG_PORT_DESCRIPTOR),
                  msg.load(fromByteOffset: d + 10, as: UInt8.self) == UInt8(MACH_MSG_TYPE_PORT_SEND)
            else { return nil }
            names.append(msg.load(fromByteOffset: d, as: mach_port_t.self))
        }
        return names
    }

    /// The surfaces of a message received into `msg`, or nil when it is
    /// not a surfaces message (`surfacePorts`). Every right the message
    /// brought is released either way, by `mach_msg_destroy`: the send
    /// rights of its descriptors, whatever their kind, and those in its
    /// header, a reply port and a voucher, which a sender may add to a
    /// well-formed message too. `IOSurfaceLookupFromMachPort` takes its own
    /// reference, so the surfaces outlive the rights. `msg` holds at least
    /// `surfacesMessageSize` bytes.
    static func takeSurfaces(_ msg: UnsafeMutablePointer<mach_msg_header_t>) -> [IOSurface]? {
        defer { mach_msg_destroy(msg) }
        return surfacePorts(UnsafeRawPointer(msg)).map { $0.compactMap(IOSurfaceLookupFromMachPort) }
    }

    /// Receives the surfaces messages until the port is destroyed.
    private func receiveSurfaces() {
        let size = 256
        let buf = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 8)
        defer { buf.deallocate() }
        while true {
            let hdr = buf.assumingMemoryBound(to: mach_msg_header_t.self)
            let kr = mach_msg(hdr, MACH_RCV_MSG, 0, mach_msg_size_t(size), port, 0, 0)
            // Without MACH_RCV_LARGE the kernel destroyed a message too
            // large for the buffer; the port is still there.
            if kr == MACH_RCV_TOO_LARGE { continue }
            if kr != KERN_SUCCESS { return }  // the port was destroyed
            // Read before the message is destroyed; it counts only when
            // the message is a surfaces one.
            let generation = buf.load(fromByteOffset: Self.surfacesGenerationOffset, as: UInt32.self)
            guard let list = Self.takeSurfaces(hdr) else { continue }
            lock.lock(); let f = onSurfaces; lock.unlock()
            f?(generation, list)
        }
    }

    private func waitForExit() {
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
        let sig = status & 0x7f
        let e = sig == 0 ? RDPHelperExit(code: (status >> 8) & 0xff, signal: nil)
                         : RDPHelperExit(code: nil, signal: sig)
        lock.lock(); exitStatus = e; inputClosed = true; lock.unlock()
        // After any write that is under way: the helper is gone, so the
        // write ends with EPIPE.
        input.async { [stdinFd] in close(stdinFd) }
        // Ends the surface thread; the app keeps its own references.
        mach_port_destruct(mach_task_self_, port, -1, 0)
    }

    var exited: RDPHelperExit? { lock.lock(); defer { lock.unlock() }; return exitStatus }

    /// Blocks until the process was reaped, at most `timeout` seconds.
    /// Whether it was.
    func waitForExit(timeout: Double) -> Bool {
        reaped.wait(timeout: .now() + timeout) == .success
    }

    /// The most bytes of commands that may wait behind the oldest unwritten
    /// one for a helper that does not read its input. A helper that lets
    /// more pile up is ended, as one that sends too long a line is.
    ///
    /// The oldest command does not count, whatever its size: a clipboard
    /// answer has no size limit of its own (a 45-megapixel picture is about
    /// 240 MB of base64), and the app already holds it in memory. Counted,
    /// it ended the session on its first send. The helper reads its input
    /// on a thread of its own and queues each line (session.rs,
    /// `start_control`), so commands pile up here only when it has stopped
    /// reading. The app then holds at most the oldest command and this
    /// much behind it.
    static let pendingLimit = 2 * lineLimit

    /// Bytes waiting behind the oldest unwritten command. Under `lock`.
    private var waitingBytes: Int {
        oldestUnwritten < unwritten.count ? unwrittenBytes - unwritten[oldestUnwritten] : 0
    }

    /// The oldest unwritten command was written, or dropped. Under `lock`.
    private func unwrittenDone() {
        unwrittenBytes -= unwritten[oldestUnwritten]
        oldestUnwritten += 1
        // The sizes written are dropped in bulk: one at a time from the
        // front would copy the array each time.
        if oldestUnwritten == unwritten.count {
            unwritten.removeAll(keepingCapacity: true)
            oldestUnwritten = 0
        } else if oldestUnwritten >= 4096 && 2 * oldestUnwritten >= unwritten.count {
            unwritten.removeFirst(oldestUnwritten)
            oldestUnwritten = 0
        }
    }

    /// One command line, written in the order of the calls. Returns at
    /// once: a helper that stops reading its input fills the pipe, and the
    /// write then waits on `input`, never on the caller's thread (the main
    /// thread sends input and clipboard offers) and never under `lock`,
    /// which the threads that read the helper's events take. Ignored once
    /// the helper has ended.
    func send(_ command: String) {
        let line = Array((command + "\n").utf8)
        lock.lock()
        let closed = inputClosed || endedForUnread
        // A command with nothing before it is the oldest and never over.
        let over = !closed && oldestUnwritten < unwritten.count
            && waitingBytes + line.count > Self.pendingLimit
        if over { endedForUnread = true }
        else if !closed {
            unwritten.append(line.count)
            unwrittenBytes += line.count
        }
        lock.unlock()
        guard !closed else { return }
        if over {
            keepLog("leyline: the helper left more than \(Self.pendingLimit >> 20) MiB of commands unread; the helper was ended")
            if exited == nil { kill(SIGKILL) }  // not a reaped pid, which may be reused
            return
        }
        input.async { [self] in
            defer { lock.lock(); unwrittenDone(); lock.unlock() }
            lock.lock(); let closed = inputClosed; lock.unlock()
            guard !closed else { return }
            // `stdinFd` stays open while this runs: it is closed on this
            // queue too (`waitForExit`), so its number is never reused
            // under a write.
            var off = 0
            while off < line.count {
                let n = line[off...].withUnsafeBufferPointer { write(stdinFd, $0.baseAddress, $0.count) }
                if n < 0 && errno == EINTR { continue }
                if n <= 0 {
                    if n < 0 && errno == EPIPE { lock.lock(); inputClosed = true; lock.unlock() }  // nobody reads it any more
                    break
                }
                off += n
            }
        }
    }

    /// Sends `fd` (or a refusal, without one) tagged for the helper's request.
    func sendFd(_ tag: UInt32, _ fd: Int32?) {
        guard let sock = fdSock else { return }
        var t = tag.littleEndian
        withUnsafeMutableBytes(of: &t) { tb in
            var iov = iovec(iov_base: tb.baseAddress, iov_len: 4)
            withUnsafeMutablePointer(to: &iov) { iovp in
                var msg = msghdr()
                msg.msg_iov = iovp
                msg.msg_iovlen = 1
                guard let fd else {
                    _ = sendmsg(sock, &msg, 0)
                    return
                }
                // cmsghdr (12 bytes) and one int: CMSG_SPACE(4) is 16 on Darwin.
                var ctrl = [UInt8](repeating: 0, count: 16)
                ctrl.withUnsafeMutableBytes { cb in
                    cb.storeBytes(of: UInt32(16), toByteOffset: 0, as: UInt32.self)
                    cb.storeBytes(of: Int32(SOL_SOCKET), toByteOffset: 4, as: Int32.self)
                    cb.storeBytes(of: Int32(SCM_RIGHTS), toByteOffset: 8, as: Int32.self)
                    cb.storeBytes(of: fd, toByteOffset: 12, as: Int32.self)
                    msg.msg_control = cb.baseAddress
                    msg.msg_controllen = 16
                    _ = sendmsg(sock, &msg, 0)
                }
            }
        }
    }

    func kill(_ sig: Int32) { _ = Darwin.kill(pid, sig) }
}
