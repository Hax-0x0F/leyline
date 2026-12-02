// Opt-in, manual test with a real Google account. A person types everything.
//
// The app never fills, reads, stores or logs a credential or any page
// content, never runs its own script in the page, never takes a screenshot,
// and prints nothing about the page. It only opens the page in a store of its
// own, and can sign out and remove that store. The person reports what they see.
import AppKit
import WebKit

@MainActor
final class GoogleProbe: NSObject, WKUIDelegate {
    static let start = URL(string: "https://admin.google.com")!
    static let signOut = URL(string: "https://accounts.google.com/Logout")!
    // Made-up store identifiers. One resource, or two resources that share a
    // store and a third with its own.
    static let single = UUID(uuidString: "6f1c2b9e-4a7d-4e2b-9c11-000000006001")!
    static let shared = UUID(uuidString: "6f1c2b9e-4a7d-4e2b-9c11-000000006002")!
    static let own = UUID(uuidString: "6f1c2b9e-4a7d-4e2b-9c11-000000006003")!

    struct Res { let name: String; let store: UUID }

    let window: NSWindow
    let resources: [Res]
    var views: [WKWebView?]
    var selected = 0
    let container = NSView()
    let status = NSTextField(labelWithString: "")
    let picker: NSSegmentedControl

    init(window: NSWindow, shared: Bool) {
        self.window = window
        resources = shared
            ? [Res(name: "Resource 1 (shared store)", store: GoogleProbe.shared),
               Res(name: "Resource 2 (shared store)", store: GoogleProbe.shared),
               Res(name: "Resource 3 (own store)", store: GoogleProbe.own)]
            : [Res(name: "Google Admin", store: GoogleProbe.single)]
        views = Array(repeating: nil, count: resources.count)
        picker = NSSegmentedControl(labels: resources.map(\.name), trackingMode: .selectOne, target: nil, action: nil)
        super.init()
    }

    func start() {
        window.title = "WebProbe: Google sign-in test (manual)"
        picker.target = self
        picker.action = #selector(pick)
        picker.selectedSegment = 0
        picker.isHidden = resources.count == 1
        let reload = NSButton(title: "Reload", target: self, action: #selector(reloadPage))
        let clear = NSButton(title: "Sign Out and Clear This Resource", target: self, action: #selector(clearResource))
        let quit = NSButton(title: "Quit", target: NSApp, action: #selector(NSApplication.terminate(_:)))
        status.lineBreakMode = .byWordWrapping
        status.maximumNumberOfLines = 2
        let bar = NSStackView(views: [picker, reload, clear, quit, status])
        bar.orientation = .horizontal
        bar.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        let root = NSStackView(views: [bar, container])
        root.orientation = .vertical
        root.spacing = 0
        root.alignment = .leading
        container.translatesAutoresizingMaskIntoConstraints = false
        window.contentView = root
        NSLayoutConstraint.activate([
            container.widthAnchor.constraint(equalTo: root.widthAnchor),
            bar.widthAnchor.constraint(equalTo: root.widthAnchor),
        ])
        show(0)
    }

    func view(_ i: Int) -> WKWebView {
        if let v = views[i] { return v }
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = WKWebsiteDataStore(forIdentifier: resources[i].store)
        let v = WKWebView(frame: container.bounds, configuration: cfg)
        v.uiDelegate = self
        v.autoresizingMask = [.width, .height]
        views[i] = v
        v.load(URLRequest(url: GoogleProbe.start))
        return v
    }

    func show(_ i: Int) {
        selected = i
        container.subviews.forEach { $0.removeFromSuperview() }
        let v = view(i)
        v.frame = container.bounds
        container.addSubview(v)
        status.stringValue = "\(resources[i].name). Store …\(resources[i].store.uuidString.suffix(4))."
    }

    @objc func pick() { show(picker.selectedSegment) }

    @objc func reloadPage() { views[selected]?.load(URLRequest(url: GoogleProbe.start)) }

    /// Signs out in the page, then removes the store from disk. Every
    /// resource that shares the store loses the session too.
    @objc func clearResource() {
        let store = resources[selected].store
        status.stringValue = "Signing out…"
        let v = view(selected)
        v.load(URLRequest(url: GoogleProbe.signOut))
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            for w in popups { w.close() }
            popups = []
            // Remove every kind of data first: a running service worker keeps
            // the store in use, so removing the store itself can fail (G6d).
            // The block ends every reference to the store before removing it.
            do {
                let data = views.first { $0?.configuration.websiteDataStore.identifier == store }??
                    .configuration.websiteDataStore
                for (i, r) in resources.enumerated() where r.store == store {
                    views[i]?.stopLoading()
                    views[i]?.removeFromSuperview()
                    views[i] = nil
                }
                await data?.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
            }
            var note = "Data removed, but the store could not be removed yet; quit and run ./run.sh google-clear."
            for _ in 0 ..< 60 {
                try? await Task.sleep(for: .milliseconds(500))
                if (try? await WKWebsiteDataStore.remove(forIdentifier: store)) != nil {
                    note = "Data and store removed."
                    break
                }
            }
            show(selected)
            status.stringValue = "\(note) Reopened \(resources[selected].name)."
        }
    }

    var popups: [NSWindow] = []

    // A page's pop-up opens as a real pop-up window, with the same store,
    // as it would in Leyline (ADR 0021 test 9).
    func webView(
        _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        let w = NSWindow(contentRect: NSRect(x: 160, y: 160, width: 520, height: 640),
                         styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.title = "Pop-up opened by the page"
        let v = WKWebView(frame: w.contentLayoutRect, configuration: configuration)
        v.uiDelegate = self
        w.contentView = v
        w.makeKeyAndOrderFront(nil)
        popups.append(w)
        return v
    }

    func webViewDidClose(_ webView: WKWebView) {
        for w in popups where w.contentView === webView { w.close() }
        popups.removeAll { $0.contentView === webView }
    }
}
