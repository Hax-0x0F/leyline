import Darwin
import Foundation
import IOSurface
import Testing
@testable import LeylineRDP

/// The session against the stand-in helper (Tests/LeylineRDPTestHelper):
/// what prototype 6's identity, login, picture, reconnection, clipboard,
/// switch and end tests checked on the app's side, without FreeRDP.
@Suite(.serialized) struct SessionTests {
    let fingerprint = String(repeating: "ab", count: 32)
    let password = "zażółć-hasło-\(UUID().uuidString.prefix(8))"

    func session(_ user: String, identity: RDPIdentity? = nil, password pw: CountingPassword? = nil,
                 options: RDPOptions = RDPOptions(), clipboard: RDPLocalClipboard? = nil,
                 downloads: String? = nil, port: UInt16? = nil, listener: Listener? = nil,
                 recorder: Recorder) -> RDPSession {
        let l = listener ?? Listener()
        return RDPSession(helper: testHelperPath(),
                          target: RDPTarget(host: "127.0.0.1", port: port ?? l.port, user: user),
                          identity: identity ?? .confirmed(fingerprint),
                          password: (pw ?? CountingPassword(password)).source,
                          options: options, clipboard: clipboard, downloads: downloads,
                          queue: recorder.queue, onEvent: recorder.add)
    }

    @Test func firstUseReportsFingerprintsAndNeverAsksForThePassword() throws {
        let r = Recorder(), pw = CountingPassword(password)
        let s = session("first", identity: .firstUse, password: pw, recorder: r)
        try s.start()
        let end = try #require(r.waitEnd())
        #expect(end.outcome == .firstUse)
        #expect(!end.byApp)
        #expect(end.helperExit == RDPHelperExit(code: 10, signal: nil))
        let fp = try #require(r.first { if case .firstUse(let f) = $0 { f } else { nil } })
        #expect(fp.certificateSHA256 == String(repeating: "ab", count: 32))
        #expect(fp.publicKeySHA256 == String(repeating: "cd", count: 32))
        #expect(pw.calls == 0)
        #expect(seen(s).contains("password-fd false"))
        #expect(seen(s).contains("socket true"))
        #expect(r.names.last == "ended")
    }

    @Test func aWrongIdentityEndsWithoutTheHelperReadingThePassword() throws {
        let r = Recorder()
        let s = session("mismatch", recorder: r)
        try s.start()
        let end = try #require(r.waitEnd())
        #expect(end.outcome == .identityMismatch)
        #expect(r.first { if case .identityMismatch(let f) = $0 { f } else { nil } } != nil)
        #expect(!seen(s).contains { $0.hasPrefix("password") })
    }

    @Test func aWrongIdentityNeverAsksTheSourceForThePassword() throws {
        let r = Recorder(), pw = CountingPassword(password)
        let s = session("mismatch", password: pw, recorder: r)
        try s.start()
        #expect(try #require(r.waitEnd()).outcome == .identityMismatch)
        #expect(pw.calls == 0)
    }

    @Test func thePasswordIsWrittenOncePerMatchedAttemptAlsoWithReconnection() throws {
        let r = Recorder(), pw = CountingPassword(password), l = Listener()
        defer { l.stop() }
        let s = session("reconnect", password: pw, listener: l, recorder: r)
        try s.start()
        #expect(r.wait { if case .reconnected = $0 { true } else { nil } } == true)
        // The writer is asked once for the first connection and once for
        // the attempt after the lost link, each after the identity matched:
        // the session holds no copy.
        #expect(eventually { seen(s).contains("password \(password)") })
        #expect(eventually { seen(s).contains("reconnect password \(password)") })
        #expect(pw.calls == 2)
        s.end()
        _ = r.waitEnd()
    }

    @Test func eachLostLinkNumbersItsAttemptsAfterTheLastOne() throws {
        // The helper counts from 1 again after each lost link; the core
        // gives the password only to a higher attempt, so the app counts.
        let r = Recorder(), pw = CountingPassword(password), l = Listener()
        defer { l.stop() }
        let s = session("reconnect", password: pw, listener: l, recorder: r)
        try s.start()
        #expect(r.wait { if case .reconnected = $0 { true } else { nil } } == true)
        s.send(.text("lose-link"))
        #expect(eventually { r.names.filter { $0 == "reconnected" }.count == 2 })
        #expect(pw.attempts == [0, 1, 2])
        #expect(l.count == 3)
        s.end()
        _ = r.waitEnd()
    }

    @Test func aRedirectionToTheSameServerIsANewAttemptThatGetsThePasswordOnce() throws {
        let r = Recorder(), pw = CountingPassword(password), l = Listener()
        defer { l.stop() }
        let s = session("redirect", password: pw, listener: l, recorder: r)
        try s.start()
        #expect(r.wait { if case .connected = $0 { true } else { nil } } == true)
        #expect(seen(s).contains("redirect socket true"))
        #expect(seen(s).contains("redirect password \(password)"))
        #expect(seen(s).contains("redirect password again refused"))
        #expect(pw.attempts == [0, 1])
        #expect(l.count == 2)
        #expect(r.first { if case .elsewhereRefused = $0 { true } else { nil } } == nil)
        s.end()
        _ = r.waitEnd()
    }

