import Darwin
import Foundation
import Testing
@testable import LeylineRDP

/// The clipboard's RDP forms, the file list and the helper's arguments.
@Suite struct FormatsTests {
    @Test func unicodeTextRoundTripsPolishGreekJapaneseAndAnEmoji() {
        let s = "Zażółć gęślą jaźń ζ 日本語 🙂"
        let d = RDPFormats.unicodeText(s)
        #expect(d.suffix(2) == Data([0, 0]))
        #expect(RDPFormats.fromUnicodeText(d) == s)
    }

    @Test func cfHtmlOffsetsPointAtTheFragment() throws {
        let frag = "<b>pogrubione</b> ż"
        let d = RDPFormats.cfHtml(frag)
        let text = String(decoding: d.dropLast(), as: UTF8.self)
        func offset(_ key: String) throws -> Int {
            let line = try #require(text.split(separator: "\r\n").first { $0.hasPrefix(key + ":") })
            return try #require(Int(line.dropFirst(key.count + 1)))
        }
        let bytes = Array(d)
        let start = try offset("StartFragment"), end = try offset("EndFragment")
        #expect(String(decoding: bytes[start..<end], as: UTF8.self) == frag)
        #expect(try offset("EndHTML") == bytes.count - 1)
        #expect(RDPFormats.fragment(d) == frag)
    }

    @Test func aFileGroupDescriptorListsFoldersBeforeTheirFiles() throws {
        let root = tempFolder("tree")
        defer { try? FileManager.default.removeItem(atPath: root) }
        try FileManager.default.createDirectory(atPath: "\(root)/b/c", withIntermediateDirectories: true)
        try Data("12345".utf8).write(to: URL(fileURLWithPath: "\(root)/b/c/plik.txt"))
        try Data("1".utf8).write(to: URL(fileURLWithPath: "\(root)/a.txt"))
        let list = listTree(root)
        #expect(list.map(\.rel) == ["a.txt", "b", "b/c", "b/c/plik.txt"])
        let d = fileGroupDescriptor(list)
        #expect(d.count == 4 + 4 * 592)
        #expect(d.withUnsafeBytes { $0.load(as: UInt32.self) } == 4)
        let last = 4 + 3 * 592
        #expect(d.withUnsafeBytes { $0.load(fromByteOffset: last + 36, as: UInt32.self) } == 0x80)
        #expect(d.withUnsafeBytes { $0.load(fromByteOffset: last + 68, as: UInt32.self) } == 5)
        let name = (0..<12).map { UInt16(d[last + 72 + 2 * $0]) | UInt16(d[last + 73 + 2 * $0]) << 8 }
        #expect(String(decoding: name, as: UTF16.self) == "b\\c\\plik.txt")
    }

    /// The offered folder is the pasteboard's folder of links, one per
    /// copied item, so a link there is followed. Below it a link is neither
    /// listed nor followed, so a copied folder offers only what is in it.
    @Test func linksBelowTheOfferedFolderAreNeitherListedNorFollowed() throws {
        let base = tempFolder("links")
        defer { try? FileManager.default.removeItem(atPath: base) }
        let fm = FileManager.default
        let root = "\(base)/offer", copied = "\(base)/copied", outside = "\(base)/outside"
        for d in [root, "\(copied)/sub", outside] { try fm.createDirectory(atPath: d, withIntermediateDirectories: true) }
        try "ours".write(toFile: "\(copied)/sub/a.txt", atomically: true, encoding: .utf8)
        try "not offered".write(toFile: "\(outside)/secret.txt", atomically: true, encoding: .utf8)
        try fm.createSymbolicLink(atPath: "\(root)/copied", withDestinationPath: copied)
        try fm.createSymbolicLink(atPath: "\(copied)/out", withDestinationPath: outside)  // a folder outside
        try fm.createSymbolicLink(atPath: "\(copied)/sub/up", withDestinationPath: copied)  // a cycle
        try fm.createSymbolicLink(atPath: "\(copied)/secret.txt", withDestinationPath: "\(outside)/secret.txt")
        #expect(listTree(root).map(\.rel) == ["copied", "copied/sub", "copied/sub/a.txt"])

        let fd = openOffered(root: root, rel: "copied/sub/a.txt")
        #expect(fd >= 0)
        if fd >= 0 { close(fd) }
        // A name that the listing left out, or a folder swapped for a link
        // after it, opens nothing.
        try fm.removeItem(atPath: "\(copied)/sub")
        try fm.createSymbolicLink(atPath: "\(copied)/sub", withDestinationPath: outside)
        try "not offered".write(toFile: "\(outside)/a.txt", atomically: true, encoding: .utf8)
        for rel in ["copied/sub/a.txt", "copied/out/secret.txt", "copied/secret.txt", "copied/../outside/secret.txt",
                    "copied/sub/up/sub/a.txt", "copied"] {
            #expect(openOffered(root: root, rel: rel) == -1, "\(rel)")
        }
    }

