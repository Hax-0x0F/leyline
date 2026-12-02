// ADR 0021's space web store, with a synthetic identity provider at
// https://other.example.com/idp/ instead of Google. Nothing here reaches Google.
import WebKit

extension Runner {
    func spaceRes(_ name: String, store: UUID, host: String) -> Resource {
        var r = like(resA, store: store, name: name)
        r.origin = "https://\(host)"
        r.trust["panel2.example.com:443"] = caRule
        return r
    }

    var spaceA1: Resource { spaceRes("Space A, resource 1", store: IDs.spaceA, host: "panel.example.com") }
    var spaceA2: Resource { spaceRes("Space A, resource 2", store: IDs.spaceA, host: "panel2.example.com") }
    var spaceB1: Resource { spaceRes("Space B, resource 1", store: IDs.spaceB, host: "panel.example.com") }
    var ownRes: Resource { spaceRes("Own store", store: IDs.ownPanel2, host: "panel2.example.com") }

    /// Opens /sso. If the identity provider asks, a person types the account
    /// and continues (only when `signIn`). Returns who the panel sees.
    func sso(_ res: Resource, signIn account: String? = nil) async -> (asked: Bool, user: String) {
        let t = tab(res)
        defer { close(t) }
        let n = await t.load("\(res.origin)/sso")
        guard n.ok else { return (false, "load \(n.text)") }
        let asked = t.webView.url?.path == "/idp/authorize"
        if asked {
            guard let account else { return (true, "") }
            // A person types the account name in the identity provider's page.
            _ = await t.page("document.getElementById('username').value = a;", ["a": account])
            _ = await personSubmits(t)
        }
        return (asked, await t.text("sso"))
    }

    struct Stored { var local = "", idb = "", sw = "", cookies = "" }

