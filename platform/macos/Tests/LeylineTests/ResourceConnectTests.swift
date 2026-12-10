import AppKit
import Foundation
import LeylineFFI
import LeylineKit
import Testing
@testable import Leyline

// Connect next to an access entry in the resource's details (ADR 0020,
// Opening a resource). The button itself is pressed in scripts/ui-ssh.sh;
// here, that what it calls opens the entry it names. In the serialized suite
// of the note editing tests: each main window takes over the workspace
// store's callbacks, and `Alerts.answer` is shared.
extension NoteEditingTests {
    /// Two VNC entries, which ask before anything opens, and an SSH entry
    /// that needs a route, which is refused: nothing connects anywhere.
    private static let screens = """
    schema: leyline/v0
    kind: resource
    id: eeeeeeee-0000-4000-8000-0000000000e1
    name: screens
    type: device
    address: 192.0.2.70
    access:
      - id: first
        protocol: vnc
        port: 5901
      - id: second
        protocol: vnc
        port: 5902
      - id: shell
        protocol: ssh
        route: eeeeeeee-0000-4000-8000-000000000014

    """

    @Test func connectOpensTheEntryItIsNextTo() async throws {
        _ = NSApplication.shared
        let main = MainWindowController()
        main.window?.setFrameAutosaveName("")
        let example = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("fixtures/example-workspace")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("leyline-test-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: example, to: dir)
        let file = "spaces/lab/resources/screens.yml"
        try Self.screens.write(to: dir.appendingPathComponent(file), atomically: true, encoding: .utf8)
        guard case let .success(workspace) = await WorkspaceStore.shared.open(dir) else { throw CocoaError(.fileReadUnknown) }
        var alerts: [(title: String, info: String)] = []
        // The second button of the VNC question is Cancel.
        Alerts.answer = { alerts.append(($0.messageText, $0.informativeText)); return $0.buttons.count - 1 }
        defer {
            Alerts.answer = nil
            WorkspaceStore.shared.close(workspace.id)
            try? FileManager.default.removeItem(at: dir)
            main.close()
        }
        let actions = main.actions(for: workspace)

        func asked(_ access: String, count: Int) async throws -> String {
            actions.openAccess(file, access, false)
            for _ in 0..<200 where alerts.count < count {
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(alerts.count == count, "no question for \(access)")
            return alerts[count - 1].info
        }

        #expect(try await asked("second", count: 1).contains("192.0.2.70:5902"))
        #expect(try await asked("first", count: 2).contains("192.0.2.70:5901"))
        // The SSH entry names the lab's `any` route, which Leyline cannot check yet.
        #expect(try await asked("shell", count: 3).contains("Local network or WireGuard"))
    }

    /// A button is offered only where pressing it can open something.
    @Test func connectIsOfferedForWhatThisVersionOpens() {
        #expect(AccessProtocol.allForms.filter { !SessionOpening.opens($0) } == [.winbox, .mcp])
    }
}
