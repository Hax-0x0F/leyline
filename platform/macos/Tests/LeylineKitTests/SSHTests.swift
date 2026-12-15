import Foundation
import Testing
@testable import LeylineKit

/// A synthetic ed25519 public key blob: the type string and 32 bytes.
private func key(_ seed: UInt8, type: String = "ssh-ed25519") -> SSHPublicKey {
    var blob = Data()
    func put(_ d: Data) {
        var len = UInt32(d.count).bigEndian
        blob.append(Data(bytes: &len, count: 4))
        blob.append(d)
    }
    put(Data(type.utf8))
    put(Data(repeating: seed, count: 32))
    return SSHPublicKey(type: type, base64: blob.base64EncodedString())!
}

private func input(_ method: SSHLoginMethod = .password) -> SSHCommandInput {
    SSHCommandInput(host: "192.0.2.10", port: 2222, user: "ops", method: method,
                    hostKeyAlgorithms: ["ssh-ed25519"], knownHostsFile: "/tmp/x/known_hosts", logFile: "/tmp/x/ssh.log",
                    home: "/tmp/x")
}

@Suite struct SSHCommandTests {
    @Test func passwordOptionsMakeOneAttempt() throws {
        let args = try SSHCommand.arguments(input())
        let joined = args.joined(separator: " ")
        for option in ["-F /dev/null", "StrictHostKeyChecking=yes", "UserKnownHostsFile=/tmp/x/known_hosts",
                       "GlobalKnownHostsFile=/dev/null", "HostKeyAlgorithms=ssh-ed25519",
                       "NumberOfPasswordPrompts=1", "PreferredAuthentications=password", "PubkeyAuthentication=no",
                       "IdentityAgent=none", "IdentityFile=none", "KbdInteractiveAuthentication=no",
                       "GSSAPIAuthentication=no", "ForwardAgent=no", "ControlPath=none", "ProxyCommand=none",
                       "EscapeChar=none", "LogLevel=VERBOSE", "LogVerbose=kex.c:choose_kex():*"] {
            #expect(joined.contains(option), "missing \(option)")
        }
        #expect(!joined.contains("BatchMode=yes"))
        // No HostKeyAlias: OpenSSH names it in the password prompt
        // (`ops@<alias>'s password:`). The per-connection known_hosts names
        // the host instead (`knownHostsLine`).
        #expect(!joined.contains("HostKeyAlias"))
        for option in ["CheckHostIP=no", "UpdateHostKeys=no", "CanonicalizeHostname=no"] {
            #expect(joined.contains(option), "missing \(option)")
        }
        // The destination comes last, after `--`, so it is never an option.
        #expect(Array(args.suffix(5)) == ["-l", "ops", "-t", "--", "192.0.2.10"])
        #expect(args.contains("2222"))
    }

    /// Keyboard-interactive (issue #94): only that method, only through
    /// the askpass helper's one answer, and the line that counts its
    /// questions in the log.
    @Test func keyboardInteractiveOptionsOfferOnlyThatMethod() throws {
        let joined = try SSHCommand.arguments(input(.keyboardInteractive)).joined(separator: " ")
        for option in ["PreferredAuthentications=keyboard-interactive", "KbdInteractiveAuthentication=yes",
                       "PasswordAuthentication=no", "PubkeyAuthentication=no", "IdentityAgent=none",
                       "NumberOfPasswordPrompts=1", "sshconnect2.c:input_userauth_info_req():*"] {
            #expect(joined.contains(option), "missing \(option)")
        }
        #expect(!joined.contains("KbdInteractiveAuthentication=no"))
        #expect(!joined.contains("PreferredAuthentications=password"))
        // The password method never offers keyboard-interactive as well.
        let password = try SSHCommand.arguments(input()).joined(separator: " ")
        #expect(password.contains("KbdInteractiveAuthentication=no"))
        #expect(!password.contains("KbdInteractiveAuthentication=yes"))
    }

    @Test func keyOptionsOfferOnlyThatKey() throws {
        let args = try SSHCommand.arguments(input(.agentKey(publicKeyFile: "/tmp/x/key.pub", agentSocket: "/tmp/agent.sock")))
        let joined = args.joined(separator: " ")
        for option in ["PreferredAuthentications=publickey", "PasswordAuthentication=no", "BatchMode=yes",
                       "IdentityAgent=/tmp/agent.sock", "IdentitiesOnly=yes", "IdentityFile=/tmp/x/key.pub"] {
            #expect(joined.contains(option), "missing \(option)")
        }
        #expect(!joined.contains("IdentityAgent=none"))
    }

