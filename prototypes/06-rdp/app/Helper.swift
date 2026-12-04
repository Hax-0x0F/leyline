// Starts the RDP helper, reads its events, receives its IOSurfaces and
// notices when it ends. One Helper per session.
import Darwin
import Foundation
import IOSurface

struct HelperEvent {
    let raw: String
    let json: [String: Any]
    let at: Double  // seconds since the helper was started
    var name: String { json["event"] as? String ?? "" }
}

/// How the helper ended, from waitpid.
struct HelperExit {
    let code: Int32?
    let signal: Int32?
    var text: String {
        if let s = signal { return "signal \(s) (\(String(cString: strsignal(s))))" }
        return "exit \(code ?? -1)"
    }
}

final class Helper: @unchecked Sendable {
    let pid: pid_t
    let started: Double
    private let lock = NSLock()
    private(set) var events: [HelperEvent] = []
    private(set) var surfaces: [IOSurface] = []
    private(set) var exit: HelperExit?
    private let stdinFd: Int32
    private let port: mach_port_t

    private let onEvent: ((HelperEvent) -> Void)?
    private let onSurfaces: (([IOSurface]) -> Void)?
    private let onExit: ((HelperExit) -> Void)?

    struct Spawn {
        var executable: String
        var arguments: [String]
        var configDir: String
        var socketFd: Int32?
        var passwordFd: Int32?
        var stderrPath: String
        var toApp = true
    }

    /// Only one spawn at a time: the registered Mach ports belong to the
    /// whole task, and every child started meanwhile would inherit them.
    private static let spawnLock = NSLock()

    init(_ s: Spawn,
         onEvent: ((HelperEvent) -> Void)? = nil,
         onSurfaces: (([IOSurface]) -> Void)? = nil,
         onExit: ((HelperExit) -> Void)? = nil) throws {
        self.onEvent = onEvent
        self.onSurfaces = onSurfaces
        self.onExit = onExit
        // The port that receives the surfaces.
        var port: mach_port_t = 0
        guard mach_port_allocate(mach_task_self_, MACH_PORT_RIGHT_RECEIVE, &port) == KERN_SUCCESS,
              mach_port_insert_right(mach_task_self_, port, port,
                                     mach_msg_type_name_t(MACH_MSG_TYPE_MAKE_SEND)) == KERN_SUCCESS
        else { throw ProbeError("mach port") }
        self.port = port

        var inPipe: [Int32] = [0, 0], outPipe: [Int32] = [0, 0]
        guard pipe(&inPipe) == 0, pipe(&outPipe) == 0 else { throw ProbeError("pipe") }
        let errFd = open(s.stderrPath, O_WRONLY | O_CREAT | O_APPEND, 0o600)

        var fa: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&fa)
        posix_spawn_file_actions_adddup2(&fa, inPipe[0], 0)
        posix_spawn_file_actions_adddup2(&fa, outPipe[1], 1)
        posix_spawn_file_actions_adddup2(&fa, errFd, 2)
        if let p = s.passwordFd { posix_spawn_file_actions_adddup2(&fa, p, 3) }
        if let k = s.socketFd { posix_spawn_file_actions_adddup2(&fa, k, 4) }
        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        // Every descriptor that the file actions do not name is closed in
        // the helper: it gets 0 to 4 and nothing else of the app.
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT))

        // A small environment of its own: no variable of the app's.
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
        Helper.spawnLock.lock()
        var ports = [port]
        if s.toApp { mach_ports_register(mach_task_self_, &ports, 1) }
        let t0 = now()
        let rc = posix_spawn(&pid, s.executable, &fa, &attr, &cArgs, &cEnv)
        if s.toApp { mach_ports_register(mach_task_self_, nil, 0) }
        Helper.spawnLock.unlock()

        close(inPipe[0]); close(outPipe[1]); close(errFd)
        guard rc == 0 else { throw ProbeError("posix_spawn: \(rc)") }
        self.pid = pid
        self.started = t0
        self.stdinFd = inPipe[1]
        let outFd = outPipe[0]

        Thread.detachNewThread { [self] in readEvents(outFd) }
        if s.toApp { Thread.detachNewThread { [self] in receiveSurfaces() } }
        Thread.detachNewThread { [self] in waitForExit() }
    }

    private func readEvents(_ fd: Int32) {
        let h = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var buf = Data()
        while true {
            let d = h.availableData
            if d.isEmpty { break }
            buf.append(d)
            while let nl = buf.firstIndex(of: 0x0A) {
                let line = String(decoding: buf[buf.startIndex..<nl], as: UTF8.self)
                buf.removeSubrange(buf.startIndex...nl)
                let json = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] ?? [:]
                let ev = HelperEvent(raw: line, json: json, at: now() - started)
                lock.lock(); events.append(ev); lock.unlock()
                onEvent?(ev)
            }
        }
    }

    /// Receives the surfaces message: two port descriptors, then the
    /// generation, width and height (see the helper's surface.rs).
    private func receiveSurfaces() {
        let size = 256
        let buf = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 8)
        defer { buf.deallocate() }
        while true {
            let hdr = buf.assumingMemoryBound(to: mach_msg_header_t.self)
            let kr = mach_msg(hdr, MACH_RCV_MSG, 0, mach_msg_size_t(size), port, 0, 0)
            if kr != KERN_SUCCESS { return }  // the port was destroyed
            guard hdr.pointee.msgh_id == 0x4C59_0006,
                  hdr.pointee.msgh_bits & MACH_MSGH_BITS_COMPLEX != 0 else { continue }
            let count = buf.load(fromByteOffset: 24, as: UInt32.self)
            var list: [IOSurface] = []
            for i in 0..<Int(min(count, 2)) {
                let name = buf.load(fromByteOffset: 28 + 12 * i, as: mach_port_t.self)
                if let s = IOSurfaceLookupFromMachPort(name) { list.append(s) }
                mach_port_deallocate(mach_task_self_, name)
            }
            lock.lock(); surfaces = list; lock.unlock()
            onSurfaces?(list)
        }
    }

    private func waitForExit() {
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
        let sig = status & 0x7f
        let e = sig == 0 ? HelperExit(code: (status >> 8) & 0xff, signal: nil)
                         : HelperExit(code: nil, signal: sig)
        lock.lock(); exit = e; lock.unlock()
        // Ends the surface thread; the app keeps its own references.
        mach_port_destruct(mach_task_self_, port, -1, 0)
        onExit?(e)
    }

    func send(_ command: String) {
        let line = command + "\n"
        _ = line.withCString { write(stdinFd, $0, strlen($0)) }
    }

    func closeInput() { close(stdinFd) }

    func snapshot() -> [HelperEvent] { lock.lock(); defer { lock.unlock() }; return events }
    var exited: HelperExit? { lock.lock(); defer { lock.unlock() }; return exit }

    func first(_ name: String) -> HelperEvent? { snapshot().first { $0.name == name } }

    /// Waits until `cond` holds or `timeout` seconds pass.
    @discardableResult
    func wait(_ timeout: Double, _ cond: (Helper) -> Bool) -> Bool {
        let end = now() + timeout
        while now() < end {
            if cond(self) { return true }
            usleep(10_000)
        }
        return cond(self)
    }

    func waitExit(_ timeout: Double) -> HelperExit? {
        wait(timeout) { $0.exited != nil }
        return exited
    }
}

struct ProbeError: Error, CustomStringConvertible {
    let description: String
    init(_ s: String) { description = s }
}

func now() -> Double {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return Double(ts.tv_sec) + Double(ts.tv_nsec) / 1e9
}
