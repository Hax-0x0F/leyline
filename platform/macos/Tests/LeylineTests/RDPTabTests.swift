import AppKit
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
    /// The stand-in's other key, for a changed identity.
    let otherKey = "sha256/" + Data(repeating: 0xEF, count: 32).base64EncodedString()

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
        // Recorded in a task of its own, after the state changes.
        #expect(await rig.until { rig.login.ended == [.accepted] })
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

    @Test func aChangedIdentityEndsTheSessionWithoutWaitingForTheHelper() async throws {
        let rig = Rig(user: "mismatch-stays")
        try rig.store.confirm(standInKey, for: rig.connection.alias)
        await rig.connection.connect()
        #expect(await rig.until { rig.log.last?.hasPrefix("ended") == true })
        #expect(rig.log.last?.contains("by-app=true") == true)
        if case .stopped(_, true) = rig.connection.state {} else { Issue.record("not a hard stop: \(rig.connection.state)") }
        #expect(rig.login.reads == 0)
    }

    @Test func closingTheTabDuringTheFirstUseReadConnectsNothing() async throws {
        let rig = Rig(user: "session")
        let connecting = Task { await rig.connection.connect() }
        // The stand-in reports at once, so no 20 ms poll: only yields until
        // the connect waits for the first-use session.
        for _ in 0..<1000 where rig.connection.state != .checkingIdentity { await Task.yield() }
        #expect(rig.connection.state == .checkingIdentity)
        rig.connection.close()
        await connecting.value
        #expect(rig.prompts.calls.isEmpty)
        #expect(!rig.log.contains("prepare"))
        #expect(rig.store.key(for: rig.connection.alias) == nil)
        #expect(rig.connection.session == nil)
        #expect(!rig.connection.canConnect)
    }

    @Test func closingTheTabDuringTheTrustQuestionKeepsNothingAndConnectsNothing() async throws {
        let rig = Rig(user: "session")
        rig.prompts.holdTrust = true
        let connecting = Task { await rig.connection.connect() }
        #expect(await rig.until { rig.prompts.calls == ["trust"] })
        rig.connection.close()
        // The person trusts the key after the tab closed.
        rig.prompts.answerTrust(true)
        await connecting.value
        #expect(rig.store.key(for: rig.connection.alias) == nil)
        #expect(!rig.log.contains("prepare"))
        #expect(rig.connection.session == nil)
        #expect(rig.login.reads == 0)
        #expect(rig.listener.count == 1)
    }

    @Test func closingTheTabWhileTheLoginIsChosenStartsNoSession() async throws {
        let rig = Rig(user: "session")
        try rig.store.confirm(standInKey, for: rig.connection.alias)
        rig.login.hold = true
        let connecting = Task { await rig.connection.connect() }
        #expect(await rig.until { rig.log.contains("prepare") })
        rig.connection.close()
        rig.login.release()
        await connecting.value
        #expect(!rig.log.contains { $0.hasPrefix("started") })
        #expect(rig.connection.session == nil)
        #expect(rig.listener.count == 0)
        #expect(rig.login.reads == 0)
        // The chosen login is dropped, not recorded.
        #expect(rig.login.ended == [.none])
    }

    /// The tab lets go of its connection when it closes, so the session's
    /// `.ended` reaches nobody: the login attempt ends at the close, and the
    /// core drops the typed password then, not at the idle time.
    @Test func closingTheTabEndsTheLoginAttemptAfterTheTabLetGo() async throws {
        let rig = Rig(user: "session")
        try rig.store.confirm(standInKey, for: rig.connection.alias)
        var connection: RDPConnection? = RDPConnection(target: rig.connection.target, helperPath: rdpTestHelperPath(),
                                                       store: rig.store, logins: rig.login, prompts: rig.prompts)
        weak let released = connection
        await connection?.connect()
        #expect(await rig.until { connection?.state == .connected })
        let pid = try #require(connection?.session?.helperPID)
        connection?.close()
        connection = nil
        #expect(released == nil)
        #expect(await rig.until { rig.login.ended == [.accepted] })
        // The helper ends all the same.
        #expect(await rig.until { kill(pid, 0) == -1 })
    }

    @Test func quittingEndsTheSessionAndRemovesItsFolderBeforeItReturns() async throws {
        // "hang" ignores quit: the helper has to be killed.
        let rig = Rig(user: "hang")
        try rig.store.confirm(standInKey, for: rig.connection.alias)
        await rig.connection.connect()
        #expect(await rig.until { rig.connection.state == .connected })
        let pid = try #require(rig.connection.session?.helperPID)
        let folder = try #require(rig.connection.session?.helperFolder)
        let work = (folder as NSString).deletingLastPathComponent
        #expect(FileManager.default.fileExists(atPath: work))
        rig.connection.quitting()
        // No wait: the helper was reaped, the folder removed and the login
        // recorded already.
        errno = 0
        #expect(kill(pid, 0) == -1 && errno == ESRCH)
        #expect(!FileManager.default.fileExists(atPath: work))
        #expect(rig.login.ended == [.accepted])
        #expect(!rig.connection.canConnect)
    }

    @Test func aRedirectionBeforeTheFirstConnectedIsNotALostConnection() async throws {
        let rig = Rig(user: "redirect")
        try rig.store.confirm(standInKey, for: rig.connection.alias)
        var states: [RDPState] = []
        rig.connection.onStateChange = { states.append(rig.connection.state) }
        await rig.connection.connect()
        #expect(await rig.until { rig.connection.state == .connected })
        // The second socket went to the helper, and no one was asked.
        #expect(rig.listener.count == 2)
        #expect(rig.prompts.calls.isEmpty)
        #expect(!states.contains(.connectionLost))
        #expect(!rig.log.contains("connection lost"))
        // The same server: a new session attempt, which got the password.
        #expect(rig.login.reads == 2)
        rig.connection.disconnect()
        #expect(await rig.until { rig.connection.state == .ended(.disconnected) })
    }

    @Test func aRedirectionToAnotherServerEndsWithItsReasonAndSendsNothingThere() async throws {
        let rig = Rig(user: "redirect-away")
        try rig.store.confirm(standInKey, for: rig.connection.alias)
        await rig.connection.connect()
        #expect(await rig.until { rig.connection.state == .ended(.elsewhere("rdp2.example.com")) })
        #expect(rig.log.contains("elsewhere refused rdp2.example.com"))
        // Only the first connection, to the entry's own address.
        #expect(rig.listener.count == 1)
        #expect(rig.login.reads == 1)
        // No one was asked; the stop sheet names the server.
        #expect(await rig.until { rig.prompts.calls == ["redirect-refused rdp2.example.com"] })
        // The password went to the approved server and no login followed.
        #expect(await rig.until { rig.login.ended == [.unknown] })
        let (text, _, _) = RDPTabController.describe(rig.connection.state)
        #expect(text.contains("rdp2.example.com"))
        #expect(!text.contains("sent nothing"))
        #expect(rig.connection.canConnect)
    }

    @Test func anotherPortIsShownWithTheHost() {
        #expect(RDPConnection.address(host: "rdp2.example.com", port: 3389, usual: 3389) == "rdp2.example.com")
        #expect(RDPConnection.address(host: "rdp2.example.com", port: 3390, usual: 3389) == "rdp2.example.com:3390")
        #expect(RDPConnection.address(host: "2001:db8::2", port: 3390, usual: 3389) == "[2001:db8::2]:3390")
        #expect(RDPConnection.address(host: "", port: nil, usual: 3389) == "?")
        // The server's text: no reordering, and no longer than a DNS name.
        #expect(RDPConnection.address(host: "a\u{202E}b", port: nil, usual: 3389) == "a\u{FFFD}b")
        #expect(RDPConnection.address(host: String(repeating: "x", count: 900), port: nil, usual: 3389).count == 255)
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

    /// The core's key check with the key that the helper matched: a
    /// helper that reports a match with another key gets nothing from the
    /// core, and the same login with the confirmed key gets the password.
    @Test func theCoreGivesNothingWhenTheHelperMatchedAnotherKey() async throws {
        // "refused" matches the confirmed key, takes the password and is
        // refused by the server; "matched-other" reports another key.
        for (scenario, matched) in [("refused", standInKey), ("matched-other", otherKey)] {
            let rig = Rig(user: scenario, logins: { try? CoreLogin(port: $0, user: scenario) })
            let core = try #require(rig.source as? CoreLogin)
            try rig.store.confirm(standInKey, for: rig.connection.alias)
            await rig.connection.connect()
            #expect(await rig.until { if case .ended = rig.connection.state { true } else { false } },
                    "\(scenario): \(rig.connection.state) \(rig.log)")
            #expect(core.handed.map(\.key) == [matched])
            if matched == standInKey {
                #expect(core.handed.map(\.failure) == [nil])
                #expect(rig.connection.state == .ended(.loginRefused(.logonFailed)))
            } else {
                #expect(core.handed.map(\.failure) == [.NotMatched])
                if case .ended(.noPassword) = rig.connection.state {} else {
                    Issue.record("\(scenario): not ended without a password: \(rig.connection.state)")
                }
            }
        }
    }

    /// A refusal ends the session after it was connected once: the
    /// password no longer works, so the core must stop for it (ADR 0004).
    @Test func aLoginRefusedAfterAReconnectionIsRecordedAsRejected() async throws {
        let rig = Rig(user: "reconnect-refused")
        try rig.store.confirm(standInKey, for: rig.connection.alias)
        await rig.connection.connect()
        #expect(await rig.until { rig.connection.state == .ended(.loginRefused(.logonFailed)) })
        #expect(rig.log.contains("connected"))
        #expect(rig.login.reads == 2)
        #expect(await rig.until { rig.login.ended == [.rejected] })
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
        // The late answer has reached the connection, which dropped it.
        #expect(await rig.until { rig.prompts.reconnectAnswersReturned == 1 })
        #expect(!rig.log.contains { $0.hasPrefix("reconnect answered") })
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
        rig.connection.makeClipboard = { RDPMemoryClipboard() }
        rig.connection.sharing = RDPSharing(clipboard: true, folder: folder)
        await rig.connection.connect()
        #expect(await rig.until { rig.connection.state == .connected })
        #expect(rig.connection.sharedNow.clipboard && rig.connection.sharedNow.folder == folder)
        rig.connection.stopSharing()
        #expect(await rig.until { !rig.connection.sharedNow.isOn })
        rig.connection.disconnect()
        #expect(await rig.until { rig.connection.state == .ended(.disconnected) })
        // The switches held for that connection only: the next shares
        // nothing until the person turns them on again.
        #expect(rig.connection.sharing == RDPSharing())
    }

    /// The tab after a resize, with the new surfaces after their frame or
    /// before it (#125).
    @Test(arguments: ["late-surfaces", "early-surfaces"])
    func afterAResizeTheTabShowsTheNewSurfaces(order: String) async throws {
        let rig = Rig(user: order)
        let tab = try await rig.tab()
        rig.connection.resize(RDPDesktopSize(width: 640, height: 480, scale: 100))
        #expect(await rig.until { tab.desktopView.shownSize ?? (0, 0) == (640, 480) },
                "shown \(String(describing: tab.desktopView.shownSize))")
        rig.connection.disconnect()
        #expect(await rig.until { rig.connection.state == .ended(.disconnected) })
    }

    /// Surfaces that never reach the app hold back nothing but their own
    /// frames: the next size is shown and the session ends as any other.
    @Test(arguments: ["lost-surfaces", "unsent-surfaces"])
    func surfacesThatNeverComeDoNotStallTheNextSize(order: String) async throws {
        let rig = Rig(user: order)
        let tab = try await rig.tab()
        rig.connection.resize(RDPDesktopSize(width: 640, height: 480, scale: 100))
        rig.connection.resize(RDPDesktopSize(width: 800, height: 600, scale: 100))
        #expect(await rig.until { tab.desktopView.shownSize ?? (0, 0) == (800, 600) },
                "shown \(String(describing: tab.desktopView.shownSize))")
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
        #expect(pl.localizedString(forKey: "Share clipboard", value: nil, table: "RDP") == "Udostępniaj schowek"
            || L10n.language == "en")
    }

    @Test func fingerprintsBreakOnlyBetweenBytesAndAreSelectable() throws {
        let fp = RDPFingerprints(certificateSHA256: String(repeating: "ab", count: 32),
                                 publicKeySHA256: String(repeating: "cd", count: 32))
        let facts = RDPTabController.fingerprintFacts(fp)
        guard case let .exact(value, _)? = facts.last else {
            Issue.record("no certificate line")
            return
        }
        let lines = value.split(separator: "\n")
        #expect(lines.count == 2)
        #expect(lines.allSatisfy { $0.count == 47 && $0.split(separator: ":").count == 16 })
        let view = AlertFacts.view(facts)
        let labels = view.subviews.compactMap { $0 as? NSTextField }
        #expect(!labels.isEmpty && labels.allSatisfy(\.isSelectable))
    }

    @Test func theAddressFitsTheBarsTextColumnAtTheSmallestWindow() {
        // 720 pt window, the sidebar's least width taken off, the icon and
        // the two widest buttons (Log In As… and Connect…) at the right.
        let column = ConnectionBar.textWidth(bar: 720 - 200, fixed: 20 + 2 * 110, gaps: 16, insets: 24)
        let address = NSAttributedString(string: "session@host.example.com:3390", attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular),
        ])
        #expect(address.size().width < column)
    }

    @Test func theFirstUseSheetMakesCancelTheDefault() {
        let fp = RDPFingerprints(certificateSHA256: String(repeating: "ab", count: 32),
                                 publicKeySHA256: String(repeating: "cd", count: 32))
        let alert = RDPTabController.firstUseAlert(fp, matchesExpected: nil, resourceName: "Server", address: "host.example.com")
        #expect(alert.buttons.map(\.title) == [LS("Cancel"), LS("Trust and Connect")])
        #expect(alert.buttons[0].keyEquivalent == "\r")
        #expect(alert.buttons[1].keyEquivalent == "")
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

    /// The tab's login source: `login`, or the one `logins` made for the
    /// listener's port.
    let source: RDPLoginSource

    init(user: String, expected: [String] = [], closed: Bool = false,
         logins: ((UInt16) -> RDPLoginSource?)? = nil) {
        listener = TestListener()
        let port = closed ? closedPort() : listener.port
        folder = NSTemporaryDirectory() + "leyline-rdp-tab-\(UUID().uuidString)"
        store = CertificateKeyStore(file: URL(fileURLWithPath: folder).appendingPathComponent("certificates"))
        login = FakeLogin(user: user)
        source = logins?(port) ?? login
        let target = RDPConnection.Target(workspaceDataID: "11111111-1111-4111-8111-111111111111",
                                          resourceID: "22222222-2222-4222-8222-222222222222", accessID: "rdp",
                                          host: "127.0.0.1", port: port, expected: expected, emergency: false)
        connection = RDPConnection(target: target, helperPath: rdpTestHelperPath(), store: store, logins: source,
                                   prompts: prompts)
        prompts.connection = connection
        login.note = { [weak self] in self?.log.append($0) }
        connection.onEvent = { [weak self] in self?.log.append($0) }
    }

    deinit {
        listener.stop()
        try? FileManager.default.removeItem(atPath: folder)
    }

    /// The connection in a tab, connected and showing its first picture.
    func tab() async throws -> RDPTabController {
        try store.confirm("sha256/" + Data(repeating: 0xCD, count: 32).base64EncodedString(), for: connection.alias)
        let tab = RDPTabController(connection: connection, resourceName: "Server", accessName: "rdp")
        connection.prompts = prompts
        _ = tab.view
        await connection.connect()
        let shown = await until { tab.desktopView.shownSize ?? (0, 0) == (1024, 768) }
        #expect(shown, "shown \(String(describing: tab.desktopView.shownSize))")
        return tab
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

    /// Holds the trust question open until `answerTrust`.
    var holdTrust = false
    private var heldTrust: CheckedContinuation<Bool, Never>?

    func trustFirstUse(_ fingerprints: RDPFingerprints, matchesExpected: Bool?) async -> Bool {
        calls.append("trust")
        guard holdTrust else { return trust }
        return await withCheckedContinuation { heldTrust = $0 }
    }

    func answerTrust(_ yes: Bool) {
        heldTrust?.resume(returning: yes)
        heldTrust = nil
    }

    func identityChanged(confirmed: String, offered: RDPFingerprints) async { calls.append("changed") }
    func notExpected(key: String, expected: [String], confirmedBefore: Bool) async { calls.append("not-expected") }
    func redirectRefused(address: String) async { calls.append("redirect-refused \(address)") }

    var stateWhenAsked: RDPState?
    weak var connection: RDPConnection?

    /// Holds the reconnect prompt open until `reconnectQuestionGone`.
    var holdReconnect = false
    private var held: CheckedContinuation<Bool, Never>?

    /// How many answers went back to the connection. Counted before the
    /// return, but the connection handles the answer in the same run of
    /// the main actor, so a test that sees the count sees what it did.
    private(set) var reconnectAnswersReturned = 0

    func askReconnect() async -> Bool {
        calls.append("reconnect")
        stateWhenAsked = connection?.state
        defer { reconnectAnswersReturned += 1 }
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

    /// Holds the choice open until `release`, like a picker.
    var hold = false
    private var held: CheckedContinuation<Void, Never>?

    func release() {
        held?.resume()
        held = nil
    }

    func prepare(logInAs: Bool, key: String) async -> RDPLoginPreparation {
        note("prepare")
        if hold { await withCheckedContinuation { held = $0 } }
        let counter = counter
        let login = RDPPreparedLogin(user: user, emergency: false) { pipe, _, _ in
            counter.add()
            let bytes = Array("zażółć-\(UUID().uuidString.prefix(6))".utf8)
            _ = bytes.withUnsafeBufferPointer { write(pipe, $0.baseAddress, $0.count) }
            return nil
        }
        login.onEnded = { [weak self] result in self?.ended.append(LoginResultBox(result)) }
        login.onEndedNow = { [weak self] result in self?.ended.append(LoginResultBox(result)) }
        return .ready(login)
    }
}

/// Logins from the core's `Logins`, as `RDPVaultLogins` asks for them, on a
/// synthetic workspace with one RDP access entry on 127.0.0.1 and a
/// password typed in Leyline: no vault, no keychain, no window.
@MainActor
final class CoreLogin: RDPLoginSource {
    static let typed = "typed-synthetic-not-a-secret"
    private let root: URL
    private let logins: Logins
    private let port: UInt16
    /// The stand-in helper's scenario, which it reads from the user name.
    private let user: String
    private let calls = Handed()
    private let file = "spaces/lab/resources/desktop.yml"

    /// Each call of the password writer: the key it passed to the core, and
    /// the core's refusal or nil.
    var handed: [(key: String, failure: HandFailure?)] { calls.list }

    private final class Handed: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [(key: String, failure: HandFailure?)] = []
        var list: [(key: String, failure: HandFailure?)] { lock.lock(); defer { lock.unlock() }; return items }
        func add(_ key: String, _ failure: HandFailure?) { lock.lock(); items.append((key, failure)); lock.unlock() }
    }

    private final class MemoryStore: KeychainStore, @unchecked Sendable {
        private let lock = NSLock()
        private var items: [String: Data] = [:]
        func load(service: String, account: String) throws -> Data? {
            lock.lock(); defer { lock.unlock() }
            return items[account]
        }
        func save(service: String, account: String, label: String, bytes: Data) throws {
            lock.lock(); items[account] = bytes; lock.unlock()
        }
    }

    init(port: UInt16, user: String) throws {
        self.port = port
        self.user = user
        root = FileManager.default.temporaryDirectory.appendingPathComponent("leyline-rdp-core-\(UUID().uuidString)")
        let resources = root.appendingPathComponent("spaces/lab/resources")
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        try "schema: leyline/v0\nkind: workspace\nid: eeeeeeee-0e2e-4000-8000-000000000003\nname: RDP\n"
            .write(to: root.appendingPathComponent("leyline.yml"), atomically: true, encoding: .utf8)
        try "schema: leyline/v0\nkind: space\nid: eeeeeeee-0e2e-4000-8000-000000000030\nname: Lab\n"
            .write(to: root.appendingPathComponent("spaces/lab/space.yml"), atomically: true, encoding: .utf8)
        try """
        schema: leyline/v0
        kind: resource
        id: eeeeeeee-0e2e-4000-8000-000000000301
        name: desktop
        type: device
        address: 127.0.0.1
        access:
          - id: desktop
            protocol: rdp
            port: \(port)

        """.write(to: root.appendingPathComponent(file), atomically: true, encoding: .utf8)
        let workspace = try openWorkspace(path: root.path, limits: defaultLimits())
        let paths = HelperPaths(vaultHelper: root.appendingPathComponent("no-helper").path, bwProgram: nil,
                                bwData: root.appendingPathComponent("bw").path)
        logins = try openLogins(workspace: workspace, location: root.path, keychain: MemoryStore(), paths: paths,
                                autoLockMinutes: 15)
    }

    deinit {
        logins.lockAll(event: .person)
        try? FileManager.default.removeItem(at: root)
    }

    func prepare(logInAs: Bool, key: String) async -> RDPLoginPreparation {
        let connection: UInt64 = 1
        logins.tlsIdentityConfirmed(connection: connection, address: "127.0.0.1", port: port, spki: key)
        let step = logins.manualLogin(resourceFile: file, access: "desktop", connection: connection,
                                      target: TargetCheck(address: "127.0.0.1", port: port, agentKeys: []),
                                      user: user, password: LoginRules.bytes(Self.typed))
        guard case let .ready(token, _) = step else { return .refused("not ready: \(step)") }
        let (logins, calls) = (logins, calls)
        let login = RDPPreparedLogin(user: user, emergency: false) { pipe, attempt, matchedKey in
            do {
                try logins.handRdpPassword(token: token, pipe: pipe, matchedKey: matchedKey, sessionAttempt: attempt)
                calls.add(matchedKey, nil)
                return nil
            } catch {
                let failure = (error as? HandFailure) ?? .Pipe
                calls.add(matchedKey, failure)
                return RDPPasswordFailure(hand: failure)
            }
        }
        login.onEnded = { result in
            if let result { _ = try? logins.finishAttempt(token: token, result: result) } else { logins.cancelAttempt(token: token) }
            logins.disconnect(connection: connection)
        }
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
