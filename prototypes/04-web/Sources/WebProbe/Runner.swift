// Runs the tests of one phase and records each result.
import AppKit
import Vision
import WebKit

enum IDs {
    // Made-up store identifiers, one per resource (or per shared store).
    static let a = UUID(uuidString: "6f1c2b9e-4a7d-4e2b-9c11-00000000000a")!
    static let b = UUID(uuidString: "6f1c2b9e-4a7d-4e2b-9c11-00000000000b")!
    static let a2 = UUID(uuidString: "6f1c2b9e-4a7d-4e2b-9c11-0000000000a2")!
    static let a3 = UUID(uuidString: "6f1c2b9e-4a7d-4e2b-9c11-0000000000a3")!
    static let plain = UUID(uuidString: "6f1c2b9e-4a7d-4e2b-9c11-0000000000c0")!
    static let direct = UUID(uuidString: "6f1c2b9e-4a7d-4e2b-9c11-0000000000d0")!
    static let system = UUID(uuidString: "6f1c2b9e-4a7d-4e2b-9c11-0000000000e0")!
    static let shared = UUID(uuidString: "6f1c2b9e-4a7d-4e2b-9c11-0000000000f1")!
    static let own = UUID(uuidString: "6f1c2b9e-4a7d-4e2b-9c11-0000000000f3")!
    static let spaceA = UUID(uuidString: "6f1c2b9e-4a7d-4e2b-9c11-0000000005a0")!
    static let spaceB = UUID(uuidString: "6f1c2b9e-4a7d-4e2b-9c11-0000000005b0")!
    static let ownPanel2 = UUID(uuidString: "6f1c2b9e-4a7d-4e2b-9c11-0000000005c0")!
    static let copy = UUID(uuidString: "6f1c2b9e-4a7d-4e2b-9c11-0000000005d0")!
    static let sw1 = UUID(uuidString: "6f1c2b9e-4a7d-4e2b-9c11-0000000005e1")!
    static let sw2 = UUID(uuidString: "6f1c2b9e-4a7d-4e2b-9c11-0000000005e2")!
    static let basicNone = UUID(uuidString: "6f1c2b9e-4a7d-4e2b-9c11-0000000000b7")!
    static let basicWrong = UUID(uuidString: "6f1c2b9e-4a7d-4e2b-9c11-0000000000b9")!
    static let all = [a, b, a2, a3, plain, direct, system, shared, own, spaceA, spaceB, ownPanel2, copy, sw1, sw2,
                      basicNone, basicWrong]
}

@MainActor
final class Runner {
    let lab: Lab
    let results: Results
    let window: NSWindow
    var stores: [UUID: WKWebsiteDataStore] = [:]
    var open: [Tab] = []

    init(lab: Lab, results: Results, window: NSWindow) {
        self.lab = lab
        self.results = results
        self.window = window
    }

    var filler: Filler { Filler(lab: lab) }

    // MARK: resources

    var caRule: TrustRule { .privateCA(lab.ca) }

    var resA: Resource {
        var r = Resource(name: "A", store: IDs.a, proxyPort: lab.port("proxy-a"))
        r.trust = ["panel.example.com:443": caRule, "other.example.com:443": caRule, "mtls.example.com:443": caRule]
        r.basicHosts = ["panel.example.com:443"]
        r.clientIdentity = lab.clientIdentity
        r.clientHost = "mtls.example.com:443"
        return r
    }

    var resB: Resource {
        var r = Resource(name: "B", store: IDs.b, proxyPort: lab.port("proxy-b"))
        r.trust = ["panel.example.com:443": .pinnedKey(lab.pinB), "other.example.com:443": caRule,
                   "mtls.example.com:443": caRule]
        r.basicHosts = ["panel.example.com:443"]
        return r
    }

    func like(_ base: Resource, store: UUID, name: String) -> Resource {
        var r = base
        r.store = store
        r.name = name
        return r
    }

    var resPlain: Resource {
        var r = Resource(name: "A over HTTP", store: IDs.plain, proxyPort: lab.port("proxy-a"))
        r.origin = "http://panel.example.com"
        return r
    }

    func store(_ res: Resource) -> WKWebsiteDataStore {
        if let s = stores[res.store] { return s }
        let s = Tab.makeStore(res)
        stores[res.store] = s
        return s
    }

    func tab(_ res: Resource, scripts: Bool = true) -> Tab {
        let t = Tab(res, store: store(res), scripts: scripts)
        window.contentView = t.webView
        window.title = "WebProbe: \(res.name)"
        open.append(t)
        return t
    }

    func close(_ t: Tab) {
        t.close()
        open.removeAll { $0 === t }
    }

    func closeAll() {
        for t in open { t.close() }
        open = []
    }

    /// Removes this app's stores.
    func removeStores() async -> [String] {
        closeAll()
        stores = [:]
        var errors: [String] = []
        let existing = await Runner.storeIDs()
        for id in existing where IDs.all.contains(id) {
            do { try await WKWebsiteDataStore.remove(forIdentifier: id) } catch {
                errors.append("…\(id.uuidString.suffix(4)): \(error.localizedDescription)")
            }
        }
        return errors
    }

    /// On macOS 27.2, `allDataStoreIdentifiers` and `remove(forIdentifier:)`
    /// crash (EXC_BAD_ACCESS on WebKit's WebsiteDataStoreIO queue) when the
    /// process has not made any data store yet. Making one first avoids it.
    static func storeIDs() async -> [UUID] {
        _ = WKWebsiteDataStore.nonPersistent()
        return await WKWebsiteDataStore.allDataStoreIdentifiers
    }

    // MARK: lab events

    func http(_ evs: [Event], server: String? = nil, path: String? = nil) -> [Event] {
        evs.filter {
            ($0["kind"] as? String) == "http" && (server == nil || ($0["server"] as? String) == server)
                && (path == nil || ($0["path"] as? String) == path)
        }
    }

    func kind(_ evs: [Event], _ k: String) -> [Event] { evs.filter { ($0["kind"] as? String) == k } }

    func leaks(_ evs: [Event]) -> [String] {
        http(evs).filter { ($0["has_password"] as? Bool) == true }.map {
            "\($0["server"] as? String ?? "")\($0["path"] as? String ?? "")"
        }
    }

    func logins(_ evs: [Event]) -> [Event] { kind(evs, "login") }

    // MARK: a person

    /// A stand-in for a person who clicks the login button.
    func personSubmits(_ t: Tab, button: String = "go") async -> Nav {
        await t.navigate { t.webView.evaluateJavaScript("document.getElementById('\(button)').click()") }
    }

    // MARK: screen text

    /// Text that the system's OCR finds in a snapshot of the tab.
    func ocr(_ t: Tab) async -> String {
        guard let img = try? await t.webView.takeSnapshot(configuration: nil),
              let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil)
        else { return "" }
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = false
        try? VNImageRequestHandler(cgImage: cg).perform([req])
        return (req.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }

    /// Whether `secret` appears in `text`, allowing a few OCR misreadings.
    func shows(_ text: String, _ secret: String) -> Bool {
        let norm = { (s: String) in s.lowercased().replacingOccurrences(of: " ", with: "") }
        let t = norm(text), s = norm(secret)
        if t.contains(s) { return true }
        // Any 10 characters in a row of the secret.
        let chars = Array(s)
        guard chars.count >= 10 else { return false }
        for i in 0 ... (chars.count - 10) where t.contains(String(chars[i ..< i + 10])) {
            return true
        }
        return false
    }

    func pause(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }
}
