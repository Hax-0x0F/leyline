import Foundation
import LeylineFFI
import Testing
@testable import LeylineKit

// Issue #94, end to end without the app: a password typed in Leyline goes
// through the core's `Logins`, Leyline's askpass helper and the system's
// OpenSSH with the SSH tab's arguments, to the disposable server of
// `fixtures/sshd-auth`, whose login methods each step switches. The SSH tab's
// order is followed: the `password` method first, and keyboard-interactive
// on a second connection only when the server does not list `password`.
// `scripts/ssh-auth-e2e.sh` starts the server and runs it; without its
// variables the test is skipped. Everything is synthetic.

private let env = ProcessInfo.processInfo.environment

private struct AuthLab {
    let port: UInt16
    let helpers: URL
    let container: String
    let context: String
    let password: String

    static var current: AuthLab? {
        guard let port = env["LEYLINE_AUTH_PORT"].flatMap(UInt16.init), let helpers = env["LEYLINE_AUTH_HELPERS"],
              let container = env["LEYLINE_AUTH_CONTAINER"], let context = env["LEYLINE_AUTH_CONTEXT"],
              let password = env["LEYLINE_AUTH_PASSWORD"] else { return nil }
        return AuthLab(port: port, helpers: URL(fileURLWithPath: helpers), container: container, context: context,
                       password: password)
    }

    @discardableResult
    func docker(_ args: [String]) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["docker", "--context", context] + args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        p.standardInput = FileHandle.nullDevice
        try? p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    /// Switches the server's methods (`leyline-mode`), then waits until it
    /// answers again.
    func mode(_ name: String) throws {
        #expect(docker(["exec", container, "leyline-mode", name]).contains("mode \(name)"))
        for _ in 0..<30 {
            if (try? hostKey()) != nil { return }
            Thread.sleep(forTimeInterval: 0.2)
        }
        Issue.record("the server did not come back after mode \(name)")
    }

    /// Authentication lines in the server's log: the log lags behind, so
    /// it is read after a moment.
    func attempts() -> [String] {
        Thread.sleep(forTimeInterval: 0.8)
        return docker(["logs", container]).split(whereSeparator: \.isNewline).map(String.init)
            .filter { $0.range(of: "(Accepted|Failed) (password|publickey|keyboard-interactive)", options: .regularExpression) != nil }
    }

