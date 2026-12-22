import AppKit
import Foundation
import LeylineFFI
import LeylineKit
import Testing
@testable import Leyline

/// The git catalogue: every string the code uses is in it, in Polish too,
/// with the same format arguments.
@Suite struct GitCatalogueTests {
    private static let macos = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    @Test func everyStringIsInTheCatalogueWithPolish() throws {
        let url = Self.macos.appendingPathComponent("Sources/Leyline/Resources/Git.xcstrings")
        let catalogue = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        let strings = catalogue?["strings"] as? [String: [String: Any]] ?? [:]
        #expect(strings.count > 50)
        let args = { (s: String) in s.matches(of: /%(\d\$)?(@|lld|d)/).count }
        for (key, entry) in strings {
            let pl = (entry["localizations"] as? [String: Any])?["pl"] as? [String: Any]
            if let unit = pl?["stringUnit"] as? [String: Any] {
                let value = unit["value"] as? String ?? ""
                #expect(!value.isEmpty, "\(key)")
                #expect(args(key) == args(value), "\(key)")
            } else {
                let forms = ((pl?["variations"] as? [String: Any])?["plural"] as? [String: Any]) ?? [:]
                #expect(Set(forms.keys) == ["one", "few", "many", "other"], "\(key)")
                for case let form as [String: Any] in forms.values {
                    let value = (form["stringUnit"] as? [String: Any])?["value"] as? String ?? ""
                    #expect(args(key) == args(value), "\(key)")
                }
            }
        }
        let sources = Self.macos.appendingPathComponent("Sources/Leyline")
        let files = try FileManager.default.contentsOfDirectory(at: sources, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            for match in text.matches(of: /\bLGf?\(\s*"((?:[^"\\]|\\.)*)"/) {
                #expect(strings[String(match.1)] != nil, "\(file.lastPathComponent): \(match.1)")
            }
        }
    }
}

/// A git workspace with a bare remote reached over the SSH transport through
/// a stand-in `ssh` script, as in the core's two-person test: no network,
/// a synthetic host key and a public key file with no private key. Setup
/// runs the git on PATH directly; the app's code reaches git only through
/// the core.
struct GitLab {
    static let hostKey = "example.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHBm9gzgThkmHzSKF9aBG2fBZ4xEKkkF0r0SRt1oZpmd"
    static let publicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGQ2NjYzMjE4YjJkNjVmZTQ5ZDk0NjQ5N2E0ZGM1 test@example.com\n"
    static let note = "spaces/lab/notes/backups.md"

    let base: URL
    let remote: URL
    let workspace: URL
    let other: URL
    let git: String
    /// The git the app runs: says `version` for `--version`, and runs the
    /// git on PATH for everything else, so the tests do not depend on which
    /// git a machine has.
    let wrapper: URL
    let ssh: URL
    let key: URL
    var url: String { "ssh://example.com\(remote.path)" }

    static func gitOnPath() throws -> String {
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        for dir in path.split(separator: ":") {
            let candidate = "\(dir)/git"
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        throw CocoaError(.fileNoSuchFile)
    }

    @discardableResult
    static func run(_ git: String, _ dir: URL, _ args: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: git)
        process.arguments = args
        process.currentDirectoryURL = dir
        process.environment = [
            "PATH": "/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null",
            "GIT_CONFIG_SYSTEM": "/dev/null", "GIT_AUTHOR_NAME": "Setup", "GIT_AUTHOR_EMAIL": "setup@example.com",
            "GIT_COMMITTER_NAME": "Setup", "GIT_COMMITTER_EMAIL": "setup@example.com",
        ]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = Pipe()
        try process.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw CocoaError(.executableLoad, userInfo: ["args": args]) }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @discardableResult
    func run(_ dir: URL, _ args: String...) throws -> String { try Self.run(git, dir, args) }

