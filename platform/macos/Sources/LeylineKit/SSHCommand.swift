import Foundation

/// How the person logs in, version 1 (ADR 0004, manual entry). Exactly one
/// method, so OpenSSH makes exactly one attempt (prototype 5).
public enum SSHLoginMethod: Equatable, Sendable {
    /// The `password` method. With `SSHAskpass`, Leyline hands the one
    /// password to its askpass helper; without, the person types it at
    /// OpenSSH's prompt in the terminal (the manual login form only).
    case password
    /// The `keyboard-interactive` method, only with `SSHAskpass`: the helper
    /// answers one password prompt and nothing else (`leyline-askpass`).
    /// Used only for a server that does not list `password`, so one run
    /// never offers both methods: OpenSSH would try the second after the
    /// first was refused, a second attempt.
    case keyboardInteractive
    /// One key from the person's SSH agent: only that key is offered.
    /// `publicKeyFile` holds its public key, `agentSocket` is the agent.
    case agentKey(publicKeyFile: String, agentSocket: String)
}

/// Leyline's askpass helper and the socket of one handed password
/// (`Logins.handPassword`). Neither is secret.
public struct SSHAskpass: Equatable, Sendable {
    /// The variable that names the socket for the helper.
    public static let socketVariable = "LEYLINE_ASKPASS_SOCKET"
    public var helper: String
    public var socket: String

    public init(helper: String, socket: String) {
        self.helper = helper
        self.socket = socket
    }
}

/// Everything that one run of the OpenSSH client needs.
public struct SSHCommandInput: Equatable, Sendable {
    public var host: String
    public var port: UInt16?
    public var user: String
    public var method: SSHLoginMethod
    /// The host key algorithms of the one confirmed key, so OpenSSH accepts
    /// only that key.
    public var hostKeyAlgorithms: [String]
    /// A known_hosts file with only the confirmed key, under the host as
    /// OpenSSH names it (`SSHCommand.knownHostsLine`), never the person's
    /// own `~/.ssh/known_hosts`.
    public var knownHostsFile: String
    /// Where OpenSSH writes its own messages (`-E`), for Leyline to read the
    /// outcome. It never holds a password.
    public var logFile: String
    /// A private folder for this connection, used as `HOME`.
    public var home: String

    public init(host: String, port: UInt16?, user: String, method: SSHLoginMethod,
                hostKeyAlgorithms: [String], knownHostsFile: String, logFile: String, home: String) {
        self.host = host
        self.port = port
        self.user = user
        self.method = method
        self.hostKeyAlgorithms = hostKeyAlgorithms
        self.knownHostsFile = knownHostsFile
        self.logFile = logFile
        self.home = home
    }
}

/// The arguments and environment of the system's OpenSSH client for one
/// connection. They come from prototype 5, where they made exactly one
/// authentication attempt, and add a strict host key check against
/// Leyline's own known_hosts (ADR 0008, provisional).
public enum SSHCommand {
    /// The system's client, never one found on `PATH`.
    public static let program = "/usr/bin/ssh"
    /// The system's SFTP client, which starts `program` for its connection.
    public static let sftpProgram = "/usr/bin/sftp"
    /// The system's key scanner, for the host key before the first
    /// connection.
    public static let keyscan = "/usr/bin/ssh-keyscan"
    /// The system's agent client, to list the agent's public keys.
    public static let sshAdd = "/usr/bin/ssh-add"
    /// What the terminal tells the server it is.
    public static let terminalType = "xterm-256color"

    public enum Refusal: Error, Equatable {
        case host
        case user
        case path(String)
        case algorithms
    }

    /// A path that OpenSSH reads as one value: absolute, without
    /// whitespace, quotes, `%` (tokens) or `~`.
    static func safePath(_ path: String) -> Bool {
        path.hasPrefix("/") && !path.contains { $0.isWhitespace || $0.isNewline || "\"'%~,\\".contains($0) }
    }

    /// Whether the agent's socket can be passed to OpenSSH (`IdentityAgent`).
    /// A path with a space, a quote, `%` or `~` cannot, so the login form
    /// says so and offers no agent keys, before any host key is read.
    public static func agentSocketIsUsable(_ path: String) -> Bool { safePath(path) }

    /// The same rule as the core's `ssh_host_is_valid`, checked again here
    /// because these arguments go straight to a program.
    static func safeHost(_ host: String) -> Bool {
        guard let first = host.unicodeScalars.first, host.utf8.count <= 253 else { return false }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.:%_-")
        return CharacterSet.alphanumerics.contains(first) && first.isASCII
            && host.unicodeScalars.allSatisfy { $0.isASCII && allowed.contains($0) }
    }

