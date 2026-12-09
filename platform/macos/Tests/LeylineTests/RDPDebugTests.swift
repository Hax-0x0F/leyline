import Foundation
import Testing
@testable import Leyline

/// The Debug bridge's `rdp-share folder` shares only a test folder of a GUI
/// loop: the launch guard's roots (scripts/launch-guard.sh, ADR 0027).
@Suite struct RDPDebugTests {
    @Test func aSharedFolderMustBeUnderTheGuardsRootsAfterItsLinksAreResolved() throws {
        let base = NSTemporaryDirectory() + "leyline-rdp-debug-\(UUID().uuidString)"
        let ui = base + "/ui"
        let temporary = base + "/tmp"
        let fm = FileManager.default
        for folder in ["\(ui)/rdp-test/shared", "\(temporary)/leyline-ui-loop/shared", "\(temporary)/other/leyline-ui-deep",
                       "\(temporary)/leyline-ui-", "\(base)/outside"] {
            try fm.createDirectory(atPath: folder, withIntermediateDirectories: true)
        }
        defer { try? fm.removeItem(atPath: base) }
        try fm.createSymbolicLink(atPath: "\(ui)/link-out", withDestinationPath: "\(base)/outside")
        fm.createFile(atPath: "\(ui)/file", contents: Data())
        let real = { (path: String) in realpath(path, nil).map { p in defer { free(p) }; return String(cString: p) } }
        let share = { (path: String) in RDPDebug.sharedFolder(path, uiFolder: ui, temporary: temporary) }

        #expect(share("\(ui)/rdp-test/shared") == real("\(ui)/rdp-test/shared"))
        #expect(share(ui) == real(ui))
        #expect(share("\(temporary)/leyline-ui-loop/shared") == real("\(temporary)/leyline-ui-loop/shared"))
        // A leyline-ui- folder deeper down, or with no name, is not a root.
        #expect(share("\(temporary)/other/leyline-ui-deep") == nil)
        #expect(share("\(temporary)/leyline-ui-") == nil)
        #expect(share(temporary) == nil)
        // A link that leads out, a way up and out, a file, a relative path
        // and a folder that does not exist.
        #expect(share("\(ui)/link-out") == nil)
        #expect(share("\(ui)/../outside") == nil)
        #expect(share("\(ui)/file") == nil)
        #expect(share("rdp-test/shared") == nil)
        #expect(share("\(ui)/missing") == nil)
        #expect(share("/") == nil)
        // Without the checkout's folder only the temporary root is left.
        #expect(RDPDebug.sharedFolder("\(ui)/rdp-test/shared", uiFolder: nil, temporary: temporary) == nil)
    }
}
