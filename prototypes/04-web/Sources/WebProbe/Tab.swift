// A resource, and a tab that opens it in WKWebView with that resource's own
// store, route (a proxy) and certificate trust.
import AppKit
import Network
import Security
import WebKit

enum TrustRule {
    /// Only this CA, never the system's roots.
    case privateCA(SecCertificate)
    /// Only a certificate with this public key (SHA-256 of the key).
    case pinnedKey(Data)
    /// The system's default handling.
    case system
}

/// How the route to a plain HTTP resource was checked (ADR 0004). The test
/// app cannot check VPN peers: run.sh sets this by hand.
enum PlainRoute { case confirmedPeer, localNetwork, unreadablePeer }

struct Resource {
    var name: String
    var store: UUID
    var proxyPort: Int?
    /// "host:port" -> rule. A host and port without a rule get the system's handling.
    var trust: [String: TrustRule] = [:]
    var origin: String = "https://panel.example.com"
    var clientIdentity: SecIdentity?
    var clientHost = ""
    /// "host:port" whose Basic authentication the person has confirmed.
    var basicHosts: Set<String> = []
    var basicPersistence: URLCredential.Persistence = .forSession
    var emergency = false
    var plainRoute: PlainRoute = .localNetwork
}

func originString(_ o: WKSecurityOrigin) -> String {
    let defaultPort = (o.protocol == "https" && o.port == 443) || (o.protocol == "http" && o.port == 80)
    return o.port == 0 || defaultPort ? "\(o.protocol)://\(o.host)" : "\(o.protocol)://\(o.host):\(o.port)"
}

enum Nav: Equatable {
    case finished, failed(String), timeout
    var ok: Bool { self == .finished }
    var text: String {
        switch self {
        case .finished: "loaded"
        case let .failed(e): "failed: \(e)"
        case .timeout: "timed out"
        }
    }
}

/// Keeps WKUserContentController from retaining the tab.
final class WeakHandler: NSObject, WKScriptMessageHandler {
    weak var target: Tab?
    init(_ t: Tab) { target = t }
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        MainActor.assumeIsolated { target?.message(m) }
    }
}

@MainActor
final class Waiter {
    var c: CheckedContinuation<Nav, Never>?
    var result: Nav?
    func resume(_ n: Nav) {
        guard result == nil else { return }
        result = n
        c?.resume(returning: n)
        c = nil
    }

    func wait() async -> Nav {
        if let result { return result }
        return await withCheckedContinuation { self.c = $0 }
    }
}

@MainActor
final class Tab: NSObject, WKNavigationDelegate {
    static var world: WKContentWorld { WKContentWorld.world(name: "leyline-fill") }

    let res: Resource
    let store: WKWebsiteDataStore
    let webView: WKWebView
    private var waiters: [Waiter] = []

    // What the engine did, for the results.
    var trustLog: [(host: String, ok: Bool, why: String)] = []
    var basicChallenges = 0
    var clientChallenges = 0
    var lastStatus: Int?
    var focus: (frame: WKFrameInfo, tag: String, type: String)?
    var submissions: [(path: String, recipe: [String: Any])] = []
    var blocked: [String] = []
    /// Frames that ran the agent, in load order.
    var frames: [WKFrameInfo] = []

    // Leyline's rules for this connection.
    var passwordFilled = false
    var viewPaused = false
    var plainClickedThisConnection = false

