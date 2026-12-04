// The app's side of the clipboard: it owns the local clipboard, answers
// the helper's requests and opens every file itself, so the helper's
// sandbox needs no path for a transfer. Tests use a clipboard in memory;
// the live run uses the Mac's pasteboard.
import AppKit
import CryptoKit
import Darwin
import Foundation

/// The local clipboard, with each format already in its RDP form.
protocol LocalClipboard: AnyObject {
    var kinds: [String] { get }
    func data(_ kind: String) -> Data?
    /// The folder whose contents are offered as files.
    var filesRoot: String? { get }
}

final class MemoryClipboard: LocalClipboard, @unchecked Sendable {
    var items: [String: Data] = [:]
    var filesRoot: String?
    var kinds: [String] { items.keys.sorted() + (filesRoot == nil ? [] : ["files"]) }
    func data(_ kind: String) -> Data? { items[kind] }
}

/// The Mac's pasteboard, for the live run: text, HTML, an image and files.
final class SystemClipboard: LocalClipboard, @unchecked Sendable {
    private var staged: String?
    var kinds: [String] {
        let pb = NSPasteboard.general
        var k: [String] = []
        if pb.string(forType: .string) != nil { k.append("text") }
        if pb.data(forType: .html) != nil { k.append("html") }
        if pb.data(forType: .tiff) != nil || pb.data(forType: .png) != nil { k.append("dib") }
        if filesRoot != nil { k.append("files") }
        return k
    }
    func data(_ kind: String) -> Data? {
        let pb = NSPasteboard.general
        switch kind {
        case "text": return pb.string(forType: .string).map(RdpFormats.unicodeText)
        case "html": return pb.string(forType: .html).map(RdpFormats.cfHtml)
        case "dib":
            guard let d = pb.data(forType: .tiff) ?? pb.data(forType: .png),
                  let rep = NSBitmapImageRep(data: d),
                  let bmp = rep.representation(using: .bmp, properties: [:]), bmp.count > 14
            else { return nil }
            return bmp.subdata(in: 14..<bmp.count)  // without BITMAPFILEHEADER
        default: return nil
        }
    }
    /// Files on the pasteboard are offered from a folder of links, so one
    /// root holds them all.
    var filesRoot: String? {
        let urls = (NSPasteboard.general.readObjects(forClasses: [NSURL.self],
                    options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        guard !urls.isEmpty else { return nil }
        if let s = staged { try? FileManager.default.removeItem(atPath: s) }
        let dir = NSTemporaryDirectory() + "leyline-p6-offer-\(getpid())"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        for u in urls { try? FileManager.default.createSymbolicLink(atPath: "\(dir)/\(u.lastPathComponent)", withDestinationPath: u.path) }
        staged = dir
        return dir
    }

    /// What the server sent, placed on the pasteboard.
    static func put(kind: String, data: Data) {
        let pb = NSPasteboard.general
        pb.clearContents()
        switch kind {
        case "text": pb.setString(RdpFormats.fromUnicodeText(data), forType: .string)
        case "html": pb.setString(RdpFormats.fragment(data), forType: .html)
        case "dib":
            var header = Data([0x42, 0x4D])
            var size = UInt32(14 + data.count).littleEndian
            header.append(Data(bytes: &size, count: 4))
            header.append(Data(count: 4))
            let bits = data.count >= 40 ? UInt32(14 + 40 + Int(data[32]) * 4) : 54
            var off = bits.littleEndian
            header.append(Data(bytes: &off, count: 4))
            if let img = NSImage(data: header + data) { pb.writeObjects([img]) }
        default: break
        }
    }
}

enum RdpFormats {
    static func unicodeText(_ s: String) -> Data {
        var d = Data()
        for u in s.utf16 { d.append(UInt8(u & 0xFF)); d.append(UInt8(u >> 8)) }
        return d + Data([0, 0])
    }
    static func fromUnicodeText(_ d: Data) -> String {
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
    /// CF_HTML: a header with byte offsets, then the document.
    static func cfHtml(_ fragment: String) -> Data {
        let pre = "<html><body>\r\n<!--StartFragment-->", post = "<!--EndFragment-->\r\n</body></html>"
        func header(_ a: Int, _ b: Int, _ c: Int, _ d: Int) -> String {
            String(format: "Version:0.9\r\nStartHTML:%010d\r\nEndHTML:%010d\r\nStartFragment:%010d\r\nEndFragment:%010d\r\n", a, b, c, d)
        }
        let h = header(0, 0, 0, 0).utf8.count
        let f = Array(fragment.utf8)
        let sf = h + pre.utf8.count, ef = sf + f.count, eh = ef + post.utf8.count
        return Data((header(h, eh, sf, ef) + pre).utf8) + Data(f) + Data(post.utf8) + Data([0])
    }
    static func fragment(_ d: Data) -> String {
        let s = String(decoding: d.prefix { $0 != 0 }, as: UTF8.self)
        guard let a = s.range(of: "<!--StartFragment-->"), let b = s.range(of: "<!--EndFragment-->") else { return s }
        return String(s[a.upperBound..<b.lowerBound])
    }
}

struct OfferedFile {
    let rel: String  // with "/" separators
    let dir: Bool
    let size: UInt64
}

/// Lists a folder for a FileGroupDescriptorW, folders before their contents.
func listTree(_ root: String) -> [OfferedFile] {
    var out: [OfferedFile] = []
    func walk(_ rel: String) {
        let path = rel.isEmpty ? root : "\(root)/\(rel)"
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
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

func fileGroupDescriptor(_ files: [OfferedFile]) -> Data {
    var d = Data(count: 4 + files.count * 592)
    func put(_ v: UInt32, _ at: Int) { d.replaceSubrange(at..<at + 4, with: withUnsafeBytes(of: v.littleEndian) { Data($0) }) }
    put(UInt32(files.count), 0)
    for (i, f) in files.enumerated() {
        let base = 4 + i * 592
        put(0x4 | 0x40 | 0x4000, base)
        put(f.dir ? 0x10 : 0x80, base + 36)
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

/// Connects a helper's clipboard events with a local clipboard and a folder
/// for files that arrive. Runs on the helper's event thread.
final class ClipBridge: @unchecked Sendable {
    let board: LocalClipboard
    let downloads: String
    let putOnPasteboard: Bool
    private let lock = NSLock()
    private var offered: [OfferedFile] = []
    private var offeredRoot = ""
    private var incoming: [Int: (name: String, dir: Bool)] = [:]
    private var created: [String] = []
    private(set) var received: [String: Data] = [:]
    private(set) var filesResult: [String: Any]?
    private(set) var remoteKinds: [String] = []
    weak var helper: Helper?

    init(board: LocalClipboard, downloads: String, putOnPasteboard: Bool = false) {
        self.board = board
        self.downloads = downloads
        self.putOnPasteboard = putOnPasteboard
    }

    func offer() { helper?.send("clip offer " + board.kinds.joined(separator: " ")) }

    func handle(_ ev: HelperEvent) {
        let j = ev.json
        switch ev.name {
        case "clip_remote_formats":
            lock.lock(); remoteKinds = j["formats"] as? [String] ?? []; lock.unlock()
        case "clip_request":
            let kind = j["format"] as? String ?? ""
            if kind == "files", let root = board.filesRoot {
                let list = listTree(root)
                lock.lock(); offered = list; offeredRoot = root; lock.unlock()
                helper?.send("clip data files " + fileGroupDescriptor(list).base64EncodedString())
            } else if let d = board.data(kind) {
                helper?.send("clip data \(kind) " + d.base64EncodedString())
            } else {
                helper?.send("clip nodata \(kind)")
            }
        case "clip_data":
            let kind = j["format"] as? String ?? ""
            let d = Data(base64Encoded: j["data"] as? String ?? "") ?? Data()
            lock.lock(); received[kind] = d; lock.unlock()
            if putOnPasteboard, j["ok"] as? Bool == true {
                DispatchQueue.main.async { SystemClipboard.put(kind: kind, data: d) }
            }
        case "clip_file_list":
            var map: [Int: (String, Bool)] = [:]
            for f in j["files"] as? [[String: Any]] ?? [] {
                let name = (f["name"] as? String ?? "").replacingOccurrences(of: "\\", with: "/")
                // Only names inside the download folder.
                if name.isEmpty || name.hasPrefix("/") || name.split(separator: "/").contains("..") { continue }
                let dir = f["dir"] as? Bool ?? false
                map[f["index"] as? Int ?? -1] = (name, dir)
                if dir {
                    try? FileManager.default.createDirectory(atPath: "\(downloads)/\(name)", withIntermediateDirectories: true)
                }
            }
            lock.lock(); incoming = map; created = []; filesResult = nil; lock.unlock()
        case "clip_file_needed":
            let tag = UInt32(j["tag"] as? Int ?? 0), index = j["index"] as? Int ?? -1
            var fd: Int32 = -1
            lock.lock()
            if j["mode"] as? String == "read", index >= 0, index < offered.count, !offered[index].dir {
                fd = open("\(offeredRoot)/\(offered[index].rel)", O_RDONLY | O_CLOEXEC)
            } else if j["mode"] as? String == "write", let f = incoming[index], !f.dir {
                let part = "\(downloads)/\(f.name).part"
                let parent = (part as NSString).deletingLastPathComponent
                try? FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
                fd = open(part, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0o600)
                if fd >= 0 { created.append(part) }
            }
            lock.unlock()
            helper?.sendFd(tag, fd >= 0 ? fd : nil)
            if fd >= 0 { close(fd) }
        case "clip_file_done":
            lock.lock()
            if let f = incoming[j["index"] as? Int ?? -1] {
                let part = "\(downloads)/\(f.name).part"
                _ = rename(part, "\(downloads)/\(f.name)")
                created.removeAll { $0 == part }
            }
            lock.unlock()
        case "clip_files_done":
            lock.lock(); filesResult = j; lock.unlock()
            if j["result"] as? String != "complete" { removePartials() }
        default: break
        }
    }

    /// A copy that did not finish leaves nothing half-written behind.
    func removePartials() {
        lock.lock(); let parts = created; created = []; lock.unlock()
        for p in parts { unlink(p) }
    }

    var result: [String: Any]? { lock.lock(); defer { lock.unlock() }; return filesResult }
    func got(_ kind: String) -> Data? { lock.lock(); defer { lock.unlock() }; return received[kind] }
    var remote: [String] { lock.lock(); defer { lock.unlock() }; return remoteKinds }
}

/// SHA-256 of every regular file under a folder, by relative path.
func treeHashes(_ root: String) -> [String: String] {
    var out: [String: String] = [:]
    for f in listTree(root) where !f.dir {
        if let d = FileManager.default.contents(atPath: "\(root)/\(f.rel)") {
            out[f.rel] = SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined()
        }
    }
    return out
}

/// Files whose name ends in .part under a folder.
func partials(_ root: String) -> [String] {
    (FileManager.default.enumerator(atPath: root)?.allObjects as? [String] ?? []).filter { $0.hasSuffix(".part") }
}
