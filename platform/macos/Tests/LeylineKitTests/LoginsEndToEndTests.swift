import Foundation
import LeylineFFI
import Testing
@testable import LeylineKit

// An end-to-end check of logins from a vault, without the app: the core's
// `Logins` through the FFI, the real vault helper on the synthetic KDBX
// fixture, Leyline's askpass helper, and the system's OpenSSH with exactly
// the SSH tab's arguments and environment, against prototype 5's disposable
// sshd. `scripts/logins-e2e.sh` starts the server and runs it; without its
// variables the test is skipped.

private let env = ProcessInfo.processInfo.environment

private struct Lab {
    let port: UInt16
    let helpers: URL
    let fixtures: URL
    let container: String
    let context: String

    static var current: Lab? {
        guard let port = env["LEYLINE_E2E_PORT"].flatMap(UInt16.init), let helpers = env["LEYLINE_E2E_HELPERS"],
              let fixtures = env["LEYLINE_E2E_KDBX"], let container = env["LEYLINE_E2E_CONTAINER"],
              let context = env["LEYLINE_E2E_CONTEXT"] else { return nil }
        return Lab(port: port, helpers: URL(fileURLWithPath: helpers), fixtures: URL(fileURLWithPath: fixtures),
                   container: container, context: context)
    }

    func docker(_ args: [String], input: String? = nil) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["docker", "--context", context] + args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        let inPipe = Pipe()
        p.standardInput = input == nil ? FileHandle.nullDevice : inPipe
        try? p.run()
        if let input {
            inPipe.fileHandleForWriting.write(Data(input.utf8))
            try? inPipe.fileHandleForWriting.close()
        }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    /// Authentication lines in the server's log, after waiting until there
    /// are `count` (or a moment, for none): the log lags behind.
    func attempts(settled count: Int) -> [String] {
        var lines = attempts()
        for _ in 0..<50 where lines.count < count {
            Thread.sleep(forTimeInterval: 0.1)
            lines = attempts()
        }
        Thread.sleep(forTimeInterval: 0.5)
        return attempts()
    }

    /// Authentication lines in the server's log.
    func attempts() -> [String] {
        // The log's lines end in "\r\n", one Character in Swift.
        docker(["logs", container]).split(whereSeparator: \.isNewline).map(String.init)
            .filter { $0.range(of: "(Accepted|Failed) (password|publickey|keyboard-interactive)", options: .regularExpression) != nil }
    }
}

/// The keychain in memory: the seed answers the first read, the location's.
private final class SeedStore: KeychainStore, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: Data] = [:]
    private var seed: Data?
    init(seed: Data?) { self.seed = seed }
    /// Every item's bytes, for checking what was saved.
    var all: [Data] { lock.lock(); defer { lock.unlock() }; return Array(items.values) }
    func load(service: String, account: String) throws -> Data? {
        lock.lock(); defer { lock.unlock() }
        if let item = items[account] { return item }
        // It becomes the location's item, so a save finds what was read.
        guard let seed else { return nil }
        items[account] = seed
        self.seed = nil
        return seed
    }
    func save(service: String, account: String, label: String, bytes: Data) throws {
        lock.lock(); items[account] = bytes; lock.unlock()
    }
}

private let workspaceID = "eeeeeeee-0e2e-4000-8000-000000000001"
private let routerEntry = "aaaaaaaa-0007-4000-8000-000000000001"

/// The shared login that names the fixture's `router` entry (user `ops`).
private let sharedLogin = """
    login:
      account: shared
      user: ops
      secret: {provider: keepass, database: lab, entry: \(routerEntry)}
"""

/// A personal login: each person sets up slot `admin` on their computer.
private let personalLogin = """
    login: {account: personal, slot: admin, method: password}
"""

