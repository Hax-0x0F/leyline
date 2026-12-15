import AppKit
import Foundation
import Testing
@testable import Leyline

// A second copy of a workspace that is open now (a clone of it, a copy made
// in the Finder) is not opened beside the first: the person is told which one
// is open and from where, and can show it. Nothing is deleted or moved.
// Issue #90, the user's decision of 2026-12-15.
@MainActor
struct SecondCopyTests {
    private func twoCopies() async throws -> (dir: URL, first: URL, copy: URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("leyline-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard case let .success(first) = await NewWorkspace.create(in: dir, newFolder: "Office", name: "Office") else {
            throw CocoaError(.fileWriteUnknown)
        }
        let copy = dir.appendingPathComponent("Office clone")
        try FileManager.default.copyItem(at: first, to: copy)
        return (dir, first, copy)
    }

    @Test func aCopyWithTheIdOfAnOpenWorkspaceIsRefusedAndStaysOnDisk() async throws {
        let (dir, first, copy) = try await twoCopies()
        defer { try? FileManager.default.removeItem(at: dir) }
        guard case let .success(one) = await WorkspaceStore.shared.open(first, refusingSecondCopy: true) else {
            Issue.record("the first did not open")
            return
        }
        defer { WorkspaceStore.shared.close(one.id) }
        guard case let .failure(failure) = await WorkspaceStore.shared.open(copy, refusingSecondCopy: true) else {
            Issue.record("the copy opened beside the first")
            return
        }
        #expect(failure.openElsewhere == one.id)
        #expect(failure.message.contains(first.standardizedFileURL.path), "names the folder it is open from")
        #expect(failure.message.contains(copy.standardizedFileURL.path), "names where the copy stays")
        #expect(WorkspaceStore.shared.workspace(at: copy) == nil)
        #expect(WorkspaceStore.shared.workspaces.filter { $0.dataID == one.dataID }.count == 1)
        #expect(FileManager.default.fileExists(atPath: copy.appendingPathComponent("leyline.yml").path), "nothing deleted or moved")
        #expect(!WorkspaceStore.shared.recent.contains { $0.standardizedFileURL.path == copy.standardizedFileURL.path }, "a refused copy is not remembered as recent")
    }

    @Test func theSamePlaceTwiceStillReturnsTheOpenOne() async throws {
        let (dir, first, _) = try await twoCopies()
        defer { try? FileManager.default.removeItem(at: dir) }
        guard case let .success(one) = await WorkspaceStore.shared.open(first, refusingSecondCopy: true),
              case let .success(again) = await WorkspaceStore.shared.open(first, refusingSecondCopy: true) else {
            Issue.record("not opened")
            return
        }
        defer { WorkspaceStore.shared.close(one.id) }
        #expect(again === one)
    }

    @Test func theCopyOpensOnceTheFirstIsClosed() async throws {
        let (dir, first, copy) = try await twoCopies()
        defer { try? FileManager.default.removeItem(at: dir) }
        guard case let .success(one) = await WorkspaceStore.shared.open(first, refusingSecondCopy: true) else {
            Issue.record("not opened")
            return
        }
        WorkspaceStore.shared.close(one.id)
        guard case let .success(two) = await WorkspaceStore.shared.open(copy, refusingSecondCopy: true) else {
            Issue.record("the copy did not open after the first closed")
            return
        }
        WorkspaceStore.shared.close(two.id)
    }
}

// The alert of a refused second copy. In the serialized suite of the note
// editing tests, because `Alerts.answer` is shared.
extension NoteEditingTests {
    @MainActor private func twoCopiesOfOneWorkspace() async throws -> (dir: URL, first: URL, copy: URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("leyline-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard case let .success(first) = await NewWorkspace.create(in: dir, newFolder: "Office", name: "Office") else {
            throw CocoaError(.fileWriteUnknown)
        }
        let copy = dir.appendingPathComponent("Office clone")
        try FileManager.default.copyItem(at: first, to: copy)
        return (dir, first, copy)
    }

    @MainActor @Test func showSelectsTheOpenOneAndCancelDoesNothing() async throws {
        let (dir, first, copy) = try await twoCopiesOfOneWorkspace()
        defer { try? FileManager.default.removeItem(at: dir); Alerts.answer = nil }
        guard case let .success(one) = await WorkspaceStore.shared.open(first, refusingSecondCopy: true),
              case let .failure(failure) = await WorkspaceStore.shared.open(copy, refusingSecondCopy: true) else {
            Issue.record("unexpected result")
            return
        }
        defer { WorkspaceStore.shared.close(one.id) }
        var alerts: [NSAlert] = []
        var shown: [LoadedWorkspace] = []
        // Show is the first button.
        Alerts.answer = { alerts.append($0); return 0 }
        await AppDelegate.showAlreadyOpen(failure, in: nil) { shown.append($0) }
        #expect(shown.map(\.id) == [one.id])
        let alert = try #require(alerts.first)
        #expect(alert.messageText == LWSf("“%@” is already open", "Office"))
        #expect(alert.buttons.map(\.title) == [LWS("Show"), LWS("Cancel")])
        #expect(alert.informativeText.contains(first.standardizedFileURL.path) && alert.informativeText.contains(copy.standardizedFileURL.path))
        // Cancel is the last button.
        Alerts.answer = { $0.buttons.count - 1 }
        await AppDelegate.showAlreadyOpen(failure, in: nil) { shown.append($0) }
        #expect(shown.count == 1)
    }
}