    init(_ res: Resource, store: WKWebsiteDataStore, scripts: Bool = true) {
        self.res = res
        self.store = store
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = store
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 1000, height: 700), configuration: cfg)
        super.init()
        if scripts {
            let ucc = cfg.userContentController
            ucc.addUserScript(WKUserScript(
                source: FillJS.agent, injectionTime: .atDocumentEnd, forMainFrameOnly: false, in: Tab.world
            ))
            ucc.add(WeakHandler(self), contentWorld: Tab.world, name: "leyline")
        }
        webView.navigationDelegate = self
    }

    /// Makes the store for a resource, with its route.
    static func makeStore(_ res: Resource) -> WKWebsiteDataStore {
        let store = WKWebsiteDataStore(forIdentifier: res.store)
        if let p = res.proxyPort {
            let ep = NWEndpoint.hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: UInt16(p))!)
            store.proxyConfigurations = [ProxyConfiguration(httpCONNECTProxy: ep)]
        }
        return store
    }

    func close() {
        webView.stopLoading()
        webView.configuration.userContentController.removeAllScriptMessageHandlers()
        webView.navigationDelegate = nil
        webView.removeFromSuperview()
        for w in waiters { w.resume(.failed("closed")) }
        waiters = []
    }

    // MARK: navigation

    func navigate(timeout: Double = 15, _ action: () -> Void) async -> Nav {
        let w = arm(timeout: timeout)
        action()
        return await w.wait()
    }

    /// Starts waiting for the next navigation before something triggers it.
    func arm(timeout: Double = 10) -> Waiter {
        let w = Waiter()
        waiters.append(w)
        // A weak reference, so that a pending timeout never keeps a closed
        // tab, and with it its store, alive.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(timeout))
            w.resume(.timeout)
            self?.waiters.removeAll { $0 === w }
        }
        return w
    }

    func load(_ url: String, timeout: Double = 15) async -> Nav {
        await navigate(timeout: timeout) { webView.load(URLRequest(url: URL(string: url)!)) }
    }

    private func finish(_ n: Nav) {
        let ws = waiters
        waiters = []
        for w in ws { w.resume(n) }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish(.finished) }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        fail(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        fail(error)
    }

    private func fail(_ error: Error) {
        let e = error as NSError
        // A cancelled load that a newer navigation replaced is not a result.
        if e.domain == NSURLErrorDomain, e.code == NSURLErrorCancelled, webView.isLoading { return }
        if e.domain == "WebKitErrorDomain", e.code == 102 { return }
        finish(.failed("\(e.domain) \(e.code)"))
    }

    func webView(
        _ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void
    ) {
        if navigationResponse.isForMainFrame {
            lastStatus = (navigationResponse.response as? HTTPURLResponse)?.statusCode
        }
        decisionHandler(.allow)
    }

    // MARK: certificates and HTTP authentication

    func webView(
        _ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @MainActor (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let ps = challenge.protectionSpace
        let key = "\(ps.host):\(ps.port)"
        switch ps.authenticationMethod {
        case NSURLAuthenticationMethodServerTrust:
            guard let trust = ps.serverTrust else { return completionHandler(.cancelAuthenticationChallenge, nil) }
            guard let rule = res.trust[key] else {
                trustLog.append((key, true, "system"))
                return completionHandler(.performDefaultHandling, nil)
            }
            let (ok, why) = Tab.evaluate(rule, trust: trust, host: ps.host)
            trustLog.append((key, ok, why))
            if ok {
                completionHandler(.useCredential, URLCredential(trust: trust))
            } else {
                completionHandler(.cancelAuthenticationChallenge, nil)
            }
        case NSURLAuthenticationMethodHTTPBasic:
            basicChallenges += 1
            // In the shell, a native window shows the login and the person
            // confirms it. Here the confirmation is set in the resource.
            if res.basicHosts.contains(key), challenge.previousFailureCount == 0, let lab = currentLab {
                completionHandler(.useCredential, URLCredential(
                    user: lab.info.user, password: lab.info.basic_password, persistence: res.basicPersistence
                ))
            } else {
                completionHandler(.cancelAuthenticationChallenge, nil)
            }
        case NSURLAuthenticationMethodClientCertificate:
            clientChallenges += 1
            if let id = res.clientIdentity, key == res.clientHost {
                completionHandler(.useCredential, URLCredential(identity: id, certificates: nil, persistence: .forSession))
            } else {
                completionHandler(.rejectProtectionSpace, nil)
            }
        default:
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }

    nonisolated static func evaluate(_ rule: TrustRule, trust: SecTrust, host: String) -> (Bool, String) {
        SecTrustSetNetworkFetchAllowed(trust, false)
        switch rule {
        case .system:
            var err: CFError?
            let ok = SecTrustEvaluateWithError(trust, &err)
            return (ok, ok ? "system roots" : "system: \(err.map { CFErrorCopyDescription($0) as String } ?? "")")
        case let .privateCA(ca):
            SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, host as CFString))
            SecTrustSetAnchorCertificates(trust, [ca] as CFArray)
            SecTrustSetAnchorCertificatesOnly(trust, true)
            var err: CFError?
            let ok = SecTrustEvaluateWithError(trust, &err)
            return (ok, ok ? "private CA" : "private CA: \(err.map { CFErrorCopyDescription($0) as String } ?? "")")
        case let .pinnedKey(pin):
            guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let leaf = chain.first else {
                return (false, "no certificate")
            }
            let ok = keyHash(leaf) == pin
            return (ok, ok ? "pinned key" : "pinned key: another key")
        }
    }

    /// The identity check before filling: the certificate of the page that is
    /// shown now, against the rule for the bound origin.
    func identityConfirmed() -> (Bool, String) {
        guard let url = webView.url, let host = url.host else { return (false, "no page") }
        if url.scheme == "http" { return (false, "plain HTTP has no identity") }
        let key = "\(host):\(url.port ?? 443)"
        guard let rule = res.trust[key] else { return (false, "no trust rule for \(key)") }
        guard let trust = webView.serverTrust else { return (false, "no certificate for the page") }
        return Tab.evaluate(rule, trust: trust, host: host)
    }

    // MARK: messages from Leyline's content world

    func message(_ m: WKScriptMessage) {
        guard let body = m.body as? [String: Any], let type = body["type"] as? String else { return }
        switch type {
        case "focus":
            focus = (m.frameInfo, body["tag"] as? String ?? "", body["inputType"] as? String ?? "")
        case "submit":
            submissions.append((body["path"] as? String ?? "", body["recipe"] as? [String: Any] ?? [:]))
        case "hello":
            frames.append(m.frameInfo)
        case "blocked":
            blocked.append(body["target"] as? String ?? "")
        default:
            break
        }
    }

    // MARK: JavaScript

    func js(_ body: String, _ args: [String: Any] = [:], frame: WKFrameInfo? = nil,
            world: WKContentWorld? = nil) async -> Any?
    {
        do {
            return try await webView.callAsyncJavaScript(body, arguments: args, in: frame, contentWorld: world ?? Tab.world)
        } catch {
            return ["status": "error", "reason": "\(error.localizedDescription)"]
        }
    }

    /// Runs JavaScript in the page's own world, as the page or a person would.
    func page(_ body: String, _ args: [String: Any] = [:]) async -> Any? {
        await js(body, args, world: .page)
    }

    func text(_ id: String) async -> String {
        await page("const e = document.getElementById(id); return e ? e.textContent : null;", ["id": id]) as? String ?? ""
    }

    /// Waits until an element's text matches.
    func waitText(_ id: String, timeout: Double = 5, until: (String) -> Bool) async -> String {
        let end = Date().addingTimeInterval(timeout)
        var t = await text(id)
        while !until(t), Date() < end {
            try? await Task.sleep(for: .milliseconds(100))
            t = await text(id)
        }
        return t
    }
}

/// The lab, for the Basic authentication answer.
@MainActor var currentLab: Lab?
