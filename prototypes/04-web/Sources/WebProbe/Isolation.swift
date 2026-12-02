// Stores, routes, certificate trust, client certificates and WebSockets.
import WebKit

extension Runner {
    func phaseMain() async {
        results.record("S00", "store", "WebKit's class methods for stores before any store exists", .info,
                       "allDataStoreIdentifiers, fetchAllDataStoreIdentifiers and remove(forIdentifier:) crash the process "
                           + "(EXC_BAD_ACCESS on the WebsiteDataStoreIO queue) until the process has made a data store; "
                           + "found with a separate minimal app, and avoided here by making a non-persistent store first")
        let leftover = await removeStores()
        results.record("S0", "store", "Old stores of this app removed before the run", leftover.isEmpty ? .info : .fail,
                       leftover.isEmpty ? "none left" : leftover.joined(separator: "; "))
        await lab.resetRoutes()
        // --only a,b runs only those groups, for development.
        let only = Set((arg("--only") ?? "").split(separator: ",").map(String.init))
        let groups: [(String, () async -> Void)] = [
            ("isolation", isolation), ("trust", trust), ("routes", routes), ("client", clientCertificate),
            ("shared", sharedStore), ("basic", basic), ("basic-remove", basicRemove), ("logins", webLogins), ("plain", plainHTTP),
            ("learned", learned), ("spaces", spaces), ("sw", serviceWorkerRemoval),
        ]
        for (name, run) in groups where only.isEmpty || only.contains(name) {
            await run()
            await lab.resetRoutes()
        }
        await lab.resetRoutes()
        closeAll()
    }

    /// Runs in a bundle without NSAllowsArbitraryLoadsInWebContent.
    func phaseATS() async {
        _ = await removeStores()
        let t = tab(resA)
        let n = await t.load("https://panel.example.com/")
        results.record("A1", "trust", "Without NSAllowsArbitraryLoadsInWebContent: device A with Leyline's private CA rule", .info,
                       "\(n.text); the delegate accepted: \(t.trustLog.map { "\($0.why)" })")
        close(t)
        let tb = tab(resB)
        let nb = await tb.load("https://panel.example.com/")
        results.record("A2", "trust", "Without that key: device B with Leyline's pinned key", .info,
                       "\(nb.text); the delegate accepted: \(tb.trustLog.map { "\($0.why)" })")
        close(tb)
        let tp = tab(resPlain)
        let np = await tp.load("http://panel.example.com/")
        results.record("A3", "plain HTTP", "Without that key: plain HTTP through the store's proxy", .info, np.text)
        close(tp)
        _ = await removeStores()
    }

    /// One panel page, as each resource sees it.
    struct PanelView {
        var nav: Nav
        var device = "", cookies = "", ls = "", cached = "", ws = ""
        var line: String { "\(nav.text), device \(device), cookies [\(cookies)], localStorage [\(ls)], cached \(cached), ws [\(ws)]" }
    }

    func panel(_ t: Tab, _ url: String = "https://panel.example.com/") async -> PanelView {
        var v = PanelView(nav: await t.load(url))
        guard v.nav.ok else { return v }
        v.ws = await t.waitText("ws") { $0 != "waiting" }
        v.device = await t.text("device")
        v.cookies = await t.text("cookies")
        v.ls = await t.text("ls")
        v.cached = await t.text("cached")
        return v
    }

    func cookieNames(_ s: WKWebsiteDataStore) async -> [String] {
        await s.httpCookieStore.allCookies().map { "\($0.name)@\($0.domain)" }.sorted()
    }

    // MARK: S: one store per resource