/// A synthetic workspace with one SSH entry to the lab, with `login`.
private func makeWorkspace(port: UInt16, login: String = sharedLogin) throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("leyline-e2e-\(UUID().uuidString)")
    let res = root.appendingPathComponent("spaces/lab/resources")
    try FileManager.default.createDirectory(at: res, withIntermediateDirectories: true)
    try "schema: leyline/v0\nkind: workspace\nid: \(workspaceID)\nname: Logins end to end\n"
        .write(to: root.appendingPathComponent("leyline.yml"), atomically: true, encoding: .utf8)
    try "schema: leyline/v0\nkind: space\nid: eeeeeeee-0e2e-4000-8000-000000000010\nname: Lab\n"
        .write(to: root.appendingPathComponent("spaces/lab/space.yml"), atomically: true, encoding: .utf8)
    try """
    schema: leyline/v0
    kind: resource
    id: eeeeeeee-0e2e-4000-8000-000000000101
    name: lab-sshd
    type: device
    address: 127.0.0.1
    access:
      - id: ssh
        protocol: ssh
        port: \(port)
    \(login)

    """.write(to: res.appendingPathComponent("lab-sshd.yml"), atomically: true, encoding: .utf8)
    return root
}

private func localState(location: String, mode: String, kdbx: URL) throws -> Data {
    let state: [String: Any] = [
        "format": "leyline.local/1",
        "workspace": ["id": workspaceID, "location": location, "mode": mode],
        "kdbx": ["lab": ["path": kdbx.path]],
    ]
    return try JSONSerialization.data(withJSONObject: state, options: [.sortedKeys])
}

/// The server's host key, as the SSH tab reads it.
private func scanHostKey(port: UInt16) throws -> SSHPublicKey {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: SSHCommand.keyscan)
    p.arguments = try SSHCommand.keyscanArguments(host: "127.0.0.1", port: port, types: ["ed25519"])
    let out = Pipe()
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    try p.run()
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return try #require(SSHPublicKey.parseKeyscan(String(decoding: data, as: UTF8.self)).first)
}

/// One run of OpenSSH as the SSH tab starts it, with the handed password's
/// socket. Returns its outcome from its own log.
private func runSSH(port: UInt16, user: String, key: SSHPublicKey, askpass: SSHAskpass?) throws -> SSHOutcome? {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ley-e2e-\(UUID().uuidString.prefix(8))")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                            attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: folder) }
    let alias = "leyline-e2e0test"
    let known = folder.appendingPathComponent("known_hosts")
    try (KnownHostsStore.line(alias: alias, key: key) + "\n").write(to: known, atomically: true, encoding: .utf8)
    let log = folder.appendingPathComponent("ssh.log")
    let input = SSHCommandInput(host: "127.0.0.1", port: port, user: user, method: .password, hostKeyAlias: alias,
                                hostKeyAlgorithms: key.hostKeyAlgorithms, knownHostsFile: known.path, logFile: log.path,
                                home: folder.path)
    let p = Process()
    p.executableURL = URL(fileURLWithPath: SSHCommand.program)
    // No terminal here: the remote shell ends at once on empty input.
    p.arguments = try SSHCommand.arguments(input).filter { $0 != "-t" } + ["true"]
    p.environment = SSHCommand.environment(home: folder.path, language: "en_US.UTF-8", askpass: askpass)
    p.standardInput = FileHandle.nullDevice
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    try p.run()
    p.waitUntilExit()
    let text = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
    return SSHOutcome.read(log: text, exitCode: p.terminationStatus)
}

