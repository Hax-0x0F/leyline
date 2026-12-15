import AppKit
import LeylineFFI
import LeylineKit

/// A string from the git catalogue (Resources/Git.xcstrings), so git's
/// strings never touch the other catalogues.
func LG(_ key: String) -> String {
    L10n.bundle.localizedString(forKey: key, value: nil, table: "Git")
}

/// A formatted string from the git catalogue.
func LGf(_ key: String, _ args: CVarArg...) -> String {
    String(format: LG(key), locale: L10n.locale, arguments: args)
}

/// The programs and the known hosts file that git operations use on this
/// computer (ADR 0025, section 1). Local preferences, never workspace data:
/// the person chooses git once; `ssh` is the system's unless they choose
/// another. Shells never run git themselves: the core runs these.
enum GitPlace {
    static let gitKey = "LeylineGitProgram"
    static let sshKey = "LeylineGitSSHProgram"
    static let defaultSSH = "/usr/bin/ssh"

    /// The git program the person chose, or `nil`. A Debug launch can name
    /// one with `--git-program`, for the loop test.
    static var git: String? {
        #if DEBUG
        if let testGit { return testGit }
        if let path = SSHLocal.launchValue("--git-program") { return path }
        #endif
        let value = LocalDefaults.store.string(forKey: gitKey)
        return value?.isEmpty == false ? value : nil
    }

    /// The `ssh` program for remotes. A Debug launch can name a stand-in with
    /// `--git-ssh-program`, so the loop test reaches no network.
    static var ssh: String {
        #if DEBUG
        if let testSSH { return testSSH }
        if let path = SSHLocal.launchValue("--git-ssh-program") { return path }
        #endif
        let value = LocalDefaults.store.string(forKey: sshKey)
        return value?.isEmpty == false ? value! : defaultSSH
    }

    /// Leyline's own folder for git: its known hosts file. Not the SSH tab's
    /// file, because the core rewrites this one when a host key is
    /// confirmed. A Debug launch can point it elsewhere with
    /// `--git-state-dir`.
    static var stateFolder: URL {
        #if DEBUG
        if let testStateFolder { return testStateFolder }
        if let path = SSHLocal.launchValue("--git-state-dir") { return URL(fileURLWithPath: path, isDirectory: true) }
        #endif
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent(Bundle.main.bundleIdentifier ?? "com.example.leyline", isDirectory: true)
            .appendingPathComponent("git", isDirectory: true)
    }

    #if DEBUG
    /// The Swift tests' own programs and folder, held in memory: the tests'
    /// preferences are shared with other test processes, and a test never
    /// writes the app's folder.
    nonisolated(unsafe) static var testGit: String?
    nonisolated(unsafe) static var testSSH: String?
    nonisolated(unsafe) static var testStateFolder: URL?
    /// What this Mac offers in place of the real search, so a test does not
    /// depend on the git that is installed here.
    nonisolated(unsafe) static var testSuggestions: [String]?
    #endif

    static var knownHosts: URL { stateFolder.appendingPathComponent("known_hosts") }

    /// What the core needs, or `nil` before the person chose git. Makes the
    /// state folder, readable only by this user.
    static func paths() -> GitPaths? {
        guard let git else { return nil }
        try? FileManager.default.createDirectory(at: stateFolder, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        return GitPaths(git: git, ssh: ssh, knownHosts: knownHosts.path)
    }

    /// Places where git is often installed, that exist on this Mac, to
    /// offer in Settings. Nothing is run to find them.
    static var suggestions: [String] {
        #if DEBUG
        if let testSuggestions { return testSuggestions }
        #endif
        return ["/opt/homebrew/bin/git", "/usr/local/bin/git", "/usr/bin/git"]
            .filter { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static func setGitProgram(_ path: String?) {
        if let path, !path.isEmpty { LocalDefaults.store.set(path, forKey: gitKey) } else {
            LocalDefaults.store.removeObject(forKey: gitKey)
        }
    }

    static func setSSHProgram(_ path: String?) {
        if let path, !path.isEmpty, path != defaultSSH { LocalDefaults.store.set(path, forKey: sshKey) } else {
            LocalDefaults.store.removeObject(forKey: sshKey)
        }
    }
}

/// The chosen git program and what `git --version` said, for Settings, the
/// git window and the warning before each operation. The core runs the
/// program; this only asks it, off the main thread.
@MainActor
@Observable
final class GitProgramModel {
    static let shared = GitProgramModel()

    private(set) var path: String? = GitPlace.git
    private(set) var ssh: String = GitPlace.ssh
    private(set) var info: GitProgramInfo?
    /// Why the program cannot be used, in words.
    private(set) var problem: String?
    private(set) var checking = false

    /// Whether operations may run: a program is chosen and is not too old.
    var usable: Bool { path != nil && info != nil && info?.tooOld == false && problem == nil }

    /// Reads `git --version` again, off the main thread.
    func check() async {
        path = GitPlace.git
        ssh = GitPlace.ssh
        guard let path else {
            info = nil
            problem = nil
            return
        }
        checking = true
        defer { checking = false }
        let result: Result<GitProgramInfo, GitFailure> = await offMain {
            do { return .success(try gitProgramVersion(git: path)) } catch let e as GitFailure { return .failure(e) } catch {
                return .failure(.Failed(message: error.localizedDescription))
            }
        }
        guard path == GitPlace.git else { return }
        switch result {
        case let .success(found):
            info = found
            problem = found.tooOld ? LGf("Leyline needs git 2.45.0 or later. This one says “%@”.", D(found.text)) : nil
        case let .failure(failure):
            info = nil
            problem = GitText.failure(failure)
        }
        DebugBridge.log("git program path=\(path.debugDescription) version=\(info?.number ?? "-") lacksFix=\(info?.lacksSecurityFix ?? false) problem=\(problem != nil)")
    }

    func choose(_ path: String?) async {
        GitPlace.setGitProgram(path)
        info = nil
        await check()
        NotificationCenter.default.post(name: .gitProgramChanged, object: nil)
    }

    func chooseSSH(_ path: String?) async {
        GitPlace.setSSHProgram(path)
        ssh = GitPlace.ssh
        NotificationCenter.default.post(name: .gitProgramChanged, object: nil)
    }
}

extension Notification.Name {
    /// The person chose another git or ssh program.
    static let gitProgramChanged = Notification.Name("LeylineGitProgramChanged")
}