    func isolation() async {
        let m0 = await lab.mark()
        let a1 = tab(resA)
        let va1 = await panel(a1)
        results.check("S1", "store", "Resource A opens https://panel.example.com/ through its route and reaches device A",
                      va1.nav.ok && va1.device == "A" && va1.cookies.isEmpty && va1.ws.hasPrefix("device=A"),
                      va1.line + "; trust: \(a1.trustLog.map { "\($0.host) \($0.why)" })")
        close(a1)
        let m1 = await lab.mark()
        let a2 = tab(resA)
        let va2 = await panel(a2)
        let ev1 = await lab.events(since: m1)
        let cachedHits = http(ev1, server: "dev-a", path: "/cached.js").count
        results.check("S2", "store", "A second tab of resource A shares A's cookies, localStorage and cache",
                      va2.cookies.contains("sid_A=") && va2.ls == "A" && va2.cached == va1.cached && cachedHits == 0,
                      "\(va2.line); requests for cached.js: \(cachedHits)")
        close(a2)
        let m2 = await lab.mark()
        let b1 = tab(resB)
        let vb = await panel(b1)
        let ev2 = await lab.events(since: m2)
        results.check("S3", "store", "Resource B, same URL, own store and route: device B, none of A's cookies, storage or cache",
                      vb.nav.ok && vb.device == "B" && !vb.cookies.contains("sid_A") && vb.ls.isEmpty
                          && vb.cached.hasPrefix("B-") && vb.ws.hasPrefix("device=B"),
                      vb.line + "; cached.js requests to dev-b: \(http(ev2, server: "dev-b", path: "/cached.js").count)")
        close(b1)
        let ca = await cookieNames(store(resA)), cb = await cookieNames(store(resB))
        let def = await WKWebsiteDataStore.default().httpCookieStore.allCookies().filter { $0.domain.contains("example.com") }
        results.check("S4", "store", "Native cookie stores: A holds only A's, B only B's, the default store none",
                      ca.allSatisfy { !$0.hasPrefix("sid_B") } && cb.allSatisfy { !$0.hasPrefix("sid_A") }
                          && ca.contains { $0.hasPrefix("sid_A") } && cb.contains { $0.hasPrefix("sid_B") } && def.isEmpty,
                      "A: \(ca.joined(separator: ", ")); B: \(cb.joined(separator: ", ")); default: \(def.count)")
        let ev = await lab.events(since: m0)
        let proxied = kind(ev, "proxy")
        let viaA = Set(proxied.filter { ($0["proxy"] as? String) == "proxy-a" }.compactMap { $0["upstream"] as? String })
        let viaB = Set(proxied.filter { ($0["proxy"] as? String) == "proxy-b" }.compactMap { $0["upstream"] as? String })
        let wsA = http(ev, server: "dev-a").count + kind(ev, "ws").filter { ($0["server"] as? String) == "dev-a" }.count
        results.check("S5", "route", "Each store's traffic, WebSockets included, goes only through its own proxy",
                      viaA == ["dev-a"] && viaB == ["dev-b"] && wsA > 0,
                      "proxy-a reached \(viaA.sorted()), proxy-b reached \(viaB.sorted()); \(proxied.count) proxy connections")
        let ids = await Runner.storeIDs()
        results.record("S6", "store", "Stores that WebKit lists for this app", .info,
                       ids.map { "…" + $0.uuidString.suffix(4) }.sorted().joined(separator: ", "))
    }

    // MARK: T: certificate trust per resource