    @Test func aRedirectionToAnotherServerGetsNoSocketAndNoPasswordAndEndsTheSession() throws {
        let r = Recorder(), pw = CountingPassword(password), l = Listener()
        defer { l.stop() }
        let s = session("redirect-away", password: pw, listener: l, recorder: r)
        try s.start()
        let end = try #require(r.waitEnd())
        let elsewhere: [String]? = r.first {
            if case let .elsewhereRefused(host, port) = $0 { [host, port.map(String.init) ?? "-"] } else { nil }
        }
        #expect(elsewhere == ["rdp2.example.com", String(l.port)])
        #expect(seen(s).contains("redirect socket refused"))
        #expect(seen(s).contains("redirect password refused"))
        #expect(seen(s).contains("redirect password again refused"))
        // Only the first connection, to the approved target, had it.
        #expect(pw.attempts == [0])
        #expect(l.count == 1)
        // The app ended the session; the helper did not have to.
        #expect(end.byApp)
        #expect(seen(s).contains("command quit"))
        #expect(r.names.last == "ended")
    }

    @Test func onlyTheSessionsOwnHostAndPortGetASocket() {
        let rc = Reconnection(host: "RDP.example.com", port: 3389)
        #expect(rc.isTarget(host: "rdp.example.com", port: 3389))
        #expect(!rc.isTarget(host: "rdp2.example.com", port: 3389))
        #expect(!rc.isTarget(host: "rdp.example.com", port: 3390))
        #expect(!rc.isTarget(host: nil, port: 3389))
        #expect(!rc.isTarget(host: "rdp.example.com", port: nil))
    }

    @Test func aRefusedLoginAsksForThePasswordOnce() throws {
        let r = Recorder(), pw = CountingPassword(password)
        let s = session("refused", password: pw, recorder: r)
        try s.start()
        _ = try #require(r.waitEnd())
        #expect(pw.calls == 1)
    }

    @Test func askingBeforeReconnectingOpensNoSocketUntilTheAnswer() throws {
        let r = Recorder(), l = Listener()
        defer { l.stop() }
        var o = RDPOptions()
        o.askBeforeReconnecting = true
        let s = session("session", options: o, listener: l, recorder: r)
        try s.start()
        _ = r.wait { if case .connected = $0 { true } else { nil } }
        // The question is the helper's: it waits, with no socket asked for.
        #expect(try s.arguments(helperDir: "/x").contains("--ask-reconnect"))
        s.send(.text("lose-link"))
        #expect(r.wait { if case .reconnectQuestion = $0 { true } else { nil } } == true)
        usleep(300_000)
        #expect(l.count == 1)
        #expect(r.first { if case .reconnecting = $0 { true } else { nil } } == nil)
        s.answerReconnect(true)
        #expect(r.wait { if case .reconnected = $0 { true } else { nil } } == true)
        #expect(l.count == 2)
        #expect(seen(s).contains("command reconnect go"))
        let names = r.names
        let lost = try #require(names.firstIndex(of: "connectionLost"))
        let asked = try #require(names.firstIndex(of: "reconnectQuestion"))
        #expect(lost < asked)
        // A second lost link asks again; no ends the session as the app's.
        s.send(.text("lose-link"))
        #expect(eventually { r.names.filter { $0 == "reconnectQuestion" }.count == 2 })
        s.answerReconnect(false)
        let end = try #require(r.waitEnd())
        #expect(end.byApp)
        #expect(end.outcome == .disconnected)
        #expect(end.helperExit.signal == nil)
        #expect(l.count == 2)
        #expect(seen(s).filter { $0 == "command reconnect go" }.count == 1)
        #expect(r.names.last == "ended")
    }

    @Test func onlyTheFirstAnswerToAnOpenQuestionGoesToTheHelper() throws {
        let r = Recorder(), l = Listener()
        defer { l.stop() }
        var o = RDPOptions()
        o.askBeforeReconnecting = true
        let s = session("session", options: o, listener: l, recorder: r)
        try s.start()
        _ = r.wait { if case .connected = $0 { true } else { nil } }
        // No question is open: nothing is sent.
        s.answerReconnect(true)
        s.send(.text("lose-link"))
        _ = r.wait { if case .reconnectQuestion = $0 { true } else { nil } }
        s.answerReconnect(true)
        s.answerReconnect(false)
        #expect(r.wait { if case .reconnected = $0 { true } else { nil } } == true)
        usleep(200_000)
        #expect(seen(s).filter { $0.hasPrefix("command reconnect") } == ["command reconnect go"])
        #expect(!r.names.contains("ended"))
        s.end()
        #expect(r.waitEnd()?.byApp == true)
    }