    /// S4: an agent socket that OpenSSH cannot be given safely is known
    /// before the login form offers its keys.
    @Test func agentSocketWithASpaceIsNotUsable() {
        #expect(SSHCommand.agentSocketIsUsable("/tmp/agent.sock"))
        #expect(!SSHCommand.agentSocketIsUsable("/var/x/Library/Group Containers/T.agent/agent.sock"))
        #expect(!SSHCommand.agentSocketIsUsable("~/agent.sock"))
        #expect(!SSHCommand.agentSocketIsUsable("relative.sock"))
    }

    @Test func unsafeValuesAreRefused() {
        var i = input()
        i.host = "-oProxyCommand=x"
        #expect(throws: SSHCommand.Refusal.host) { try SSHCommand.arguments(i) }
        i = input()
        i.user = "-l"
        #expect(throws: SSHCommand.Refusal.user) { try SSHCommand.arguments(i) }
        i.user = "a b"
        #expect(throws: SSHCommand.Refusal.user) { try SSHCommand.arguments(i) }
        i.user = "%u"
        #expect(throws: SSHCommand.Refusal.user) { try SSHCommand.arguments(i) }
        i = input()
        i.knownHostsFile = "/var/x/Application Support/known_hosts"
        #expect(throws: SSHCommand.Refusal.path(i.knownHostsFile)) { try SSHCommand.arguments(i) }
        i = input()
        i.logFile = "/tmp/%d.log"
        #expect(throws: SSHCommand.Refusal.path(i.logFile)) { try SSHCommand.arguments(i) }
        i = input()
        i.hostKeyAlgorithms = ["ssh-ed25519,ssh-rsa x"]
        #expect(throws: SSHCommand.Refusal.algorithms) { try SSHCommand.arguments(i) }
    }

    /// The per-connection known_hosts names the host as OpenSSH looks it
    /// up: lowercased, and `[host]:port` when the port is not 22. Any other
    /// name finds no key, and `StrictHostKeyChecking=yes` refuses.
    @Test func knownHostsLineNamesTheHostAsOpenSSHLooksItUp() throws {
        let k = key(3)
        let tail = " ssh-ed25519 \(k.base64)"
        #expect(try SSHCommand.knownHostsLine(host: "192.0.2.10", port: nil, key: k) == "192.0.2.10" + tail)
        #expect(try SSHCommand.knownHostsLine(host: "192.0.2.10", port: 22, key: k) == "192.0.2.10" + tail)
        #expect(try SSHCommand.knownHostsLine(host: "192.0.2.10", port: 2222, key: k) == "[192.0.2.10]:2222" + tail)
        #expect(try SSHCommand.knownHostsLine(host: "Router.Example.COM", port: nil, key: k) == "router.example.com" + tail)
        #expect(try SSHCommand.knownHostsLine(host: "2001:DB8::1", port: nil, key: k) == "2001:db8::1" + tail)
        #expect(try SSHCommand.knownHostsLine(host: "2001:db8::1", port: 2222, key: k) == "[2001:db8::1]:2222" + tail)
        #expect(throws: SSHCommand.Refusal.host) { try SSHCommand.knownHostsLine(host: "-x", port: nil, key: k) }
        #expect(throws: SSHCommand.Refusal.host) { try SSHCommand.knownHostsLine(host: "a,b", port: nil, key: k) }
    }

    @Test func environmentIsBuiltFromNothing() {
        let env = SSHCommand.environment(home: "/tmp/x", language: "en_US.UTF-8")
        #expect(env["SSH_AUTH_SOCK"] == nil)
        #expect(env["SSH_ASKPASS"] == nil)
        #expect(env["DISPLAY"] == nil)
        #expect(env["SSH_ASKPASS_REQUIRE"] == "never")
        #expect(env["HOME"] == "/tmp/x")
        #expect(SSHCommand.environment(home: "/tmp/x", language: "x; rm").keys.contains("LANG") == false)
    }

    @Test func keyscanArguments() throws {
        #expect(try SSHCommand.keyscanArguments(host: "192.0.2.10", port: nil, types: ["ed25519"]) == ["-T", "10", "-t", "ed25519", "--", "192.0.2.10"])
        #expect(throws: SSHCommand.Refusal.host) { try SSHCommand.keyscanArguments(host: "-x", port: 22, types: ["rsa"]) }
    }
}

