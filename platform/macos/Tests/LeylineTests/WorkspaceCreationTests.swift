import Foundation
import LeylineFFI
import Testing
@testable import Leyline

/// Making, cloning, renaming and removing workspaces in the shell (ADR
/// 0030), in temporary folders. The core's tests cover git init, the
/// clone's checks and the rename itself.
struct WorkspaceCreationTests {
    private func temporary() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("leyline-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// The workspace catalogue, with its English and Polish text.
    private func catalogue() throws -> [String: [String: Any]] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/Leyline/Resources/Workspaces.xcstrings")
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        return json?["strings"] as? [String: [String: Any]] ?? [:]
    }

    /// A child process keeps the signal mask of the thread that starts it,
    /// and Swift's worker threads block SIGTERM: git's `ssh` and
    /// `upload-pack` then ignored the SIGTERM that git sends when it stops.
    @Test func gitCallsRunWithNoSignalBlockedAndTheMaskComesBack() {
        var term = sigset_t()
        sigemptyset(&term)
        sigaddset(&term, SIGTERM)
        var before = sigset_t()
        pthread_sigmask(SIG_BLOCK, &term, &before)
        defer { pthread_sigmask(SIG_SETMASK, &before, nil) }
        func blocked() -> Bool {
            var now = sigset_t()
            pthread_sigmask(SIG_BLOCK, nil, &now)
            return sigismember(&now, SIGTERM) == 1
        }
        #expect(blocked())
        let inside = withSignalsUnblocked { blocked() }
        #expect(!inside)
        #expect(blocked())
    }

    @MainActor @Test func aRemoteWithAPasswordIsNamedForTheGitLine() {
        // Its own words, not the general failure's and not the SSH-only text.
        let text = GitText.failure(.PasswordInUrl)
        #expect(!text.isEmpty)
        #expect(text != GitText.failure(.UnsupportedRemote(url: "ssh://example.com/x")))
        #expect(text != GitText.failure(.Failed(message: "")))
    }

    @Test func everyStringOfTheWorkspaceFlowsHasPolishText() throws {
        let strings = try catalogue()
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/Leyline")
        let pattern = try NSRegularExpression(pattern: #"\bLWSf?\("((?:[^"\\]|\\.)*)""#)
        var used = Set<String>()
        for name in try FileManager.default.contentsOfDirectory(atPath: sources.path) where name.hasSuffix(".swift") {
            let text = try String(contentsOf: sources.appendingPathComponent(name), encoding: .utf8)
            for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                if let range = Range(match.range(at: 1), in: text) { used.insert(String(text[range])) }
            }
        }
        #expect(!used.isEmpty)
        for key in used {
            let pl = ((strings[key]?["localizations"] as? [String: Any])?["pl"] as? [String: Any])?["stringUnit"] as? [String: Any]
            #expect((pl?["value"] as? String)?.isEmpty == false, "no Polish text for \(key)")
        }
    }

