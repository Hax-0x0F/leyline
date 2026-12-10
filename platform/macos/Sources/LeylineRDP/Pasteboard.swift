// The Mac's pasteboard as an RDP session's local clipboard: text, HTML, an
// image and files. The helper's sandbox denies it the pasteboard, so the app
// reads and writes it here. From prototype 6's SystemClipboard.
import AppKit
import Foundation

public final class RDPPasteboard: RDPLocalClipboard, @unchecked Sendable {
    private let lock = NSLock()
    private var staged: String?
    /// Where the links to offered files are made: a folder of the session's.
    private let stagingParent: String
    private let pb: NSPasteboard

    /// `stagingParent` is a private folder that the session removes. Tests
    /// pass a named pasteboard instead of the general one.
    public init(stagingParent: String, pasteboard: NSPasteboard = .general) {
        self.stagingParent = stagingParent
        self.pb = pasteboard
    }

    deinit {
        if let s = staged { try? FileManager.default.removeItem(atPath: s) }
    }

    /// The three reads below check their thread: AppKit's pasteboard crashes
    /// the process when read elsewhere (see `RDPLocalClipboard`).
    @MainActor
    public var kinds: [RDPClipboardKind] {
        dispatchPrecondition(condition: .onQueue(.main))
        var k: [RDPClipboardKind] = []
        if pb.string(forType: .string) != nil { k.append(.text) }
        if pb.data(forType: .html) != nil { k.append(.html) }
        if pb.data(forType: .tiff) != nil || pb.data(forType: .png) != nil { k.append(.dib) }
        if !fileURLs().isEmpty { k.append(.files) }
        return k
    }

    @MainActor
    public func data(_ kind: RDPClipboardKind) -> Data? {
        dispatchPrecondition(condition: .onQueue(.main))
        switch kind {
        case .text: return pb.string(forType: .string).map(RDPFormats.unicodeText)
        case .html: return pb.string(forType: .html).map(RDPFormats.cfHtml)
        case .dib:
            guard let d = pb.data(forType: .tiff) ?? pb.data(forType: .png),
                  let rep = NSBitmapImageRep(data: d),
                  let bmp = rep.representation(using: .bmp, properties: [:]), bmp.count > 14
            else { return nil }
            return bmp.subdata(in: 14..<bmp.count)  // without BITMAPFILEHEADER
        case .files: return nil
        }
    }

    @MainActor
    private func fileURLs() -> [URL] {
        (pb.readObjects(forClasses: [NSURL.self],
                                          options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }

    /// Files on the pasteboard are offered from a folder of links, so one
    /// root holds them all.
    @MainActor
    public var filesRoot: String? {
        dispatchPrecondition(condition: .onQueue(.main))
        let urls = fileURLs()
        guard !urls.isEmpty else { return nil }
        lock.lock(); defer { lock.unlock() }
        if let s = staged { try? FileManager.default.removeItem(atPath: s) }
        let dir = "\(stagingParent)/offer-\(UUID().uuidString)"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        for u in urls {
            try? FileManager.default.createSymbolicLink(atPath: "\(dir)/\(u.lastPathComponent)",
                                                        withDestinationPath: u.path)
        }
        staged = dir
        return dir
    }

    /// Puts what the server sent on the pasteboard. Main thread.
    @MainActor
    public static func put(_ kind: RDPClipboardKind, _ data: Data, on pb: NSPasteboard = .general) {
        switch kind {
        case .text:
            pb.clearContents()
            pb.setString(RDPFormats.fromUnicodeText(data), forType: .string)
        case .html:
            pb.clearContents()
            pb.setString(RDPFormats.fragment(data), forType: .html)
        case .dib:
            // The server's bytes reach ImageIO only with a header the app
            // checked (`RDPFormats.dibPixelOffset`); anything else is
            // dropped and the pasteboard stays as it was.
            guard let pixels = RDPFormats.dibPixelOffset(data) else { return }
            // BITMAPFILEHEADER: "BM", the file size, reserved, the offset of
            // the pixels after the header, the masks and the colour table.
            var header = Data([0x42, 0x4D])
            var size = UInt32(14 + data.count).littleEndian
            header.append(Data(bytes: &size, count: 4))
            header.append(Data(count: 4))
            var off = UInt32(14 + pixels).littleEndian
            header.append(Data(bytes: &off, count: 4))
            if let img = NSImage(data: header + data) {
                pb.clearContents()
                pb.writeObjects([img])
            }
        case .files: break
        }
    }
}