@Suite struct HostKeyTests {
    @Test func fingerprintMatchesOpenSSH() throws {
        // A synthetic key made now with the system's ssh-keygen; its
        // fingerprint must be the one `ssh-keygen -lf` prints.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("leyline-fp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        for type in ["ed25519", "ecdsa", "rsa"] {
            let file = dir.appendingPathComponent(type)
            func run(_ args: [String]) throws -> String {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keygen")
                p.arguments = args
                let out = Pipe()
                p.standardOutput = out
                p.standardError = FileHandle.nullDevice
                try p.run()
                let data = out.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                return String(decoding: data, as: UTF8.self)
            }
            _ = try run(["-q", "-t", type, "-N", "", "-C", "synthetic", "-f", file.path])
            let expected = try run(["-lf", file.path + ".pub"]).split(separator: " ")[1]
            let k = try #require(SSHPublicKey.parse(publicKeyLine: try String(contentsOf: file.appendingPathExtension("pub"), encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines)))
            #expect(k.fingerprint == String(expected))
            #expect(k.comment == "synthetic")
        }
    }

    @Test func blobTypeMustMatch() {
        let ed = key(1)
        #expect(SSHPublicKey(type: "ssh-rsa", base64: ed.base64) == nil)
        #expect(SSHPublicKey(type: "ssh-dss", base64: ed.base64) == nil)
        #expect(SSHPublicKey(type: "ssh-ed25519", base64: "not base64") == nil)
    }

    @Test func keyscanOutputIsSortedBestFirst() {
        let rsa = key(2, type: "ssh-rsa")
        let ed = key(3)
        let out = "# 192.0.2.10:22 SSH-2.0-OpenSSH\n[192.0.2.10]:2222 \(rsa.type) \(rsa.base64)\n[192.0.2.10]:2222 \(ed.type) \(ed.base64)\nbroken line\n"
        #expect(SSHPublicKey.parseKeyscan(out) == [ed, rsa])
        #expect(rsa.hostKeyAlgorithms == ["rsa-sha2-512", "rsa-sha2-256"])
        #expect(ed.hostKeyAlgorithms == ["ssh-ed25519"])
    }

    @Test func agentList() {
        let a = key(4), b = key(5)
        let out = "\(a.publicKeyLine) alice@example.com\n\(b.publicKeyLine)\n\(a.publicKeyLine) again\n"
        let keys = SSHPublicKey.parseAgentList(out)
        #expect(keys.map(\.base64) == [a.base64, b.base64])
        #expect(keys[0].comment == "alice@example.com")
    }

    @Test func decisions() {
        let a = key(6), b = key(7)
        #expect(HostKeyDecision.decide(confirmed: nil, offered: [], expected: []) == .unreachable)
        #expect(HostKeyDecision.decide(confirmed: nil, offered: [a], expected: []) == .firstUse(a, matchesExpected: nil, addressChanged: false))
        #expect(HostKeyDecision.decide(confirmed: nil, offered: [a, b], expected: [b.fingerprint]) == .firstUse(b, matchesExpected: true, addressChanged: false))
        #expect(HostKeyDecision.decide(confirmed: nil, offered: [a], expected: [b.fingerprint]) == .notExpected(a, expected: [b.fingerprint], confirmedBefore: false))
        #expect(HostKeyDecision.decide(confirmed: a, offered: [b, a], expected: []) == .known(a))
        #expect(HostKeyDecision.decide(confirmed: a, offered: [b, a], expected: [a.fingerprint]) == .known(a))
        // A confirmed key always wins over shared data: an expected value never grants trust.
        #expect(HostKeyDecision.decide(confirmed: a, offered: [b], expected: [b.fingerprint]) == .changed(confirmed: a, offered: b))
    }

    /// B1: no answer (device off, no VPN, keyscan timeout) is not a changed key.
    @Test func noAnswerAfterConfirmationIsNotAChange() {
        let a = key(6)
        #expect(HostKeyDecision.decide(confirmed: a, offered: [], expected: []) == .unreachable)
        #expect(HostKeyDecision.decide(confirmed: a, offered: [], expected: [a.fingerprint]) == .unreachable)
    }

    /// A changed key names the offered key of the confirmed type, if any.
    @Test func changedNamesTheKeyOfTheSameType() {
        let a = key(6), b = key(7), rsa = key(8, type: "ssh-rsa")
        #expect(HostKeyDecision.decide(confirmed: a, offered: [rsa], expected: []) == .changed(confirmed: a, offered: rsa))
        #expect(HostKeyDecision.decide(confirmed: rsa, offered: [a, key(9, type: "ssh-rsa")], expected: [])
            == .changed(confirmed: rsa, offered: key(9, type: "ssh-rsa")))
        #expect(HostKeyDecision.decide(confirmed: a, offered: [rsa, b], expected: []) == .changed(confirmed: a, offered: b))
    }

    /// B2: expected fingerprints are checked on every connection, also
    /// after a person confirmed a key.
    @Test func expectedValuesAreCheckedAfterConfirmation() {
        let a = key(6), b = key(7)
        #expect(HostKeyDecision.decide(confirmed: a, offered: [a], expected: [b.fingerprint])
            == .notExpected(a, expected: [b.fingerprint], confirmedBefore: true))
        #expect(HostKeyDecision.decide(confirmed: a, offered: [a, b], expected: [b.fingerprint])
            == .notExpected(a, expected: [b.fingerprint], confirmedBefore: true))
        #expect(HostKeyDecision.decide(confirmed: a, offered: [a], expected: [b.fingerprint, a.fingerprint]) == .known(a))
    }

    /// S3: a host or port changed in shared data is asked as a change.
    @Test func changedAddressIsNotAFirstConnection() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("leyline-kh-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = KnownHostsStore(file: dir.appendingPathComponent("ssh/known_hosts"))
        let entry = HostKeyAlias.entry(workspace: "w", resource: "r", access: "ssh")
        let old = HostKeyAlias.make(workspace: "w", resource: "r", access: "ssh", host: "192.0.2.1", port: 22)
        let new = HostKeyAlias.make(workspace: "w", resource: "r", access: "ssh", host: "198.51.100.7", port: 22)
        let other = HostKeyAlias.entry(workspace: "w", resource: "r2", access: "ssh")
        #expect(!store.hasKey(forEntry: entry, otherThan: new))
        try store.confirm(key(11), for: old, entry: entry)
        #expect(store.hasKey(forEntry: entry, otherThan: new))
        #expect(!store.hasKey(forEntry: entry, otherThan: old))
        #expect(!store.hasKey(forEntry: other, otherThan: new))
        let changed = store.hasKey(forEntry: entry, otherThan: new)
        #expect(HostKeyDecision.decide(confirmed: store.key(for: new), offered: [key(12)], expected: [], addressChanged: changed)
            == .firstUse(key(12), matchesExpected: nil, addressChanged: true))
        // The file holds digests only, and OpenSSH reads the line as before.
        let text = try String(contentsOf: store.file, encoding: .utf8)
        #expect(!text.contains("192.0.2.1"))
        #expect(text.hasPrefix(KnownHostsStore.line(alias: old, key: key(11)) + " entry-"))
    }

    @Test func aliasIsPerAccessAndAddress() {
        let one = HostKeyAlias.make(workspace: "w", resource: "r", access: "ssh", host: "192.0.2.1", port: nil)
        #expect(one == HostKeyAlias.make(workspace: "w", resource: "r", access: "ssh", host: "192.0.2.1", port: 22))
        #expect(one != HostKeyAlias.make(workspace: "w", resource: "r2", access: "ssh", host: "192.0.2.1", port: 22))
        #expect(one != HostKeyAlias.make(workspace: "w", resource: "r", access: "ssh", host: "192.0.2.2", port: 22))
        #expect(one != HostKeyAlias.make(workspace: "w", resource: "r", access: "ssh", host: "192.0.2.1", port: 2222))
        #expect(one.range(of: "^leyline-[0-9a-f]{32}$", options: .regularExpression) != nil)
    }

    @Test func storeKeepsTheFirstKey() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("leyline-kh-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = KnownHostsStore(file: dir.appendingPathComponent("ssh/known_hosts"))
        #expect(store.key(for: "leyline-a") == nil)
        try store.confirm(key(8), for: "leyline-a")
        try store.confirm(key(9), for: "leyline-b")
        // A second confirm never replaces a key.
        try store.confirm(key(10), for: "leyline-a")
        #expect(store.key(for: "leyline-a") == key(8))
        #expect(store.key(for: "leyline-b") == key(9))
        let attrs = try FileManager.default.attributesOfItem(atPath: store.file.path)
        #expect((attrs[.posixPermissions] as? Int) == 0o600)
        let text = try String(contentsOf: store.file, encoding: .utf8)
        #expect(text.split(separator: "\n").count == 2)
    }
}

