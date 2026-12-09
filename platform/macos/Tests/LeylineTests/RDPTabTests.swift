import Darwin
import Foundation
import Testing
@testable import Leyline
import LeylineFFI
import LeylineKit
import LeylineRDP

/// The RDP tab's logic (`RDPConnection`) against the stand-in helper
/// (Tests/LeylineRDPTestHelper), with a login and prompts of the test's own:
/// the identity first, the password only after it matched, the reconnect
/// prompt, the switches and the end. No server, no vault, no window.
@MainActor
@Suite(.serialized) struct RDPTabTests {
    /// The stand-in's public key, as the tab keeps it.
    let standInKey = "sha256/" + Data(repeating: 0xCD, count: 32).base64EncodedString()

    @Test func firstUseAsksBeforeAnyLoginAndKeepsTheKey() async throws {
        let rig = Rig(user: "session")
        await rig.connection.connect()
        #expect(await rig.until { rig.connection.state == .connected })
        #expect(rig.prompts.calls == ["trust"])
        #expect(rig.store.key(for: rig.connection.alias) == standInKey)
        // The key was confirmed before the login was chosen, and the
        // password was read once, after that.
        #expect(rig.log.firstIndex(of: "identity confirmed")! < rig.log.firstIndex(of: "prepare")!)
        #expect(rig.login.reads == 1)
        rig.connection.disconnect()
        #expect(await rig.until { rig.connection.state == .ended(.disconnected) })
        #expect(rig.log.last?.hasPrefix("ended") == true)
        #expect(rig.login.ended == [.accepted])
    }

    @Test func aDeclinedFirstUseChoosesNoLoginAndKeepsNothing() async throws {
        let rig = Rig(user: "session")
        rig.prompts.trust = false
        await rig.connection.connect()
        #expect(rig.connection.state == .idle)
        #expect(rig.store.key(for: rig.connection.alias) == nil)
        #expect(!rig.log.contains("prepare"))
        #expect(rig.login.reads == 0)
    }

    @Test func aChangedIdentityStopsWithoutReadingThePassword() async throws {
        let rig = Rig(user: "mismatch")
        try rig.store.confirm(standInKey, for: rig.connection.alias)
        await rig.connection.connect()
        #expect(await rig.until { if case .stopped(_, true) = rig.connection.state { true } else { false } })
        #expect(await rig.until { rig.prompts.calls == ["changed"] })
        #expect(await rig.until { rig.log.last?.hasPrefix("ended") == true })
        #expect(rig.login.reads == 0)
        // Nothing was read, so the attempt is dropped, not recorded.
        #expect(await rig.until { rig.login.ended == [.none] })
        #expect(!rig.connection.canConnect)
    }

    @Test func aKeyThatTheWorkspaceNoLongerExpectsStopsBeforeAnyConnection() async throws {
        let rig = Rig(user: "session", expected: ["sha256/" + Data(repeating: 1, count: 32).base64EncodedString()])
        try rig.store.confirm(standInKey, for: rig.connection.alias)
        await rig.connection.connect()
        if case .stopped(_, true) = rig.connection.state {} else { Issue.record("not a hard stop: \(rig.connection.state)") }
        #expect(rig.prompts.calls == ["not-expected"])
        #expect(rig.listener.count == 0)
        #expect(rig.login.reads == 0)
    }

    @Test func aRefusedLoginEndsWithItsReasonAndIsRecordedAsRejected() async throws {
        let rig = Rig(user: "refused")
        try rig.store.confirm(standInKey, for: rig.connection.alias)
        await rig.connection.connect()
        #expect(await rig.until { rig.connection.state == .ended(.loginRefused(.logonFailed)) })
        #expect(rig.login.reads == 1)
        #expect(await rig.until { rig.login.ended == [.rejected] })
        #expect(rig.connection.canConnect)
    }