    @Test func aServerGoneAfterTheLostLinkEndsAfterTheAttempts() throws {
        let r = Recorder(), l = Listener()
        var o = RDPOptions()
        o.askBeforeReconnecting = true
        let s = session("session", options: o, listener: l, recorder: r)
        try s.start()
        _ = r.wait { if case .connected = $0 { true } else { nil } }
        l.stop()
        s.send(.text("lose-link"))
        _ = r.wait { if case .reconnectQuestion = $0 { true } else { nil } }
        s.answerReconnect(true)
        // Each refused socket is one failed attempt, as with FreeRDP, and
        // no attempt asks the person again.
        let end = try #require(r.waitEnd())
        #expect(end.outcome == .reconnectFailed)
        #expect(end.needsPerson)
        #expect(r.names.filter { $0 == "reconnectQuestion" }.count == 1)
        #expect(seen(s).filter { $0 == "reconnect socket refused" }.count == 5)
    }

    @Test func endingWhileTheQuestionWaitsEndsTheSession() throws {
        let r = Recorder()
        var o = RDPOptions()
        o.askBeforeReconnecting = true
        let s = session("session", options: o, recorder: r)
        try s.start()
        _ = r.wait { if case .connected = $0 { true } else { nil } }
        s.send(.text("lose-link"))
        _ = r.wait { if case .reconnectQuestion = $0 { true } else { nil } }
        s.end(timeout: 3)
        let end = try #require(r.waitEnd())
        #expect(end.byApp)
        #expect(end.helperExit.signal == nil)
        #expect(r.names.last == "ended")
    }

    @Test func aSessionGetsDescriptorsSurfacesAndFramesAndNoSecretInArgumentsOrEnvironment() throws {
        let r = Recorder()
        var o = RDPOptions()
        o.width = 320
        o.height = 200
        let s = session("session", options: o, recorder: r)
        try s.start()
        let surfaces = try #require(r.wait { if case .surfaces(let l) = $0 { l } else { nil } })
        #expect(surfaces.count == 2)
        #expect(surfaces.first?.width == 320 && surfaces.first?.height == 200)
        #expect(pixel(surfaces[0], x: 5, y: 5) == [0x00, 0x40, 0x80, 0xFF])
        #expect(r.wait { if case .frame(let i) = $0 { i } else { nil } } == 0)
        #expect(r.first { if case .connected = $0 { true } else { nil } } == true)

        // The password went through descriptor 3, and only there.
        #expect(eventually { seen(s).contains("password \(password)") })
        let pid = try #require(s.helperPID)
        let raw = try #require(processArgsAndEnv(pid))
        #expect(!contains(raw, Array(password.utf8)))
        #expect(seen(s).contains("fds 0,1,2,3,4,5"))
        // The environment as the kernel started the helper with it.
        #expect(environmentNames(raw) == ["HOME", "TMPDIR", "WLOG_LEVEL"])

        // A new size gives new surfaces.
        s.resize(width: 640, height: 480)
        #expect(eventually { r.all { if case .surfaces(let l) = $0 { l } else { nil } }.count == 2 })
        let second = r.all { if case .surfaces(let l) = $0 { l } else { nil } }[1]
        #expect(second.first?.width == 640)
        #expect(seen(s).contains("command resize 640 480 100"))

        let folder = try #require(s.helperFolder)
        #expect(FileManager.default.fileExists(atPath: folder))
        s.end()
        let end = try #require(r.waitEnd())
        #expect(end.byApp)
        #expect(end.outcome == .disconnected)
        #expect(end.helperExit == RDPHelperExit(code: 0, signal: nil))
        #expect(!FileManager.default.fileExists(atPath: folder))
        #expect(r.names.last == "ended")
    }

    /// The surfaces come over a Mach port and `frame` over the pipe. However
    /// they arrive, a new size's surfaces are reported before its frame.
    @Test(arguments: ["late-surfaces", "early-surfaces"])
    func aFrameNeverComesBeforeItsSurfaces(order: String) throws {
        let r = Recorder()
        var o = RDPOptions()
        o.width = 320
        o.height = 200
        let s = session(order, options: o, recorder: r)
        try s.start()
        defer { s.end(); _ = r.waitEnd() }
        #expect(r.wait { if case .frame(let i) = $0 { i } else { nil } } == 0)
        s.resize(width: 640, height: 480)
        // Both of the resize have come, in whatever order.
        #expect(eventually { r.names.filter { $0 == "surfaces" }.count == 2 && r.names.filter { $0 == "frame" }.count == 2 })
        let pictures = r.names.filter { $0 == "surfaces" || $0 == "frame" }
        #expect(pictures == ["surfaces", "frame", "surfaces", "frame"])
    }

