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

    /// A picture from the server reaches the pasteboard only with a header
    /// the app checked; any other leaves the pasteboard as it was.
    @Test func onlyACheckedPictureFromTheServerIsDecoded() throws {
        let pb = NSPasteboard(name: NSPasteboard.Name("leyline-rdp-test-\(UUID().uuidString)"))
        defer { pb.releaseGlobally() }
        // 2 x 2 at 32 bits, bottom-up, then a 2 x 2 at 8 bits with two colours.
        var header = Data(count: 40)
        func put(_ v: UInt32, _ at: Int, into d: inout Data) {
            withUnsafeBytes(of: v.littleEndian) { d.replaceSubrange(at..<at + 4, with: $0) }
        }
        put(40, 0, into: &header); put(2, 4, into: &header); put(2, 8, into: &header)
        put(1 | 32 << 16, 12, into: &header)
        let picture = header + Data(repeating: 0x80, count: 16)
        var paletted = header
        put(1 | 8 << 16, 12, into: &paletted); put(2, 32, into: &paletted)
        paletted += Data([0, 0, 0, 0, 255, 255, 255, 0]) + Data([0, 1, 0, 0, 1, 0, 0, 0])

        pb.clearContents()
        pb.setString("kept", forType: .string)
        var rle = header
        put(1, 16, into: &rle)  // BI_RLE8
        RDPPasteboard.put(.dib, rle + Data(count: 16), on: pb)
        RDPPasteboard.put(.dib, picture.prefix(50), on: pb)
        #expect(pb.string(forType: .string) == "kept")

        RDPPasteboard.put(.dib, picture, on: pb)
        #expect(pb.data(forType: .tiff) != nil)
        RDPPasteboard.put(.dib, paletted, on: pb)
        let rep = try #require(pb.data(forType: .tiff).flatMap(NSBitmapImageRep.init(data:)))
        #expect(rep.pixelsWide == 2 && rep.pixelsHigh == 2)
    }

    /// A password manager marks a copied password as concealed, and some
    /// apps mark an item as transient: neither is offered or read.
    @Test func concealedAndTransientItemsStayOnTheMac() throws {
        let pb = NSPasteboard(name: NSPasteboard.Name("leyline-rdp-test-\(UUID().uuidString)"))
        defer { pb.releaseGlobally() }
        let staging = tempFolder("staging")
        defer { try? FileManager.default.removeItem(atPath: staging) }
        let board = RDPPasteboard(stagingParent: staging, pasteboard: pb)
        for marker in ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType"] {
            pb.clearContents()
            pb.setString("hasło", forType: .string)
            pb.setData(Data(), forType: NSPasteboard.PasteboardType(marker))
            #expect(board.kinds.isEmpty, "\(marker)")
            #expect(board.data(.text) == nil, "\(marker)")
        }
        pb.clearContents()
        pb.setString("zwykły", forType: .string)
        #expect(board.kinds == [.text])
    }

    /// Files on the clipboard are not in the tab: the app's pasteboard
    /// offers none unless asked to.
    @Test func filesAreNotOfferedByDefault() throws {
        let pb = NSPasteboard(name: NSPasteboard.Name("leyline-rdp-test-\(UUID().uuidString)"))
        defer { pb.releaseGlobally() }
        let staging = tempFolder("staging"), src = tempFolder("src")
        defer { [staging, src].forEach { try? FileManager.default.removeItem(atPath: $0) } }
        try Data("treść".utf8).write(to: URL(fileURLWithPath: "\(src)/plik.txt"))
        let board = RDPPasteboard(stagingParent: staging, pasteboard: pb)
        pb.clearContents()
        pb.writeObjects([URL(fileURLWithPath: "\(src)/plik.txt") as NSURL])
        #expect(!board.kinds.contains(.files))
        #expect(board.filesRoot == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: staging).isEmpty)
    }

    @Test func filesAreOfferedFromAFolderOfLinks() throws {
        let pb = NSPasteboard(name: NSPasteboard.Name("leyline-rdp-test-\(UUID().uuidString)"))
        defer { pb.releaseGlobally() }
        let staging = tempFolder("staging"), src = tempFolder("src")
        defer { [staging, src].forEach { try? FileManager.default.removeItem(atPath: $0) } }
        try Data("treść".utf8).write(to: URL(fileURLWithPath: "\(src)/plik.txt"))
        let board = RDPPasteboard(stagingParent: staging, pasteboard: pb, offersFiles: true)
        pb.clearContents()
        pb.writeObjects([URL(fileURLWithPath: "\(src)/plik.txt") as NSURL])
        #expect(board.kinds.contains(.files))
        let root = try #require(board.filesRoot)
        #expect(root.hasPrefix(staging))
        #expect(listTree(root).map(\.rel) == ["plik.txt"])
        #expect(FileManager.default.contents(atPath: "\(root)/plik.txt") == Data("treść".utf8))
    }
}
