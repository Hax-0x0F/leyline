import Darwin
import Foundation
import Testing
@testable import LeylineTerminal

/// Waits up to `seconds` for `condition`.
private func eventually(_ seconds: Double, _ condition: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        if condition() { return true }
        usleep(20_000)
    }
    return condition()
}

/// The controlling terminal of process `pid`, such as "ttys012", or nil
/// before the child has one.
private func controllingTTY(_ pid: pid_t) -> String? {
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0, info.kp_eproc.e_tdev != -1,
          let name = devname(info.kp_eproc.e_tdev, S_IFCHR) else { return nil }
    return String(cString: name)
}

/// TIOCPTYGNAME from <sys/ttycom.h>, `_IOC(IOC_OUT, 't', 83, 128)`, which
/// Swift does not import: the slave's path of a PTY master, as ptsname(3)
/// gives it, but safe to call from several threads.
private let tiocPtyGName: UInt = 0x4080_7453

/// The file descriptors of this process that are the master of the PTY
/// whose slave is `/dev/<tty>`. Other tests run in parallel and open and
/// close their own descriptors, so counting all of them proves nothing.
private func masters(of tty: String) -> [Int32] {
    let fds = (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd")) ?? []
    return fds.compactMap(Int32.init).filter { fd in
        var buffer = [CChar](repeating: 0, count: 128)
        return ioctl(fd, tiocPtyGName, &buffer) == 0 && String(cString: buffer) == "/dev/" + tty
    }
}

private final class Box: @unchecked Sendable {
    let lock = NSLock()
    var status: Int32?
    func set(_ s: Int32) { lock.lock(); status = s; lock.unlock() }
    var value: Int32? { lock.lock(); defer { lock.unlock() }; return status }
}

/// The PTY child process, with system programs only and no network.
@Suite(.serialized) struct PTYProcessTests {
    let queue = DispatchQueue(label: "test.pty")

    private func start(_ program: String, _ args: [String], exit: Box) throws -> PTYProcess {
        try PTYProcess(program: program, arguments: args, environment: ["PATH": "/usr/bin:/bin"], cols: 80, rows: 24,
                       queue: queue, onData: { _ in }, onExit: { exit.set($0) })
    }

    /// S1: a process whose owner lets go while the child runs (a closed
    /// tab) is still reaped, its PTY closed and `onExit` called.
    @Test func releasedWhileRunningIsReapedAndClosed() throws {
        let exit = Box()
        weak var weakProcess: PTYProcess?
        var pid: pid_t = 0
        var tty = ""
        do {
            let p = try start("/bin/sleep", ["30"], exit: exit)
            pid = p.pid
            weakProcess = p
            #expect(eventually(2) { controllingTTY(pid) != nil }, "the child has no terminal")
            tty = controllingTTY(pid) ?? ""
            #expect(masters(of: tty).count == 1, "the PTY master was not found")
            p.terminate()
        }
        #expect(eventually(5) { exit.value != nil }, "onExit never ran")
        // Reaped: a zombie would still answer kill(pid, 0).
        #expect(eventually(2) { kill(pid, 0) == -1 && errno == ESRCH })
        #expect(eventually(2) { weakProcess == nil }, "the process was never freed")
        #expect(eventually(2) { masters(of: tty).isEmpty }, "the PTY master was not closed")
    }

    /// A child that ignores the hang-up is killed after the grace time.
    @Test func ignoredHangUpIsKilled() throws {
        let exit = Box()
        let p = try start("/bin/sh", ["-c", "trap '' HUP; sleep 30"], exit: exit)
        usleep(200_000)
        p.terminate(grace: .milliseconds(300))
        #expect(eventually(5) { exit.value != nil })
        #expect(PTYProcess.exitCode(exit.value ?? 0) == nil, "expected an end by signal")
        #expect(p.hasExited)
        // Signals after the reap do nothing.
        p.hangUp()
    }

    /// The exit status of a normal end.
    @Test func exitStatus() throws {
        let exit = Box()
        _ = try start("/bin/sh", ["-c", "exit 3"], exit: exit)
        #expect(eventually(5) { exit.value != nil })
        #expect(PTYProcess.exitCode(exit.value ?? 0) == 3)
    }

    /// S5: the slot is read on the PTY queue while the main thread sets
    /// it. Run with `swift test --sanitize=thread` to see a race.
    @Test func slotIsSafeAcrossThreads() throws {
        let slot = PTYProcessSlot()
        let exit = Box()
        let p = try start("/bin/cat", [], exit: exit)
        let group = DispatchGroup()
        DispatchQueue.global().async(group: group) {
            for _ in 0..<2000 { slot.write([0x61]) }
        }
        for i in 0..<2000 { slot.process = i % 2 == 0 ? p : nil }
        group.wait()
        slot.process = nil
        p.terminate(grace: .milliseconds(200))
        #expect(eventually(5) { exit.value != nil })
    }
}
