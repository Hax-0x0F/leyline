import AppKit
import Foundation
import Testing
@testable import LeylineRDP

/// RDPPasteboard on a named pasteboard of its own, never the general one.
/// It needs the pasteboard server of a GUI login, so it runs with the lab
/// (scripts/rdp-lab.sh), as prototype 6's pasteboard checks did.
@Suite(.serialized, .enabled(if: Lab.current != nil, "set by scripts/rdp-lab.sh"))
@MainActor
struct PasteboardTests {
    @Test func textAndHTMLCrossInTheirRDPForms() throws {
        let pb = NSPasteboard(name: NSPasteboard.Name("leyline-rdp-test-\(UUID().uuidString)"))
        defer { pb.releaseGlobally() }
        let staging = tempFolder("staging")
        defer { try? FileManager.default.removeItem(atPath: staging) }
        let board = RDPPasteboard(stagingParent: staging, pasteboard: pb)

        pb.clearContents()
        pb.setString("Zażółć 🙂", forType: .string)
        #expect(board.kinds == [.text])
        #expect(board.data(.text) == RDPFormats.unicodeText("Zażółć 🙂"))

        RDPPasteboard.put(.html, RDPFormats.cfHtml("<i>ą</i>"), on: pb)
        #expect(pb.string(forType: .html) == "<i>ą</i>")
        RDPPasteboard.put(.text, RDPFormats.unicodeText("z serwera"), on: pb)
        #expect(pb.string(forType: .string) == "z serwera")
    }

    @Test func filesAreOfferedFromAFolderOfLinks() throws {
        let pb = NSPasteboard(name: NSPasteboard.Name("leyline-rdp-test-\(UUID().uuidString)"))
        defer { pb.releaseGlobally() }
        let staging = tempFolder("staging"), src = tempFolder("src")
        defer { [staging, src].forEach { try? FileManager.default.removeItem(atPath: $0) } }
        try Data("treść".utf8).write(to: URL(fileURLWithPath: "\(src)/plik.txt"))
        let board = RDPPasteboard(stagingParent: staging, pasteboard: pb)
        pb.clearContents()
        pb.writeObjects([URL(fileURLWithPath: "\(src)/plik.txt") as NSURL])
        #expect(board.kinds.contains(.files))
        let root = try #require(board.filesRoot)
        #expect(root.hasPrefix(staging))
        #expect(listTree(root).map(\.rel) == ["plik.txt"])
        #expect(FileManager.default.contents(atPath: "\(root)/plik.txt") == Data("treść".utf8))
    }
}
