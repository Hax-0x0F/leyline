// The app's side of the clipboard: it owns the local clipboard, answers the
// helper's requests and opens every file itself, so the helper's sandbox
// needs no path for a transfer. From prototype 6
// (prototypes/06-rdp/app/Clipboard.swift).
import Darwin
import Foundation

/// A clipboard format as the helper names it.
public enum RDPClipboardKind: String, Sendable, CaseIterable {
    /// CF_UNICODETEXT: UTF-16LE with a terminating NUL.
    case text
    /// CF_HTML: a header with byte offsets, then the document.
    case html
    /// CF_DIB: a bitmap without its file header.
    case dib
    /// FileGroupDescriptorW, then each file's contents on request.
    case files
}

/// The local clipboard, with each format already in its RDP form
/// (`RDPFormats`). The app supplies one; `RDPPasteboard` is the Mac's.
///
/// Every read is on the main actor, because AppKit's pasteboard belongs to
/// the main thread: `stringForType:` on the helper's event thread crashed the
/// app with EXC_BAD_ACCESS in `RDPPasteboard.kinds` (seen in a `ui-rdp.sh`
/// run on 2026-12-09, once Share clipboard was on). `ClipboardBridge` hops
/// to the main thread for each read. A clipboard that is plain memory, as
/// `RDPMemoryClipboard` is, may declare its members `nonisolated`.
public protocol RDPLocalClipboard: AnyObject, Sendable {
    /// The formats on offer now.
    @MainActor var kinds: [RDPClipboardKind] { get }
    /// One format's data, or nil.
    @MainActor func data(_ kind: RDPClipboardKind) -> Data?
    /// The folder whose contents are offered as files, or nil. A clipboard
    /// that has to make that folder makes it inside `staging`, a private
    /// folder of the session's that the session removes when it ends.
    @MainActor func filesRoot(staging: String) -> String?
}

/// A clipboard in memory, for tests and for a session without the Mac's.
public final class RDPMemoryClipboard: RDPLocalClipboard, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [RDPClipboardKind: Data] = [:]
    private var root: String?

    public init() {}

    public func set(_ kind: RDPClipboardKind, _ data: Data?) {
        lock.lock(); items[kind] = data; lock.unlock()
    }

    public func setFiles(root: String?) { lock.lock(); self.root = root; lock.unlock() }

    public var kinds: [RDPClipboardKind] {
        lock.lock(); defer { lock.unlock() }
        return RDPClipboardKind.allCases.filter { $0 == .files ? root != nil : items[$0] != nil }
    }

    public func data(_ kind: RDPClipboardKind) -> Data? { lock.lock(); defer { lock.unlock() }; return items[kind] }
    public func filesRoot(staging: String) -> String? { lock.lock(); defer { lock.unlock() }; return root }
}

/// The RDP forms of the clipboard formats.
public enum RDPFormats {
    public static func unicodeText(_ s: String) -> Data {
        var d = Data()
        for u in s.utf16 { d.append(UInt8(u & 0xFF)); d.append(UInt8(u >> 8)) }
        return d + Data([0, 0])
    }

    public static func fromUnicodeText(_ d: Data) -> String {
        var units: [UInt16] = []
        var i = d.startIndex
        while i + 1 < d.endIndex {
            let u = UInt16(d[i]) | UInt16(d[i + 1]) << 8
            if u == 0 { break }
            units.append(u)
            i += 2
        }
        return String(decoding: units, as: UTF16.self)
    }

    /// CF_HTML around a fragment.
    public static func cfHtml(_ fragment: String) -> Data {
        let pre = "<html><body>\r\n<!--StartFragment-->", post = "<!--EndFragment-->\r\n</body></html>"
        func header(_ a: Int, _ b: Int, _ c: Int, _ d: Int) -> String {
            String(format: "Version:0.9\r\nStartHTML:%010d\r\nEndHTML:%010d\r\nStartFragment:%010d\r\nEndFragment:%010d\r\n", a, b, c, d)
        }
        let h = header(0, 0, 0, 0).utf8.count
        let f = Array(fragment.utf8)
        let sf = h + pre.utf8.count, ef = sf + f.count, eh = ef + post.utf8.count
        return Data((header(h, eh, sf, ef) + pre).utf8) + Data(f) + Data(post.utf8) + Data([0])
    }

    /// The fragment of CF_HTML, or the whole text when it has no markers.
    public static func fragment(_ d: Data) -> String {
        let s = String(decoding: d.prefix { $0 != 0 }, as: UTF8.self)
        guard let a = s.range(of: "<!--StartFragment-->"), let b = s.range(of: "<!--EndFragment-->"),
              a.upperBound <= b.lowerBound else { return s }
        return String(s[a.upperBound..<b.lowerBound])
    }
}