    /// A user name as the core's `ssh_user_is_valid` accepts it.
    static func safeUser(_ user: String) -> Bool {
        !user.isEmpty && user.utf8.count <= 256 && !user.hasPrefix("-")
            && !user.unicodeScalars.contains {
                $0.properties.isWhitespace || $0.properties.generalCategory == .control
                    || $0.properties.generalCategory == .format || "%'\"`$;&|<>(){}*?!~[]#".unicodeScalars.contains($0)
            }
    }

    /// The arguments, after the program name.
    public static func arguments(_ input: SSHCommandInput) throws(Refusal) -> [String] {
        let shared = try options(input)
        guard safePath(input.logFile) else { throw .path(input.logFile) }
        var args = [
            "-F", "/dev/null", // no user or system configuration
            "-E", input.logFile,
            "-o", "LogLevel=VERBOSE",
            // One debug line more, only in the log file: the key exchange
            // that was negotiated (`kex: algorithm: …`, read by
            // `SSHKeyExchange`). Not `-v` or `LogLevel=DEBUG1`, which also log
            // the server's own version text before the host key is checked;
            // `SSHOutcome.read` searches this log. Never for sftp, which has
            // no log file: the line would reach the terminal. The second
            // pattern logs how many questions each keyboard-interactive
            // request asks (`num_prompts N`), never a question or an answer
            // (OpenSSH 10.5p1, seen on 2026-12-14), for `SSHRefusal`.
            "-o", "LogVerbose=kex.c:choose_kex():*,sshconnect2.c:input_userauth_info_req():*",
        ] + shared
        if let port = input.port { args += ["-p", String(port)] }
        args += ["-l", input.user, "-t", "--", input.host]
        return args
    }

    /// The arguments of the system's `sftp`, after the program name: the
    /// same options as `arguments`, so the same host key rules and the one
    /// login method apply. `sftp` has no `-E`, so OpenSSH's messages stay
    /// at `ERROR` and reach the terminal, and Leyline reads the outcome
    /// from the output ([`SSHOutcome.readSFTP`]). `input.logFile` is not used.
    public static func sftpArguments(_ input: SSHCommandInput) throws(Refusal) -> [String] {
        var args = [
            "-F", "/dev/null",
            "-S", program, // the system's ssh, never one found on PATH
            "-o", "LogLevel=ERROR",
        ]
        args += try options(input)
        if let port = input.port { args += ["-P", String(port)] }
        // `sftp -l` is a bandwidth limit, so the user goes in an option; an
        // address with `:` needs brackets, or sftp reads a path after it.
        let destination = input.host.contains(":") ? "[\(input.host)]" : input.host
        args += ["-o", "User=\(input.user)", "--", destination]
        return args
    }