    func trust() async {
        // Default handling: the private CA is not trusted by the system.
        var sys = resA
        sys.store = IDs.system
        sys.name = "A without its CA"
        sys.trust = [:]
        let t0 = tab(sys)
        let n0 = await t0.load("https://panel.example.com/")
        results.check("T1", "trust", "Without a rule for its CA, the system refuses device A's certificate",
                      !n0.ok, "\(n0.text); challenges: \(t0.trustLog.map { "\($0.host) \($0.why)" })")
        close(t0)

        // Route change while a connection to device A is still open.
        let tk = tab(resA)
        _ = await tk.load("https://panel.example.com/login/clear")
        await lab.route("proxy-a", "panel.example.com:443", "dev-b")
        let mk = await lab.mark()
        let nk = await tk.load("https://panel.example.com/login/clear")
        let evk = await lab.events(since: mk)
        results.record("T2", "route", "The route changes to device B while A's connection is open; the tab loads again", .info,
                       "\(nk.text); device \(await tk.text("device")); new proxy connections: \(kind(evk, "proxy").count); "
                           + "challenges in this tab: \(tk.trustLog.count). WebKit keeps using the open connection")
        close(tk)

        // The same change, once that connection has closed.
        await lab.drop()
        let m = await lab.mark()
        let t1 = tab(resA)
        let n1 = await t1.load("https://panel.example.com/")
        let ev = await lab.events(since: m)
        results.check("T3", "trust", "A's route leads to device B on a new connection: the private CA rule refuses B's certificate",
                      !n1.ok && http(ev, server: "dev-b").isEmpty,
                      "\(n1.text); \(t1.trustLog.last.map { $0.why } ?? "no challenge"); requests reaching dev-b: \(http(ev, server: "dev-b").count)")
        close(t1)
        await lab.route("proxy-a", "panel.example.com:443", "dev-a")
        await lab.route("proxy-b", "panel.example.com:443", "dev-a", drop: true)
        let t2 = tab(resB)
        let n2 = await t2.load("https://panel.example.com/")
        results.check("T4", "trust", "B's route leads to device A on a new connection: the pinned key refuses A's certificate",
                      !n2.ok, "\(n2.text); \(t2.trustLog.last.map { $0.why } ?? "no challenge")")
        close(t2)
        await lab.route("proxy-b", "panel.example.com:443", "dev-b", drop: true)

        // A changed certificate: on the open connection, then on a new one.
        let t4 = tab(resB)
        let n3 = await t4.load("https://panel.example.com/login/clear")
        await lab.set(["b_cert": "b2"])
        let n4 = await t4.load("https://panel.example.com/login/clear")
        results.record("T5", "trust", "B changes its certificate; the open tab loads again over its open connection", .info,
                       "before: \(n3.text), after: \(n4.text); challenges: \(t4.trustLog.map { $0.why })")
        await lab.drop()
        let n5 = await t4.load("https://panel.example.com/login/clear")
        results.check("T6", "trust", "Once that connection closes, the changed certificate is refused in the same tab",
                      !n5.ok, "\(n5.text); challenges: \(t4.trustLog.map { $0.why })")
        close(t4)
        let t5 = tab(resB)
        let n6 = await t5.load("https://panel.example.com/")
        results.check("T7", "trust", "A new tab of B after the certificate changed is refused",
                      !n6.ok, "\(n6.text); \(t5.trustLog.map { $0.why })")
        close(t5)
        await lab.set(["b_cert": "b", "drop": true])
        let t6 = tab(resB)
        let n7 = await t6.load("https://panel.example.com/")
        results.check("T8", "trust", "Back to the confirmed certificate, B loads again: a refusal is not remembered",
                      n7.ok, "\(n7.text); \(t6.trustLog.map { $0.why })")
        close(t6)

        // Two stores with the same route: does the second reuse the first's
        // connection, and with it the first's trust decision?
        await lab.drop()
        let ta = tab(resA)
        _ = await ta.load("https://panel.example.com/login/clear")
        var strict = like(resA, store: IDs.a2, name: "A2, pinned to B's key")
        strict.trust["panel.example.com:443"] = .pinnedKey(lab.pinB)
        let m9 = await lab.mark()
        let ts = tab(strict)
        let n9 = await ts.load("https://panel.example.com/login/clear")
        let ev9 = await lab.events(since: m9)
        results.check("T9", "trust", "A second store on the same route makes its own connection and its own trust decision",
                      !n9.ok && !ts.trustLog.isEmpty,
                      "\(n9.text); its challenges: \(ts.trustLog.map { $0.why }); new proxy connections: \(kind(ev9, "proxy").count)")
        close(ts)
        close(ta)
    }

    // MARK: R: routes as per-store proxies

