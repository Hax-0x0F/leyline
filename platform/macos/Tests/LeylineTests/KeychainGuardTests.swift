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
}