    /// The options that `ssh` and `sftp` share, checked first.
    private static func options(_ input: SSHCommandInput) throws(Refusal) -> [String] {
        guard safeHost(input.host) else { throw .host }
        guard safeUser(input.user) else { throw .user }
        guard !input.hostKeyAlgorithms.isEmpty,
              input.hostKeyAlgorithms.allSatisfy({ $0.range(of: "^[a-z0-9@.-]+$", options: .regularExpression) != nil })
        else { throw .algorithms }
        guard safePath(input.knownHostsFile) else { throw .path(input.knownHostsFile) }
        var args = [
            "-o", "UserKnownHostsFile=\(input.knownHostsFile)",
            "-o", "GlobalKnownHostsFile=/dev/null",
            "-o", "StrictHostKeyChecking=yes",
            // No HostKeyAlias: OpenSSH puts it into the password prompt in
            // place of the host. The file holds one line, under the host as
            // OpenSSH looks it up (`knownHostsLine`), and any other name
            // finds no key, so the check stays strict.
            "-o", "HostKeyAlgorithms=\(input.hostKeyAlgorithms.joined(separator: ","))",
            "-o", "UpdateHostKeys=no",
            "-o", "CheckHostIP=no",
            "-o", "VerifyHostKeyDNS=no",
            "-o", "KnownHostsCommand=none",
            "-o", "ControlMaster=no",
            "-o", "ControlPath=none",
            "-o", "ProxyCommand=none",
            "-o", "ProxyJump=none",
            "-o", "ForwardAgent=no",
            "-o", "ForwardX11=no",
            "-o", "ClearAllForwardings=yes",
            "-o", "PermitLocalCommand=no",
            "-o", "Tunnel=no",
            "-o", "EscapeChar=none",
            "-o", "EnableEscapeCommandline=no",
            "-o", "GSSAPIAuthentication=no",
            "-o", "GSSAPIDelegateCredentials=no",
            "-o", "HostbasedAuthentication=no",
            "-o", "AddKeysToAgent=no",
            "-o", "CanonicalizeHostname=no",
            "-o", "ConnectTimeout=15",
            "-o", "ServerAliveInterval=30",
            "-o", "NumberOfPasswordPrompts=1",
        ]
        switch input.method {
        case let .agentKey(publicKeyFile, agentSocket):
            guard safePath(publicKeyFile) else { throw .path(publicKeyFile) }
            guard safePath(agentSocket) else { throw .path(agentSocket) }
            args += [
                "-o", "KbdInteractiveAuthentication=no",
                "-o", "PreferredAuthentications=publickey",
                "-o", "PubkeyAuthentication=yes",
                "-o", "PasswordAuthentication=no",
                "-o", "BatchMode=yes",
                "-o", "IdentityAgent=\(agentSocket)",
                "-o", "IdentitiesOnly=yes",
                "-o", "IdentityFile=\(publicKeyFile)",
            ]
        case .password:
            args += [
                "-o", "KbdInteractiveAuthentication=no",
                "-o", "PreferredAuthentications=password",
                "-o", "PubkeyAuthentication=no",
                "-o", "PasswordAuthentication=yes",
                "-o", "IdentityAgent=none",
                "-o", "IdentitiesOnly=yes",
                "-o", "IdentityFile=none",
            ]
        case .keyboardInteractive:
            args += [
                "-o", "KbdInteractiveAuthentication=yes",
                "-o", "PreferredAuthentications=keyboard-interactive",
                "-o", "PubkeyAuthentication=no",
                "-o", "PasswordAuthentication=no",
                "-o", "IdentityAgent=none",
                "-o", "IdentitiesOnly=yes",
                "-o", "IdentityFile=none",
            ]
        }
        return args
    }

    /// The environment, built from nothing: no `SSH_AUTH_SOCK`,
    /// `SSH_ASKPASS` or `DISPLAY` from the app, and OpenSSH uses only the
    /// agent named in its arguments. Without `askpass` it asks for a
    /// password only in the terminal. With it (a password that Leyline
    /// hands over, prototype 5's method), it asks only Leyline's askpass
    /// helper, which fetches the value once over the private socket: the
    /// value is never an argument or environment value.
    public static func environment(home: String, language: String?, askpass: SSHAskpass? = nil) -> [String: String] {
        var env = [
            "PATH": "/usr/bin:/bin",
            "HOME": home,
            "TERM": terminalType,
            "SSH_ASKPASS_REQUIRE": "never",
        ]
        if let askpass {
            env["SSH_ASKPASS"] = askpass.helper
            env["SSH_ASKPASS_REQUIRE"] = "force"
            env[SSHAskpass.socketVariable] = askpass.socket
        }
        if let language, language.range(of: "^[A-Za-z_]+(\\.UTF-8)?$", options: .regularExpression) != nil {
            env["LANG"] = language
        }
        return env
    }

    /// The one line of a connection's known_hosts: the key that the person
    /// confirmed (kept in `KnownHostsStore` under its `HostKeyAlias`
    /// digest), under the name that OpenSSH looks up for this host and
    /// port. OpenSSH lowercases the host and writes `[host]:port` for a
    /// port other than 22 (`put_host_port`). With `CanonicalizeHostname=no`
    /// and `CheckHostIP=no` it looks up no other name.
    public static func knownHostsLine(host: String, port: UInt16?, key: SSHPublicKey) throws(Refusal) -> String {
        guard safeHost(host) else { throw .host }
        let name = host.lowercased()
        let entry = port.map { $0 == 22 ? name : "[\(name)]:\($0)" } ?? name
        return KnownHostsStore.line(alias: entry, key: key)
    }

    /// The arguments of `ssh-keyscan` for one host, with only the key types
    /// that Leyline confirms.
    public static func keyscanArguments(host: String, port: UInt16?, types: [String]) throws(Refusal) -> [String] {
        guard safeHost(host) else { throw .host }
        var args = ["-T", "10", "-t", types.joined(separator: ",")]
        if let port { args += ["-p", String(port)] }
        args += ["--", host]
        return args
    }
}
