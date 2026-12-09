import AppKit
import Foundation
import Testing
@testable import Leyline

/// Tests never read or write the person's Keychain (AGENTS.md: synthetic
/// fixtures only). On an account without a keychain, a search would also
/// never return.
@Suite struct KeychainGuardTests {
    @Test func theTestRunIsRecognised() {
        #expect(TestRun.isActive)
    }

    /// Every workspace that a test opens gets its local state from memory.
    @MainActor @Test func workspacesInTestsKeepTheirLocalStateInMemory() {
        #expect(LoginsHub.keychain is MemoryLocalState)
    }

    /// A test that reaches the Keychain store stops at once, before any
    /// call to the Keychain.
    @Test func theKeychainStoreStopsATest() async {
        await #expect(processExitsWith: .failure) {
            _ = try? KeychainLocalState().load(service: "leyline-test", account: "guard")
        }
    }

    /// Quick unlock in a test run has no items and no Touch ID.
    @MainActor @Test func quickUnlockInTestsHasNoKeychainOrTouchID() {
        #expect(QuickUnlockHub.shared.support == .noTouchID)
        #expect(QuickUnlockHub.shared.offer(String(repeating: "a", count: 64)) == .password)
    }

    /// The quick unlock item store stops a test before any `SecItem*` call.
    @Test func theQuickUnlockKeychainStopsATest() async {
        await #expect(processExitsWith: .failure) {
            QuickUnlockKeychain().deleteAll()
        }
    }

    /// So does Touch ID, before any LocalAuthentication call.
    @Test func touchIDStopsATest() async {
        await #expect(processExitsWith: .failure) {
            _ = SystemBiometrics().availability()
        }
    }

    /// A GUI loop's launch (`--ui-test`, ADR 0027) starts only with local
    /// state in memory; other Debug launches are not affected.
    @Test func aGUILoopLaunchNeedsLocalStateInMemory() {
        #expect(UITestLaunch.refusal(arguments: ["Leyline", "--ui-test", "--open", "/w"]) != nil)
        #expect(UITestLaunch.refusal(arguments: ["Leyline", "--ui-test", "--logins-state"]) != nil)
        #expect(UITestLaunch.refusal(arguments: ["Leyline", "--ui-test", "--logins-state", "/s.json"]) == nil)
        #expect(UITestLaunch.refusal(arguments: ["Leyline", "--open", "/w"]) == nil)
    }

    /// The test run is no GUI loop's launch, so it is not stopped.
    @Test func theTestRunIsNoGUILoopLaunch() {
        #expect(!UITestLaunch.isActive)
    }

    /// A GUI loop's launch stays behind the person's work (`open -g`): the
    /// app does not bring itself to the front. A person's launch does.
    @Test func aGUILoopLaunchDoesNotActivateTheApp() {
        #expect(!AppActivation.activates(arguments: ["Leyline", "--ui-test", "--logins-state", "/s.json"]))
        #expect(!AppActivation.activates(arguments: ["Leyline", "--ui-test"]))
        #expect(AppActivation.activates(arguments: ["Leyline"]))
        #expect(AppActivation.activates(arguments: ["Leyline", "--open", "/w"]))
    }

    /// In a GUI loop every window, also a floating panel or an alert, stays
    /// under the normal windows of other apps. A person's windows keep their
    /// level.
    @Test func aGUILoopKeepsWindowsBehindOtherApps() {
        let loop = ["Leyline", "--ui-test", "--logins-state", "/s.json"]
        for level in [NSWindow.Level.normal, .floating, .modalPanel, .statusBar] {
            #expect(AppActivation.level(for: level, arguments: loop) < .normal)
            #expect(AppActivation.level(for: level, arguments: ["Leyline"]) == level)
        }
    }
}