    @Test func aSessionThatTheTabLetGoStillCleansUpWhenItsHelperEnds() throws {
        let r = Recorder()
        var pid: pid_t = 0
        var folder = ""
        do {
            let s = session("session", recorder: r)
            try s.start()
            _ = r.wait { if case .connected = $0 { true } else { nil } }
            pid = try #require(s.helperPID)
            folder = try #require(s.helperFolder)
        }
        #expect(FileManager.default.fileExists(atPath: folder))
        kill(pid, SIGTERM)
        #expect(r.waitEnd()?.helperExit.signal == SIGTERM)
        #expect(!FileManager.default.fileExists(atPath: folder))
    }

    @Test func aRefusedLoginIsReported() throws {
        let r = Recorder()
        let s = session("refused", recorder: r)
        try s.start()
        let end = try #require(r.waitEnd())
        #expect(end.outcome == .logonFailed)
        #expect(r.first { if case .loginRefused(let o) = $0 { o } else { nil } } == RDPOutcome.logonFailed)
    }

    @Test func reconnectionGetsANewSocketAndTheHeldPasswordAfterTheIdentityMatched() throws {
        let r = Recorder(), l = Listener()
        defer { l.stop() }
        let s = session("reconnect", listener: l, recorder: r)
        try s.start()
        #expect(r.wait { if case .reconnected = $0 { true } else { nil } } == true)
        let attempt: [Int]? = r.first { if case .reconnecting(let a, let of) = $0 { [a, of] } else { nil } }
        #expect(attempt == [1, 5])
        #expect(r.first { if case .connectionLost = $0 { true } else { nil } } == true)
        #expect(eventually { seen(s).contains("reconnect password \(password)") })
        #expect(seen(s).contains("reconnect socket true"))
        #expect(l.count == 2)
        s.end()
        #expect(r.waitEnd()?.byApp == true)
    }

    @Test func reconnectionRefusesThePasswordWhenTheIdentityChanged() throws {
        let r = Recorder()
        let s = session("reconnect-mismatch", recorder: r)
        try s.start()
        let end = try #require(r.waitEnd())
        #expect(seen(s).contains("reconnect password refused"))
        #expect(!seen(s).contains { $0.hasPrefix("reconnect password z") })
        #expect(end.needsPerson)
        #expect(r.first { if case .identityMismatch(let f) = $0 { f } else { nil } } != nil)
    }

    @Test func withoutReconnectionTheAppHoldsNoPassword() throws {
        let r = Recorder()
        var o = RDPOptions()
        o.reconnect = false
        let s = session("reconnect", options: o, recorder: r)
        try s.start()
        _ = try #require(r.waitEnd())
        #expect(seen(s).contains("reconnect password refused"))
    }

    @Test func aCrashEndsTheSessionWithTheSignal() throws {
        let r = Recorder()
        let s = session("crash", recorder: r)
        try s.start()
        let end = try #require(r.waitEnd())
        #expect(end.helperExit.signal == SIGABRT)
        #expect(end.outcome == .other)
        #expect(!end.byApp)
    }

    @Test func aHelperThatDoesNotQuitIsKilled() throws {
        let r = Recorder()
        let s = session("hang", recorder: r)
        try s.start()
        _ = r.wait { if case .connected = $0 { true } else { nil } }
        s.end(timeout: 0.5)
        let end = try #require(r.waitEnd())
        #expect(end.helperExit.signal == SIGKILL)
        #expect(end.byApp)
    }

    @Test func aServerThatCannotBeReachedEndsWithoutAHelper() throws {
        let r = Recorder()
        let s = session("session", port: closedPort(), recorder: r)
        try s.start()
        let end = try #require(r.waitEnd())
        #expect(end.outcome == .network)
        #expect(s.helperPID == nil)
    }