@Suite struct SSHOutcomeTests {
    /// What `ssh-keyscan` of OpenSSH 10.5p1 wrote on macOS 27.2: a name with
    /// no address is told apart from a device that does not answer.
    @Test func aNameThatDoesNotResolveIsNotASilentDevice() {
        #expect(HostKeyScanFailure.read(errors: "getaddrinfo no-such-host.invalid: nodename nor servname provided, or not known\n")
            == .unresolvedName)
        #expect(HostKeyScanFailure.read(errors: "write (127.0.0.1): Broken pipe\n") == .noAnswer)
        // A timeout writes nothing.
        #expect(HostKeyScanFailure.read(errors: "") == .noAnswer)
        // OpenSSH's own words for the same failure, if it fails there.
        #expect(SSHOutcome.read(log: "ssh: Could not resolve hostname no-such-host.invalid: nodename nor servname provided, or not known", exitCode: 255)
            == .unreachable(SSHOutcome.unresolvedName))
    }

    @Test func outcomes() {
        #expect(SSHOutcome.read(log: "Authenticated to 192.0.2.10 ([192.0.2.10]:22) using \"password\".", exitCode: nil) == .authenticated)
        #expect(SSHOutcome.read(log: "ops@192.0.2.10: Permission denied (password).", exitCode: 255) == .rejected)
        #expect(SSHOutcome.read(log: "Host key verification failed.", exitCode: 255) == .hostKeyRefused)
        #expect(SSHOutcome.read(log: "ssh: connect to host 192.0.2.10 port 22: Connection refused", exitCode: 255) == .unreachable("Connection refused"))
        #expect(SSHOutcome.read(log: "", exitCode: nil) == nil)
        #expect(SSHOutcome.read(log: "", exitCode: 255) == .other(code: 255))
    }

    @Test func memoryLogKeepsNoContent() {
        let log = MemorySessionLog()
        let r = SessionRecord(start: Date(), workspaceID: "w", resourceID: "r", accessID: "ssh", account: "ops",
                              method: .password, keyFingerprint: nil, emergency: false)
        log.started(r)
        log.ended(r.id, at: Date(), result: "ended")
        log.ended(r.id, at: Date.distantFuture, result: "again")
        #expect(log.records.count == 1)
        #expect(log.records[0].result == "ended")
    }

    @Test func aDoubleClickOpensTheLastEntryElseTheFirstThatOpens() {
        #expect(AccessChoice.choose(entries: [], opening: [], lastUsed: nil) == nil)
        #expect(AccessChoice.choose(entries: ["ssh"], opening: ["ssh"], lastUsed: "web") == "ssh")
        #expect(AccessChoice.choose(entries: ["web", "ssh"], opening: ["web", "ssh"], lastUsed: "ssh") == "ssh")
        // An entry that is gone, and the first time: the first entry that opens.
        #expect(AccessChoice.choose(entries: ["winbox", "web", "ssh"], opening: ["web", "ssh"], lastUsed: "gone") == "web")
        #expect(AccessChoice.choose(entries: ["winbox", "web"], opening: ["web"], lastUsed: nil) == "web")
        // Nothing opens: the first, so opening it says why.
        #expect(AccessChoice.choose(entries: ["winbox", "api"], opening: [], lastUsed: nil) == "winbox")
    }
}

