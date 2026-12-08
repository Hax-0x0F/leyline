import AppKit
import Testing
@testable import Leyline

/// What the Debug bridge's `ssh-state` reports about the main window, for
/// the UI loop (scripts/ui-ssh.sh).
@MainActor
@Suite struct SSHDebugTests {
    /// The sidebar's width comes from the split view with the main window's
    /// autosave name, found anywhere below the content view, so the loop
    /// can check the restored width as an absolute value.
    @Test func sidebarWidthIsTheFirstPaneOfTheMainSplit() throws {
        _ = NSApplication.shared
        let split = NSSplitView(frame: NSRect(x: 0, y: 0, width: 900, height: 500))
        split.isVertical = true
        split.autosaveName = "LeylineMainSplit"
        split.addArrangedSubview(NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 500)))
        split.addArrangedSubview(NSView(frame: NSRect(x: 261, y: 0, width: 639, height: 500)))
        let other = NSSplitView(frame: NSRect(x: 0, y: 0, width: 400, height: 500))
        other.isVertical = true
        other.addArrangedSubview(NSView(frame: NSRect(x: 0, y: 0, width: 120, height: 500)))
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 500))
        root.addSubview(other)
        root.addSubview(split)
        #expect(SSHDebug.sidebarWidth(below: root) == 260)
        #expect(SSHDebug.sidebarWidth(below: other) == nil)
        #expect(SSHDebug.sidebarWidth(below: nil) == nil)
    }
}