extension RDPFormats {
    /// The largest CF_DIB the app decodes: 64 MiB of base64, the longest
    /// line it reads from the helper (`HelperProcess.lineLimit`).
    public static let dibMaxBytes = 48 << 20
    /// The longest side, and the most pixels, of a picture the app decodes.
    public static let dibMaxSide = 16384
    public static let dibMaxPixels = 1 << 26

    /// Where the pixels of a CF_DIB start, counted from its first byte, or
    /// nil when its BITMAPINFOHEADER is not one the app decodes. The server
    /// chose these bytes, and ImageIO's decoder runs in the app, which is
    /// not sandboxed: only an uncompressed picture (BI_RGB, or BI_BITFIELDS
    /// at 16 or 32 bits) of a sane size whose pixels are all there gets to
    /// it. Header and colour table as in Microsoft's BITMAPINFOHEADER page.
    public static func dibPixelOffset(_ d: Data) -> Int? {
        guard d.count >= 40, d.count <= dibMaxBytes else { return nil }
        func u32(_ at: Int) -> UInt32 {
            var v: UInt32 = 0
            for i in 0..<4 { v |= UInt32(d[d.startIndex + at + i]) << (8 * i) }
            return v
        }
        func u16(_ at: Int) -> UInt16 { UInt16(d[d.startIndex + at]) | UInt16(d[d.startIndex + at + 1]) << 8 }
        let size = Int(u32(0))
        let width = Int(Int32(bitPattern: u32(4))), height = Int(Int32(bitPattern: u32(8)))
        let planes = u16(12), bpp = Int(u16(14)), compression = u32(16), used = Int(u32(32))
        // BITMAPINFOHEADER, its two extensions with masks, V4 and V5.
        guard [40, 52, 56, 108, 124].contains(size), d.count >= size, planes == 1,
              (1...dibMaxSide).contains(width), height != 0, abs(height) <= dibMaxSide,
              width * abs(height) <= dibMaxPixels,
              [1, 4, 8, 16, 24, 32].contains(bpp)
        else { return nil }
        switch compression {
        case 0: break  // BI_RGB
        case 3 where bpp == 16 || bpp == 32: break  // BI_BITFIELDS
        default: return nil
        }
        let colors = bpp <= 8 && used == 0 ? 1 << bpp : used
        guard colors <= 256 else { return nil }
        // BI_BITFIELDS after a 40-byte header: three masks follow it.
        let masks = compression == 3 && size == 40 ? 12 : 0
        let offset = size + masks + colors * 4
        let stride = (width * bpp + 31) / 32 * 4
        guard d.count >= offset + stride * abs(height) else { return nil }
        return offset
    }
}

/// A file or folder offered from the local clipboard, relative to its root.
struct OfferedFile: Equatable {
    let rel: String  // with "/" separators
    let dir: Bool
    let size: UInt64
}

/// Lists a folder for a FileGroupDescriptorW, folders before their contents.
/// Hidden names are left out. The pasteboard's files are offered from a
/// folder of links, one per copied item, so a link directly in `root` is
/// followed. Below it a link is left out and never followed (lstat): a
/// copied folder that held a link to the home folder would offer the home
/// folder, and a link cycle would recurse until the path grew too long.
/// Only folders and regular files are listed: no FIFOs or devices.
func listTree(_ root: String) -> [OfferedFile] {
    var out: [OfferedFile] = []
    func walk(_ rel: String) {
        let path = rel.isEmpty ? root : "\(root)/\(rel)"
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? [])
            .filter { !$0.hasPrefix(".") }.sorted()
        for n in names {
            let r = rel.isEmpty ? n : "\(rel)/\(n)"
            var st = stat()
            let found = rel.isEmpty ? stat("\(root)/\(r)", &st) : lstat("\(root)/\(r)", &st)
            guard found == 0 else { continue }
            let kind = st.st_mode & S_IFMT
            guard kind == S_IFDIR || kind == S_IFREG else { continue }
            let dir = kind == S_IFDIR
            out.append(OfferedFile(rel: r, dir: dir, size: dir ? 0 : UInt64(st.st_size)))
            if dir { walk(r) }
        }
    }
    walk("")
    return out
}

/// Opens a file that `listTree` listed, for reading, or returns -1. As in
/// the listing, only the first name may be a link (the pasteboard's); each
/// later one is opened in its folder with O_NOFOLLOW, so a folder swapped
/// for a link after the listing is not followed either, and the path
/// cannot leave `root` with "..". Only a regular file opens; O_NONBLOCK
/// keeps a FIFO put in its place from blocking the open.
func openOffered(root: String, rel: String) -> Int32 {
    let parts = rel.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
    guard !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return -1 }
    var fd = open(root, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    for (i, name) in parts.enumerated() {
        guard fd >= 0 else { return -1 }
        var flags = O_RDONLY | O_CLOEXEC | O_NONBLOCK
        if i < parts.count - 1 { flags |= O_DIRECTORY }
        if i > 0 { flags |= O_NOFOLLOW }
        let next = openat(fd, name, flags)
        close(fd)
        fd = next
    }
    guard fd >= 0 else { return -1 }
    var st = stat()
    guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG else {
        close(fd)
        return -1
    }
    _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) & ~O_NONBLOCK)
    return fd
}

