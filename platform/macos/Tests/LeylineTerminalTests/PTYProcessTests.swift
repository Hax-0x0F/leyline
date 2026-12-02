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

/// The number of open file descriptors of this process.
private func openFDs() -> Int {
    (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count) ?? -1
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
        let before = openFDs()
        let exit = Box()
        weak var weakProcess: PTYProcess?
        var pid: pid_t = 0
        do {
            let p = try start("/bin/sleep", ["30"], exit: exit)
            pid = p.pid
            weakProcess = p
            p.terminate()
        }
        #expect(eventually(5) { exit.value != nil }, "onExit never ran")
        // Reaped: a zombie would still answer kill(pid, 0).
        #expect(eventually(2) { kill(pid, 0) == -1 && errno == ESRCH })
        #expect(eventually(2) { weakProcess == nil }, "the process was never freed")
        #expect(eventually(2) { openFDs() == before }, "the PTY master was not closed")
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
