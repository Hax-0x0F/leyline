import Foundation
import LeylineFFI
import Testing
@testable import Leyline

/// Making a workspace (issue #70) and the example's copy (issue #72), in
/// temporary folders. The core's tests cover the workspace file itself.
struct NewWorkspaceTests {
    private let example = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("fixtures/example-workspace")

    private func temporary() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("leyline-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Every file below a folder with its bytes.
    private func files(_ root: URL) throws -> [String: Data] {
        var found: [String: Data] = [:]
        // The temporary folder is behind a link (/var is /private/var).
        let base = root.resolvingSymlinksInPath().path
        let walk = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]))
        for case let url as URL in walk where (try url.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true {
            found[String(url.resolvingSymlinksInPath().path.dropFirst(base.count))] = try Data(contentsOf: url)
        }
        return found
    }

    @Test func theFirstOpenCopiesTheExampleAndLaterOnesFindTheCopy() throws {
        let documents = try temporary()
        defer { try? FileManager.default.removeItem(at: documents) }
        let before = try files(example)
        guard case let .success(.copied(first)) = ExampleCopy.prepare(example: example, in: documents) else {
            Issue.record("the first open did not copy")
            return
        }
        #expect(first.lastPathComponent == "Leyline Example")
        #expect(try files(first) == before)
        guard case let .success(.opened(second)) = ExampleCopy.prepare(example: example, in: documents) else {
            Issue.record("the second open did not find the copy")
            return
        }
        #expect(second == first)
        #expect(try FileManager.default.contentsOfDirectory(atPath: documents.path) == ["Leyline Example"])
        #expect(try files(example) == before, "the example is never changed")
    }

    @Test func aFolderWithTheCopysNameThatIsNotTheCopyIsLeftAlone() throws {
        let documents = try temporary()
        defer { try? FileManager.default.removeItem(at: documents) }
        let other = documents.appendingPathComponent("Leyline Example")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
        try Data("mine\n".utf8).write(to: other.appendingPathComponent("notes.txt"))
        // Another workspace, with another id, under the next name.
        let workspace = documents.appendingPathComponent("Leyline Example 2")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: false)
        try Data("schema: leyline/v0\nkind: workspace\nid: dddddddd-0000-4000-8000-000000000001\nname: Mine\n".utf8)
            .write(to: workspace.appendingPathComponent("leyline.yml"))
        let mine = try files(documents)
        guard case let .success(.copied(copy)) = ExampleCopy.prepare(example: example, in: documents) else {
            Issue.record("the example was not copied")
            return
        }
        #expect(copy.lastPathComponent == "Leyline Example 3")
        var now = try files(documents)
        now = now.filter { !$0.key.hasPrefix("/Leyline Example 3/") }
        #expect(now == mine, "the other folders are not touched")
    }

    @Test func theCopyCanBeWrittenAndTheBundleIsNotOpened() async throws {
        let documents = try temporary()
        defer { try? FileManager.default.removeItem(at: documents) }
        guard case let .success(.copied(copy)) = ExampleCopy.prepare(example: example, in: documents) else {
            Issue.record("the example was not copied")
            return
        }
        let core = try openWorkspace(path: copy.path, limits: defaultLimits())
        #expect(core.noteWriting().refusal == nil)
        #expect(ExampleCopy.inBundle(Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/Example Workspace")))
        #expect(!ExampleCopy.inBundle(copy))
    }

    @MainActor @Test func aFolderWithoutAWorkspaceFileIsNotOpenedButOffered() async throws {
        let dir = try temporary()
        defer { try? FileManager.default.removeItem(at: dir) }
        guard case let .failure(failure) = await WorkspaceStore.shared.open(dir) else {
            Issue.record("a folder without leyline.yml opened")
            return
        }
        #expect(failure.noWorkspaceFile)
        #expect(WorkspaceStore.shared.workspace(at: dir) == nil)
    }

    @Test func aNewWorkspaceIsWrittenAndATakenFolderIsRefused() async throws {
        let parent = try temporary()
        defer { try? FileManager.default.removeItem(at: parent) }
        guard case let .success(folder) = await NewWorkspace.create(in: parent, newFolder: "Home lab", name: "Home lab") else {
            Issue.record("the workspace was not created")
            return
        }
        #expect(folder.lastPathComponent == "Home lab")
        let core = try openWorkspace(path: folder.path, limits: defaultLimits())
        #expect(core.info().name == "Home lab")
        guard case let .failure(failure) = await NewWorkspace.create(in: parent, newFolder: "Home lab", name: "Other") else {
            Issue.record("a taken folder was used")
            return
        }
        #expect(failure.message.contains("Home lab"))
        #expect(try openWorkspace(path: folder.path, limits: defaultLimits()).info().name == "Home lab")
    }

    @MainActor @Test func aNameOfOnlySpacesFallsBack() {
        #expect(NewWorkspace.name("  ", fallback: "x") == "x")
        #expect(NewWorkspace.name(" Lab ", fallback: "x") == "Lab")
    }
}