@Suite struct PaletteAccessTests {
    @Test func anEntryNamedInTheQueryGoesAboveItsResource() {
        // "pve ssh": the protocol names the entry, even with another id.
        #expect(PaletteRanking.accessScore(resource: 80, id: "shell", label: nil, protocolName: "ssh", query: "pve ssh") == 81)
        // By its id, or a word of its label, ignoring case.
        #expect(PaletteRanking.accessScore(resource: 80, id: "panel", label: nil, protocolName: "web", query: "pve PANEL") == 81)
        #expect(PaletteRanking.accessScore(resource: 80, id: "a1", label: "Management shell", protocolName: "ssh",
                                            query: "pve management") == 81)
    }

    @Test func anEntryNotNamedGoesJustBelowItsResource() {
        #expect(PaletteRanking.accessScore(resource: 80, id: "ssh", label: nil, protocolName: "ssh", query: "pve") == 79)
        // A part of a word does not name an entry.
        #expect(PaletteRanking.accessScore(resource: 80, id: "ssh", label: nil, protocolName: "ssh", query: "pve ss") == 79)
    }
}

/// Reading why a server refused a login (issue #94), from OpenSSH 10.5p1's
/// log lines as they were seen against synthetic servers on 2026-12-14.
@Suite struct SSHRefusalTests {
    let keysOnly = "alice@192.0.2.10: Permission denied (publickey)."
    let keysAndInteractive = """
        sshconnect2.c:userauth():549 (bin=/usr/bin/ssh, pid=19332): alice@192.0.2.10: Permission denied (publickey,keyboard-interactive).
        """
    let passwordRefused = "Permission denied, please try again.\nalice@192.0.2.10: Permission denied (publickey,password)."

