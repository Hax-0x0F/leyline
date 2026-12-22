import Foundation
import Network
import Testing
@testable import LeylineKit

private func input(host: String = "192.0.2.10", port: UInt16? = 2222,
                   _ method: SSHLoginMethod = .password) -> SSHCommandInput {
    SSHCommandInput(host: host, port: port, user: "ops", method: method,
                    hostKeyAlgorithms: ["ssh-ed25519"], knownHostsFile: "/tmp/x/known_hosts", logFile: "/tmp/x/ssh.log",
                    home: "/tmp/x")
}

@Suite struct SFTPCommandTests {
    /// SFTP has exactly the host key and login rules of the SSH tab.
    @Test func sftpSharesTheOptionsOfSSH() throws {
        for method in [SSHLoginMethod.password, .keyboardInteractive,
                       .agentKey(publicKeyFile: "/tmp/x/key.pub", agentSocket: "/tmp/agent.sock")] {
            let ssh = try SSHCommand.arguments(input(method))
            let sftp = try SSHCommand.sftpArguments(input(method))
            let joined = sftp.joined(separator: " ")
            for option in ["StrictHostKeyChecking=yes", "UserKnownHostsFile=/tmp/x/known_hosts",
                           "GlobalKnownHostsFile=/dev/null",
                           "HostKeyAlgorithms=ssh-ed25519", "ProxyCommand=none", "ControlPath=none"] {
                #expect(joined.contains(option), "missing \(option)")
            }
            // Every `-o` value of ssh is also given to sftp.
            let values = { (args: [String]) in Set(zip(args, args.dropFirst()).filter { $0.0 == "-o" }.map(\.1)) }
            #expect(values(ssh).filter { !$0.hasPrefix("LogLevel=") && !$0.hasPrefix("LogVerbose=") }.isSubset(of: values(sftp)))
            // sftp has no log file: a forced debug line would reach the
            // person's terminal.
            #expect(!joined.contains("LogVerbose"))
        }
    }

    @Test func sftpUsesTheSystemSSHAndEndsWithTheDestination() throws {
        let args = try SSHCommand.sftpArguments(input())
        #expect(Array(args.prefix(4)) == ["-F", "/dev/null", "-S", "/usr/bin/ssh"])
        #expect(Array(args.suffix(4)) == ["-o", "User=ops", "--", "192.0.2.10"])
        // `-P` is sftp's port; `-l` would be a bandwidth limit.
        #expect(zip(args, args.dropFirst()).contains { $0 == ("-P", "2222") })
        #expect(!args.contains("-l"))
        #expect(!args.contains("-E"))
        #expect(SSHCommand.sftpProgram == "/usr/bin/sftp")
    }

    @Test func sftpBracketsAnIPv6Address() throws {
        let args = try SSHCommand.sftpArguments(input(host: "2001:db8::1", port: nil))
        #expect(args.last == "[2001:db8::1]")
        #expect(!args.contains("-P"))
    }

    @Test func sftpRefusesWhatSSHRefuses() {
        #expect(throws: SSHCommand.Refusal.self) { try SSHCommand.sftpArguments(input(host: "-oProxyCommand=x")) }
        var bad = input()
        bad = SSHCommandInput(host: bad.host, port: bad.port, user: "-x", method: bad.method,
                              hostKeyAlgorithms: bad.hostKeyAlgorithms, knownHostsFile: bad.knownHostsFile,
                              logFile: bad.logFile, home: bad.home)
        #expect(throws: SSHCommand.Refusal.self) { try SSHCommand.sftpArguments(bad) }
    }