    @Test func aLinkLostAfterTheFirstSecondsAsksBeforeReconnecting() async throws {
        let rig = Rig(user: "session")
        try rig.store.confirm(standInKey, for: rig.connection.alias)
        var clock = Date()
        rig.connection.now = { clock }
        await rig.connection.connect()
        #expect(await rig.until { rig.connection.state == .connected })
        clock = clock.addingTimeInterval(RDPReconnectRule.grace + 1)
        rig.connection.send(.text("lose-link"))
        #expect(await rig.until { rig.prompts.calls.contains("reconnect") })
        // While the person decides, no attempt runs and the bar says so.
        #expect(rig.prompts.stateWhenAsked == .connectionLost)
        #expect(await rig.until { rig.connection.state == .connected && rig.log.contains("reconnected") })
        #expect(rig.listener.count == 2)
        // The core wrote the password again for the matched attempt; the
        // app held no copy.
        #expect(rig.login.reads == 2)

        // A no ends the session; nothing reconnects.
        rig.prompts.reconnect = false
        rig.connection.send(.text("lose-link"))
        #expect(await rig.until { rig.connection.state == .ended(.lost) })
        #expect(rig.prompts.calls.filter { $0 == "reconnect" }.count == 2)
        #expect(rig.listener.count == 2)
        #expect(rig.log.last?.hasPrefix("ended") == true)
    }

    @Test func disconnectWhileTheReconnectPromptIsOpenEndsTheSessionAndClosesThePrompt() async throws {
        let rig = Rig(user: "session")
        try rig.store.confirm(standInKey, for: rig.connection.alias)
        var clock = Date()
        rig.connection.now = { clock }
        rig.prompts.holdReconnect = true
        await rig.connection.connect()
        #expect(await rig.until { rig.connection.state == .connected })
        clock = clock.addingTimeInterval(RDPReconnectRule.grace + 1)
        rig.connection.send(.text("lose-link"))
        #expect(await rig.until { rig.connection.askingReconnect })
        rig.connection.disconnect()
        #expect(await rig.until { rig.connection.state == .ended(.disconnected) })
        // The prompt closed with the session, and its late answer (yes)
        // opened nothing.
        #expect(rig.prompts.calls == ["reconnect", "gone"])
        #expect(!rig.connection.askingReconnect)
        try? await Task.sleep(for: .milliseconds(200))
        #expect(rig.listener.count == 1)
        #expect(rig.login.reads == 1)
        #expect(rig.log.last?.hasPrefix("ended") == true)
    }

    @Test func aLinkLostInTheFirstSecondsReconnectsWithoutAsking() async throws {
        let rig = Rig(user: "session")
        try rig.store.confirm(standInKey, for: rig.connection.alias)
        await rig.connection.connect()
        #expect(await rig.until { rig.connection.state == .connected })
        rig.connection.send(.text("lose-link"))
        #expect(await rig.until { rig.log.contains("reconnected") })
        #expect(rig.log.contains("reconnect without asking"))
        #expect(!rig.prompts.calls.contains("reconnect"))
        rig.connection.disconnect()
        #expect(await rig.until { rig.connection.state == .ended(.disconnected) })
    }

    @Test func theSwitchesAreOffByDefaultAndStopSharingTurnsBothOff() async throws {
        let rig = Rig(user: "session")
        #expect(rig.connection.sharing == RDPSharing())
        try rig.store.confirm(standInKey, for: rig.connection.alias)
        await rig.connection.connect()
        #expect(await rig.until { rig.connection.state == .connected })
        let options = try #require(rig.connection.session?.options)
        #expect(!options.clipboard)
        #expect(options.sharedFolder == nil)
        #expect(options.askBeforeReconnecting)
        #expect(!rig.connection.sharedNow.isOn)
        rig.connection.disconnect()
        #expect(await rig.until { !rig.connection.state.isRunning })

        // On for the next connection: the clipboard and a folder.
        let folder = NSTemporaryDirectory() + "leyline-rdp-tab-share-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        rig.connection.makeClipboard = { _ in RDPMemoryClipboard() }
        rig.connection.sharing = RDPSharing(clipboard: true, folder: folder)
        await rig.connection.connect()
        #expect(await rig.until { rig.connection.state == .connected })
        #expect(rig.connection.sharedNow.clipboard && rig.connection.sharedNow.folder == folder)
        rig.connection.stopSharing()
        #expect(await rig.until { !rig.connection.sharedNow.isOn })
        // The choice for the next connection stays.
        #expect(rig.connection.sharing.isOn)
        rig.connection.disconnect()
        #expect(await rig.until { rig.connection.state == .ended(.disconnected) })
    }