@Suite(.serialized) struct LoginsEndToEndTests {
    @Test(.enabled(if: Lab.current != nil, "needs scripts/logins-e2e.sh"))
    func aVaultPasswordLogsInOnceAndARejectionStops() throws {
        let lab = try #require(Lab.current)
        let root = try makeWorkspace(port: lab.port)
        defer { try? FileManager.default.removeItem(at: root) }
        let workspace = try openWorkspace(path: root.path, limits: defaultLimits())
        let mode = FileManager.default.fileExists(atPath: root.appendingPathComponent(".git").path) ? "git" : "folder"
        let store = SeedStore(seed: try localState(location: root.path, mode: mode, kdbx: lab.fixtures))
        let paths = HelperPaths(vaultHelper: lab.helpers.appendingPathComponent("leyline-vault-helper").path,
                                bwProgram: nil, bwData: root.appendingPathComponent("bw").path)
        let logins = try openLogins(workspace: workspace, location: root.path, keychain: store, paths: paths,
                                    autoLockMinutes: 15)
        let askpassHelper = lab.helpers.appendingPathComponent("leyline-askpass").path
        let file = "spaces/lab/resources/lab-sshd.yml"
        let check = TargetCheck(address: "127.0.0.1", port: lab.port, agentKeys: [])
        let hostKey = try scanHostKey(port: lab.port)
        let before = lab.attempts().count

        // 1. The vault is locked: unlocking reads nothing of the entry.
        // Then no password before a confirmed host key: nothing is read.
        #expect(logins.connect(resourceFile: file, access: "ssh", connection: 1, target: check) == .unlock(vault: "kdbx:lab"))
        try logins.unlockKdbx(alias: "lab", password: LoginRules.bytes("leyline-fixture-not-a-secret"))
        #expect(logins.connect(resourceFile: file, access: "ssh", connection: 1, target: check)
            == .refused(reason: "host-key-not-confirmed"))
        #expect(lab.attempts(settled: before).count == before)

        // 2. The host key confirmed for this connection: confirm the
        // binding with one click, then one attempt.
        logins.hostKeyConfirmed(connection: 1, address: "127.0.0.1", port: lab.port, fingerprint: hostKey.fingerprint)
        guard case let .confirm(token, summary) = logins.connect(resourceFile: file, access: "ssh", connection: 1, target: check)
        else { Issue.record("expected a confirmation"); return }
        #expect(summary.account.text == "ops" && summary.method == "password")
        try logins.confirmBinding(token: token)
        guard case let .ready(ready, attempt) = logins.connect(resourceFile: file, access: "ssh", connection: 1, target: check)
        else { Issue.record("expected a ready attempt"); return }
        #expect(attempt.user == "ops" && attempt.deliversPassword && !attempt.typed)
        let socket = try logins.handPassword(token: ready)
        let ok = try runSSH(port: lab.port, user: attempt.user, key: hostKey,
                            askpass: SSHAskpass(helper: askpassHelper, socket: socket))
        #expect(ok == .authenticated)
        let accepted = try logins.finishAttempt(token: ready, result: LoginRules.result(ok ?? .other(code: nil)))
        #expect(!accepted.stopped && !accepted.nothingSent)
        logins.disconnect(connection: 1)
        let first = Array(lab.attempts(settled: before + 1).dropFirst(before))
        #expect(first.count == 1 && first[0].contains("Accepted password for ops"), "\(first)")

        // 3. The server's password changes: the same bound login is tried
        // once, rejected, and the entry stops.
        _ = lab.docker(["exec", "-i", lab.container, "chpasswd"], input: "ops:Synthetic-changed-\(UUID().uuidString)\n")
        let mark = lab.attempts().count
        logins.hostKeyConfirmed(connection: 2, address: "127.0.0.1", port: lab.port, fingerprint: hostKey.fingerprint)
        guard case let .ready(again, _) = logins.connect(resourceFile: file, access: "ssh", connection: 2, target: check)
        else { Issue.record("expected a ready attempt"); return }
        let socket2 = try logins.handPassword(token: again)
        let rejected = try runSSH(port: lab.port, user: "ops", key: hostKey,
                                  askpass: SSHAskpass(helper: askpassHelper, socket: socket2))
        #expect(rejected == .rejected)
        let record = try logins.finishAttempt(token: again, result: LoginRules.result(rejected ?? .other(code: nil)))
        #expect(record.stopped)
        logins.disconnect(connection: 2)
        let second = Array(lab.attempts(settled: mark + 1).dropFirst(mark))
        #expect(second.count == 1 && second[0].contains("Failed password for ops"),
                "\(second)")
        // Nothing tries it again by itself: a person's connect opens the picker.
        logins.hostKeyConfirmed(connection: 3, address: "127.0.0.1", port: lab.port, fingerprint: hostKey.fingerprint)
        #expect(logins.connect(resourceFile: file, access: "ssh", connection: 3, target: check)
            == .picker(reason: "stopped", prefillUser: nil, slot: nil))
        #expect(lab.attempts(settled: mark + 1).count == mark + 1)

        // 4. A changed host key: the tab stops before any login, and
        // OpenSSH itself refuses a key that is not the confirmed one.
        let other = SSHPublicKey(type: "ssh-ed25519", base64: hostKeyWithOtherBytes(hostKey))!
        #expect(HostKeyDecision.decide(confirmed: other, offered: [hostKey], expected: [], addressChanged: false)
            == .changed(confirmed: other, offered: hostKey))
        guard case let .ready(third, _) = logins.tryAgain(resourceFile: file, access: "ssh", connection: 3, target: check)
        else { Issue.record("expected a ready attempt"); return }
        let socket3 = try logins.handPassword(token: third)
        let refused = try runSSH(port: lab.port, user: "ops", key: other,
                                 askpass: SSHAskpass(helper: askpassHelper, socket: socket3))
        #expect(refused == .hostKeyRefused)
        let none = try logins.finishAttempt(token: third, result: LoginRules.result(refused ?? .other(code: nil)))
        #expect(none.nothingSent, "OpenSSH never asked, so no password left Leyline")
        #expect(lab.attempts(settled: mark + 1).count == mark + 1, "no attempt reached the server")
        logins.lockAll(event: .person)
    }
}