    @Test func sftpOutcomes() {
        #expect(SSHOutcome.readSFTP(output: "Connected to 192.0.2.10.\r\nsftp> ", exitCode: nil) == .authenticated)
        #expect(SSHOutcome.readSFTP(output: "ops@192.0.2.10's password: \r\n", exitCode: nil) == nil)
        let refused = "ssh: connect to host 192.0.2.10 port 2222: Connection refused\r\nConnection closed\r\n"
        if case .unreachable = SSHOutcome.readSFTP(output: refused, exitCode: 255) {} else {
            Issue.record("expected unreachable")
        }
        #expect(SSHOutcome.readSFTP(output: "", exitCode: 1) == .other(code: 1))
        // As the system's sftp shows them at LogLevel=ERROR (checked against
        // OpenSSH in a container, 2026-12-03).
        let changed = "@    WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED!     @\r\nHost key verification failed.\r\nConnection closed\r\n"
        #expect(SSHOutcome.readSFTP(output: changed, exitCode: 255) == .hostKeyRefused)
        #expect(SSHOutcome.readSFTP(output: "alice@127.0.0.1: Permission denied (password).\r\nConnection closed\r\n",
                                    exitCode: 255) == .rejected)
    }
}

@Suite struct VNCLinkTests {
    @Test func linksHoldOnlyHostAndPort() {
        #expect(VNCLink.url(host: "192.0.2.10", port: nil)?.absoluteString == "vnc://192.0.2.10")
        #expect(VNCLink.url(host: "screen.example.com", port: 5901)?.absoluteString == "vnc://screen.example.com:5901")
        #expect(VNCLink.url(host: "2001:db8::1", port: 5900)?.absoluteString == "vnc://[2001:db8::1]:5900")
    }

    @Test func unsafeHostsGiveNoLink() {
        for host in ["user@host", "user:pass@host", "-x", "host/path", "host?x=1", "host#x", "", "a b"] {
            #expect(VNCLink.url(host: host, port: nil) == nil, "\(host)")
        }
    }
}

/// A synthetic Telnet server on this Mac's loopback, for the channel only:
/// it negotiates, shows a prompt, and records what arrives.
private final class TelnetLab: @unchecked Sendable {
    let listener: NWListener
    let queue = DispatchQueue(label: "telnet.lab")
    private let lock = NSLock()
    private var received: [UInt8] = []
    private var connection: NWConnection?

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [self] c in
            connection = c
            c.start(queue: queue)
            // WILL ECHO, DO NAWS, DO TTYPE, then an unknown option (DO 39).
            let hello: [UInt8] = [255, 251, 1, 255, 253, 31, 255, 253, 24, 255, 253, 39] + Array("login: ".utf8)
            c.send(content: Data(hello), completion: .idempotent)
            read(c)
        }
    }

    private func read(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [self] data, _, done, _ in
            if let data {
                lock.lock()
                received += data
                lock.unlock()
            }
            if !done { read(c) }
        }
    }

    func start() async throws -> UInt16 {
        listener.start(queue: queue)
        for _ in 0..<100 {
            if let port = listener.port?.rawValue, port != 0 { return port }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw CancellationError()
    }

    var bytes: [UInt8] {
        lock.lock()
        defer { lock.unlock() }
        return received
    }

    func hangUp() { connection?.cancel() }
}

private final class Collected: @unchecked Sendable {
    private let lock = NSLock()
    private var data: [UInt8] = []
    private var ends: [TelnetEnd] = []
    private var ready = 0
    func add(_ b: [UInt8]) { lock.lock(); data += b; lock.unlock() }
    func end(_ e: TelnetEnd) { lock.lock(); ends.append(e); lock.unlock() }
    func opened() { lock.lock(); ready += 1; lock.unlock() }
    var snapshot: (data: [UInt8], ends: [TelnetEnd], ready: Int) {
        lock.lock()
        defer { lock.unlock() }
        return (data, ends, ready)
    }
}

private func until(_ check: () -> Bool) async throws {
    for _ in 0..<250 where !check() { try await Task.sleep(for: .milliseconds(20)) }
}

private func contains(_ hay: [UInt8], _ needle: [UInt8]) -> Bool {
    hay.count >= needle.count && (0...(hay.count - needle.count)).contains { Array(hay[$0..<$0 + needle.count]) == needle }
}

