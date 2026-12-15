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
        #expect(place.line.contains("lab.leyline"))
        #expect(place.help == FileText.audience)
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

/// Notes in a `.leyline` file: saved through the file, conflicts that are
/// never overwritten, Save a Copy, and deleting for good.
extension NoteEditingTests {
    /// Opens the test file with a tab on its note.
    func openFileNote() async throws -> (URL, URL, LoadedWorkspace, DocumentTabController) {
        let (root, url) = try Self.makeFile()
        guard case let .success(workspace) = await WorkspaceStore.shared.open(url),
              let document = workspace.core.document(path: Self.fileNote)
        else { throw CocoaError(.fileReadUnknown) }
        let tab = DocumentTabController(document: document, workspaceID: workspace.id, actions: ViewActions())
        _ = tab.view
        return (root, url, workspace, tab)
    }

    /// A file's entry, read from the archive on disk; `nil` if it has none.
    static func entry(_ url: URL, _ path: String) -> String? {
        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        unzip.arguments = ["-p", url.path, path]
        let pipe = Pipe()
        unzip.standardOutput = pipe
        unzip.standardError = Pipe()
        guard (try? unzip.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        unzip.waitUntilExit()
        return unzip.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
    }

    /// Another computer changes the file on disk: a second open of the same
    /// path, with a store of its own, adds a note and saves. With this
    /// computer's store, its save would be a version this computer kept,
    /// which a conflict reports as an older version put back.
    static func changeElsewhere(_ url: URL, note: String = "spaces/lab/notes/elsewhere.md") throws {
        let store = url.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("other-store")
        let other = try openFile(path: url.path, storePath: store.path, backups: 5, limits: defaultLimits())
        let change = try other.noteChange(path: note, text: "# Elsewhere\n\nSynthetic.\n", baseVersion: nil, acceptSuspectedSecrets: false)
        _ = try other.save(change: change)
    }

    @Test func aFileThatCannotBeWrittenSaysSoInTheBars() async throws {
        let (root, url) = try Self.makeFile()
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: url.path)
        guard case let .success(workspace) = await WorkspaceStore.shared.open(url) else { throw CocoaError(.fileReadUnknown) }
        defer { Self.closeFile(root, workspace) }
        #expect(workspace.volume?.blocked == .unsafe(kind: .readOnlyFile))
        #expect(FileText.place(path: Self.fileNote, in: workspace).notice == LF("The file is read-only, so only a copy can be saved."))
    }

    @Test func aNoteIsSavedInTheFile() async throws {
        let (root, url, workspace, tab) = try await openFileNote()
        defer { Self.closeFile(root, workspace) }
        tab.beginEditing()
        tab.debugSetText("# Backups\n\nSaved in the file.\n", append: false)
        #expect(await tab.save() == .saved)
        #expect(!tab.editing)
        #expect(Self.entry(url, Self.fileNote) == "# Backups\n\nSaved in the file.\n")
        // A second save goes through the same open file.
        tab.beginEditing()
        tab.debugSetText("# Backups\n\nSaved again.\n", append: false)
        #expect(await tab.save() == .saved)
        #expect(Self.entry(url, Self.fileNote) == "# Backups\n\nSaved again.\n")
    }

    @Test func aChangeOnDiskIsNeverOverwrittenAndReapplyKeepsTheText() async throws {
        let (root, url, workspace, tab) = try await openFileNote()
        defer { Self.closeFile(root, workspace) }
        tab.beginEditing()
        tab.debugSetText("# Backups\n\nMine.\n", append: false)
        try Self.changeElsewhere(url)
        let onDisk = try Data(contentsOf: url)
        var asked: [String] = []
        Alerts.answer = { alert in
            asked.append(alert.messageText + "\n" + alert.informativeText + "\n" + alert.buttons.map(\.title).joined(separator: "|"))
            return 0 // Reapply My Changes
        }
        #expect(await tab.save() == .notSaved)
        // Nothing was overwritten; the comparison names the note added on
        // disk and the note changed here, in words.
        #expect(try Data(contentsOf: url) == onDisk)
        let text = asked.first ?? ""
        #expect(text.contains(LFf("“%@” changed on disk", "lab.leyline")))
        #expect(text.contains(LFf("Note %@", "spaces/lab/notes/elsewhere.md") + ": " + LF("changed on disk")))
        #expect(text.contains(LF("changed by you")))
        #expect(text.contains(LF("Reapply My Changes")) && text.contains(LF("Save a Copy…")) && text.contains(LF("Keep Editing")))
        // Reapply: the file is open again as it is on disk, the text waits
        // in the editor, and only Save writes it.
        #expect(tab.editing && tab.reapplied)
        #expect(tab.editor?.string == "# Backups\n\nMine.\n")
        #expect(Self.entry(url, Self.fileNote) != "# Backups\n\nMine.\n")
        #expect(await tab.save() == .saved)
        #expect(Self.entry(url, Self.fileNote) == "# Backups\n\nMine.\n")
        #expect(Self.entry(url, "spaces/lab/notes/elsewhere.md") != nil)
    }

