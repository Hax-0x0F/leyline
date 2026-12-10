import AppKit
import CryptoKit
import Foundation
import LeylineKit

/// Local state of the SSH tab on this computer, and the small programs it
/// runs. Nothing here goes into a workspace ([ADR 0013]).
enum SSHLocal {
    /// The folder of Leyline's own SSH state: its known_hosts. In Application
    /// Support, by bundle id, so a Debug build never shares it. A Debug
    /// launch can point it elsewhere with `--ssh-state-dir`, for tests.
    static let stateFolder: URL = {
        #if DEBUG
        if let path = launchValue("--ssh-state-dir") { return URL(fileURLWithPath: path, isDirectory: true) }
        #endif
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent(Bundle.main.bundleIdentifier ?? "com.example.leyline", isDirectory: true)
            .appendingPathComponent("ssh", isDirectory: true)
    }()

    static let knownHosts = KnownHostsStore(file: stateFolder.appendingPathComponent("known_hosts"))

    /// The records of this run (a seam: the core has no local log yet).
    static let sessionLog: SessionLog = MemorySessionLog()

    /// The person's SSH agent: `SSH_AUTH_SOCK` of the app. A Debug launch can
    /// name another with `--ssh-agent-socket`, so tests use a synthetic agent.
    static var agentSocket: String? {
        #if DEBUG
        if let path = launchValue("--ssh-agent-socket") { return path }
        #endif
        let value = ProcessInfo.processInfo.environment["SSH_AUTH_SOCK"]
        return value?.isEmpty == false ? value : nil
    }

    #if DEBUG
    static func launchValue(_ flag: String) -> String? {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
        return args[i + 1]
    }
    #endif

    // MARK: Last access entry opened, per resource (ADR 0020)