    func hostKey() throws -> SSHPublicKey {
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

/// One run of OpenSSH as the SSH tab starts it: its outcome, and the log
/// that a refusal is read from.
private func runSSH(port: UInt16, user: String, key: SSHPublicKey, method: SSHLoginMethod,
                    askpass: SSHAskpass) throws -> (SSHOutcome?, String) {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ley-auth-\(UUID().uuidString.prefix(8))")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                            attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: folder) }
    let known = folder.appendingPathComponent("known_hosts")
    try (SSHCommand.knownHostsLine(host: "127.0.0.1", port: port, key: key) + "\n")
        .write(to: known, atomically: true, encoding: .utf8)
    let log = folder.appendingPathComponent("ssh.log")
    let input = SSHCommandInput(host: "127.0.0.1", port: port, user: user, method: method,
                                hostKeyAlgorithms: key.hostKeyAlgorithms, knownHostsFile: known.path, logFile: log.path,
                                home: folder.path)
    let p = Process()
    p.executableURL = URL(fileURLWithPath: SSHCommand.program)
    // No terminal here: the remote command ends at once.
    p.arguments = try SSHCommand.arguments(input).filter { $0 != "-t" } + ["true"]
    p.environment = SSHCommand.environment(home: folder.path, language: "en_US.UTF-8", askpass: askpass)
    p.standardInput = FileHandle.nullDevice
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    try p.run()
    p.waitUntilExit()
    let text = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
    return (SSHOutcome.read(log: text, exitCode: p.terminationStatus), text)
}

@Suite(.serialized) struct SSHAuthEndToEndTests {
    private let file = "spaces/lab/resources/auth.yml"

    private func makeWorkspace(port: UInt16) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("leyline-auth-\(UUID().uuidString)")
        let res = root.appendingPathComponent("spaces/lab/resources")
        try FileManager.default.createDirectory(at: res, withIntermediateDirectories: true)
        try "schema: leyline/v0\nkind: workspace\nid: eeeeeeee-0e2e-4000-8000-000000000094\nname: SSH logins\n"
            .write(to: root.appendingPathComponent("leyline.yml"), atomically: true, encoding: .utf8)
        try "schema: leyline/v0\nkind: space\nid: eeeeeeee-0e2e-4000-8000-000000000940\nname: Lab\n"
            .write(to: root.appendingPathComponent("spaces/lab/space.yml"), atomically: true, encoding: .utf8)
        try """
        schema: leyline/v0
        kind: resource
        id: eeeeeeee-0e2e-4000-8000-000000000941
        name: auth
        type: device
        address: 127.0.0.1
        access:
          - id: ssh
            protocol: ssh
            port: \(port)

        """.write(to: res.appendingPathComponent("auth.yml"), atomically: true, encoding: .utf8)
        return root
    }

    /// What one typed-password login did, as the SSH tab would see it.
    struct Result {
        var outcome: SSHOutcome?
        var refusal: SSHRefusal?
        var runs: Int
        var record: AttemptRecord
        var attempts: [String]
    }

    /// A password typed in Leyline for a new connection, then the SSH tab's
    /// runs: `password`, and keyboard-interactive with the same handed
    /// password if the first run says the server takes it only that way.
    private func logIn(_ lab: AuthLab, _ logins: Logins, connection: UInt64, password: String) throws -> Result? {
        let key = try lab.hostKey()
        let check = TargetCheck(address: "127.0.0.1", port: lab.port, agentKeys: [])
        logins.hostKeyConfirmed(connection: connection, address: "127.0.0.1", port: lab.port, fingerprint: key.fingerprint)
        let step = logins.manualLogin(resourceFile: file, access: "ssh", connection: connection, target: check,
                                      user: "carol", password: LoginRules.bytes(password))
        guard case let .ready(token, attempt) = step, attempt.deliversPassword else {
            Issue.record("expected a ready attempt, got \(step)")
            return nil
        }
        let before = lab.attempts().count
        let askpass = SSHAskpass(helper: lab.helpers.appendingPathComponent("leyline-askpass").path,
                                 socket: try logins.handPassword(token: token))
        var (outcome, log) = try runSSH(port: lab.port, user: "carol", key: key, method: .password, askpass: askpass)
        var offered = SSHRefusal.Offered.password
        var runs = 1
        if outcome == .rejected, SSHRefusal.read(log: log, offered: .password, nothingSent: nil) == .keyboardInteractiveOnly {
            (outcome, log) = try runSSH(port: lab.port, user: "carol", key: key, method: .keyboardInteractive, askpass: askpass)
            offered = .keyboardInteractive
            runs = 2
        }
        let record = try logins.finishAttempt(token: token, result: LoginRules.result(outcome ?? .other(code: nil)))
        logins.disconnect(connection: connection)
        let refusal = outcome == .rejected ? SSHRefusal.read(log: log, offered: offered, nothingSent: record.nothingSent) : nil
        return Result(outcome: outcome, refusal: refusal, runs: runs, record: record,
                      attempts: Array(lab.attempts().dropFirst(before)))
    }

    @Test(.enabled(if: AuthLab.current != nil, "needs scripts/ssh-auth-e2e.sh"))
    func eachServerSaysWhyAPasswordWorksOrNot() throws {
        let lab = try #require(AuthLab.current)
        let root = try makeWorkspace(port: lab.port)
        defer { try? FileManager.default.removeItem(at: root) }
        let workspace = try openWorkspace(path: root.path, limits: defaultLimits())
        let paths = HelperPaths(vaultHelper: root.appendingPathComponent("no-helper").path, bwProgram: nil,
                                bwData: root.appendingPathComponent("bw").path)
        let logins = try openLogins(workspace: workspace, location: root.path, keychain: MemoryStore(), paths: paths,
                                    autoLockMinutes: 15)
        defer { logins.lockAll(event: .person) }

        // 1. A server that accepts only keys: OpenSSH never asks for the
        // password, nothing reaches the server, and the core records nothing.
        try lab.mode("keys")
        let keys = try #require(try logIn(lab, logins, connection: 1, password: lab.password))
        #expect(keys.outcome == .rejected && keys.refusal == .keysOnly && keys.runs == 1)
        #expect(keys.record.nothingSent && !keys.record.stopped)
        #expect(keys.attempts.isEmpty, "\(keys.attempts)")

        // 2. Keyboard-interactive with one password prompt: a first run
        // that sends nothing, then one accepted attempt.
        try lab.mode("kbd")
        let kbd = try #require(try logIn(lab, logins, connection: 2, password: lab.password))
        #expect(kbd.outcome == .authenticated && kbd.runs == 2)
        #expect(!kbd.record.nothingSent)
        #expect(kbd.attempts.count == 1 && kbd.attempts[0].contains("Accepted keyboard-interactive"), "\(kbd.attempts)")

        // 3. A wrong password there: one failed attempt, and the entry stops.
        let wrong = try #require(try logIn(lab, logins, connection: 3, password: "wrong-" + lab.password))
        #expect(wrong.outcome == .rejected && wrong.refusal == .refused(.keyboardInteractive))
        #expect(wrong.record.stopped && !wrong.record.nothingSent)
        #expect(wrong.attempts.count == 1 && wrong.attempts[0].contains("Failed keyboard-interactive"), "\(wrong.attempts)")

        // 4. A one-time code only: the helper does not answer it, so the
        // password never leaves Leyline; the server sees an empty answer.
        try lab.mode("otp")
        let otp = try #require(try logIn(lab, logins, connection: 4, password: lab.password))
        #expect(otp.outcome == .rejected && otp.refusal == .notAPasswordPrompt)
        #expect(otp.record.nothingSent && !otp.record.stopped)
        #expect(!otp.attempts.contains { $0.contains("Accepted") }, "\(otp.attempts)")

        // 5. A password, then a code: the password goes to this server
        // once, the code gets an empty answer, and the refusal says why.
        try lab.mode("password-otp")
        let both = try #require(try logIn(lab, logins, connection: 5, password: lab.password))
        #expect(both.outcome == .rejected && both.refusal == .moreThanOneQuestion)
        #expect(!both.record.nothingSent)
        #expect(both.attempts.count == 1 && both.attempts[0].contains("Failed keyboard-interactive"), "\(both.attempts)")

        // 6. A server that lists `password`: one run, one attempt, never
        // keyboard-interactive.
        try lab.mode("password")
        let password = try #require(try logIn(lab, logins, connection: 6, password: lab.password))
        #expect(password.outcome == .authenticated && password.runs == 1)
        #expect(password.attempts.count == 1 && password.attempts[0].contains("Accepted password"), "\(password.attempts)")
    }
}
