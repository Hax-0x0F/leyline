// Basic authentication: which requests carry the login, and how long WebKit
// keeps it (ADR 0004, "a login window of the HTTP protocol itself").
import WebKit

extension Runner {
    /// Which requests after `mark` carried a Basic login, as "server path".
    func authed(_ evs: [Event]) -> (with: [String], without: [String]) {
        var with: [String] = [], without: [String] = []
        for e in http(evs) {
            let name = "\(e["server"] as? String ?? "")\(e["path"] as? String ?? "")\((e["query"] as? String).map { $0.isEmpty ? "" : "?\($0)" } ?? "")"
            if (e["auth"] as? String) == "basic" { with.append(name) } else { without.append(name) }
        }
        return (with, without)
    }

    func basicPage(_ t: Tab) async -> Nav {
        let n = await t.load("https://panel.example.com/basic/")
        if n.ok { _ = await t.page("""
            for (let i = 0; i < 50 && !document.getElementById('ok').dataset.done; i++)
              await new Promise(r => setTimeout(r, 100));
            await new Promise(r => setTimeout(r, 300));
            return true;
            """) }
        return n
    }

    func basic() async {
        let m = await lab.mark()
        let t = tab(resA)
        let n = await basicPage(t)
        let ev = await lab.events(since: m)
        let (with, without) = authed(ev)
        let other = with.filter { $0.hasPrefix("other") }
        results.check("B1", "basic", "Basic login in store A (persistence forSession): the page and its own requests get it, another origin does not",
                      n.ok && t.basicChallenges == 1 && other.isEmpty && with.contains("dev-a/basic/api"),
                      "\(n.text); challenges \(t.basicChallenges); with the login: \(with); without: \(without)")
        let publicWith = with.filter { $0.contains("/public/") }
        results.record("B2", "basic", "Requests outside the protected path on the same origin", .info,
                       publicWith.isEmpty ? "none got the login" : "got the login: \(publicWith)")

        // The same store in a new tab.
        close(t)
        let m2 = await lab.mark()
        let t2 = tab(resA)
        let n2 = await basicPage(t2)
        let (with2, _) = authed(await lab.events(since: m2))
        results.record("B3", "basic", "Closing the tab and opening a new one in the same store", .info,
                       "\(n2.text); new challenges: \(t2.basicChallenges); requests with the login: \(with2.count). "
                           + (t2.basicChallenges == 0 ? "WebKit kept the login for the store: closing a tab does not clear it"
                               : "WebKit asked again"))
        close(t2)

        // A new data store object for the same identifier, in the same process.
        stores[IDs.a] = nil
        let m3 = await lab.mark()
        let t3 = tab(resA)
        let n3 = await basicPage(t3)
        _ = m3
        results.record("B4", "basic", "A new WKWebsiteDataStore object for the same store, after every tab closed", .info,
                       "\(n3.text); new challenges: \(t3.basicChallenges)")
        close(t3)

        // Another store on the same route never gets it.
        let m4 = await lab.mark()
        let t4 = tab(like(resA, store: IDs.a2, name: "A2"))
        let n4 = await basicPage(t4)
        let ev4 = await lab.events(since: m4)
        let first = http(ev4, server: "dev-a", path: "/basic/").first
        results.check("B5", "basic", "Another store, same route and origin, has to log in itself",
                      t4.basicChallenges >= 1 && (first?["auth"] as? String) != "basic",
                      "\(n4.text); challenges \(t4.basicChallenges); first request carried a login: \((first?["auth"] as? String) == "basic")")
        close(t4)

        // Removing the store's data in the same process, in a store of its own
        // so that store A keeps its data for the check after a restart.
        let all = WKWebsiteDataStore.allWebsiteDataTypes()
        let wiped = like(resA, store: IDs.a3, name: "A3")
        let tw = tab(wiped)
        _ = await basicPage(tw)
        close(tw)
        await store(wiped).removeData(ofTypes: all, modifiedSince: .distantPast)
        let t5 = tab(wiped)
        let n5 = await basicPage(t5)
        results.record("B6", "basic", "After removeData(ofTypes: allWebsiteDataTypes) on the store", .info,
                       "\(n5.text); new challenges: \(t5.basicChallenges) "
                           + (t5.basicChallenges == 0 ? "(the login survived)" : "(the login was cleared)"))
        close(t5)

        // Persistence .none: how often WebKit asks.
        var none = like(resA, store: IDs.basicNone, name: "persistence none")
        none.basicPersistence = .none
        let m6 = await lab.mark()
        let t6 = tab(none)
        let n6 = await basicPage(t6)
        let (with6, _) = authed(await lab.events(since: m6))
        results.record("B7", "basic", "Persistence .none in its own store", .info,
                       "\(n6.text); challenges \(t6.basicChallenges); requests with the login: \(with6)")
        close(t6)
        let t7 = tab(none)
        let n7 = await basicPage(t7)
        results.record("B8", "basic", "Persistence .none, a new tab in that store", .info,
                       "\(n7.text); challenges \(t7.basicChallenges)")
        close(t7)

        // A wrong login: one attempt only.
        var wrong = like(resA, store: IDs.basicWrong, name: "no confirmation")
        wrong.basicHosts = []
        let t8 = tab(wrong)
        await store(wrong).removeData(ofTypes: all, modifiedSince: .distantPast)
        let n8 = await t8.load("https://panel.example.com/basic/")
        results.record("B9", "basic", "Without the person's confirmation, the challenge is cancelled", .info,
                       "\(n8.text); status \(t8.lastStatus.map(String.init) ?? "none"); challenges \(t8.basicChallenges)")
        close(t8)
    }

    /// Removing the whole store, then a new store with the same identifier.
    /// A separate function, so that no tab of the store is still referenced.
    func basicRemove() async {
        do {
            let t9 = tab(like(resA, store: IDs.a2, name: "A2, removed"))
            _ = await basicPage(t9)
            close(t9)
        }
        let viaRemove = like(resA, store: IDs.a2, name: "A2, removed")
        stores[IDs.a2] = nil
        await pause(1500)
        var removeError = ""
        do { try await WKWebsiteDataStore.remove(forIdentifier: IDs.a2) } catch { removeError = error.localizedDescription }
        let t10 = tab(viaRemove)
        let n10 = await basicPage(t10)
        results.record("B11", "basic", "After remove(forIdentifier:) of the whole store, a new store with the same identifier", .info,
                       "\(removeError.isEmpty ? "removed" : "remove failed: \(removeError)"); \(n10.text); new challenges: \(t10.basicChallenges) "
                           + (t10.basicChallenges == 0 ? "(the login survived)" : "(the login was cleared)"))
        close(t10)

    }
}