    @Test func reloadDiscardsTheChangeAndShowsTheFileOnDisk() async throws {
        let (root, url, workspace, tab) = try await openFileNote()
        defer { Self.closeFile(root, workspace) }
        tab.beginEditing()
        tab.debugSetText("# Backups\n\nDiscarded.\n", append: false)
        try Self.changeElsewhere(url)
        Alerts.answer = { _ in 2 } // Reload and Discard My Changes
        #expect(await tab.save() == .discarded)
        #expect(!tab.editing)
        #expect(WorkspaceStore.shared.workspace(workspace.id)?.core.document(path: "spaces/lab/notes/elsewhere.md") != nil)
        #expect(Self.entry(url, Self.fileNote)?.contains("Discarded.") == false)
    }

    @Test func aConflictCanBeSavedAsACopyThatNeverReplacesAFile() async throws {
        let (root, url, workspace, tab) = try await openFileNote()
        defer { Self.closeFile(root, workspace) }
        tab.beginEditing()
        tab.debugSetText("# Backups\n\nIn the copy.\n", append: false)
        try Self.changeElsewhere(url)
        let onDisk = try Data(contentsOf: url)
        let copy = url.deletingLastPathComponent().appendingPathComponent("lab copy.leyline")
        // A file at the chosen place is refused, then another name is asked
        // for (here: none, so nothing is saved).
        try Data("synthetic".utf8).write(to: copy)
        FileSaveFlow.nextCopy = copy
        var titles: [String] = []
        Alerts.answer = { alert in
            titles.append(alert.messageText)
            return alert.messageText == LFf("“%@” changed on disk", "lab.leyline") ? 1 : 0
        }
        #expect(await tab.save() == .notSaved)
        #expect(titles.contains(LFf("“%@” is already there", "lab copy.leyline")))
        #expect(try Data(contentsOf: copy) == Data("synthetic".utf8))
        try FileManager.default.removeItem(at: copy)
        FileSaveFlow.nextCopy = copy
        var saved: NSAlert?
        Alerts.answer = { alert in
            if alert.messageText == LFf("“%@” changed on disk", "lab.leyline") { return 1 } // Save a Copy…
            saved = alert
            return 0 // OK
        }
        #expect(await tab.save() == .saved)
        // The alert says where the copy is and has only OK: the copy has the
        // id of the file that is open, so Leyline does not offer to open it
        // beside it (a second copy is refused, issue #90).
        #expect(saved?.messageText == LF("A copy was saved"))
        #expect(saved?.buttons.map(\.title) == [LF("OK")])
        #expect(saved?.informativeText.contains("lab copy.leyline") == true)
        #expect(!tab.editing)
        #expect(Self.entry(copy, Self.fileNote) == "# Backups\n\nIn the copy.\n")
        #expect(try Data(contentsOf: url) == onDisk)
    }

    @Test func anOlderVersionPutBackIsSaidAndOnlyACopyIsOffered() async throws {
        let (root, url, workspace, tab) = try await openFileNote()
        defer { Self.closeFile(root, workspace) }
        let original = try Data(contentsOf: url)
        tab.beginEditing()
        tab.debugSetText("# Backups\n\nFirst save.\n", append: false)
        #expect(await tab.save() == .saved)
        // A sync tool puts the version from before the save back.
        try original.write(to: url)
        tab.beginEditing()
        tab.debugSetText("# Backups\n\nSecond save.\n", append: false)
        var asked: [NSAlert] = []
        Alerts.answer = { alert in
            asked.append(alert)
            return 1 // Keep Editing
        }
        #expect(await tab.save() == .notSaved)
        #expect(asked.first?.messageText == LFf("An older version of “%@” is on disk", "lab.leyline"))
        #expect(asked.first?.buttons.map(\.title) == [LF("Save a Copy…"), LF("Keep Editing")])
        // What differs on disk is then a saved change that the older
        // version lacks, never "changed on disk".
        #expect(FileText.outcome(.theirs, restoredOlder: true) == LF("older on disk: a saved change is missing there"))
        #expect(FileText.outcome(.theirs) == LF("changed on disk"))
        #expect(try Data(contentsOf: url) == original)
        #expect(tab.editing)
    }