    @MainActor @Test func everyRefusalOfAClonesTreeNamesWhatAndWhere() {
        let problems: [CloneProblemKind] = [
            .symbolicLink, .submodule, .submoduleFile, .gitName, .notAFile, .unsafeName, .pathTooLong,
            .sameName, .tooLarge, .noWorkspaceFile, .notAWorkspace,
        ]
        for problem in problems where problem != .noWorkspaceFile {
            let text = WorkspaceCreation.refusal(problem, path: "docs/link", other: "Docs/link")
            #expect(text.contains("docs/link"), "\(problem): \(text)")
        }
        #expect(WorkspaceCreation.refusal(.sameName, path: "x/a", other: "X/A").contains("X/A"))
        #expect(WorkspaceCreation.text(.Refused(problem: .symbolicLink, path: "docs/link", other: nil))
            == WorkspaceCreation.refusal(.symbolicLink, path: "docs/link", other: nil))
        #expect(!WorkspaceCreation.text(.EmptyRemote).isEmpty)
    }

    @Test func aClonesFolderIsNamedAfterTheAddress() {
        #expect(AppDelegate.suggestedName("example.com:team/lab.git") == "lab")
        #expect(AppDelegate.suggestedName("ssh://example.com:2222/srv/git/Home lab.git") == "Home lab")
        #expect(AppDelegate.suggestedName("example.com:.git") == L("Untitled Workspace"))
    }

    @MainActor @Test func aNewLeylineFileOpensWithItsName() async throws {
        let dir = try temporary()
        defer { try? FileManager.default.removeItem(at: dir) }
        let created = try createFileWorkspace(path: dir.path, fileName: "Lab.leyline", name: "Lab", limits: defaultLimits())
        #expect(created.path.hasSuffix("/Lab.leyline"))
        guard case let .success(workspace) = await WorkspaceStore.shared.open(URL(fileURLWithPath: created.path)) else {
            Issue.record("the new file did not open")
            return
        }
        defer { WorkspaceStore.shared.close(workspace.id) }
        #expect(workspace.isFile)
        #expect(workspace.name == "Lab")
        #expect(throws: ObjectWriteError.self) {
            try createFileWorkspace(path: dir.path, fileName: "Lab.leyline", name: "Other", limits: defaultLimits())
        }
    }

    @MainActor @Test func aRenameKeepsTheFolderAndCommitsAsASave() async throws {
        let dir = try temporary()
        defer { try? FileManager.default.removeItem(at: dir) }
        guard case let .success(folder) = await NewWorkspace.create(in: dir, newFolder: "Lab", name: "Lab") else {
            Issue.record("not created")
            return
        }
        guard case let .success(workspace) = await WorkspaceStore.shared.open(folder) else {
            Issue.record("not opened")
            return
        }
        defer { WorkspaceStore.shared.close(workspace.id) }
        let base = try #require(workspace.core.workspaceFileVersion())
        guard case let .saved(_, _, _, read) = await NoteWrites.shared.renameWorkspace(workspace.core, name: "Lab two", base: base) else {
            Issue.record("not renamed")
            return
        }
        #expect(read.tree.workspace.name == "Lab two")
        let change = try #require(read.core.takeSavedChange())
        #expect(change.kind == .workspace)
        #expect(change.paths == ["leyline.yml"])
        #expect(GitSaveMessage.line(change) == WorkspaceCreation.renameMessage("Lab two"))
        #expect(FileManager.default.fileExists(atPath: folder.path), "the folder keeps its name")
    }

    @MainActor @Test func theRemovalAlertNamesWhatGoesAndThatTheRemoteKeepsItsCopy() async throws {
        let dir = try temporary()
        defer { try? FileManager.default.removeItem(at: dir) }
        guard case let .success(folder) = await NewWorkspace.create(in: dir, newFolder: "Lab", name: "Lab"),
              case let .success(workspace) = await WorkspaceStore.shared.open(folder)
        else {
            Issue.record("not made")
            return
        }
        defer { WorkspaceStore.shared.close(workspace.id) }
        let git = AppDelegate.removalText(workspace, git: true, notSent: 2, drafts: 1)
        #expect(git.contains(folder.path))
        #expect(git.contains(LWS("The copy on the remote stays.")))
        #expect(git.contains("2"))
        let plain = AppDelegate.removalText(workspace, git: false, notSent: 0, drafts: 0)
        #expect(!plain.contains(LWS("The copy on the remote stays.")))
    }

    @MainActor @Test func forgetRemovesTheItemOfThisLocationOnly() throws {
        let store = MemoryLocalState(seed: nil)
        try store.save(service: "s", account: "other", label: "", bytes: Data("{}".utf8))
        try store.save(service: "s", account: "mine", label: "", bytes: Data("{}".utf8))
        try store.delete(service: "s", account: "mine")
        #expect(try store.load(service: "s", account: "mine") == nil)
        #expect(try store.load(service: "s", account: "other") != nil)
    }

    @MainActor @Test func onlyAFolderWorkspaceWithoutGitIsOfferedARepository() async throws {
        let dir = try temporary()
        defer { try? FileManager.default.removeItem(at: dir) }
        guard case let .success(folder) = await NewWorkspace.create(in: dir, newFolder: "Lab", name: "Lab"),
              case let .success(workspace) = await WorkspaceStore.shared.open(folder)
        else {
            Issue.record("not made")
            return
        }
        defer { WorkspaceStore.shared.close(workspace.id) }
        #expect(AppDelegate.mayMakeRepository(workspace))
    }
}
