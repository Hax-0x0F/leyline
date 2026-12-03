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
}