extension LoginsEndToEndTests {
    /// The Settings window's path, without the app: nothing is mapped on
    /// this computer, so the login asks for the vault to be set up; a
    /// mapping written through `set_vault_mapping` (as the Vaults pane
    /// saves it) is saved in the keychain at once, and the vault password
    /// then logs in with exactly one attempt.
    @Test(.enabled(if: Lab.current != nil, "needs scripts/logins-e2e.sh"))
    func aMappingFromTheSettingsLogsIn() throws {
        let lab = try #require(Lab.current)
        // The first test may have changed the server's password.
        _ = lab.docker(["exec", "-i", lab.container, "chpasswd"], input: "ops:fake-password-router\n")
        let root = try makeWorkspace(port: lab.port)
        defer { try? FileManager.default.removeItem(at: root) }
        let workspace = try openWorkspace(path: root.path, limits: defaultLimits())
        let store = SeedStore(seed: nil)
        let paths = HelperPaths(vaultHelper: lab.helpers.appendingPathComponent("leyline-vault-helper").path,
                                bwProgram: nil, bwData: root.appendingPathComponent("bw").path)
        let logins = try openLogins(workspace: workspace, location: root.path, keychain: store, paths: paths,
                                    autoLockMinutes: 15)
        let file = "spaces/lab/resources/lab-sshd.yml"
        let check = TargetCheck(address: "127.0.0.1", port: lab.port, agentKeys: [])
        let hostKey = try scanHostKey(port: lab.port)
        let before = lab.attempts().count

        // 1. Nothing is mapped: the settings list the workspace's alias, and
        // the login asks for it to be set up, with nothing read or sent.
        let rows = logins.vaultSettings()
        #expect(rows.map(\.vault) == ["kdbx:lab"])
        #expect(rows.first?.namedByWorkspace == true && rows.first?.mapping == nil)
        logins.hostKeyConfirmed(connection: 1, address: "127.0.0.1", port: lab.port, fingerprint: hostKey.fingerprint)
        let unmapped = logins.connect(resourceFile: file, access: "ssh", connection: 1, target: check)
        guard case .picker(reason: "vault-not-mapped", _, _) = unmapped else {
            Issue.record("expected the picker for a vault that is not set up, got \(unmapped)")
            return
        }
        #expect(throws: UnlockFailure.NotMapped) {
            try logins.unlockKdbx(alias: "lab", password: LoginRules.bytes("leyline-fixture-not-a-secret"))
        }

        // 2. The Vaults pane saves the fixture's path: checked by the core,
        // saved in the keychain at once, as chosen.
        let mapping = VaultSettingsRules.kdbx(path: lab.fixtures.path, keyFile: "")
        #expect(VaultSettingsRules.problem(mapping) == nil)
        let saved = try logins.setVaultMapping(vault: "kdbx:lab", mapping: mapping)
        #expect(saved.changed && saved.droppedBindings == 0)
        #expect(store.all.contains { String(decoding: $0, as: UTF8.self).contains(lab.fixtures.path) })
        #expect(logins.vaultSettings().first?.mapping == mapping)