/// FileGroupDescriptorW: a count, then one 592-byte FILEDESCRIPTORW each.
func fileGroupDescriptor(_ files: [OfferedFile]) -> Data {
    var d = Data(count: 4 + files.count * 592)
    func put(_ v: UInt32, _ at: Int) {
        d.replaceSubrange(at..<at + 4, with: withUnsafeBytes(of: v.littleEndian) { Data($0) })
    }
    put(UInt32(files.count), 0)
    for (i, f) in files.enumerated() {
        let base = 4 + i * 592
        put(0x4 | 0x40 | 0x4000, base)  // FD_ATTRIBUTES, FD_FILESIZE, FD_UNICODE
        put(f.dir ? 0x10 : 0x80, base + 36)  // directory or normal
        put(UInt32(f.size >> 32), base + 64)
        put(UInt32(f.size & 0xFFFF_FFFF), base + 68)
        let units = Array(f.rel.replacingOccurrences(of: "/", with: "\\").utf16.prefix(259))
        for (j, u) in units.enumerated() {
            d[base + 72 + 2 * j] = UInt8(u & 0xFF)
            d[base + 73 + 2 * j] = UInt8(u >> 8)
        }
    }
    return d
}

/// A name from the server, as a path under the download folder, or nil when
/// it would leave the folder.
func safeRelativeName(_ name: String) -> String? {
    let n = name.replacingOccurrences(of: "\\", with: "/")
    let parts = n.split(separator: "/", omittingEmptySubsequences: false)
    guard !n.isEmpty, !n.hasPrefix("/"), !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }),
          !n.contains("\0") else { return nil }
    return n
}

/// What the clipboard bridge tells the session.
enum ClipboardNews {
    case remoteFormats([RDPClipboardKind])
    case data(RDPClipboardKind, Data)
    case files(result: String, folder: String)
}

/// Connects a helper's clipboard events with a local clipboard and a folder
/// for files that arrive. `handle` runs on the helper's event thread, which
/// never reads the clipboard itself: it hops to the main thread, reads there
/// and sends the answer from there. The hop is `async`, never `sync`: the
/// event thread keeps reading, and the main thread may be blocked for a
/// moment (`RDPSession.endNow`).
final class ClipboardBridge: @unchecked Sendable {
    let board: RDPLocalClipboard
    let downloads: String
    /// Where the clipboard makes its folder of offered files.
    let staging: String
    private let lock = NSLock()
    /// Answers are built here, one after the other, so they leave in the
    /// order the server asked, as they did when the event thread built them.
    private let answers = DispatchQueue(label: "leyline.rdp.clipboard.answers", qos: .userInitiated)
    private var offered: [OfferedFile] = []
    private var offeredRoot = ""
    private var incoming: [Int: (name: String, dir: Bool)] = [:]
    private var created: [String] = []
    /// Stop Sharing was pressed: the app shares nothing more in this
    /// session, whatever the helper asks or reports afterwards.
    private var stopped = false

    init(board: RDPLocalClipboard, downloads: String, staging: String) {
        self.board = board
        self.downloads = downloads
        self.staging = staging
    }

    /// Stop Sharing, enforced here and not by the helper: from now on a
    /// request for the Mac's clipboard gets `clip nodata`, a request for a
    /// file gets no descriptor, and nothing from the server reaches the
    /// session. Takes effect at once, before the helper reports
    /// `redirection_off`; a helper that never does still gets nothing.
    /// Descriptors handed out earlier stay open in the helper.
    func stop() {
        lock.lock(); stopped = true; offered = []; incoming = [:]; lock.unlock()
        removePartials()
    }

    var isStopped: Bool { lock.lock(); defer { lock.unlock() }; return stopped }

    /// Runs `body` on the main thread, in the order of the calls.
    private func onMain(_ body: @escaping @MainActor () -> Void) {
        DispatchQueue.main.async { MainActor.assumeIsolated(body) }
    }

    /// Reads the formats on the main thread, then passes the `clip offer`
    /// line to `send` on the answers queue, in order with the answers, so
    /// the main thread never sends to the helper itself.
    func offer(_ send: @escaping @Sendable (String) -> Void) {
        let board = self.board, answers = self.answers
        onMain { [self] in
            guard !isStopped else { return }
            let line = "clip offer " + board.kinds.map(\.rawValue).joined(separator: " ")
            answers.async { [self] in
                // Stop Sharing may have come while the offer waited.
                if !isStopped { send(line) }
            }
        }
    }