    func routes() async {
        // A proxy that is not running: no direct connection instead.
        var d = resA
        d.store = IDs.direct
        d.name = "A with a dead proxy"
        let dead = deadPort()
        d.proxyPort = dead
        d.trust["127.0.0.1:\(lab.port("dev-a"))"] = caRule
        let m = await lab.mark()
        let t = tab(d)
        let n1 = await t.load("https://panel.example.com/", timeout: 10)
        let n2 = await t.load("https://127.0.0.1:\(lab.port("dev-a"))/", timeout: 10)
        let n3 = await t.load("http://127.0.0.1:\(lab.port("plain-a"))/", timeout: 10)
        let ev = await lab.events(since: m)
        let reached = http(ev).map { "\($0["server"] as? String ?? "")\($0["path"] as? String ?? "")" }
        results.check("R1", "route", "With its proxy down, nothing goes direct, also not to 127.0.0.1",
                      !n1.ok && !n3.ok && reached.isEmpty,
                      "name: \(n1.text); https 127.0.0.1: \(n2.text); http 127.0.0.1: \(n3.text); requests reaching a server: \(reached)")
        close(t)
        // With a working proxy: does WebKit send a loopback address through it?
        let m2 = await lab.mark()
        let t2 = tab(resA)
        let n4 = await t2.load("http://127.0.0.1:\(lab.port("plain-a"))/", timeout: 10)
        let n5 = await t2.load("http://localhost:\(lab.port("plain-a"))/", timeout: 10)
        let ev2 = await lab.events(since: m2)
        let seen = kind(ev2, "proxy").compactMap { $0["target"] as? String }
        let direct = http(ev2, server: "plain-a").count
        results.check("R2", "route", "127.0.0.1 and localhost also go through the store's proxy",
                      direct == 0, "127.0.0.1: \(n4.text), localhost: \(n5.text); proxy saw \(seen); direct requests to plain-a: \(direct). "
                          + "A name that only the proxy knows failed with -1004 (cannot connect), not -1003 (no such host): no DNS fallback")
        // A page of a panel can reach a loopback service directly.
        _ = await t2.load("https://panel.example.com/login/clear")
        let m3 = await lab.mark()
        let got = await t2.page("""
        try { const r = await fetch(u, { mode: 'no-cors' }); return 'answered'; } catch (e) { return 'error'; }
        """, ["u": "http://127.0.0.1:\(lab.port("plain-b"))/public/from-page"])
        let ev3 = await lab.events(since: m3)
        results.check("R3", "route", "A panel's page cannot reach another local service on 127.0.0.1 directly",
                      http(ev3, server: "plain-b").isEmpty,
                      "fetch from https://panel.example.com: \(got as? String ?? "?"); requests reaching plain-b: \(http(ev3, server: "plain-b").count)")
        close(t2)
        let tp = tab(resPlain)
        _ = await tp.load("http://panel.example.com/login/clear")
        let m4 = await lab.mark()
        let got2 = await tp.page("""
        try { const r = await fetch(u, { mode: 'no-cors' }); return 'answered'; } catch (e) { return 'error'; }
        """, ["u": "http://127.0.0.1:\(lab.port("plain-b"))/public/from-page"])
        let ev4 = await lab.events(since: m4)
        results.check("R4", "route", "A plain HTTP panel's page cannot reach another local service on 127.0.0.1 directly",
                      http(ev4, server: "plain-b").isEmpty,
                      "fetch from http://panel.example.com: \(got2 as? String ?? "?"); requests reaching plain-b: \(http(ev4, server: "plain-b").count)")
        close(tp)
    }

    func deadPort() -> Int {
        // Bind and close: the port is free and nothing listens on it.
        let s = socket(AF_INET, SOCK_STREAM, 0)
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, len) }
        }
        _ = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(s, $0, &len) }
        }
        Darwin.close(s)
        return Int(UInt16(bigEndian: addr.sin_port))
    }

    // MARK: C: client certificate

    func clientCertificate() async {
        guard lab.clientIdentity != nil else {
            results.record("C1", "client certificate", "Client certificate from memory", .notTested, lab.clientIdentityError)
            return
        }
        let t = tab(resA)
        let n = await t.load("https://mtls.example.com/mtls")
        let who = await t.text("client")
        results.check("C1", "client certificate", "Resource A sends its client certificate, imported into memory only",
                      n.ok && who.contains("lab-user"), "\(n.text); server saw [\(who)]; challenges \(t.clientChallenges)")
        close(t)
        let m = await lab.mark()
        let tb = tab(resB)
        let nb = await tb.load("https://mtls.example.com/mtls")
        let ev = await lab.events(since: m)
        results.check("C2", "client certificate", "Resource B, without that identity, sends none and is refused",
                      !nb.ok && http(ev, server: "mtls").isEmpty,
                      "\(nb.text); challenges \(tb.clientChallenges); TLS failures at the server: \(kind(ev, "tls-fail").count)")
        close(tb)
    }

    // MARK: X: two resources share a store, a third has its own

    func sharedStore() async {
        let r1 = like(resA, store: IDs.shared, name: "Shared 1")
        let r2 = like(resA, store: IDs.shared, name: "Shared 2")
        let r3 = like(resA, store: IDs.own, name: "Own 3")
        let t1 = tab(r1)
        let v1 = await panel(t1)
        let t2 = tab(r2)
        let v2 = await panel(t2)
        let t3 = tab(r3)
        let v3 = await panel(t3)
        results.check("X1", "store", "Two resources that share a store share the session; a third with its own does not",
                      v1.nav.ok && v2.cookies.contains("sid_A") && v2.ls == "A" && v3.nav.ok && !v3.cookies.contains("sid_A")
                          && v3.ls.isEmpty,
                      "shared 2: cookies [\(v2.cookies)], localStorage [\(v2.ls)]; own 3: cookies [\(v3.cookies)], localStorage [\(v3.ls)]")
        closeAll()
    }
}
