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

    /// Issue #79: a write in the app reads the workspace again and the hub
    /// reloads the logins. When nothing a login reads changed, an RDP
    /// session's reconnection still gets the password typed for it; after
    /// a change to the entry it gets nothing.
    @Test func anRDPReconnectionKeepsItsAttemptAcrossAReloadThatChangesNothing() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("leyline-test-\(UUID().uuidString)")
        let file = "spaces/lab/resources/desktop.yml"
        let resource = """
        schema: leyline/v0
        kind: resource
        id: eeeeeeee-0e2e-4000-8000-000000000791
        name: desktop
        type: device
        address: 192.0.2.79
        access:
          - id: desktop
            protocol: rdp
            port: 3389

        """
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("spaces/lab/resources"),
                                                withIntermediateDirectories: true)
        try "schema: leyline/v0\nkind: workspace\nid: eeeeeeee-0e2e-4000-8000-000000000790\nname: Reload\n"
            .write(to: dir.appendingPathComponent("leyline.yml"), atomically: true, encoding: .utf8)
        try "schema: leyline/v0\nkind: space\nid: eeeeeeee-0e2e-4000-8000-000000000792\nname: Lab\n"
            .write(to: dir.appendingPathComponent("spaces/lab/space.yml"), atomically: true, encoding: .utf8)
        try resource.write(to: dir.appendingPathComponent(file), atomically: true, encoding: .utf8)
        guard case let .success(workspace) = await WorkspaceStore.shared.open(dir) else { throw CocoaError(.fileReadUnknown) }
        let hub = LoginsHub(store: { MemoryLocalState(seed: nil) })
        defer {
            hub.close(workspace)
            WorkspaceStore.shared.close(workspace.id)
            try? FileManager.default.removeItem(at: dir)
        }
        guard case let .success(logins) = await hub.logins(for: workspace) else {
            Issue.record("the logins did not open")
            return
        }
        let key = "sha256/AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
        let typed = "typed-synthetic-not-a-secret"
        logins.tlsIdentityConfirmed(connection: 1, address: "192.0.2.79", port: 3389, spki: key)
        let step = await offMain {
            logins.manualLogin(resourceFile: file, access: "desktop", connection: 1,
                               target: TargetCheck(address: "192.0.2.79", port: 3389, agentKeys: []),
                               user: "ops", password: Data(typed.utf8))
        }
        guard case let .ready(token, _) = step else {
            Issue.record("not ready: \(step)")
            return
        }
        /// What session attempt `attempt` got through its pipe.
        func hand(_ attempt: UInt32) async -> Result<String, HandFailure> {
            await offMain {
                let pipe = Pipe()
                var failure: HandFailure?
                do {
                    try logins.handRdpPassword(token: token, pipe: pipe.fileHandleForWriting.fileDescriptor,
                                               matchedKey: key, sessionAttempt: attempt)
                } catch {
                    failure = (error as? HandFailure) ?? .Pipe
                }
                try? pipe.fileHandleForWriting.close()
                let got = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                if let failure { return .failure(failure) }
                return .success(got)
            }
        }
        /// Writes `text` to `path` in the workspace, reads it again as the
        /// app does after a write, and waits for the hub's reload.
        func write(_ path: String, _ text: String) async throws {
            let url = dir.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
            #expect(await WorkspaceStore.shared.reload(workspace.id))
            hub.reload(workspace)
            _ = await hub.logins(for: workspace)
        }

        #expect(await hand(0) == .success(typed))
        // A note, and a fact that moves the entry's lines: nothing a login
        // reads.
        try await write("spaces/lab/notes/visit.md", "# Visit\n\nThe desk was moved.\n")
        try await write(file, resource.replacingOccurrences(of: "access:\n", with: "facts:\n  desk: 4\naccess:\n"))
        #expect(await hand(1) == .success(typed))
        // The entry's port changed: the reconnection gets nothing.
        try await write(file, resource.replacingOccurrences(of: "port: 3389", with: "port: 3390"))
        #expect(await hand(2) == .failure(.Stale))
        logins.cancelAttempt(token: token)
        logins.disconnect(connection: 1)
    }
}
