import AppKit
import Foundation
import LeylineFFI
import LeylineKit
import Testing
@testable import Leyline

// `.leyline` files (ADR 0015), built when the tests run from copies of the
// example workspace. In the serialized suite of the note editing tests:
// they answer alerts through `Alerts.answer`, which is shared.
extension NoteEditingTests {
    static let fileNote = "spaces/lab/notes/backups.md"

    /// The store of bases and backups for the tests, outside every test's
    /// folder: the core refuses a store in the file's folder or above it.
    static func useTestFileStore() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("leyline-test-file-store")
        setenv("LEYLINE_TEST_FILE_STORE", folder.path, 0)
    }

    /// Makes `<root>/file/lab.leyline` from a copy of the example workspace,
    /// changed by `prepare` first: stored entries, `leyline.yml` at the top,
    /// no `.DS_Store`.
    static func makeFile(prepare: (URL) throws -> Void = { _ in }) throws -> (root: URL, file: URL) {
        useTestDrafts()
        useTestFileStore()
        let example = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("fixtures/example-workspace")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("leyline-test-\(UUID().uuidString)")
        let source = root.appendingPathComponent("source")
        let folder = root.appendingPathComponent("file")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: example, to: source)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try prepare(source)
        let file = folder.appendingPathComponent("lab.leyline")
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.currentDirectoryURL = source
        zip.arguments = ["-q", "-0", "-X", "-D", "-r", file.path, ".", "-x", "*.DS_Store"]
        try zip.run()
        zip.waitUntilExit()
        guard zip.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
        return (root, file)
    }

    static func closeFile(_ root: URL, _ workspace: LoadedWorkspace?) {
        Alerts.answer = nil
        if let workspace {
            if let drafts = workspace.drafts { for draft in drafts.list() { try? drafts.remove(note: draft.note) } }
            WorkspaceStore.shared.close(workspace.id)
        }
        try? FileManager.default.removeItem(at: root)
    }

    @Test func aLeylineFileOpensAndCanBeWritten() async throws {
        let (root, url) = try Self.makeFile()
        guard case let .success(workspace) = await WorkspaceStore.shared.open(url) else { throw CocoaError(.fileReadUnknown) }
        defer { Self.closeFile(root, workspace) }
        // The fixture itself must open writable, or every other test of
        // saving would test a read-only file.
        #expect(workspace.isFile)
        #expect(workspace.writing.refusal == nil)
        #expect(workspace.tree.spaces.contains { $0.folder == "lab" })
        #expect(workspace.core.document(path: Self.fileNote)?.editable == true)
        #expect(workspace.volume?.kind == .local)
        #expect(workspace.leftovers.isEmpty)
        // The bar names the file and who gets a change.
        let place = NoteText.place(path: Self.fileNote, in: workspace)
        #expect(place.contains("lab.leyline"))
        #expect(place.contains(FileText.audience))
        // A folder is still a folder.
        #expect(!FilePlace.isFile(root.appendingPathComponent("source")))
        #expect(FilePlace.isFile(url))
    }

    @Test func aFileEncryptedWithAgeIsRefusedInADR0024sWords() async throws {
        let (root, url) = try Self.makeFile()
        defer { Self.closeFile(root, nil) }
        try Data("age-encryption.org/v1\n-> X25519 c3ludGhldGlj\nAAAA\n--- AAAA\n".utf8).write(to: url)
        guard case let .failure(failure) = await WorkspaceStore.shared.open(url) else {
            Issue.record("an encrypted file opened")
            return
        }
        #expect(failure.message == LF("This file uses encryption that this version of Leyline cannot read. Update Leyline."))
    }

    @Test func aFileWithAFileOutsideTheLayoutOpensReadOnlyWithTheReason() async throws {
        let (root, url) = try Self.makeFile { source in
            try Data("synthetic\n".utf8).write(to: source.appendingPathComponent("notes-outside.txt"))
        }
        guard case let .success(workspace) = await WorkspaceStore.shared.open(url) else { throw CocoaError(.fileReadUnknown) }
        defer { Self.closeFile(root, workspace) }
        guard case let .readOnly(reasons) = workspace.writing.refusal else {
            Issue.record("the file opened writable")
            return
        }
        #expect(reasons.contains(.notRead))
        #expect(NoteText.refusal(.readOnly(reasons: reasons)).contains(FileText.readOnly(reasons)))
        #expect(ObjectText.refusal(.readOnly(reasons: reasons)).contains(FileText.readOnly(reasons)))
        // The notice says why, as text, once the file is open.
        var titles: [String] = []
        Alerts.answer = { alert in
            titles.append(alert.messageText + " " + alert.informativeText)
            return 0
        }
        await FileNotices.afterOpen(workspace, window: nil)
        #expect(titles.contains { $0.contains("lab.leyline") && $0.contains(FileText.readOnly(reasons)) })
    }

    @Test func aFileInASyncedFolderIsSaidOnce() async throws {
        let (root, url) = try Self.makeFile()
        // Syncthing's default marker in a folder above the file.
        try Data().write(to: root.appendingPathComponent(".stfolder"))
        guard case let .success(workspace) = await WorkspaceStore.shared.open(url) else { throw CocoaError(.fileReadUnknown) }
        defer { Self.closeFile(root, workspace) }
        #expect(workspace.volume?.kind == .synced)
        var shown: [String] = []
        Alerts.answer = { alert in
            shown.append(alert.messageText)
            return 0
        }
        await FileNotices.afterOpen(workspace, window: nil)
        await FileNotices.afterOpen(workspace, window: nil)
        #expect(shown == [LFf("“%@” is in a synced folder", "lab.leyline")])
    }
}

/// The catalogue of `.leyline` files: every string the code uses is in it,
/// in Polish too, with the same format arguments.
@Suite struct SingleFileCatalogueTests {
    private static let macos = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    @Test func everyStringIsInTheCatalogueWithPolish() throws {
        let url = Self.macos.appendingPathComponent("Sources/Leyline/Resources/SingleFile.xcstrings")
        let catalogue = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        let strings = catalogue?["strings"] as? [String: [String: Any]] ?? [:]
        #expect(strings.count > 20)
        for (key, entry) in strings {
            let pl = ((entry["localizations"] as? [String: Any])?["pl"] as? [String: Any])?["stringUnit"] as? [String: Any]
            let value = pl?["value"] as? String ?? ""
            #expect(!value.isEmpty, "\(key)")
            let args = { (s: String) in s.matches(of: /%(\d\$)?(@|lld|d)/).count }
            #expect(args(key) == args(value), "\(key)")
        }
        // Every key that the code asks for.
        let sources = Self.macos.appendingPathComponent("Sources/Leyline")
        let files = try FileManager.default.contentsOfDirectory(at: sources, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            for match in text.matches(of: /\bLFf?\(\s*"((?:[^"\\]|\\.)*)"/) {
                #expect(strings[String(match.1)] != nil, "\(file.lastPathComponent): \(match.1)")
            }
        }
    }
}