        // 3. Unlock, confirm once, and one attempt that logs in.
        #expect(logins.connect(resourceFile: file, access: "ssh", connection: 1, target: check) == .unlock(vault: "kdbx:lab"))
        try logins.unlockKdbx(alias: "lab", password: LoginRules.bytes("leyline-fixture-not-a-secret"))
        guard case let .confirm(token, _) = logins.connect(resourceFile: file, access: "ssh", connection: 1, target: check)
        else { Issue.record("expected a confirmation"); return }
        try logins.confirmBinding(token: token)
        guard case let .ready(ready, attempt) = logins.connect(resourceFile: file, access: "ssh", connection: 1, target: check)
        else { Issue.record("expected a ready attempt"); return }
        let socket = try logins.handPassword(token: ready)
        let ok = try runSSH(port: lab.port, user: attempt.user, key: hostKey,
                            askpass: SSHAskpass(helper: lab.helpers.appendingPathComponent("leyline-askpass").path, socket: socket))
        #expect(ok == .authenticated)
        _ = try logins.finishAttempt(token: ready, result: LoginRules.result(ok ?? .other(code: nil)))
        logins.disconnect(connection: 1)
        let tried = Array(lab.attempts(settled: before + 1).dropFirst(before))
        #expect(tried.count == 1 && tried[0].contains("Accepted password for ops"), "\(tried)")

        // 4. Moving the vault in the settings locks it and asks again before
        // anything is read: the binding of the old place is gone.
        let moved = try logins.setVaultMapping(vault: "kdbx:lab", mapping: .kdbx(path: lab.fixtures.path, keyFile: "/synthetic/none.keyx"))
        #expect(moved.changed && moved.droppedBindings == 1)
        #expect(logins.vaultStatuses().allSatisfy { !$0.unlocked })
        logins.hostKeyConfirmed(connection: 2, address: "127.0.0.1", port: lab.port, fingerprint: hostKey.fingerprint)
        #expect(logins.connect(resourceFile: file, access: "ssh", connection: 2, target: check) == .unlock(vault: "kdbx:lab"))
        #expect(lab.attempts(settled: before + 1).count == before + 1, "nothing more reached the server")
        logins.lockAll(event: .person)
    }
}

extension LoginsEndToEndTests {
    /// A personal login slot, written through the FFI calls of the Settings
    /// window's Logins pane: until it is set up the picker names the slot
    /// and nothing is sent; set up with the fixture's `router` entry, it is
    /// saved in the keychain at once and logs in with exactly one attempt;
    /// changing it drops the binding, so the next use asks again.
    @Test(.enabled(if: Lab.current != nil, "needs scripts/logins-e2e.sh"))
    func aPersonalSlotFromTheSettingsLogsIn() throws {
        let lab = try #require(Lab.current)
        _ = lab.docker(["exec", "-i", lab.container, "chpasswd"], input: "ops:fake-password-router\n")
        let root = try makeWorkspace(port: lab.port, login: personalLogin)
        defer { try? FileManager.default.removeItem(at: root) }
        let workspace = try openWorkspace(path: root.path, limits: defaultLimits())
        let mode = FileManager.default.fileExists(atPath: root.appendingPathComponent(".git").path) ? "git" : "folder"
        // The vault is mapped; the slot is not.
        let store = SeedStore(seed: try localState(location: root.path, mode: mode, kdbx: lab.fixtures))
        let paths = HelperPaths(vaultHelper: lab.helpers.appendingPathComponent("leyline-vault-helper").path,
                                bwProgram: nil, bwData: root.appendingPathComponent("bw").path)
        let logins = try openLogins(workspace: workspace, location: root.path, keychain: store, paths: paths,
                                    autoLockMinutes: 15)
        let file = "spaces/lab/resources/lab-sshd.yml"
        let check = TargetCheck(address: "127.0.0.1", port: lab.port, agentKeys: [])
        let hostKey = try scanHostKey(port: lab.port)
        let before = lab.attempts().count

        // 1. Not set up: listed, and the picker names the slot.
        let rows = logins.loginSlots()
        #expect(rows.map(\.name) == ["admin"] && rows.first?.status == .notSetUp)
        #expect(rows.first?.sharedMethods == [.password])
        logins.hostKeyConfirmed(connection: 1, address: "127.0.0.1", port: lab.port, fingerprint: hostKey.fingerprint)
        #expect(logins.connect(resourceFile: file, access: "ssh", connection: 1, target: check)
            == .picker(reason: "slot-not-mapped", prefillUser: nil, slot: "admin"))

