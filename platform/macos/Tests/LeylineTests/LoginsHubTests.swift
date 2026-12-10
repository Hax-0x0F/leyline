import Foundation
import LeylineFFI
import Testing
@testable import Leyline

/// A store whose reads fail until `failing` is cleared, as a locked
/// Keychain or a declined prompt does, and that counts them.
private final class FlakyStore: KeychainStore, @unchecked Sendable {
    private let lock = NSLock()
    private var _failing = true
    private var _loads = 0

    var failing: Bool {
        get { lock.withLock { _failing } }
        set { lock.withLock { _failing = newValue } }
    }

    var loads: Int { lock.withLock { _loads } }

    func load(service: String, account: String) throws -> Data? {
        try lock.withLock {
            _loads += 1
            if _failing { throw KeychainError.Failed(message: "synthetic: the keychain is locked") }
            return nil
        }
    }

    func save(service: String, account: String, label: String, bytes: Data) throws {}
}

@MainActor @Suite struct LoginsHubTests {
    /// A failure to open the logins is kept for automatic callers, so a
    /// declined Keychain prompt does not come back by itself; a person's
    /// action opens them once more.
    @Test func onlyAPersonsActionOpensTheLoginsAgain() async throws {
        let example = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("fixtures/example-workspace")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("leyline-test-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: example, to: dir)
        guard case let .success(workspace) = await WorkspaceStore.shared.open(dir) else { throw CocoaError(.fileReadUnknown) }
        let store = FlakyStore()
        let hub = LoginsHub(store: { store })
        defer {
            hub.close(workspace)
            WorkspaceStore.shared.close(workspace.id)
            try? FileManager.default.removeItem(at: dir)
        }

        guard case .failure = await hub.logins(for: workspace) else {
            Issue.record("a locked keychain opens no logins")
            return
        }
        let first = store.loads
        #expect(first > 0)
        store.failing = false
        // Automatic callers get the kept failure and never read again.
        for _ in 0..<3 {
            guard case .failure = await hub.logins(for: workspace) else {
                Issue.record("an automatic caller opened the logins again")
                return
            }
        }
        #expect(store.loads == first)
        // A person's action reads again, and from then on everyone gets the
        // logins.
        guard case .success = await hub.logins(for: workspace, retry: true) else {
            Issue.record("a person's action did not open the logins again")
            return
        }
        #expect(store.loads > first)
        let after = store.loads
        guard case .success = await hub.logins(for: workspace) else {
            Issue.record("the logins opened for the person are not kept")
            return
        }
        #expect(store.loads == after)
    }
}