    /// The app does not ignore SIGPIPE, and the pipe to the helper's standard
    /// input had no F_SETNOSIGPIPE. A command sent after the helper's read end
    /// closed, and before the app had reaped it and set `inputClosed`, killed
    /// the whole process with signal 13: a typed key after a helper crash, the
    /// `quit` of `end()`, the clipboard timer. In the test runner it took the
    /// whole `swift test` run down once. The stand-in closes its standard input
    /// and stays alive, which makes the window as long as the test needs. The
    /// body runs in a child process, so that without the fix the test fails
    /// instead of ending the run.
    @Test func aCommandAfterTheHelperClosedItsInputIsAnErrorNotASignal() async {
        await #expect(processExitsWith: .success) {
            let r = Recorder()
            let l = Listener()
            let s = RDPSession(helper: testHelperPath(),
                               target: RDPTarget(host: "127.0.0.1", port: l.port, user: "stdin-closed"),
                               identity: .confirmed(String(repeating: "ab", count: 32)),
                               password: CountingPassword("x").source,
                               queue: r.queue, onEvent: r.add)
            try s.start()
            let closed = eventually { seen(s).contains("stdin closed") }
            guard closed else { exit(2) }
            for _ in 0..<5 { s.send(.text("after the input closed")) }
            s.endNow(grace: 0.3)
        }
    }

    /// A helper that stops reading its input fills the pipe; the commands
    /// then wait on the helper's input queue, never in `send`, which the
    /// main thread calls for input and clipboard offers. The sends run on
    /// another thread, so that a send that blocks fails the test instead of
    /// hanging it.
    @Test func aHelperThatStopsReadingNeverBlocksTheSender() throws {
        let r = Recorder()
        let s = session("stops-reading", recorder: r)
        try s.start()
        #expect(eventually { seen(s).contains("stopped reading") })
        let done = DispatchSemaphore(value: 0)
        let line = String(repeating: "x", count: 64 << 10)
        Thread.detachNewThread {
            // 1 MiB, far past what the pipe holds.
            for _ in 0..<16 { s.send(.text(line)) }
            s.end(timeout: 0.5)
            done.signal()
        }
        #expect(done.wait(timeout: .now() + 5) == .success, "a send waited for the helper")
        let end = try #require(r.waitEnd())
        #expect(end.helperExit.signal == SIGKILL)
        #expect(end.byApp)
    }

    /// Commands that a stalled helper leaves unread behind the oldest are
    /// kept in memory only up to `HelperProcess.pendingLimit`; past it the
    /// helper is ended, once. The first stays stuck in the full pipe and
    /// does not count; the next three wait (127 MiB), and each 2 MiB
    /// command after them passes the limit: only the first of those ends
    /// the helper and is logged, the rest are dropped.
    @Test func commandsPilingUpPastTheLimitEndTheHelperOnce() throws {
        let r = Recorder()
        let s = session("stops-reading", recorder: r)
        try s.start()
        #expect(eventually { seen(s).contains("stopped reading") })
        let big = String(repeating: "x", count: 48 << 20)
        for _ in 0..<3 { s.send(.text(big)) }
        s.send(.text(String(repeating: "x", count: 31 << 20)))
        let small = String(repeating: "x", count: 2 << 20)
        for _ in 0..<50 { s.send(.text(small)) }
        let end = try #require(r.waitEnd(30))
        #expect(end.helperExit.signal == SIGKILL)
        #expect(!end.byApp)
        #expect(s.log.filter { $0.contains("commands unread") }.count == 1)
    }

    /// A clipboard answer has no size limit of its own: a picture of 97 MiB
    /// is a line of about 129 MiB in base64, past `pendingLimit`. Alone it
    /// is the oldest command and never counts, so the helper gets it and
    /// the session goes on.
    @Test func aClipboardAnswerPastThePendingLimitReachesTheHelper() throws {
        let r = Recorder(), board = RDPMemoryClipboard()
        let size = 97 << 20
        #expect((size + 2) / 3 * 4 > HelperProcess.pendingLimit)
        board.set(.dib, Data(count: size))
        let s = session("session", clipboard: board, recorder: r)
        try s.start()
        #expect(eventually(60) { seen(s).contains("data dib \(size) bytes") })
        #expect(!s.log.contains { $0.contains("commands unread") })
        s.end()
        let end = try #require(r.waitEnd())
        #expect(end.helperExit == RDPHelperExit(code: 0, signal: nil))
    }

    /// One line from the helper is at most 64 MiB: a helper that sends a
    /// longer one is killed, and the session ends.
    @Test func aHelperLinePastTheLimitEndsTheHelper() throws {
        let r = Recorder()
        let s = session("long-line", recorder: r)
        try s.start()
        let end = try #require(r.waitEnd(30))
        #expect(end.helperExit.signal == SIGKILL)
        #expect(end.outcome == .other)
        #expect(!end.byApp)
        #expect(!seen(s).contains("long line written"))
        #expect(s.log.contains { $0.contains("passed 64 MiB") })
    }

    @Test func aMissingHelperIsAnError() {
        let s = RDPSession(helper: "/nonexistent/leyline-rdp-helper",
                           target: RDPTarget(host: "127.0.0.1", user: "u"), identity: .firstUse,
                           password: nil) { _ in }
        #expect(throws: RDPSessionError.noHelper("/nonexistent/leyline-rdp-helper")) { try s.start() }
    }

    @Test func clipboardTextBothWays() throws {
        let r = Recorder(), board = RDPMemoryClipboard()
        board.set(.text, RDPFormats.unicodeText("Zażółć ζ 日本 🙂"))
        let s = session("session", clipboard: board, recorder: r)
        try s.start()
        // The cliprdr channel came up: the session offered, the server
        // asked, and the app answered with the RDP form.
        let hex = RDPFormats.unicodeText("Zażółć ζ 日本 🙂").map { String(format: "%02x", $0) }.joined()
        #expect(eventually { seen(s).contains("data text \(hex)") })
        #expect(seen(s).contains("command clip offer text"))

        s.paste(.text)
        let got = try #require(r.wait { if case .clipboardData(let k, let d) = $0 { (k, d) } else { nil } })
        #expect(got.0 == .text)
        #expect(RDPFormats.fromUnicodeText(got.1) == "zą")
        let remote: [RDPClipboardKind]? = r.first { if case .remoteClipboard(let k) = $0 { k } else { nil } }
        #expect(remote == [.text, .files])
        s.end()
        _ = r.waitEnd()
    }

    /// AppKit's pasteboard belongs to the main thread. The helper's events
    /// arrive on a thread of their own, and `RDPPasteboard.kinds` read there
    /// crashed the app (EXC_BAD_ACCESS in `NSPasteboard stringForType:`).
    /// Whoever asks, the session reads the clipboard on the main thread: the
    /// offer when the channel comes up, a request for text, a request for
    /// files, and the offer after `clipboardChanged()` called from here.
    @Test func theClipboardIsReadOnlyOnTheMainThread() throws {
        let root = tempFolder("main-thread")
        defer { try? FileManager.default.removeItem(atPath: root) }
        try "treść".write(toFile: "\(root)/plik.txt", atomically: true, encoding: .utf8)
        let board = ThreadRecordingClipboard(root: root)
        #expect(!Thread.isMainThread)  // the caller is a background thread
        let r = Recorder()
        let s = session("session", clipboard: board, recorder: r)
        try s.start()
        // The channel came up: the offer, then the server asked for text
        // and for files, and the app opened the file it listed.
        #expect(eventually { seen(s).contains { $0.hasPrefix("upload file plik.txt") } })
        #expect(seen(s).contains { $0.hasPrefix("data text ") })
        let before = board.reads.count
        s.clipboardChanged()
        #expect(eventually { board.reads.count >= before + 3 })
        s.end()
        _ = r.waitEnd()

        let reads = board.reads
        #expect(Set(reads.map(\.what)) == ["kinds", "data text", "filesRoot"])
        #expect(reads.filter { !$0.onMain }.isEmpty, "read off the main thread: \(reads.filter { !$0.onMain })")
    }

    @Test func filesFromTheServerStayInTheDownloadFolderAndOnlyWholeOnesRemain() throws {
        let r = Recorder(), downloads = tempFolder("down")
        defer { try? FileManager.default.removeItem(atPath: downloads) }
        let s = session("session", clipboard: RDPMemoryClipboard(), downloads: downloads, recorder: r)
        try s.start()
        _ = r.wait { if case .connected = $0 { true } else { nil } }
        s.paste(.files)
        let done = try #require(r.wait { if case .filesReceived(let res, let f) = $0 { (res, f) } else { nil } })
        #expect(done.0 == "complete")
        #expect(done.1 == downloads)
        let text = try String(contentsOfFile: "\(downloads)/folder/zażółć.txt", encoding: .utf8)
        #expect(text == "plik z serwera")
        // A name that would leave the folder gets no descriptor.
        #expect(seen(s).contains("download 2 refused"))
        let parent = (downloads as NSString).deletingLastPathComponent
        #expect(!FileManager.default.fileExists(atPath: "\(parent)/escape.txt"))
        // The unfinished file stays a .part until the session ends.
        s.end()
        _ = r.waitEnd()
        #expect(!FileManager.default.fileExists(atPath: "\(downloads)/partial.bin.part"))
        #expect(!FileManager.default.fileExists(atPath: "\(downloads)/partial.bin"))
    }

    @Test func aStoppedCopyLeavesNoPartialFile() throws {
        let r = Recorder(), downloads = tempFolder("cancel")
        defer { try? FileManager.default.removeItem(atPath: downloads) }
        let s = session("files-cancel", clipboard: RDPMemoryClipboard(), downloads: downloads, recorder: r)
        try s.start()
        _ = r.wait { if case .connected = $0 { true } else { nil } }
        s.paste(.files)
        let done = try #require(r.wait { if case .filesReceived(let res, _) = $0 { res } else { nil } })
        #expect(done == "cancelled")
        #expect(!FileManager.default.fileExists(atPath: "\(downloads)/partial.bin.part"))
        s.end()
        _ = r.waitEnd()
    }

    @Test func filesToTheServerGoAsDescriptorsTheAppOpened() throws {
        let r = Recorder(), root = tempFolder("up"), board = RDPMemoryClipboard()
        defer { try? FileManager.default.removeItem(atPath: root) }
        try FileManager.default.createDirectory(atPath: "\(root)/katalog", withIntermediateDirectories: true)
        try "treść".write(toFile: "\(root)/katalog/źdźbło.txt", atomically: true, encoding: .utf8)
        try "x".write(toFile: "\(root)/.hidden", atomically: true, encoding: .utf8)
        let s = session("session", clipboard: board, recorder: r)
        try s.start()
        _ = r.wait { if case .connected = $0 { true } else { nil } }
        board.setFiles(root: root)
        s.clipboardChanged()
        #expect(eventually { seen(s).contains("upload file katalog\\źdźbło.txt treść") })
        #expect(seen(s).contains("upload dir katalog"))
        #expect(!seen(s).contains { $0.contains(".hidden") })
        s.end()
        _ = r.waitEnd()
    }

    @Test func theRedirectionSwitchIsReported() throws {
        let r = Recorder()
        let s = session("session", recorder: r)
        try s.start()
        _ = r.wait { if case .connected = $0 { true } else { nil } }
        s.turnRedirectionOff()
        #expect(r.wait { if case .redirectionOff = $0 { true } else { nil } } == true)
        #expect(seen(s).contains("command redirect off"))
        s.end()
        _ = r.waitEnd()
    }

    /// Stop Sharing holds in the app, not only in the helper: a helper that
    /// keeps asking after `redirect off`, before it reports the switch,
    /// gets no clipboard, no file to read, no file to write, and the
    /// server's clipboard does not reach the session.
    @Test func afterStopSharingTheAppGivesNothingWhateverTheHelperAsks() throws {
        let r = Recorder(), root = tempFolder("stop"), downloads = tempFolder("stop-down")
        let board = RDPMemoryClipboard()
        defer {
            try? FileManager.default.removeItem(atPath: root)
            try? FileManager.default.removeItem(atPath: downloads)
        }
        try FileManager.default.createDirectory(atPath: "\(root)/katalog", withIntermediateDirectories: true)
        try "treść".write(toFile: "\(root)/katalog/źdźbło.txt", atomically: true, encoding: .utf8)
        board.set(.text, RDPFormats.unicodeText("secret of the Mac"))
        let s = session("keeps-asking", clipboard: board, downloads: downloads, recorder: r)
        try s.start()
        _ = r.wait { if case .connected = $0 { true } else { nil } }
        // Before the switch the same requests are answered.
        board.setFiles(root: root)
        s.clipboardChanged()
        #expect(eventually { seen(s).contains("upload file katalog\\źdźbło.txt treść") })
        #expect(seen(s).contains { $0.hasPrefix("data text ") })
        let answeredBefore = seen(s).filter { $0.hasPrefix("data text ") }.count
        let offersBefore = seen(s).filter { $0.hasPrefix("command clip offer") }.count

        s.turnRedirectionOff()
        #expect(r.wait { if case .redirectionOff = $0 { true } else { nil } } == true)
        #expect(eventually { seen(s).contains("nodata files") })
        #expect(seen(s).contains("nodata text"))
        #expect(seen(s).contains("after off read refused"))
        #expect(seen(s).contains("after off write refused"))
        #expect(seen(s).filter { $0.hasPrefix("data text ") }.count == answeredBefore)
        #expect(!FileManager.default.fileExists(atPath: "\(downloads)/after-off"))
        #expect(r.first { if case .clipboardData = $0 { true } else { nil } } == nil)
        #expect(r.first { if case .remoteClipboard = $0 { true } else { nil } } == nil)
        // A later change of the Mac's clipboard and a paste send nothing.
        s.clipboardChanged()
        s.paste(.text)
        usleep(300_000)
        #expect(seen(s).filter { $0.hasPrefix("command clip offer") }.count == offersBefore)
        #expect(!seen(s).contains { $0.hasPrefix("command clip paste") })
        s.end()
        _ = r.waitEnd()
    }

    /// The folder of offered files is made in the session's own folder,
    /// which goes when the session ends, not in the temporary folder.
    @Test func offeredFilesAreStagedInTheSessionsFolderAndGoWithIt() throws {
        let r = Recorder(), src = tempFolder("staged-src")
        defer { try? FileManager.default.removeItem(atPath: src) }
        try "treść".write(toFile: "\(src)/plik.txt", atomically: true, encoding: .utf8)
        let board = StagingClipboard(source: "\(src)/plik.txt")
        let s = session("session", clipboard: board, recorder: r)
        try s.start()
        _ = r.wait { if case .connected = $0 { true } else { nil } }
        let work = try #require(s.helperFolder.map { ($0 as NSString).deletingLastPathComponent })
        board.offering = true
        s.clipboardChanged()
        #expect(eventually { seen(s).contains("upload file plik.txt treść") })
        let staged = try #require(board.staged)
        #expect(staged.hasPrefix("\(work)/clipboard/offer-"))
        #expect(FileManager.default.fileExists(atPath: staged))
        s.end()
        _ = r.waitEnd()
        #expect(!FileManager.default.fileExists(atPath: staged))
        #expect(!FileManager.default.fileExists(atPath: work))
    }

    /// The writer gets the key that the helper reported with each match,
    /// not the confirmed one, so the core's check of it can fail.
    @Test func theWriterGetsTheKeyThatTheHelperMatchedInEachAttempt() throws {
        let r = Recorder(), pw = CountingPassword(password)
        let s = session("reconnect-other", password: pw, recorder: r)
        try s.start()
        #expect(r.wait { if case .reconnected = $0 { true } else { nil } } == true)
        #expect(pw.matchedKeys == [String(repeating: "cd", count: 32), String(repeating: "ef", count: 32)])
        s.end()
        _ = r.waitEnd()
    }

    /// Another child of the app, such as a vault helper or git that the
    /// core starts, inherits every descriptor without FD_CLOEXEC. One that
    /// outlived an app crash would hold the helper's input open, and the
    /// session would stay connected without the app.
    @Test func everyDescriptorOfTheSessionClosesOnExec() throws {
        let r = Recorder(), l = Listener()
        let s = session("session", listener: l, recorder: r)
        let before = openPipesAndSockets()
        try s.start()
        _ = r.wait { if case .connected = $0 { true } else { nil } }
        let held = openPipesAndSockets().subtracting(before)
        #expect(held.count >= 4)  // the helper's input, output, log and descriptor socket
        #expect(held.filter { !closesOnExec($0) }.isEmpty)
        s.end()
        _ = r.waitEnd()

        // The sockets and pipes that live only until the helper has them.
        let sock = try tcpConnect(host: "127.0.0.1", port: l.port, timeout: 5)
        #expect(closesOnExec(sock))
        close(sock)
        let token = try filledPipe(Array("token".utf8))
        #expect(closesOnExec(token))
        close(token)
    }

    @Test func theSharedFolderGoesAsAnExtensionOnDescriptorSix() throws {
        let r = Recorder(), shared = tempFolder("shared")
        defer { try? FileManager.default.removeItem(atPath: shared) }
        var o = RDPOptions()
        o.sharedFolder = shared
        let s = session("session", options: o, recorder: r)
        try s.start()
        #expect(eventually { seen(s).contains { $0.hasPrefix("drive \(shared) token ") && !$0.hasSuffix(" token 0") } })
        #expect(seen(s).contains("fds 0,1,2,3,4,5,6"))
        s.end()
        _ = r.waitEnd()
    }

    @Test func inputBecomesOneCommandLineEach() throws {
        let r = Recorder()
        let s = session("session", recorder: r)
        try s.start()
        _ = r.wait { if case .connected = $0 { true } else { nil } }
        s.send(.click(x: 10, y: 20))
        s.send(.text("a\nb"))
        s.send(.scan(code: 0x11D, down: true))
        #expect(eventually { seen(s).contains("command scan 0x11d down") })
        #expect(seen(s).contains("command click 10 20"))
        #expect(seen(s).contains("command text a\rb"))
        s.end()
        _ = r.waitEnd()
    }
}

