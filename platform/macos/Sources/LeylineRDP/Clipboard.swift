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
public protocol RDPLocalClipboard: AnyObject, Sendable {
    /// The formats on offer now.
    var kinds: [RDPClipboardKind] { get }
    /// One format's data, or nil.
    func data(_ kind: RDPClipboardKind) -> Data?
    /// The folder whose contents are offered as files, or nil.
    var filesRoot: String? { get }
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
    public var filesRoot: String? { lock.lock(); defer { lock.unlock() }; return root }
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

/// A file or folder offered from the local clipboard, relative to its root.
struct OfferedFile: Equatable {
    let rel: String  // with "/" separators
    let dir: Bool
    let size: UInt64
}

/// Lists a folder for a FileGroupDescriptorW, folders before their contents.
/// Hidden names are left out; symbolic links are followed one level, as the
/// pasteboard's files are offered from a folder of links.
func listTree(_ root: String) -> [OfferedFile] {
    var out: [OfferedFile] = []
    func walk(_ rel: String) {
        let path = rel.isEmpty ? root : "\(root)/\(rel)"
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? [])
            .filter { !$0.hasPrefix(".") }.sorted()
        for n in names {
            let r = rel.isEmpty ? n : "\(rel)/\(n)"
            var st = stat()
            guard stat("\(root)/\(r)", &st) == 0 else { continue }
            let dir = (st.st_mode & S_IFMT) == S_IFDIR
            out.append(OfferedFile(rel: r, dir: dir, size: dir ? 0 : UInt64(st.st_size)))
            if dir { walk(r) }
        }
    }
    walk("")
    return out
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
/// for files that arrive. Runs on the helper's event thread.
final class ClipboardBridge: @unchecked Sendable {
    let board: RDPLocalClipboard
    let downloads: String
    private let lock = NSLock()
    private var offered: [OfferedFile] = []
    private var offeredRoot = ""
    private var incoming: [Int: (name: String, dir: Bool)] = [:]
    private var created: [String] = []

    init(board: RDPLocalClipboard, downloads: String) {
        self.board = board
        self.downloads = downloads
    }

    func offerCommand() -> String { "clip offer " + board.kinds.map(\.rawValue).joined(separator: " ") }

    func handle(_ ev: HelperEvent, _ helper: HelperProcess, _ news: (ClipboardNews) -> Void) {
        switch ev.name {
        case "clip_remote_formats":
            let kinds = (ev.json["formats"] as? [String] ?? []).compactMap(RDPClipboardKind.init(rawValue:))
            news(.remoteFormats(kinds))
        case "clip_request":
            let kind = RDPClipboardKind(rawValue: ev.string("format") ?? "")
            if kind == .files, let root = board.filesRoot {
                let list = listTree(root)
                lock.lock(); offered = list; offeredRoot = root; lock.unlock()
                helper.send("clip data files " + fileGroupDescriptor(list).base64EncodedString())
            } else if let kind, let d = board.data(kind) {
                helper.send("clip data \(kind.rawValue) " + d.base64EncodedString())
            } else {
                helper.send("clip nodata \(ev.string("format") ?? "")")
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
                fd = open("\(offeredRoot)/\(offered[index].rel)", O_RDONLY | O_CLOEXEC)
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

    /// A copy that did not finish leaves nothing half-written behind.
    func removePartials() {
        lock.lock(); let parts = created; created = []; lock.unlock()
        for p in parts { unlink(p) }
    }
}
