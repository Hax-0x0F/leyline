// Plain HTTP (ADR 0004, "Plain HTTP and other targets without a verifiable
// identity"). The route classes are set by hand: the test app cannot check
// VPN peers or local networks, which is prototype 3.
import WebKit

extension Runner {
    func plainHTTP() async {
        let f = filler
        // H1: the page loads through the store's proxy.
        var m = await lab.mark()
        var t = tab(resPlain)
        var n = await t.load("http://panel.example.com/login/clear")
        var ev = await lab.events(since: m)
        results.check("H1", "plain HTTP", "A plain HTTP panel loads through its store's proxy",
                      n.ok && kind(ev, "proxy").contains { ($0["target"] as? String) == "panel.example.com:80" },
                      "\(n.text); proxy targets \(kind(ev, "proxy").compactMap { $0["target"] as? String })")
        // H2: a local network: no fill without a click, one click fills.
        let a0 = await f.auto(t)
        let a1 = await f.auto(t, click: true)
        results.check("H2", "plain HTTP", "Local network: auto never fills; one click fills on this connection",
                      !a0.filled && a1.filled, "without a click: \(a0.text); with one click: \(a1.text)")
        close(t)
        t = tab(resPlain)
        _ = await t.load("http://panel.example.com/login/clear")
        let a2 = await f.auto(t)
        results.check("H3", "plain HTTP", "The next connection asks again: the click is never remembered",
                      !a2.filled, a2.text)
        close(t)

        // H4: a confirmed peer, consent for the exact binding.
        var peer = resPlain
        peer.plainRoute = .confirmedPeer
        t = tab(peer)
        _ = await t.load("http://panel.example.com/login/clear")
        let b0 = await f.auto(t)
        Filler.plainConsent.insert(Filler.binding(t))
        close(t)
        t = tab(peer)
        _ = await t.load("http://panel.example.com/login/clear")
        let b1 = await f.auto(t)
        close(t)
        var moved = peer
        moved.proxyPort = lab.port("proxy-b")
        stores[moved.store] = nil
        t = tab(moved)
        _ = await t.load("http://panel.example.com/login/clear")
        let b2 = await f.auto(t)
        close(t)
        stores[moved.store] = nil
        results.check("H4", "plain HTTP", "Confirmed peer: auto fills only after consent for the exact binding, and asks again when the binding changes",
                      !b0.filled && b1.filled && !b2.filled,
                      "before consent: \(b0.text); after: \(b1.text); another route: \(b2.text). Test app logic; the peer itself is not checked")

        // H5: another device at the same address behind the same route.
        await lab.route("proxy-a", "panel.example.com:80", "plain-b", drop: true)
        m = await lab.mark()
        t = tab(peer)
        n = await t.load("http://panel.example.com/login/clear")
        let c = await f.auto(t)
        let device = await t.text("device")
        _ = await personSubmits(t)
        ev = await lab.events(since: m)
        results.check("H5", "plain HTTP", "Another device takes over the address behind the same route (expected: Leyline cannot tell)",
                      c.filled && device == "B" && leaks(ev).contains { $0.hasPrefix("plain-b") },
                      "\(n.text), device \(device); \(c.text); the password reached \(leaks(ev)). Nothing in the page or the engine shows the change")
        close(t)
        await lab.route("proxy-a", "panel.example.com:80", "plain-a", drop: true)

        // H6: a required peer that cannot be read.
        var unreadable = resPlain
        unreadable.plainRoute = .unreadablePeer
        t = tab(unreadable)
        _ = await t.load("http://panel.example.com/login/clear")
        let d = await f.auto(t, click: true)
        results.check("H6", "plain HTTP", "A required peer that cannot be read: no fill, even after a click",
                      !d.filled, "\(d.text). In Leyline the connection itself is refused before loading (ADR 0008)")
        close(t)
        Filler.plainConsent = []

        results.record("H7", "plain HTTP", "VPN with a confirmed peer, saved local network, VPN without a required peer, unreadable peer: the real checks",
                       .notTested, "needs prototype 3's route and peer checks on macOS; the cases above only test the rules of the table")
        results.record("H8", "plain HTTP", "Plans, delegated work, background reads and connectors get no password", .notTested,
                       "no gateway in this app; prototype 2")
    }
}
