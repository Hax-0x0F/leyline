import Foundation
import LeylineFFI
import Testing
@testable import LeylineKit

/// Two SSH tabs of one access entry are two sessions (issue 8): each tab's
/// connect draws its own connection id (SSHTabController, LoginsHub), and
/// the core keeps a connection's host key confirmation and typed password
/// to that connection. This drives the core's `Logins` as two tabs would,
/// with a synthetic workspace and an empty store in memory: no vault, no
/// server and no keychain.
@Suite struct SessionTabsTests {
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

    private func makeWorkspace() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("leyline-tabs-\(UUID().uuidString)")
        let res = root.appendingPathComponent("spaces/lab/resources")
        try FileManager.default.createDirectory(at: res, withIntermediateDirectories: true)
        try "schema: leyline/v0\nkind: workspace\nid: eeeeeeee-0e2e-4000-8000-000000000002\nname: Two tabs\n"
            .write(to: root.appendingPathComponent("leyline.yml"), atomically: true, encoding: .utf8)
        try "schema: leyline/v0\nkind: space\nid: eeeeeeee-0e2e-4000-8000-000000000020\nname: Lab\n"
            .write(to: root.appendingPathComponent("spaces/lab/space.yml"), atomically: true, encoding: .utf8)
        try """
        schema: leyline/v0
        kind: resource
        id: eeeeeeee-0e2e-4000-8000-000000000201
        name: router
        type: device
        address: 192.0.2.10
        access:
          - id: ssh
            protocol: ssh

        """.write(to: res.appendingPathComponent("router.yml"), atomically: true, encoding: .utf8)
        return root
    }

    private let file = "spaces/lab/resources/router.yml"
    private let target = TargetCheck(address: "192.0.2.10", port: 22, agentKeys: [])
    private let fingerprint = "SHA256:" + String(repeating: "A", count: 43)

    @Test func aPasswordTypedInOneTabNeverReachesTheOther() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let workspace = try openWorkspace(path: root.path, limits: defaultLimits())
        let paths = HelperPaths(vaultHelper: root.appendingPathComponent("no-helper").path, bwProgram: nil,
                                bwData: root.appendingPathComponent("bw").path)
        let logins = try openLogins(workspace: workspace, location: root.path, keychain: MemoryStore(), paths: paths,
                                    autoLockMinutes: 15)
        defer { logins.lockAll(event: .person) }
        let (first, second): (UInt64, UInt64) = (1, 2)

        // The first tab confirms the host key for its connection and types
        // a password: its attempt is ready, with the typed password.
        logins.hostKeyConfirmed(connection: first, address: target.address, port: target.port, fingerprint: fingerprint)
        let typed = logins.manualLogin(resourceFile: file, access: "ssh", connection: first, target: target,
                                       user: "ops", password: LoginRules.bytes("synthetic-typed-in-tab-one"))
        guard case let .ready(firstToken, firstAttempt) = typed else {
            Issue.record("expected a ready attempt, got \(typed)")
            return
        }
        #expect(firstAttempt.typed && firstAttempt.deliversPassword)

        // The second tab's connection has no confirmed host key of its own:
        // nothing goes, not even a password typed there.
        if case .ready = logins.connect(resourceFile: file, access: "ssh", connection: second, target: target) {
            Issue.record("the second tab got a ready attempt from the first")
        }
        #expect(logins.manualLogin(resourceFile: file, access: "ssh", connection: second, target: target,
                                   user: "ops", password: LoginRules.bytes("synthetic-typed-in-tab-two"))
            == .refused(reason: "host-key-not-confirmed"))

        // With its own host key confirmed, the second tab still gets no
        // ready attempt from the first tab's typed password: the core asks
        // for its own login.
        logins.hostKeyConfirmed(connection: second, address: target.address, port: target.port, fingerprint: fingerprint)
        let step = logins.connect(resourceFile: file, access: "ssh", connection: second, target: target)
        if case let .ready(_, attempt) = step { #expect(!attempt.typed, "the first tab's typed password reached the second") }

        // A password typed in the second tab is an attempt of its own.
        guard case let .ready(secondToken, secondAttempt) = logins.manualLogin(
            resourceFile: file, access: "ssh", connection: second, target: target,
            user: "ops", password: LoginRules.bytes("synthetic-typed-in-tab-two"))
        else {
            Issue.record("expected the second tab's own ready attempt")
            return
        }
        #expect(secondAttempt.typed && secondToken != firstToken)

        // Closing the first tab forgets its connection's host key and
        // typed password: connecting on it again asks from the start.
        logins.cancelAttempt(token: firstToken)
        logins.disconnect(connection: first)
        #expect(logins.manualLogin(resourceFile: file, access: "ssh", connection: first, target: target,
                                   user: "ops", password: LoginRules.bytes("synthetic-typed-again"))
            == .refused(reason: "host-key-not-confirmed"))
        logins.cancelAttempt(token: secondToken)
        logins.disconnect(connection: second)
    }
}