    @Test func theServersMethodsAreParsed() {
        #expect(SSHRefusal.serverMethods(log: keysOnly) == ["publickey"])
        #expect(SSHRefusal.serverMethods(log: keysAndInteractive) == ["publickey", "keyboard-interactive"])
        #expect(SSHRefusal.serverMethods(log: passwordRefused) == ["publickey", "password"])
        #expect(SSHRefusal.serverMethods(log: "Connection refused") == nil)
        #expect(SSHRefusal.serverMethods(log: "x: Permission denied ().") == nil)
        #expect(SSHRefusal.serverMethods(log: "x: Permission denied (publickey") == nil)
        // The last line counts.
        #expect(SSHRefusal.serverMethods(log: "a: Permission denied (password).\nb: Permission denied (publickey).")
            == ["publickey"])
    }

    @Test func aKeyOnlyServerIsNotAWrongPassword() {
        #expect(SSHRefusal.read(log: keysOnly, offered: .password, nothingSent: true) == .keysOnly)
        #expect(SSHRefusal.read(log: keysOnly, offered: .password, nothingSent: nil) == .keysOnly)
        #expect(SSHRefusal.read(log: passwordRefused, offered: .password, nothingSent: false) == .refused(.password))
        #expect(SSHRefusal.read(log: "Too many authentication failures", offered: .password, nothingSent: false)
            == .refused(.password))
    }

    @Test func aServerWithoutPasswordButWithKeyboardInteractiveGetsIt() {
        #expect(SSHRefusal.read(log: keysAndInteractive, offered: .password, nothingSent: true) == .keyboardInteractiveOnly)
    }

    @Test func keysAndOtherMethods() {
        let passwordOnly = "alice@192.0.2.10: Permission denied (password,keyboard-interactive)."
        #expect(SSHRefusal.read(log: passwordOnly, offered: .key, nothingSent: nil) == .noKeys)
        #expect(SSHRefusal.read(log: passwordRefused, offered: .key, nothingSent: nil) == .refused(.key))
        let gssapi = "alice@192.0.2.10: Permission denied (gssapi-with-mic,hostbased)."
        #expect(SSHRefusal.read(log: gssapi, offered: .key, nothingSent: nil) == .noMethodInCommon(["gssapi-with-mic", "hostbased"]))
        #expect(SSHRefusal.read(log: gssapi, offered: .password, nothingSent: true) == .noMethodInCommon(["gssapi-with-mic", "hostbased"]))
    }

    @Test func keyboardInteractiveQuestionsAreCounted() {
        let line = { (n: Int) in "debug2: sshconnect2.c:input_userauth_info_req():2134 (bin=/usr/bin/ssh, pid=1): num_prompts \(n)" }
        let entering = "debug2: sshconnect2.c:input_userauth_info_req():2102 (bin=/usr/bin/ssh, pid=1): entering"
        let one = [entering, line(1), keysAndInteractive].joined(separator: "\n")
        let two = [entering, line(1), entering, line(1), keysAndInteractive].joined(separator: "\n")
        let twoInOne = [entering, line(2), keysAndInteractive].joined(separator: "\n")
        #expect(SSHRefusal.questions(log: one) == [1])
        #expect(SSHRefusal.questions(log: [entering, line(1), entering, line(0)].joined(separator: "\n")) == [1])
        // A wrong password: one question, answered.
        #expect(SSHRefusal.read(log: one, offered: .keyboardInteractive, nothingSent: false) == .refused(.keyboardInteractive))
        // A one-time code: the helper did not answer, nothing was sent.
        #expect(SSHRefusal.read(log: one, offered: .keyboardInteractive, nothingSent: true) == .notAPasswordPrompt)
        // A password, then a code; or both at once.
        #expect(SSHRefusal.read(log: two, offered: .keyboardInteractive, nothingSent: false) == .moreThanOneQuestion)
        #expect(SSHRefusal.read(log: twoInOne, offered: .keyboardInteractive, nothingSent: false) == .moreThanOneQuestion)
    }
}