    @Test func deletingANoteInAFileIsFinalAndSaysSo() async throws {
        let (root, url, workspace, tab) = try await openFileNote()
        defer { Self.closeFile(root, workspace) }
        #expect(!tab.canMove)
        var asked: [NSAlert] = []
        Alerts.answer = { alert in
            asked.append(alert)
            return 1 // Cancel
        }
        #expect(await tab.trash() == false)
        #expect(Self.entry(url, Self.fileNote) != nil)
        let alert = try #require(asked.first)
        #expect(alert.messageText == LFf("Delete “%@” for good?", tab.noteTitle))
        #expect(alert.informativeText.contains(LFf("A .leyline file has no Trash, so the note cannot be put back from the Finder. Only the last %lld backups of the file on this computer keep it, until newer saves replace them.", Int64(FilePlace.backups))))
        #expect(alert.buttons.first?.title == LF("Delete"))
        #expect(alert.buttons.first?.hasDestructiveAction == true)
        #expect(alert.buttons.first?.keyEquivalent == "")
        Alerts.answer = { _ in 0 }
        #expect(await tab.trash())
        #expect(Self.entry(url, Self.fileNote) == nil)
        #expect(WorkspaceStore.shared.workspace(workspace.id)?.core.document(path: Self.fileNote) == nil)
    }
}

/// Spaces and resources in a `.leyline` file.
extension NoteEditingTests {
    private func openFileObject(_ object: ObjectFormModel.Kind) async throws -> (URL, URL, LoadedWorkspace, ObjectTabController) {
        let (root, url) = try Self.makeFile()
        guard case let .success(workspace) = await WorkspaceStore.shared.open(url) else { throw CocoaError(.fileReadUnknown) }
        let tab = ObjectTabController(object: object, workspaceID: workspace.id, reading: NSViewController(nibName: nil, bundle: nil))
        tab.reading.view = NSView()
        _ = tab.view
        return (root, url, workspace, tab)
    }

    @Test func aResourceIsSavedInTheFileAsOneChangedLine() async throws {
        let (root, url, workspace, tab) = try await openFileObject(.resource(file: Self.switchFile))
        defer { Self.closeFile(root, workspace) }
        let before = try #require(Self.entry(url, Self.switchFile))
        #expect(await tab.beginEditing())
        tab.model?.address = "192.0.2.12"
        #expect(await tab.save() == .saved)
        let after = try #require(Self.entry(url, Self.switchFile))
        let changed = zip(before.split(separator: "\n"), after.split(separator: "\n")).filter { $0 != $1 }
        #expect(changed.count == 1)
        #expect(after.contains("address: 192.0.2.12"))
        #expect(WorkspaceStore.shared.workspace(workspace.id)?.resourceNode(Self.switchFile)?.address == "192.0.2.12")
    }

    @Test func aResourceInAFileThatChangedOnDiskIsReappliedNotOverwritten() async throws {
        let (root, url, workspace, tab) = try await openFileObject(.resource(file: Self.switchFile))
        defer { Self.closeFile(root, workspace) }
        #expect(await tab.beginEditing())
        tab.model?.address = "192.0.2.13"
        try Self.changeElsewhere(url)
        let onDisk = try Data(contentsOf: url)
        var titles: [String] = []
        Alerts.answer = { alert in
            titles.append(alert.messageText)
            return 0 // Reapply My Changes
        }
        #expect(await tab.save() == .notSaved)
        #expect(titles == [LFf("“%@” changed on disk", "lab.leyline")])
        #expect(try Data(contentsOf: url) == onDisk)
        // The form is open on the file as it is now, with the change put back.
        #expect(tab.editing)
        #expect(tab.model?.address == "192.0.2.13")
        #expect(await tab.save() == .saved)
        #expect(Self.entry(url, Self.switchFile)?.contains("address: 192.0.2.13") == true)
        #expect(Self.entry(url, "spaces/lab/notes/elsewhere.md") != nil)
    }

    /// Another computer changes the resource's address in the file.
    static func changeAddressElsewhere(_ url: URL, to address: String) throws {
        let store = url.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("other-store")
        let other = try openFile(path: url.path, storePath: store.path, backups: 5, limits: defaultLimits())
        var edit = try other.workspace().editResource(file: switchFile)
        edit.form.address = address
        let change = try other.resourceChange(path: switchFile, form: edit.form, baseVersion: edit.version, acceptSuspectedSecrets: false)
        _ = try other.save(change: change)
    }

    @Test func aFieldChangedOnBothSidesHasNoDefaultAndIsNamedAfterReapply() async throws {
        let (root, url, workspace, tab) = try await openFileObject(.resource(file: Self.switchFile))
        defer { Self.closeFile(root, workspace) }
        #expect(await tab.beginEditing())
        tab.model?.address = "192.0.2.13"
        try Self.changeAddressElsewhere(url, to: "192.0.2.77")
        var asked: [NSAlert] = []
        Alerts.answer = { alert in
            asked.append(alert)
            return 0 // Reapply My Changes
        }
        #expect(await tab.save() == .notSaved)
        // Return chooses nothing: a difference needs the person's choice.
        let alert = try #require(asked.first)
        #expect(alert.buttons.first?.title == LF("Reapply My Changes"))
        #expect(alert.buttons.allSatisfy { $0.keyEquivalent != "\r" })
        // The form keeps the person's value and names the value on disk.
        #expect(tab.model?.address == "192.0.2.13")
        let notice = try #require(tab.model?.notice)
        #expect(notice.contains(LFf("%@ (on disk: “%@”)", ObjectText.field("address"), "192.0.2.77")))
    }