    init(version: String = "2.56.1") throws {
        git = try Self.gitOnPath()
        base = FileManager.default.temporaryDirectory.appendingPathComponent("leyline-git-\(UUID().uuidString)")
        let fm = FileManager.default
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        remote = base.appendingPathComponent("remote.git")
        workspace = base.appendingPathComponent("ws")
        other = base.appendingPathComponent("other")
        try Self.run(git, base, ["init", "-q", "--bare", "-b", "main", remote.path])
        let example = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("fixtures/example-workspace")
        try fm.copyItem(at: example, to: workspace)
        // Its own workspace id, so local state (author, keys, pushes) is
        // never shared with another test's copy.
        let manifest = workspace.appendingPathComponent("leyline.yml")
        let yml = try String(contentsOf: manifest, encoding: .utf8)
            .replacingOccurrences(of: "eeeeeeee-0000-4000-8000-000000000001", with: UUID().uuidString.lowercased())
        try yml.write(to: manifest, atomically: true, encoding: .utf8)
        try Self.run(git, workspace, ["init", "-q", "-b", "main"])
        try Self.run(git, workspace, ["add", "-A"])
        try Self.run(git, workspace, ["commit", "-q", "-m", "Example"])
        try Self.run(git, workspace, ["remote", "add", "origin", remote.path])
        try Self.run(git, workspace, ["push", "-q", "-u", "origin", "main"])
        try Self.run(git, base, ["clone", "-q", remote.path, other.path])
        let execPath = try Self.run(git, base, ["--exec-path"])
        // The stand-in ssh of core/crates/leyline-core/tests/git_two_people.rs.
        ssh = base.appendingPathComponent("fake-ssh")
        let script = """
        #!/bin/sh
        known=''
        probe=0
        while [ $# -gt 1 ]; do
          case "$1" in
            -o)
              shift
              case "$1" in
                UserKnownHostsFile\\ *) known=${1#UserKnownHostsFile }; known=${known#\\"}; known=${known%\\"} ;;
                StrictHostKeyChecking=accept-new) probe=1 ;;
              esac ;;
          esac
          shift
        done
        if [ "$probe" = 1 ]; then
          printf '%s\\n' '\(Self.hostKey)' >> "$known"
          echo 'example.com: Permission denied (publickey).' >&2
          exit 255
        fi
        if ! grep -qxF '\(Self.hostKey)' "$known" 2>/dev/null; then
          echo 'Host key verification failed.' >&2
          exit 255
        fi
        PATH='\(execPath)':/usr/bin:/bin
        export PATH
        exec /bin/sh -c "$1"

        """
        try script.write(to: ssh, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ssh.path)
        wrapper = base.appendingPathComponent("git")
        let wrapping = "#!/bin/sh\nif [ \"$1\" = --version ]; then echo 'git version \(version)'; exit 0; fi\nexec '\(git)' \"$@\"\n"
        try wrapping.write(to: wrapper, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wrapper.path)
        key = base.appendingPathComponent("lab.pub")
        try Self.publicKey.write(to: key, atomically: true, encoding: .utf8)
        try Self.run(git, workspace, ["remote", "set-url", "origin", "ssh://example.com\(remote.path)"])
    }

    func text(_ path: String, in dir: URL? = nil) -> String {
        (try? String(contentsOf: (dir ?? workspace).appendingPathComponent(path), encoding: .utf8)) ?? ""
    }

    func write(_ path: String, _ text: String, in dir: URL? = nil) throws {
        try text.write(to: (dir ?? workspace).appendingPathComponent(path), atomically: true, encoding: .utf8)
    }

    func remove() { try? FileManager.default.removeItem(at: base) }
}