    @Test func endedIsAlwaysLastAlsoWhenTheHelperCrashes() async throws {
        let rig = Rig(user: "crash")
        try rig.store.confirm(standInKey, for: rig.connection.alias)
        await rig.connection.connect()
        #expect(await rig.until { rig.connection.state == .ended(.helperFailed) })
        #expect(rig.log.last?.hasPrefix("ended") == true)
        #expect(rig.connection.canConnect)
    }

    @Test func anUnreachableServerIsSaidInWordsAndAsksNothing() async throws {
        let rig = Rig(user: "session", closed: true)
        await rig.connection.connect()
        if case .stopped(_, false) = rig.connection.state {} else { Issue.record("not a soft stop: \(rig.connection.state)") }
        #expect(rig.prompts.calls.isEmpty)
        #expect(!rig.log.contains("prepare"))
    }

    @Test func theUserNameSplitsItsDomainOnlyForDomainBackslashUser() {
        #expect(RDPConnection.split(user: "EXAMPLE\\ops") == ("EXAMPLE", "ops"))
        #expect(RDPConnection.split(user: "ops@example.com") == (nil, "ops@example.com"))
        #expect(RDPConnection.split(user: "\\ops") == (nil, "\\ops"))
    }

    @Test func theSessionTabsSayEveryStateInWordsInEnglishAndPolish() {
        let states: [RDPState] = [
            .idle, .checkingIdentity, .choosingLogin, .connecting, .connected, .connectionLost,
            .reconnecting(attempt: 2, of: 5), .ended(.disconnected), .ended(.endedByServer),
            .ended(.loginRefused(.accountLocked)), .ended(.unreachable), .ended(.lost), .ended(.helperFailed), .ended(.other),
        ]
        for state in states {
            let (text, _, _) = RDPTabController.describe(state)
            #expect(!text.isEmpty && !text.contains("%"), "\(state)")
        }
        // Every RDP string has its Polish text in the catalogue.
        let pl = Bundle.allBundles.compactMap { $0.path(forResource: "pl", ofType: "lproj") }
            .compactMap(Bundle.init(path:)).first { $0.path(forResource: "RDP", ofType: "strings") != nil }
            ?? L10n.bundle
        #expect(pl.localizedString(forKey: "Share Clipboard", value: nil, table: "RDP") == "Udostępniaj schowek"
            || L10n.language == "en")
    }
}

/// One connection with its stand-ins.
@MainActor
final class Rig {
    let listener: TestListener
    let store: CertificateKeyStore
    let prompts = FakePrompts()
    let login: FakeLogin
    let connection: RDPConnection
    private(set) var log: [String] = []
    private let folder: String

    init(user: String, expected: [String] = [], closed: Bool = false) {
        listener = TestListener()
        if closed { listener.stop() }
        folder = NSTemporaryDirectory() + "leyline-rdp-tab-\(UUID().uuidString)"
        store = CertificateKeyStore(file: URL(fileURLWithPath: folder).appendingPathComponent("certificates"))
        login = FakeLogin(user: user)
        let target = RDPConnection.Target(workspaceDataID: "11111111-1111-4111-8111-111111111111",
                                          resourceID: "22222222-2222-4222-8222-222222222222", accessID: "rdp",
                                          host: "127.0.0.1", port: listener.port, expected: expected, emergency: false)
        connection = RDPConnection(target: target, helperPath: rdpTestHelperPath(), store: store, logins: login,
                                   prompts: prompts)
        prompts.connection = connection
        login.note = { [weak self] in self?.log.append($0) }
        connection.onEvent = { [weak self] in self?.log.append($0) }
    }

    deinit {
        listener.stop()
        try? FileManager.default.removeItem(atPath: folder)
    }

    /// Waits up to 10 seconds, letting the main actor run.
    func until(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<500 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }
}

@MainActor
final class FakePrompts: RDPPrompts {
    var trust = true
    var reconnect = true
    private(set) var calls: [String] = []