    @Test func deletingANoteThatChangedOnDiskOffersOnlyReload() async throws {
        let (root, url) = try Self.makeFile()
        guard case let .success(workspace) = await WorkspaceStore.shared.open(url),
              let document = workspace.core.document(path: Self.fileNote)
        else { throw CocoaError(.fileReadUnknown) }
        defer { Self.closeFile(root, workspace) }
        let tab = DocumentTabController(document: document, workspaceID: workspace.id, actions: ViewActions())
        _ = tab.view
        try Self.changeElsewhere(url)
        var asked: [NSAlert] = []
        Alerts.answer = { alert in
            asked.append(alert)
            return 0 // Delete, then Reload
        }
        #expect(await tab.trash() == false)
        #expect(Self.entry(url, Self.fileNote) != nil)
        let alert = try #require(asked.last)
        #expect(alert.messageText == LF("The note was not deleted"))
        #expect(alert.buttons.map(\.title) == [LF("Reload"), LF("Cancel")])
        // Reloaded: the note can be deleted on the file as it is now.
        #expect(WorkspaceStore.shared.workspace(workspace.id)?.core.document(path: "spaces/lab/notes/elsewhere.md") != nil)
    }

    @Test func savingInTheClosePromptThenReloadingLetsTheTabClose() async throws {
        let (root, url, workspace, tab) = try await openFileObject(.resource(file: Self.switchFile))
        defer { Self.closeFile(root, workspace) }
        #expect(await tab.beginEditing())
        tab.model?.address = "192.0.2.14"
        try Self.changeElsewhere(url)
        Alerts.answer = { alert in
            if alert.messageText == LFf("“%@” changed on disk", "lab.leyline") { return 2 } // Reload and Discard
            return 0 // Save
        }
        #expect(await tab.mayClose())
    }

    @Test func aBackupOpenedFromTheStoreIsReadOnlyAndOffersACopy() async throws {
        let (root, url, workspace, tab) = try await openFileNote()
        defer { Self.closeFile(root, workspace) }
        tab.beginEditing()
        tab.debugSetText("# Backups\n\nSaved once.\n", append: false)
        #expect(await tab.save() == .saved)
        let backups = try #require(workspace.file?.backups())
        let backup = try #require(backups.backups.first)
        guard case let .success(opened) = await WorkspaceStore.shared.open(URL(fileURLWithPath: backup)) else { throw CocoaError(.fileReadUnknown) }
        defer { WorkspaceStore.shared.close(opened.id) }
        #expect(opened.writing.refusal == .readOnly(reasons: [.inStore]))
        let copy = root.appendingPathComponent("recovered.leyline")
        FileSaveFlow.nextCopy = copy
        var asked: [NSAlert] = []
        Alerts.answer = { alert in
            asked.append(alert)
            return asked.count == 1 ? 0 : 1 // Save a Copy…, then OK
        }
        await FileNotices.afterOpen(opened, window: nil)
        #expect(asked.first?.buttons.map(\.title) == [LF("Save a Copy…"), LF("OK")])
        #expect(asked.first?.informativeText.contains(FileText.readOnly([.inStore])) == true)
        #expect(Self.entry(copy, Self.fileNote) == Self.entry(URL(fileURLWithPath: backup), Self.fileNote))
    }

    @Test func showBackupsSaysWhenAFileHasNone() async throws {
        let (root, url) = try Self.makeFile()
        guard case let .success(workspace) = await WorkspaceStore.shared.open(url) else { throw CocoaError(.fileReadUnknown) }
        defer { Self.closeFile(root, workspace) }
        #expect(workspace.file?.backups().backups.isEmpty == true)
        var titles: [String] = []
        Alerts.answer = { alert in
            titles.append(alert.messageText)
            return 0
        }
        await FileBackupsCommand.show(workspace, window: nil)
        #expect(titles == [LFf("No backups of “%@” yet", "lab.leyline")])
        // Open Recent tells a file by its name alone, without the disk.
        #expect(FilePlace.looksLikeFile(URL(fileURLWithPath: "/Volumes/gone/lab.leyline")))
        #expect(!FilePlace.looksLikeFile(URL(fileURLWithPath: "/Volumes/gone/lab")))
    }
}