    /// What the main thread read for a request of the server's.
    private enum Reply: Sendable {
        case files(root: String)
        case data(RDPClipboardKind, Data)
        case none
    }

    func handle(_ ev: HelperEvent, _ helper: HelperProcess, _ news: (ClipboardNews) -> Void) {
        if isStopped {
            refuse(ev, helper)
            return
        }
        switch ev.name {
        case "clip_remote_formats":
            let kinds = (ev.json["formats"] as? [String] ?? []).compactMap(RDPClipboardKind.init(rawValue:))
            news(.remoteFormats(kinds))
        case "clip_request":
            let name = ev.string("format") ?? ""
            let kind = RDPClipboardKind(rawValue: name)
            let board = self.board, answers = self.answers, staging = self.staging
            onMain { [self] in
                let reply: Reply
                if isStopped { reply = .none }
                else if kind == .files, let root = board.filesRoot(staging: staging) { reply = .files(root: root) }
                else if let kind, let d = board.data(kind) { reply = .data(kind, d) }
                else { reply = .none }
                // The folder is listed and the answer encoded off the main
                // thread, in order: a large tree or picture would stall the
                // interface.
                answers.async { [self] in
                    // Stop Sharing may have come while the answer waited.
                    switch isStopped ? Reply.none : reply {
                    case .files(let root):
                        let list = listTree(root)
                        lock.lock(); offered = list; offeredRoot = root; lock.unlock()
                        helper.send("clip data files " + fileGroupDescriptor(list).base64EncodedString())
                    case .data(let kind, let d):
                        helper.send("clip data \(kind.rawValue) " + d.base64EncodedString())
                    case .none:
                        helper.send("clip nodata \(name)")
                    }
                }
            }
        case "clip_data":
            guard ev.bool("ok"), let kind = RDPClipboardKind(rawValue: ev.string("format") ?? ""),
                  kind != .files,
                  let d = Data(base64Encoded: ev.string("data") ?? "") else { return }
            news(.data(kind, d))
        case "clip_file_list":
            var map: [Int: (String, Bool)] = [:]
            for f in ev.json["files"] as? [[String: Any]] ?? [] {
                // Only names inside the download folder.
                guard let name = safeRelativeName(f["name"] as? String ?? "") else { continue }
                let dir = f["dir"] as? Bool ?? false
                map[f["index"] as? Int ?? -1] = (name, dir)
                if dir {
                    try? FileManager.default.createDirectory(atPath: "\(downloads)/\(name)",
                                                             withIntermediateDirectories: true)
                }
            }
            lock.lock(); incoming = map; created = []; lock.unlock()
        case "clip_file_needed":
            let tag = UInt32(ev.int("tag") ?? 0), index = ev.int("index") ?? -1
            var fd: Int32 = -1
            lock.lock()
            if ev.string("mode") == "read", index >= 0, index < offered.count, !offered[index].dir {
                fd = openOffered(root: offeredRoot, rel: offered[index].rel)
            } else if ev.string("mode") == "write", let f = incoming[index], !f.dir {
                let part = "\(downloads)/\(f.name).part"
                let parent = (part as NSString).deletingLastPathComponent
                try? FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
                // O_NOFOLLOW: a link placed at the name is not written through.
                fd = open(part, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC | O_NOFOLLOW, 0o600)
                if fd >= 0 { created.append(part) }
            }
            lock.unlock()
            helper.sendFd(tag, fd >= 0 ? fd : nil)
            if fd >= 0 { close(fd) }
        case "clip_file_done":
            lock.lock()
            if let f = incoming[ev.int("index") ?? -1] {
                let part = "\(downloads)/\(f.name).part"
                _ = rename(part, "\(downloads)/\(f.name)")
                created.removeAll { $0 == part }
            }
            lock.unlock()
        case "clip_files_done":
            let result = ev.string("result") ?? ""
            if result != "complete" { removePartials() }
            news(.files(result: result, folder: downloads))
        default: break
        }
    }

    /// After Stop Sharing: every request is answered with nothing, so the
    /// helper does not wait, and every other event is dropped.
    private func refuse(_ ev: HelperEvent, _ helper: HelperProcess) {
        switch ev.name {
        case "clip_request": helper.send("clip nodata \(ev.string("format") ?? "")")
        case "clip_file_needed": helper.sendFd(UInt32(ev.int("tag") ?? 0), nil)
        default: break
        }
    }

    /// A copy that did not finish leaves nothing half-written behind.
    func removePartials() {
        lock.lock(); let parts = created; created = []; lock.unlock()
        for p in parts { unlink(p) }
    }
}