/// A clipboard that offers text and files and notes whether each read was
/// on the main thread. Its members are `nonisolated` so that the thread
/// they run on is the caller's, whatever the protocol declares.
final class ThreadRecordingClipboard: RDPLocalClipboard, @unchecked Sendable {
    struct Read: CustomStringConvertible {
        let what: String
        let onMain: Bool
        var description: String { "\(what) onMain=\(onMain)" }
    }

    private let lock = NSLock()
    private var list: [Read] = []
    private let root: String
    init(root: String) { self.root = root }

    var reads: [Read] { lock.lock(); defer { lock.unlock() }; return list }
    private func note(_ what: String) {
        lock.lock(); list.append(Read(what: what, onMain: Thread.isMainThread)); lock.unlock()
    }

    nonisolated var kinds: [RDPClipboardKind] { note("kinds"); return [.text, .files] }
    nonisolated func data(_ kind: RDPClipboardKind) -> Data? {
        note("data \(kind.rawValue)")
        return kind == .text ? RDPFormats.unicodeText("text of the Mac") : nil
    }
    nonisolated func filesRoot(staging: String) -> String? { note("filesRoot"); return root }
}

/// A clipboard that stages one file as `RDPPasteboard` does: a folder of
/// links made inside the folder the session names.
final class StagingClipboard: RDPLocalClipboard, @unchecked Sendable {
    private let lock = NSLock()
    private let source: String
    private var made: String?
    private var on = false
    init(source: String) { self.source = source }

    var offering: Bool {
        get { lock.lock(); defer { lock.unlock() }; return on }
        set { lock.lock(); on = newValue; lock.unlock() }
    }
    var staged: String? { lock.lock(); defer { lock.unlock() }; return made }

    nonisolated var kinds: [RDPClipboardKind] { offering ? [.files] : [] }
    nonisolated func data(_ kind: RDPClipboardKind) -> Data? { nil }
    nonisolated func filesRoot(staging: String) -> String? {
        guard offering else { return nil }
        let dir = "\(staging)/offer-\(UUID().uuidString)"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        try? FileManager.default.createSymbolicLink(atPath: "\(dir)/plik.txt", withDestinationPath: source)
        lock.lock(); made = dir; lock.unlock()
        return dir
    }
}