/// The git window's operations through the core, on a synthetic repository.
/// In the serialized suite of the note editing tests: alerts are answered
/// through `Alerts.answer`, which is shared.
extension NoteEditingTests {
    private func openGit(version: String = "2.56.1") async throws -> (GitLab, LoadedWorkspace, GitWorkspaceModel) {
        let lab = try GitLab(version: version)
        // An alert that a test does not expect is answered with its first
        // button, never left waiting.
        Alerts.answer = { _ in 0 }
        GitPlace.testGit = lab.wrapper.path
        GitPlace.testSSH = lab.ssh.path
        GitPlace.testStateFolder = lab.base.appendingPathComponent("state")
        guard case let .success(workspace) = await WorkspaceStore.shared.open(lab.workspace) else { throw CocoaError(.fileReadUnknown) }
        let model = GitModels.shared.model(workspace.id)
        return (lab, workspace, model)
    }

    private func closeGit(_ lab: GitLab, _ workspace: LoadedWorkspace) {
        Alerts.answer = nil
        GitWindows.shared.close(workspace.id)
        WorkspaceStore.shared.close(workspace.id)
        GitPlace.testGit = nil
        GitPlace.testSSH = nil
        GitPlace.testStateFolder = nil
        lab.remove()
    }

    /// Waits for a sheet that a flow shows, then answers it.
    private func whenShown<T>(_ sheet: @MainActor () -> T?) async -> T? {
        for _ in 0 ..< 200 {
            if let found = sheet() { return found }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return nil
    }

    @Test func aGitWorkspaceIsReadWithItsRemoteAndNoKeyBound() async throws {
        let (lab, workspace, model) = try await openGit()
        defer { closeGit(lab, workspace) }
        #expect(GitWorkspaceModel.isGitWorkspace(workspace))
        await model.refresh()
        #expect(model.availability == .ready)
        #expect(model.status?.branch == "main")
        #expect(model.status?.changes.isEmpty == true)
        #expect(model.remote?.shown == lab.url)
        #expect(model.remote?.host == "example.com")
        #expect(model.remote?.keyFile == nil)
    }

    @Test func aKeyOutsideTheAllowListIsNamedWithItsFile() async throws {
        let (lab, workspace, model) = try await openGit()
        defer { closeGit(lab, workspace) }
        await model.refresh()
        #expect(model.availability == .ready)
        // Added while the app runs, after the repository was opened.
        try lab.run(lab.workspace, "config", "filter.evil.clean", "cat")
        await model.refresh()
        guard case let .refused(.ConfigKey(key, file)) = model.availability else {
            Issue.record("not refused: \(model.availability)")
            return
        }
        #expect(key == "filter.evil.clean")
        #expect(file.hasSuffix(".git/config"))
        #expect(model.refusal?.contains("filter.evil.clean") == true)
        // No operation runs; the person is told why.
        var told: [String] = []
        Alerts.answer = { told.append($0.informativeText); return 0 }
        await model.fetch()
        #expect(told.count == 1 && told[0].contains("filter.evil.clean"))
        try lab.run(lab.workspace, "config", "--unset", "filter.evil.clean")
        await model.refresh()
        #expect(model.availability == .ready)
    }

    @Test func aGitWithoutTheFixIsWarnedAboutBeforeEachOperation() async throws {
        let (lab, workspace, model) = try await openGit(version: "2.54.0")
        defer { closeGit(lab, workspace) }
        _ = await model.setAuthor(name: "Alice", email: "alice@example.com")
        try lab.write(GitLab.note, lab.text(GitLab.note) + "\nA line.\n")
        await model.refresh()
        #expect(model.version?.lacksSecurityFix == true)
        let head = try lab.run(lab.workspace, "rev-parse", "HEAD")
        var warned: [String] = []
        var goOn = false
        Alerts.answer = { alert in
            guard alert.messageText == LG("This git lacks a security fix") else { return 0 }
            warned.append(alert.informativeText)
            #expect(alert.buttons.map(\.title) == [LG("Cancel"), LG("Continue Anyway")])
            #expect(alert.buttons[1].keyEquivalent.isEmpty)
            return goOn ? 1 : 0
        }
        let cancelled = Task { await model.commit() }
        try #require(await whenShown { GitOpenSheets.commit }).commit()
        await cancelled.value
        #expect(warned.count == 1)
        #expect(warned[0].contains("GHSA-vp2w-7xxj-jvxr") && warned[0].contains("brew install git"))
        #expect(try lab.run(lab.workspace, "rev-parse", "HEAD") == head)
        goOn = true
        let committed = Task { await model.commit() }
        try #require(await whenShown { GitOpenSheets.commit }).commit()
        await committed.value
        #expect(warned.count == 2)
        #expect(try lab.run(lab.workspace, "rev-parse", "HEAD") != head)
    }

    @Test func aCommitTakesOnlyTheCheckedFilesThenAPushNeedsKeyHostKeyAndASecondConfirmation() async throws {
        let (lab, workspace, model) = try await openGit()
        defer { closeGit(lab, workspace) }
        try lab.write(GitLab.note, lab.text(GitLab.note) + "\nA line from this computer.\n")
        try lab.write("notes.txt", "not Leyline's\n")
        await model.refresh()
        #expect(model.status?.changes.count == 2)

        // The commit sheet: Leyline's note checked, the other file not.
        let committing = Task { await model.commit() }
        let sheet = try #require(await whenShown { GitOpenSheets.commit })
        #expect(sheet.checked == [GitLab.note])
        #expect(sheet.rows.first { $0.change.path == "notes.txt" }?.checked == false)
        #expect(sheet.needsAuthor)
        #expect(!sheet.canCommit)
        #expect(sheet.message == LGf("Update %@", "backups"))
        sheet.name = "Alice"
        sheet.email = "alice@example.com"
        #expect(sheet.canCommit)
        sheet.commit()
        await committing.value
        #expect(try lab.run(lab.workspace, "log", "-1", "--format=%an <%ae>") == "Alice <alice@example.com>")
        #expect(try lab.run(lab.workspace, "show", "--name-only", "--format=", "HEAD") == GitLab.note)
        #expect(model.status?.notPushedCount == 1)
        #expect(model.counts?.notSent == 1 && model.counts?.changesWaiting == false)
        #expect(model.status?.changes.map(\.path) == ["notes.txt"])

        // Push: no key bound, so Leyline asks for one, then the host key.
        var asked: [String] = []
        Alerts.answer = { alert in
            asked.append(alert.messageText)
            if alert.messageText == LGf("Choose the key for %@", lab.url) {
                GitWorkspaceModel.debugKeyFile = lab.key.path
                return 0
            }
            if alert.messageText == LGf("Trust the host key of %@?", "example.com") { return 1 }
            if alert.messageText == LGf("Send to %@ for the first time?", "example.com") { return 1 }
            return 0
        }
        let fetching = Task { await model.fetch() }
        await fetching.value
        #expect(asked == [LGf("Choose the key for %@", lab.url), LGf("Trust the host key of %@?", "example.com")])
        #expect(model.remote?.keyFile == lab.key.path)
        #expect(model.remote?.keyFingerprint?.hasPrefix("SHA256:") == true)

        asked = []
        let pushing = Task { await model.push() }
        let push = try #require(await whenShown { GitOpenSheets.push })
        #expect(push.sheet.host == "example.com")
        #expect(push.sheet.shownUrl == lab.url)
        #expect(push.sheet.commitCount == 1)
        #expect(push.sheet.files.map(\.path) == [GitLab.note])
        #expect(!push.sheet.pushedBefore)
        push.push()
        await pushing.value
        #expect(asked == [LGf("Send to %@ for the first time?", "example.com")])
        let head = try lab.run(lab.workspace, "rev-parse", "HEAD")
        #expect(try lab.run(lab.remote, "rev-parse", "main") == head)
        #expect(model.status?.notPushedCount == 0)

        // A second push to the same URL asks no second confirmation.
        try lab.write(GitLab.note, lab.text(GitLab.note) + "Another line.\n")
        let again = Task { await model.commit() }
        try #require(await whenShown { GitOpenSheets.commit }).commit()
        await again.value
        asked = []
        let second = Task { await model.push() }
        try #require(await whenShown { GitOpenSheets.push }).push()
        await second.value
        #expect(asked.isEmpty)
        #expect(try lab.run(lab.remote, "rev-parse", "main") == lab.run(lab.workspace, "rev-parse", "HEAD"))
    }

    @Test func aPullWithUncommittedChangesOffersACommitAndAConflictIsResolvedAndFinished() async throws {
        let (lab, workspace, model) = try await openGit()
        defer { closeGit(lab, workspace) }
        _ = await model.setAuthor(name: "Bob", email: "bob@example.com")
        GitWorkspaceModel.debugKeyFile = lab.key.path
        Alerts.answer = { alert in
            if alert.messageText == LGf("Trust the host key of %@?", "example.com") { return 1 }
            return 0
        }
        await model.refresh()
        _ = await model.chooseKey(for: try #require(model.remote?.url))
        // The other person changes the note and pushes.
        let theirs = lab.text(GitLab.note, in: lab.other).replacingOccurrences(of: "14 daily", with: "30 daily", options: [], range: nil)
        try lab.write(GitLab.note, theirs, in: lab.other)
        try lab.run(lab.other, "commit", "-q", "-am", "Theirs")
        try lab.run(lab.other, "push", "-q", "origin", "main")
        // This computer changes the same line and does not commit yet.
        let ours = lab.text(GitLab.note).replacingOccurrences(of: "14 daily", with: "7 daily", options: [], range: nil)
        try lab.write(GitLab.note, ours)

        var asked: [String] = []
        Alerts.answer = { alert in
            asked.append(alert.messageText)
            if alert.messageText == LGf("Trust the host key of %@?", "example.com") { return 1 }
            // "Add your changes to the history first": Cancel.
            return 1
        }
        await model.pull()
        #expect(asked.last == LG("Add your changes to the history first"))
        #expect(lab.text(GitLab.note) == ours)

        let committing = Task { await model.commit() }
        try #require(await whenShown { GitOpenSheets.commit }).commit()
        await committing.value
        asked = []
        await model.pull()
        #expect(model.status?.merging == true)
        // The sheet: the note's one section differs on both sides.
        let merge = try #require(GitMergeSheets.shared.model(workspace.id))
        #expect(merge.state?.choices.map(\.path) == [GitLab.note])
        #expect(merge.state?.choices.first?.choice.mine?.contains("7 daily") == true)
        #expect(merge.state?.choices.first?.choice.theirs?.contains("30 daily") == true)
        #expect(merge.state?.canFinish == false)
        for row in merge.state?.choices ?? [] { merge.pick(row.id, .theirs) }
        await merge.preview()
        #expect(merge.state?.canFinish == true)
        await merge.finish()
        #expect(model.status?.merging == false)
        #expect(lab.text(GitLab.note) == theirs)
        #expect(model.status?.notPushedCount == 2)
        #expect(model.counts?.notSent == 2 && model.counts?.changesWaiting == false)
    }

    @Test func aChangedHostKeyStopsWithBothFingerprintsAndIsNeverKept() async throws {
        let (lab, workspace, model) = try await openGit()
        defer { closeGit(lab, workspace) }
        GitWorkspaceModel.debugKeyFile = lab.key.path
        var alerts: [NSAlert] = []
        Alerts.answer = { alert in
            alerts.append(alert)
            return alert.messageText == LGf("Trust the host key of %@?", "example.com") ? 1 : 0
        }
        await model.refresh()
        _ = await model.chooseKey(for: try #require(model.remote?.url))
        await model.fetch()
        #expect(alerts.map(\.messageText) == [LGf("Trust the host key of %@?", "example.com")])
        let knownHosts = GitPlace.knownHosts
        let kept = try String(contentsOf: knownHosts, encoding: .utf8)

        // The server now shows another key.
        let other = "example.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGQ2NjYzMjE4YjJkNjVmZTQ5ZDk0NjQ5N2E0ZGM1"
        let script = try String(contentsOf: lab.ssh, encoding: .utf8).replacingOccurrences(of: GitLab.hostKey, with: other)
        try script.write(to: lab.ssh, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lab.ssh.path)
        alerts = []
        await model.fetch()
        let stop = try #require(alerts.first)
        #expect(alerts.count == 1)
        #expect(stop.messageText == LGf("The host key of %@ changed", "example.com"))
        #expect(stop.alertStyle == .critical)
        #expect(stop.buttons.map(\.title) == [LG("OK")])
        let facts = DebugBridge.accessoryFacts(of: stop)
        #expect(facts.contains { $0.hasPrefix("SHA256:") })
        #expect(facts.filter { $0.hasPrefix("SHA256:") }.count == 2)
        #expect(try String(contentsOf: knownHosts, encoding: .utf8) == kept)
    }

    /// ADR 0029 on a real repository: a save is one commit of its own file
    /// only, in the interface language, and the fetch by itself moves
    /// forward, waits, or leaves a diverged branch to a person.
    @Test func aSaveIsOneCommitOfItsFileAndTheFetchByItselfNeverMerges() async throws {
        let (lab, workspace, model) = try await openGit()
        defer { closeGit(lab, workspace) }
        _ = await model.setAuthor(name: "Alice", email: "alice@example.com")
        GitWorkspaceModel.debugKeyFile = lab.key.path
        Alerts.answer = { alert in alert.messageText == LGf("Trust the host key of %@?", "example.com") ? 1 : 0 }
        await model.refresh()
        _ = await model.chooseKey(for: try #require(model.remote?.url))
        await model.fetch()
        defer { GitAutos.shared.stop(workspace.id) }

        // A save of one note, with another file changed beside it.
        try lab.write("notes.txt", "not Leyline's\n")
        let before = try lab.run(lab.workspace, "rev-parse", "HEAD")
        let document = try #require(workspace.core.document(path: GitLab.note))
        guard case let .saved(_, _, read) = await NoteWrites.shared.save(
            workspace.core, path: GitLab.note, text: document.markdown + "\nA line from a save.\n", base: document.version, accept: false)
        else { throw CocoaError(.fileWriteUnknown) }
        WorkspaceStore.shared.replace(workspace.id, with: read)
        let auto = GitAutos.shared.auto(workspace.id)
        await auto.settled()
        #expect(try lab.run(lab.workspace, "rev-list", "--count", "\(before)..HEAD") == "1")
        #expect(try lab.run(lab.workspace, "show", "--name-only", "--format=", "HEAD") == GitLab.note)
        let message = try lab.run(lab.workspace, "log", "-1", "--format=%B")
        #expect(message == LGf("Change note %@", D(document.reference.title)))
        #expect(try lab.run(lab.workspace, "log", "-1", "--format=%an <%ae>") == "Alice <alice@example.com>")
        #expect(try lab.run(lab.workspace, "status", "--porcelain").contains("?? notes.txt"))
        #expect(model.status?.notPushedCount == 1)
        #expect(GitDebug.lineState(workspace.id).contains("state=notSent:1 action=send"))

        // Another person's commit is fast-forwarded: the workspace shows it.
        func sync() async {
            while auto.syncing { try? await Task.sleep(for: .milliseconds(20)) }
            await auto.syncOnce()
        }
        try lab.run(lab.other, "pull", "-q", "--ff-only", "origin", "main")
        let other = "spaces/lab/notes/router01.md"
        try lab.write(other, lab.text(other, in: lab.other) + "\nTheirs.\n", in: lab.other)
        try lab.run(lab.other, "commit", "-q", "-am", "Theirs")
        try lab.run(lab.other, "push", "-q", "origin", "main")
        // Diverged: this computer has a commit the server lacks.
        await sync()
        #expect(!auto.paused)
        let heads = try lab.run(lab.workspace, "rev-list", "--count", "HEAD")
        #expect(try lab.run(lab.workspace, "rev-parse", "HEAD") != lab.run(lab.workspace, "rev-parse", "origin/main"))
        #expect(try lab.run(lab.workspace, "rev-list", "--merges", "--count", "HEAD") == "0")
        #expect(try lab.run(lab.workspace, "rev-list", "--count", "HEAD") == heads)
        #expect(GitDebug.lineState(workspace.id).contains("state=diverged action=get"))
        #expect(lab.text(other) == lab.text(other, in: lab.other).replacingOccurrences(of: "\nTheirs.\n", with: ""))

        // Merge by hand, push, and the next commit of the other person is
        // fast-forwarded by itself.
        _ = try lab.run(lab.workspace, "-c", "user.name=Alice", "-c", "user.email=alice@example.com", "merge", "-q", "--no-edit", "origin/main")
        // To the bare repository's path: the workspace's `origin` is an
        // ssh:// URL that only the stand-in ssh answers.
        try lab.run(lab.workspace, "push", "-q", lab.remote.path, "main:main")
        try lab.run(lab.other, "pull", "-q", "--ff-only", "origin", "main")
        try lab.write(other, lab.text(other, in: lab.other) + "\nMore.\n", in: lab.other)
        try lab.run(lab.other, "commit", "-q", "-am", "More")
        try lab.run(lab.other, "push", "-q", "origin", "main")
        await sync()
        #expect(try lab.run(lab.workspace, "rev-parse", "HEAD") == lab.run(lab.remote, "rev-parse", "main"))
        #expect(lab.text(other).hasSuffix("More.\n"))
        #expect(workspace.core.document(path: other)?.markdown.hasSuffix("More.\n") == true)
        #expect(auto.lastFetch != nil)

        // A tracked file with an uncommitted change: the commits wait.
        try lab.run(lab.other, "pull", "-q", "--ff-only", "origin", "main")
        try lab.write(other, lab.text(other, in: lab.other) + "\nAgain.\n", in: lab.other)
        try lab.run(lab.other, "commit", "-q", "-am", "Again")
        try lab.run(lab.other, "push", "-q", "origin", "main")
        let mine = lab.text(other) + "\nUncommitted.\n"
        try lab.write(other, mine)
        let waitingHead = try lab.run(lab.workspace, "rev-parse", "HEAD")
        await sync()
        #expect(try lab.run(lab.workspace, "rev-parse", "HEAD") == waitingHead)
        #expect(lab.text(other) == mine)
        #expect(auto.waitingPaths == [other])
        #expect(GitDebug.lineState(workspace.id).contains("state=waitingForFiles action=get"))
    }

    @Test func aFetchByItselfThatWaitsNeverHoldsASaveAndAFetchByHandEndsIt() async throws {
        let (lab, workspace, model) = try await openGit()
        defer { closeGit(lab, workspace) }
        _ = await model.setAuthor(name: "Alice", email: "alice@example.com")
        GitWorkspaceModel.debugKeyFile = lab.key.path
        Alerts.answer = { alert in alert.messageText == LGf("Trust the host key of %@?", "example.com") ? 1 : 0 }
        await model.refresh()
        _ = await model.chooseKey(for: try #require(model.remote?.url))
        await model.fetch()
        defer { GitAutos.shared.stop(workspace.id) }

        // The server's host resolves but does not answer.
        let answering = try String(contentsOf: lab.ssh, encoding: .utf8)
        let hanging = lab.base.appendingPathComponent("hanging")
        let silent = answering.replacingOccurrences(
            of: "exec /bin/sh -c \"$1\"", with: "touch '\(hanging.path)'\nsleep 30\nexit 255")
        #expect(silent != answering)
        try silent.write(to: lab.ssh, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lab.ssh.path)
        let auto = GitAutos.shared.auto(workspace.id)
        let fetching = Task { await auto.syncOnce() }
        for _ in 0 ..< 500 where !FileManager.default.fileExists(atPath: hanging.path) {
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(FileManager.default.fileExists(atPath: hanging.path))

        // A save is written and committed while the fetch waits.
        let before = try lab.run(lab.workspace, "rev-parse", "HEAD")
        let started = Date()
        let document = try #require(workspace.core.document(path: GitLab.note))
        guard case let .saved(_, _, read) = await NoteWrites.shared.save(
            workspace.core, path: GitLab.note, text: document.markdown + "\nWhile the fetch waits.\n", base: document.version, accept: false)
        else { throw CocoaError(.fileWriteUnknown) }
        WorkspaceStore.shared.replace(workspace.id, with: read)
        await auto.settled()
        #expect(Date().timeIntervalSince(started) < 10)
        #expect(auto.syncing)
        #expect(try lab.run(lab.workspace, "rev-list", "--count", "\(before)..HEAD") == "1")

        // A fetch by hand ends the waiting fetch by itself first, then runs.
        try answering.write(to: lab.ssh, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lab.ssh.path)
        await model.fetch()
        await fetching.value
        #expect(Date().timeIntervalSince(started) < 20)
        #expect(!auto.syncing)
        #expect(!auto.paused)
        #expect(model.notice == LG("Checked. The list of changes from others is up to date."))
    }

    @Test func aBrokenLinkOffersTheRenameGitRecordedMarkedAsFromGit() async throws {
        let (lab, workspace, model) = try await openGit()
        defer { closeGit(lab, workspace) }
        let linking = "spaces/lab/notes/linking.md"
        try lab.write(linking, "# Linking\n\nSee [backups](backups.md).\n")
        try lab.run(lab.workspace, "add", linking)
        try lab.run(lab.workspace, "commit", "-q", "-m", "Link")
        try lab.run(lab.workspace, "mv", GitLab.note, "spaces/lab/notes/backup-plan.md")
        try lab.run(lab.workspace, "commit", "-q", "-m", "Rename")
        #expect(await WorkspaceStore.shared.reload(workspace.id))
        await model.refresh()
        let link = try #require(workspace.core.noteLinks(note: linking)?.first)
        guard case let .broken(_, plain) = link.state else {
            Issue.record("the link is not broken: \(link.state)")
            return
        }
        #expect(plain.isEmpty)
        let found = await GitRenames.suggestions(note: linking, link: link, plain: plain, in: workspace)
        #expect(found.paths == ["spaces/lab/notes/backup-plan.md"])
        #expect(found.fromGit == "spaces/lab/notes/backup-plan.md")
        #expect(GitRenames.title("spaces/lab/notes/backup-plan.md", in: found)
            == LGf("%@ (renamed, as the history shows)", "spaces/lab/notes/backup-plan.md"))
    }
}

/// The key panel opens where ssh keeps keys, so a person does not have to
/// find the hidden folder. The test reads what the panel is set up with and
/// makes no panel: the CI runner has no GUI session.
@Suite struct PublicKeyPanelTests {
    @MainActor @Test func thePanelStartsInTheSSHFolder() {
        let setup = PublicKeyPanel.Setup()
        #expect(setup.directoryURL.path == FileManager.default.homeDirectoryForCurrentUser.path + "/.ssh")
        #expect(setup.showsHiddenFiles)
        #expect(setup.canChooseFiles && !setup.canChooseDirectories && !setup.allowsMultipleSelection)
        #expect(!setup.resolvesAliases)
        #expect(setup.allowedContentTypes.map(\.preferredFilenameExtension) == ["pub"])
    }
}