@Suite(.serialized) struct TelnetChannelTests {
    /// The person's own Disconnect while connecting is a stop, not an
    /// unreachable device, and carries no system word (GUI round 5).
    @Test func aCloseByThePersonBeforeTheConnectionOpensIsNotUnreachable() {
        #expect(TelnetChannel.endAfterCancel(ready: false, closedByPerson: true) == .cancelled)
        // Without the Local Network permission the path says so; the error
        // alone would read as a broken network.
        #expect(TelnetChannel.reason(.posix(.ENETUNREACH), path: .localNetworkDenied) == SSHOutcome.localNetworkDenied)
        #expect(TelnetChannel.reason(.posix(.ENETUNREACH), path: .notAvailable) == "Network is unreachable")
        #expect(TelnetChannel.endAfterCancel(ready: true, closedByPerson: true) == .closed)
        #expect(TelnetChannel.endAfterCancel(ready: true, closedByPerson: false) == .closed)
        #expect(TelnetChannel.endAfterCancel(ready: false, closedByPerson: false) == .unreachable("Cancelled"))
    }

    @Test func negotiatesShowsThePromptAndEnds() async throws {
        let lab = try TelnetLab()
        let port = try await lab.start()
        let got = Collected()
        let channel = TelnetChannel(host: "127.0.0.1", port: port, cols: 100, rows: 30, terminalType: "xterm-256color",
                                    queue: DispatchQueue(label: "telnet.test"),
                                    onData: { got.add($0) }, onReady: { got.opened() }, onEnd: { got.end($0) })
        channel.start()
        try await until { String(decoding: got.snapshot.data, as: UTF8.self).contains("login: ") }
        #expect(String(decoding: got.snapshot.data, as: UTF8.self) == "login: ")
        #expect(got.snapshot.ready == 1)
        try await until { contains(lab.bytes, [255, 252, 39]) }
        let wire = lab.bytes
        // NAWS with the terminal's size, and the unknown option refused.
        #expect(contains(wire, [255, 250, 31, 0, 100, 0, 30, 255, 240]))
        #expect(contains(wire, [255, 252, 39]))

        // The server echoes: nothing is shown locally, and IAC is doubled.
        channel.write(Array("ops\r".utf8) + [255])
        try await until { contains(lab.bytes, Array("ops\r\0".utf8)) }
        #expect(contains(lab.bytes, Array("ops\r\0".utf8) + [255, 255]))
        #expect(!String(decoding: got.snapshot.data, as: UTF8.self).contains("ops"))

        channel.resize(cols: 120, rows: 40)
        try await until { contains(lab.bytes, [255, 250, 31, 0, 120, 0, 40, 255, 240]) }
        #expect(contains(lab.bytes, [255, 250, 31, 0, 120, 0, 40, 255, 240]))

        lab.hangUp()
        try await until { !got.snapshot.ends.isEmpty }
        #expect(got.snapshot.ends == [.closed])
        channel.close()
        try await Task.sleep(for: .milliseconds(100))
        #expect(got.snapshot.ends == [.closed], "onEnd runs once")
        lab.listener.cancel()
    }

    @Test func aClosedPortIsUnreachable() async throws {
        let port = closedPort()
        let got = Collected()
        let channel = TelnetChannel(host: "127.0.0.1", port: port, cols: 80, rows: 24, terminalType: "xterm-256color",
                                    queue: DispatchQueue(label: "telnet.test2"),
                                    onData: { got.add($0) }, onReady: { got.opened() }, onEnd: { got.end($0) })
        channel.start()
        try await until { !got.snapshot.ends.isEmpty }
        #expect(got.snapshot.ready == 0)
        #expect(got.snapshot.ends.count == 1)
        if case .unreachable = got.snapshot.ends.first {} else { Issue.record("expected unreachable, got \(got.snapshot.ends)") }
    }
}
