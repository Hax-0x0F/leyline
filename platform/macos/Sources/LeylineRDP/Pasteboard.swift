// The Mac's pasteboard as an RDP session's local clipboard: text, HTML, an
// image and files. The helper's sandbox denies it the pasteboard, so the app
// reads and writes it here. From prototype 6's SystemClipboard.
import AppKit
import Foundation

public final class RDPPasteboard: RDPLocalClipboard, @unchecked Sendable {
    private let lock = NSLock()
    /// The folder of links last offered, inside the session's folder.
    private var staged: String?
    private let pb: NSPasteboard
    /// Whether files on the pasteboard are offered. Off in the app: files
    /// on the clipboard are not in the tab yet (docs/rdp.md, The RDP tab),
    /// and the sharing line names only the clipboard.
    private let offersFiles: Bool

    /// Tests pass a named pasteboard instead of the general one.
    public init(pasteboard: NSPasteboard = .general, offersFiles: Bool = false) {
        self.pb = pasteboard
        self.offersFiles = offersFiles
    }

    /// Types with which an app marks a pasteboard item that must not be
    /// shared or kept: a password manager's copied password, or something
    /// put there only for a moment (nspasteboard.org).
    public static let privateTypes: Set<NSPasteboard.PasteboardType> = [
        .init("org.nspasteboard.ConcealedType"), .init("org.nspasteboard.TransientType"),
    ]

    /// Whether an item with these types stays on the Mac.
    public static func isPrivate(_ types: [NSPasteboard.PasteboardType]?) -> Bool {
        types?.contains(where: privateTypes.contains) ?? false
    }

    deinit {
        if let s = staged { try? FileManager.default.removeItem(atPath: s) }
    }

    /// The three reads below check their thread: AppKit's pasteboard crashes
    /// the process when read elsewhere (see `RDPLocalClipboard`).
    @MainActor
    public var kinds: [RDPClipboardKind] {
        dispatchPrecondition(condition: .onQueue(.main))
        guard !Self.isPrivate(pb.types) else { return [] }
        var k: [RDPClipboardKind] = []
        if pb.string(forType: .string) != nil { k.append(.text) }
        if pb.data(forType: .html) != nil { k.append(.html) }
        if pb.data(forType: .tiff) != nil || pb.data(forType: .png) != nil { k.append(.dib) }
        if offersFiles && !fileURLs().isEmpty { k.append(.files) }
        return k
    }

    @MainActor
    public func data(_ kind: RDPClipboardKind) -> Data? {
        dispatchPrecondition(condition: .onQueue(.main))
        // Checked again here: the item may have changed since the offer.
        guard !Self.isPrivate(pb.types) else { return nil }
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
    /// root holds them all. It is made in the session's `staging` folder,
    /// which the session removes when it ends. After a crash of the app
    /// the links stay only inside that private folder.
    @MainActor
    public func filesRoot(staging: String) -> String? {
        dispatchPrecondition(condition: .onQueue(.main))
        guard offersFiles, !Self.isPrivate(pb.types) else { return nil }
        let urls = fileURLs()
        guard !urls.isEmpty else { return nil }
        lock.lock(); defer { lock.unlock() }
        if let s = staged { try? FileManager.default.removeItem(atPath: s) }
        let dir = "\(staging)/offer-\(UUID().uuidString)"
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