    private static func lastUsedKey(workspace: String, resource: String) -> String {
        let digest = SHA256.hash(data: Data("\(workspace)\u{0}\(resource)".utf8))
        return "LeylineLastAccess." + digest.prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    static func lastUsedAccess(workspace: String, resource: String) -> String? {
        LocalDefaults.store.string(forKey: lastUsedKey(workspace: workspace, resource: resource))
    }

    static func setLastUsedAccess(_ access: String, workspace: String, resource: String) {
        LocalDefaults.store.set(access, forKey: lastUsedKey(workspace: workspace, resource: resource))
    }

    // MARK: Programs, off the main thread

    struct Output: Sendable {
        let status: Int32
        let stdout: String
        /// Empty unless `run` was asked to keep it.
        let stderr: String
    }

    /// Runs a system program with exactly `arguments` and `environment`,
    /// no input, and returns its output. Off the main thread. Its errors are
    /// dropped unless `keepingErrors`; they can hold workspace text, so they
    /// are only read, never shown or logged.
    static func run(_ program: String, _ arguments: [String], environment: [String: String],
                    keepingErrors: Bool = false) async -> Output? {
        await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: program)
            process.arguments = arguments
            process.environment = environment
            let out = Pipe()
            process.standardOutput = out
            let errors = keepingErrors ? Pipe() : nil
            process.standardError = errors ?? FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice
            do { try process.run() } catch { return nil }
            // Both pipes are read at once: a program that fills one while
            // only the other is read would never end.
            async let errorData = Task.detached { errors?.fileHandleForReading.readDataToEndOfFile() ?? Data() }.value
            let data = out.fileHandleForReading.readDataToEndOfFile()
            let failure = await errorData
            process.waitUntilExit()
            return Output(status: process.terminationStatus, stdout: String(decoding: data, as: UTF8.self),
                          stderr: String(decoding: failure, as: UTF8.self))
        }.value
    }

    /// The public keys in the agent, from `ssh-add -L`.
    static func agentKeys(socket: String) async -> [SSHPublicKey] {
        guard let out = await run(SSHCommand.sshAdd, ["-L"], environment: ["PATH": "/usr/bin:/bin", "SSH_AUTH_SOCK": socket]),
              out.status == 0 else { return [] }
        return SSHPublicKey.parseAgentList(out.stdout)
    }

    /// The host keys that the server offers now, best type first, and, if
    /// there are none, why.
    static func scanHostKeys(host: String, port: UInt16?) async -> (keys: [SSHPublicKey], failure: HostKeyScanFailure) {
        guard let args = try? SSHCommand.keyscanArguments(host: host, port: port, types: ["ed25519", "ecdsa", "rsa"]),
              let out = await run(SSHCommand.keyscan, args, environment: ["PATH": "/usr/bin:/bin"], keepingErrors: true)
        else { return ([], .noAnswer) }
        return (SSHPublicKey.parseKeyscan(out.stdout), HostKeyScanFailure.read(errors: out.stderr))
    }

    /// A new private folder for one connection, mode 0700, with no `%`,
    /// quotes or spaces in its path.
    static func makeConnectionFolder() throws -> URL {
        let base = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true).resolvingSymlinksInPath()
        let folder = base.appendingPathComponent("leyline-ssh-\(UUID().uuidString.lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return folder
    }

    /// Writes a file that only this user can read.
    static func writePrivate(_ text: String, to url: URL) throws {
        try Data(text.utf8).write(to: url, options: .withoutOverwriting)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

/// Whether the app may come to the front. A person's launch brings it there.
/// A GUI loop's launch (`ui.sh launch`, `open -g`) must not: it drives the app
/// through AX and the debug channel and leaves the person's work on top.
/// Release builds have no GUI loops, so they always do.
enum AppActivation {
    /// Whether a launch with these arguments activates the app.
    static func activates(arguments: [String]) -> Bool {
        #if DEBUG
        return !arguments.contains("--ui-test")
        #else
        return true
        #endif
    }

    /// Brings the app to the front, unless a GUI loop started it.
    @MainActor static func activateAtLaunch() {
        guard activates(arguments: CommandLine.arguments) else { return }
        NSApp.activate()
    }

    /// The window level of every window in a GUI loop. A window of an app
    /// that is not active still comes over the windows of other apps when it
    /// is ordered front (`showWindow`, `makeKeyAndOrderFront`: a GUI loop's
    /// first window did, with `open -g`). Below the normal level it stays
    /// under every ordinary window of every app, and the AX tree, the debug
    /// channel and `screencapture -l` (by window id; `uitool windows` takes
    /// layers below 20) still reach it.
    static let loopLevel = NSWindow.Level(rawValue: -1)

    /// Puts a window under the person's windows if a GUI loop started the
    /// app. Sheets follow their parent. A person's launch is not touched.
    @MainActor static func keepBehind(_ window: NSWindow) {
        guard !window.isSheet else { return }
        let level = level(for: window.level, arguments: CommandLine.arguments)
        if level != window.level { window.level = level }
    }

    /// The level a window gets in a launch with these arguments.
    static func level(for level: NSWindow.Level, arguments: [String]) -> NSWindow.Level {
        activates(arguments: arguments) ? level : NSWindow.Level(rawValue: min(level.rawValue, loopLevel.rawValue))
    }

    /// Makes a window key and orders it front, as a person's launch does. In
    /// a GUI loop it goes under the other apps' windows first.
    @MainActor static func show(_ window: NSWindow?) {
        guard let window else { return }
        keepBehind(window)
        window.makeKeyAndOrderFront(nil)
    }

    /// In a GUI loop, also puts under the person's windows every window that
    /// nothing above made: an alert or a panel without a parent, a window
    /// of a framework. Windows made by the app call `show` and are behind
    /// before they appear; this one acts on the next update of a window.
    @MainActor static func keepAllWindowsBehind() {
        guard !activates(arguments: CommandLine.arguments) else { return }
        NSApp.windows.forEach(keepBehind)
        NotificationCenter.default.addObserver(forName: NSWindow.didUpdateNotification, object: nil, queue: .main) { note in
            guard let window = note.object as? NSWindow else { return }
            MainActor.assumeIsolated { keepBehind(window) }
        }
    }

    /// Selects items in the Finder, which comes to the front. A GUI loop
    /// leaves the Finder alone for the same reason.
    @MainActor static func revealInFinder(_ urls: [URL]) {
        guard activates(arguments: CommandLine.arguments) else {
            DebugBridge.log("reveal in Finder skipped in a GUI loop count=\(urls.count)")
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }
}

#if DEBUG
/// A Debug launch by a GUI loop: `ui.sh launch` adds `--ui-test` after its
/// guard has passed ([ADR 0027]). Such a launch reads and writes no login
/// keychain item: it needs `--logins-state`, and the Keychain stores stop it
/// as they stop a test run. Release builds have none of this.
enum UITestLaunch {
    static let isActive: Bool = CommandLine.arguments.contains("--ui-test")

    /// Why a launch with these arguments must not start, or nil.
    static func refusal(arguments: [String]) -> String? {
        guard arguments.contains("--ui-test") else { return nil }
        if let i = arguments.firstIndex(of: "--logins-state"), i + 1 < arguments.count { return nil }
        return "--ui-test needs --logins-state <file>: a GUI loop never uses the login keychain (ADR 0027)"
    }

    /// Ends the process before anything reaches the Keychain, if this
    /// launch is refused. Called by the first users of local state.
    static func stopIfRefused() {
        guard let reason = refusal(arguments: CommandLine.arguments) else { return }
        FileHandle.standardError.write(Data("Leyline: \(reason)\n".utf8))
        exit(78) // EX_CONFIG
    }
}
#endif