    func storage(_ res: Resource) async -> Stored {
        let t = tab(res)
        defer { close(t) }
        let tag = res.store == IDs.spaceA ? "A" : res.store == IDs.spaceB ? "B" : "own"
        guard await t.load("\(res.origin)/storage?tag=\(tag)").ok else { return Stored(local: "load failed") }
        let json = await t.waitText("before", timeout: 8) { $0 != "waiting" }
        let d = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: String] ?? [:]
        await pause(300)
        return Stored(local: d["local"] ?? "", idb: d["idb"] ?? "", sw: d["sw"] ?? "", cookies: await t.text("cookies"))
    }

    func basicChallenged(_ res: Resource) async -> Int {
        let t = tab(res)
        defer { close(t) }
        _ = await basicPage(t)
        return t.basicChallenges
    }

    func spaces() async {
        // G3: a sign-in in space A is reused by A's second resource, never elsewhere.
        let a1 = await sso(spaceA1, signIn: "space-a-account")
        let a1Store = await storage(spaceA1)
        let a1Basic = await basicChallenged(spaceA1)
        let a2 = await sso(spaceA2)
        let b1 = await sso(spaceB1)
        let own = await sso(ownRes)
        let b1Store = await storage(spaceB1)
        let b1Basic = await basicChallenged(spaceB1)
        let a1Again = await storage(spaceA1)
        results.check("G3", "space store", "ADR 0021 test 3: a sign-in in space A is reused by A's second resource, and never seen in space B or an own store",
                      a1.asked && a1.user == "space-a-account" && !a2.asked && a2.user == "space-a-account"
                          && b1.asked && b1.user.isEmpty && own.asked && own.user.isEmpty,
                      "A1 asked \(a1.asked), user \(a1.user); A2 asked \(a2.asked), user \(a2.user); B1 asked \(b1.asked); own store asked \(own.asked)")
        results.check("G3b", "space store", "Site data of space A is not in space B: localStorage, IndexedDB, service workers, cookies, Basic login",
                      b1Store.local.isEmpty && b1Store.idb.isEmpty && !b1Store.cookies.contains("seen=") && b1Basic >= 1
                          && a1Again.local == "A-local" && a1Again.idb == "A-idb",
                      "A1 first visit \(a1Store), again \(a1Again), Basic challenges \(a1Basic); B1 \(b1Store), Basic challenges \(b1Basic)")
        results.record("G3c", "space store", "Service workers in WKWebView, as this app is built", .info,
                       "registrations seen by A1 on its second visit: \(a1Again.sw)")

        // G7: what a page in the store gets without a click.
        await withinSpaceCost()

        // G4: the same origin twice in one space.
        let sameOrigin = spaceRes("Space A, second device at the same address", store: IDs.spaceA, host: "panel.example.com")
        let refused = Runner.mayUseSpaceStore(sameOrigin, others: [spaceA1, spaceA2])
        results.check("G4", "space store", "ADR 0021 test 4: a second resource with the same origin in a space is refused for the store",
                      !refused.ok, "\(refused.reason). WebKit itself shares cookies between them (X1), so only this rule keeps them apart")
        results.record("G5", "space store", "ADR 0021 test 5: a pulled change cannot move a resource into the store without local confirmation",
                       .notTested, "needs the core's shared data and local confirmations")

        // G6: Sign out of space A.
        _ = await sso(spaceB1, signIn: "space-b-account")
        _ = await sso(ownRes, signIn: "own-account")
        let copied = await store(spaceA1).httpCookieStore.allCookies().first { $0.name == "idp_session" }
        let signOut = await signOutOfSpace(IDs.spaceA)
        let a1After = await sso(spaceA1)
        let a2After = await sso(spaceA2)
        let a1StoreAfter = await storage(spaceA1)
        let a1BasicAfter = await basicChallenged(spaceA1)
        let bAfter = await sso(spaceB1)
        let ownAfter = await sso(ownRes)
        results.check("G6", "space store", "ADR 0021 test 6: Sign out of space clears space A only; A asks again, B and the own store stay signed in",
                      a1After.asked && a2After.asked && a1StoreAfter.local.isEmpty && a1StoreAfter.idb.isEmpty
                          && !bAfter.asked && bAfter.user == "space-b-account" && !ownAfter.asked,
                      "\(signOut); A1 asked \(a1After.asked), A2 asked \(a2After.asked); A1 storage \(a1StoreAfter), Basic challenges \(a1BasicAfter); "
                          + "B1 asked \(bAfter.asked) (\(bAfter.user)); own asked \(ownAfter.asked)")
        results.check("G6c", "space store", "Sign out of space also clears the Basic login that the store's tabs used",
                      a1BasicAfter >= 1,
                      "\(signOut); Basic challenges afterwards: \(a1BasicAfter). removeData(ofTypes: allWebsiteDataTypes) keeps "
                          + "the login (B6), and only removing the whole store clears it (B11), which a service worker delays by about 10 s (G6d)")
        var server = "no cookie was copied"
        if let copied {
            let r = spaceRes("Copied cookie", store: IDs.copy, host: "other.example.com")
            await store(r).httpCookieStore.setCookie(copied)
            let tc = tab(r)
            _ = await tc.load("https://other.example.com/idp/check")
            server = await tc.page("return document.body.innerText;") as? String ?? ""
            close(tc)
        }
        results.check("G6b", "space store", "After Sign out of space, the identity provider's session is still valid on the server (a copied cookie works)",
                      server.contains("valid") && !server.contains("none"),
                      "the copied session cookie, in a new store: \(server). Clearing the store removes only the local state")
        // Sign in again, for the check after a restart.
        _ = await sso(spaceA1, signIn: "space-a-account")
        _ = await storage(spaceA1)
        results.record("G1", "Google", "ADR 0021 test 1: embedded view with a real Google sign-in", .notTested,
                       "manual: the person runs ./run.sh google and ./run.sh google-shared (see README)")
        results.record("G2", "Google", "ADR 0021 test 2: by inspection, the code never sets a user agent or Google's testing header",
                       .info, "checked by run.sh with grep over Sources/ (row G2i). Detecting Google's block page: not built, NOT TESTED")
        results.record("G8", "Google", "ADR 0021 test 8: system browser with a profile per space", .notTested, "not part of this run")
        results.record("G9", "Google", "ADR 0021 test 9: pop-ups and ASWebAuthenticationSession", .notTested,
                       "the manual Google test opens a page's pop-up in a window of the same store; the person records whether it is blocked. ASWebAuthenticationSession was not tried")
        results.record("G10", "Google", "ADR 0021 test 10: Claude's view pauses on Google's sign-in origin", .notTested,
                       "no Claude session in this app. Filling at any origin other than the bound one is refused (W10, W12, W15)")
        results.record("G11", "Google", "ADR 0021 test 11: other mechanisms", .notTested, "none found or tried")
    }

    /// Whether a service worker keeps a store from being removed.
    func serviceWorkerRemoval() async {
        var out: [String] = []
        for (id, query) in [(IDs.sw1, "nosw"), (IDs.sw2, "sw"), (IDs.sw2, "sw"), (IDs.sw2, "sw")] {
            do {
                let t = tab(spaceRes("SW test", store: id, host: "panel.example.com"))
                _ = await t.load("https://panel.example.com/storage?\(query)")
                _ = await t.waitText("before", timeout: 8) { $0 != "waiting" }
                await pause(500)
                close(t)
            }
            out.append("\(query == "sw" ? "with" : "without") a service worker: \(await signOutOfSpace(id))")
        }
        results.record("G6d", "space store", "Removing a store after its tabs closed, with and without a registered service worker", .info,
                       out.joined(separator: "; "))
    }

    /// ADR 0021 test 7, in its own function so that its tab is released.
    func withinSpaceCost() async {
        let t = tab(spaceA2)
        _ = await t.load("https://panel2.example.com/sso")
        let user = await t.text("sso")
        let readable = await t.page("return document.cookie;") as? String ?? ""
        let crossRead = await t.page("""
        try { const r = await fetch('https://other.example.com/idp/check', { credentials: 'include' });
              return await r.text(); } catch (e) { return 'blocked'; }
        """) as? String ?? ""
        close(t)
        results.check("G7", "space store", "ADR 0021 test 7: another page in the store signs in without a click (the documented cost), but cannot read another origin's cookies",
                      user == "space-a-account" && !readable.contains("idp_session") && crossRead == "blocked",
                      "signed in as \(user) without a click; document.cookie [\(readable)]; reading the identity provider from the page: \(crossRead)")
    }

    /// ADR 0021: two resources with the same origin cannot share a store.
    static func mayUseSpaceStore(_ r: Resource, others: [Resource]) -> (ok: Bool, reason: String) {
        if let o = others.first(where: { $0.store == r.store && $0.origin == r.origin }) {
            return (false, "\(r.origin) is already used by \(o.name) in this store")
        }
        return (true, "")
    }

    /// Closes the store's tabs, removes its data, then removes the whole
    /// store. removeData(ofTypes:) alone leaves the Basic login (B6, B11), and
    /// remove(forIdentifier:) fails while a service worker keeps the store in
    /// use in the network process, about 10 s after the last tab closed (G6d).
    @discardableResult
    func signOutOfSpace(_ id: UUID) async -> String {
        for t in open where t.res.store == id { close(t) }
        if let s = stores[id] {
            await s.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        }
        stores[id] = nil
        var last = ""
        let start = Date()
        for _ in 1 ... 60 {
            await pause(500)
            do {
                try await WKWebsiteDataStore.remove(forIdentifier: id)
                return String(format: "data removed, then the store removed after %.1f s", Date().timeIntervalSince(start))
            } catch {
                last = error.localizedDescription
            }
        }
        return "data removed; removing the store still failed after 30 s: \(last)"
    }

    /// After a restart: space A is still signed in, B and the own store too.
    func spacesAfterRestart() async {
        let a2 = await sso(spaceA2)
        let a1s = await storage(spaceA1)
        let b1 = await sso(spaceB1)
        let own = await sso(ownRes)
        let b1s = await storage(spaceB1)
        results.check("G3r", "space store", "ADR 0021 test 3 after a restart: A's sign-in and site data persist, and stay out of B",
                      !a2.asked && a2.user == "space-a-account" && a1s.local == "A-local" && a1s.idb == "A-idb"
                          && !b1.asked && b1.user == "space-b-account" && !own.asked && b1s.local == "B-local",
                      "A2 asked \(a2.asked) (\(a2.user)); A1 storage \(a1s); B1 asked \(b1.asked) (\(b1.user)); own asked \(own.asked); B1 storage \(b1s)")
    }
}