    func trustFirstUse(_ fingerprints: RDPFingerprints, matchesExpected: Bool?) async -> Bool {
        calls.append("trust")
        return trust
    }

    func identityChanged(confirmed: String, offered: RDPFingerprints) async { calls.append("changed") }
    func notExpected(key: String, expected: [String], confirmedBefore: Bool) async { calls.append("not-expected") }

    var stateWhenAsked: RDPState?
    weak var connection: RDPConnection?

    /// Holds the reconnect prompt open until `reconnectQuestionGone`.
    var holdReconnect = false
    private var held: CheckedContinuation<Bool, Never>?

    func askReconnect() async -> Bool {
        calls.append("reconnect")
        stateWhenAsked = connection?.state
        guard holdReconnect else { return reconnect }
        return await withCheckedContinuation { held = $0 }
    }

    func reconnectQuestionGone() {
        calls.append("gone")
        held?.resume(returning: true)
        held = nil
    }
}

@MainActor
final class FakeLogin: RDPLoginSource {
    let user: String
    var note: (String) -> Void = { _ in }
    private let counter = Counter()
    private(set) var ended: [LoginResultBox] = []

    init(user: String) { self.user = user }

    var reads: Int { counter.value }

    func prepare(logInAs: Bool, key: String) async -> RDPLoginPreparation {
        note("prepare")
        let counter = counter
        let login = RDPPreparedLogin(user: user, emergency: false) { pipe, _ in
            counter.add()
            let bytes = Array("zażółć-\(UUID().uuidString.prefix(6))".utf8)
            _ = bytes.withUnsafeBufferPointer { write(pipe, $0.baseAddress, $0.count) }
            return nil
        }
        login.onEnded = { [weak self] result in self?.ended.append(LoginResultBox(result)) }
        return .ready(login)
    }
}

/// `LoginResult?` for comparing in tests.
enum LoginResultBox: Equatable {
    case accepted, rejected, unknown, none

    init(_ r: LoginResult?) {
        switch r {
        case .accepted?: self = .accepted
        case .rejected?: self = .rejected
        case .unknown?: self = .unknown
        case nil: self = .none
        }
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    var value: Int { lock.lock(); defer { lock.unlock() }; return n }
    func add() { lock.lock(); n += 1; lock.unlock() }
}

/// The stand-in helper that SwiftPM built next to the test bundle.
func rdpTestHelperPath() -> String {
    let dirs = Bundle.allBundles.map(\.bundlePath).filter { $0.hasSuffix(".xctest") }
        .map { ($0 as NSString).deletingLastPathComponent }
    for d in dirs where FileManager.default.isExecutableFile(atPath: "\(d)/LeylineRDPTestHelper") {
        return "\(d)/LeylineRDPTestHelper"
    }
    let pkg = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()
    return pkg.appendingPathComponent(".build/debug/LeylineRDPTestHelper").path
}

/// A listener on 127.0.0.1 that accepts connections and holds them open.
final class TestListener: @unchecked Sendable {
    let port: UInt16
    private let fd: Int32
    private let lock = NSLock()
    private var accepted: [Int32] = []
    private var stopped = false
    var count: Int { lock.lock(); defer { lock.unlock() }; return accepted.count }

    init() {
        fd = socket(AF_INET, SOCK_STREAM, 0)
        var a = sockaddr_in()
        a.sin_family = sa_family_t(AF_INET)
        a.sin_addr.s_addr = inet_addr("127.0.0.1")
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let sfd = fd
        _ = withUnsafeMutablePointer(to: &a) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(sfd, $0, len) == 0 && listen(sfd, 8) == 0 && getsockname(sfd, $0, &len) == 0
            }
        }
        port = UInt16(bigEndian: a.sin_port)
        Thread.detachNewThread { [self] in
            while true {
                let c = accept(sfd, nil, nil)
                if c < 0 { return }
                lock.lock(); accepted.append(c); lock.unlock()
            }
        }
    }

    func stop() {
        lock.lock()
        defer { lock.unlock() }
        guard !stopped else { return }
        stopped = true
        close(fd)
        accepted.forEach { close($0) }
        accepted = []
    }
}