    @Test func namesFromTheServerStayInsideTheDownloadFolder() {
        #expect(safeRelativeName("katalog\\źdźbło.txt") == "katalog/źdźbło.txt")
        #expect(safeRelativeName("..\\x") == nil)
        #expect(safeRelativeName("a\\..\\..\\x") == nil)
        #expect(safeRelativeName("/etc/x") == nil)
        #expect(safeRelativeName("\\x") == nil)
        #expect(safeRelativeName("a\\\\b") == nil)
        #expect(safeRelativeName("") == nil)
        #expect(safeRelativeName(".") == nil)
    }

    @Test func theArgumentsNameTheIdentityAndTheOptionsAndNoSecret() throws {
        var o = RDPOptions()
        o.keyboardLayout = 0x415
        o.graphics = "avc444"
        let s = RDPSession(helper: "/x", target: RDPTarget(host: "rdp.example.com", user: "alice", domain: "EXAMPLE"),
                           identity: .confirmed("ab"), password: { _, _, _ in true }, options: o,
                           clipboard: RDPMemoryClipboard()) { _ in }
        let a = try s.arguments(helperDir: "/d")
        #expect(a.joined(separator: " ") == "--host rdp.example.com --port 3389 --user alice --config-dir /d "
            + "--fd-socket 5 --size 1024x768 --scale 100 --gfx avc444 --domain EXAMPLE --fingerprint ab "
            + "--disp --clipboard --keyboard-layout 0x415 --reconnect")
        #expect(!a.contains { $0.contains("tajne") })

        let first = RDPSession(helper: "/x", target: RDPTarget(host: "h", user: "EXAMPLE\\bob", domain: "OTHER"),
                               identity: .firstUse, password: nil) { _ in }
        let b = try first.arguments(helperDir: "/d")
        #expect(b.contains("--first-use"))
        #expect(!b.contains("--domain"))
        #expect(!b.contains("--clipboard"))
    }

    @Test func realPathsKeepPrivate() throws {
        let p = try #require(realPath(NSTemporaryDirectory()))
        #expect(p.hasPrefix("/private/"))
        #expect(realPath("/nonexistent-\(UUID().uuidString)") == nil)
    }

    @Test func loginRefusalsAreTheOutcomesThatAnotherTryWouldNotFix() {
        #expect(RDPOutcome.logonFailed.isLoginRefused)
        #expect(RDPOutcome.accountLocked.isLoginRefused)
        #expect(RDPOutcome.passwordMustChange.isLoginRefused)
        #expect(!RDPOutcome.network.isLoginRefused)
        #expect(!RDPOutcome.identityMismatch.isLoginRefused)
        #expect(!RDPOutcome.disconnected.isLoginRefused)
    }

    @Test func theDriveExtensionNamesTheProfilesClass() throws {
        let profile = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../core/crates/leyline-rdp-helper/helper.sb").standardized
        let text = try String(contentsOf: profile, encoding: .utf8)
        #expect(text.contains("(extension \"\(driveExtensionClass)\")"))
    }
}