        // 2. The Logins pane saves it: user ops and the fixture's entry.
        let login = SlotSettingsRules.login(
            user: "ops", entry: .vaultEntry(vault: "kdbx:lab", id: routerEntry, field: "Password"),
            keyFingerprint: nil, preferred: .password)
        #expect(SlotSettingsRules.problem(name: "admin", login: login) == nil)
        let saved = try logins.setLoginSlot(name: "admin", login: login)
        #expect(saved.changed && saved.droppedBindings == 0)
        #expect(store.all.contains { String(decoding: $0, as: UTF8.self).contains(routerEntry) })
        #expect(!store.all.contains { String(decoding: $0, as: UTF8.self).contains("fake-password-router") })
        #expect(logins.loginSlots().first?.status == .setUp)

        // 3. Unlock, confirm once, and one attempt that logs in.
        #expect(logins.connect(resourceFile: file, access: "ssh", connection: 1, target: check) == .unlock(vault: "kdbx:lab"))
        try logins.unlockKdbx(alias: "lab", password: LoginRules.bytes("leyline-fixture-not-a-secret"))
        guard case let .confirm(token, summary) = logins.connect(resourceFile: file, access: "ssh", connection: 1, target: check)
        else { Issue.record("expected a confirmation"); return }
        #expect(summary.account.text == "ops" && summary.method == "password")
        try logins.confirmBinding(token: token)
        guard case let .ready(ready, attempt) = logins.connect(resourceFile: file, access: "ssh", connection: 1, target: check)
        else { Issue.record("expected a ready attempt"); return }
        #expect(attempt.user == "ops" && attempt.deliversPassword)
        let socket = try logins.handPassword(token: ready)
        let ok = try runSSH(port: lab.port, user: attempt.user, key: hostKey,
                            askpass: SSHAskpass(helper: lab.helpers.appendingPathComponent("leyline-askpass").path, socket: socket))
        #expect(ok == .authenticated)
        _ = try logins.finishAttempt(token: ready, result: LoginRules.result(ok ?? .other(code: nil)))
        logins.disconnect(connection: 1)
        let tried = Array(lab.attempts(settled: before + 1).dropFirst(before))
        #expect(tried.count == 1 && tried[0].contains("Accepted password for ops"), "\(tried)")

        // 4. Another user name: the binding goes, and the next use asks
        // again before anything is read or sent.
        let changed = try logins.setLoginSlot(name: "admin", login: SlotLoginValue(
            user: "ops2", methods: login.methods, preferred: .password))
        #expect(changed.changed && changed.droppedBindings == 1)
        logins.hostKeyConfirmed(connection: 2, address: "127.0.0.1", port: lab.port, fingerprint: hostKey.fingerprint)
        guard case .confirm = logins.connect(resourceFile: file, access: "ssh", connection: 2, target: check)
        else { Issue.record("expected a confirmation again"); return }
        #expect(lab.attempts(settled: before + 1).count == before + 1, "nothing more reached the server")
        logins.lockAll(event: .person)
    }
}

/// The same key type with other bytes: a key that is not the server's.
private func hostKeyWithOtherBytes(_ key: SSHPublicKey) -> String {
    var blob = Data()
    func put(_ d: Data) {
        var len = UInt32(d.count).bigEndian
        blob.append(Data(bytes: &len, count: 4))
        blob.append(d)
    }
    put(Data(key.type.utf8))
    put(Data(repeating: 0x5a, count: 32))
    return blob.base64EncodedString()
}
