import AppKit
import Foundation
import LeylineFFI
import Testing
@testable import Leyline

// Joining a team binds the key under the path that the workspace then opens
// with, also when a symbolic link is on the way (issue #125).
extension NoteEditingTests {
    @Test func theKeyBoundAtACloneIsFoundByTheOpenedWorkspace() async throws {
        _ = NSApplication.shared
        let example = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("fixtures/example-workspace")
        // The temporary folder is behind the link /var, and the core names a
        // clone's folder by where that link leads.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("leyline-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let folder = dir.appendingPathComponent("team")
        try FileManager.default.copyItem(at: example, to: folder)
        let git = Process()
        git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        git.arguments = ["init", "-q", folder.path]
        try git.run()
        git.waitUntilExit()
        let resolved = try #require(realpath(folder.path, nil).map { pointer in
            defer { free(pointer) }
            return String(cString: pointer)
        })
        #expect(resolved.hasPrefix("/private/"), "no link on the way: \(resolved)")
        let key = dir.appendingPathComponent("lab.pub")
        try "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGQ2NjYzMjE4YjJkNjVmZTQ5ZDk0NjQ5N2E0ZGM1 lab@example.com\n"
            .write(to: key, atomically: true, encoding: .utf8)
        let address = "ssh://git@example.com/team.git"
        var opened: LoadedWorkspace?
        defer {
            if let opened { WorkspaceStore.shared.close(opened.id) }
            try? FileManager.default.removeItem(at: dir)
        }
        let clone = URL(fileURLWithPath: resolved, isDirectory: true)

        // As joining does: bind, then open.
        #expect(await AppDelegate.bindCloneKey(key.path, to: address, in: clone))
        guard case let .success(workspace) = await WorkspaceStore.shared.open(clone) else { throw CocoaError(.fileReadUnknown) }
        opened = workspace

        let logins = try await LoginsHub.shared.logins(for: workspace).get()
        #expect(logins.gitSettings().remotes.map(\.url) == [address])
    }
}
