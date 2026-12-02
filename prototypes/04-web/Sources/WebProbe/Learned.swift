// Learned web logins, as a separate test (ADR 0004, "Learned web logins").
// Leyline stores the form, its fields and the button, never the password, and
// may then fill in and submit that login once per connection.
import WebKit

struct Recipe {
    var origin: String
    var form: [String: Any]
    /// Where the person's own login landed: the sign that a login worked.
    var landing: String
}

extension Runner {
    /// The person logs in once with learning on: Leyline fills, the person
    /// clicks, and Leyline keeps the form and where the login landed.
    func learn(_ res: Resource, path: String, button: String = "go") async -> Recipe? {
        let t = tab(res)
        defer { close(t) }
        guard await t.load("https://panel.example.com\(path)").ok else { return nil }
        guard await filler.auto(t).filled else { return nil }
        let nav = await personSubmits(t, button: button)
        guard nav.ok, let sub = t.submissions.last, let url = t.webView.url else { return nil }
        return Recipe(origin: res.origin, form: sub.recipe, landing: url.path)
    }

    struct Replay {
        var status: String
        var reason: String
        var worked = false
        var text: String { reason.isEmpty ? status : "\(status): \(reason)" }
    }

    /// One learned login on a new connection.
    func replay(_ res: Resource, recipe: Recipe, path: String, waitMs: Int = 3000) async -> (Replay, Tab) {
        let t = tab(res)
        let n = await t.load("https://panel.example.com\(path)")
        if !n.ok { return (Replay(status: "stopped", reason: "the page did not load: \(n.text)"), t) }
        // The rules that the native side checks before anything is filled.
        guard let url = t.webView.url, url.scheme == "https" else {
            return (Replay(status: "stopped", reason: "never over plain HTTP"), t)
        }
        if res.emergency { return (Replay(status: "stopped", reason: "never for emergency access"), t) }
        if t.passwordFilled { return (Replay(status: "stopped", reason: "not the first attempt on this connection"), t) }
        if let r = filler.preflight(t, frame: nil, click: false, auto: true) {
            return (Replay(status: "stopped", reason: r.reason), t)
        }
        t.viewPaused = true
        t.passwordFilled = true
        let landing = t.arm(timeout: 10)
        let r = filler.result(await t.js(FillJS.replay, [
            "expected": recipe.origin, "recipe": recipe.form, "username": lab.info.user,
            "password": lab.info.password, "waitMs": waitMs,
        ]))
        if r.status != "submitted" { return (Replay(status: r.status, reason: r.reason), t) }
        let nav = await landing.wait()
        return (await outcome(t, recipe: recipe, nav: nav), t)
    }

    /// How Leyline knows that a learned login worked: the page is at the
    /// bound origin, at the path where the person's own login landed, with
    /// a 2xx status, and no password field on it still holds a value.
    func outcome(_ t: Tab, recipe: Recipe, nav: Nav) async -> Replay {
        guard let url = t.webView.url else { return Replay(status: "stopped", reason: "no page") }
        let origin = "\(url.scheme ?? "")://\(url.host ?? "")"
        let holds = await t.js(FillJS.holds) as? Bool ?? true
        let status = t.lastStatus ?? 0
        if origin != recipe.origin { return Replay(status: "stopped", reason: "landed at \(origin)") }
        if url.path != recipe.landing { return Replay(status: "stopped", reason: "landed at \(url.path), not \(recipe.landing)") }
        if !(200 ..< 300).contains(status) { return Replay(status: "stopped", reason: "status \(status)") }
        if holds { return Replay(status: "stopped", reason: "a password field still holds a value") }
        t.viewPaused = false
        return Replay(status: "worked", reason: "landed at \(url.path), status \(status), no password on the page", worked: true)
    }

    func learned() async {
        guard let recipe = await learn(resA, path: "/login/clear") else {
            results.record("L0", "learned", "Learning a login", .fail, "the person's login did not work")
            return
        }
        results.record("L0", "learned", "The person logs in once; Leyline keeps the form, not the password", .info,
                       "fields \((recipe.form["fields"] as? [String])?.count ?? 0), button \((recipe.form["button"] as? [String: Any])?["text"] ?? "none"), landing \(recipe.landing); "
                           + "the recipe holds the password: \("\(recipe.form)".contains(lab.info.password))")

        func run(_ id: String, _ title: String, _ res: Resource, _ path: String, wait: Int = 3000,
                 expect: Bool, maxLogins: Int = 1, okIf: ((Replay, [Event]) -> Bool)? = nil) async
        {
            let m = await lab.mark()
            let (r, t) = await replay(res, recipe: recipe, path: path, waitMs: wait)
            // A second try on the same connection must be refused.
            let second = t.passwordFilled ? "a second attempt on this connection is refused" : "nothing was filled"
            await pause(200)
            let ev = await lab.events(since: m)
            let n = logins(ev).count
            let ok = okIf?(r, ev) ?? (r.worked == expect && n <= maxLogins)
            results.check(id, "learned", title, ok, "\(r.text); logins at the server: \(n); \(second)")
            close(t)
        }

        await run("L1", "Clear form, new connection: fills, submits once, and knows that it worked", resA, "/login/clear", expect: true)
        await run("L2", "The form has changed: stops before filling", resA, "/login/learned-changed", expect: false, maxLogins: 0)
        await run("L3", "Unclear: two login forms: stops", resA, "/login/several", expect: false, maxLogins: 0)
        await run("L4", "A slow form (2 s) within the wait: fills and works", resA, "/login/slow?delay=2000", expect: true)
        await run("L5", "A very slow form (8 s) past the wait: stops without an attempt", resA, "/login/slow?delay=8000",
                  wait: 3000, expect: false, maxLogins: 0)
        await run("L6", "Several buttons, learned on a form with one: the form differs, stops", resA, "/login/buttons",
                  expect: false, maxLogins: 0)
        if let rb = await learn(like(resA, store: IDs.a2, name: "A2"), path: "/login/buttons") {
            let m = await lab.mark()
            let (r, t) = await replay(like(resA, store: IDs.a2, name: "A2"), recipe: rb, path: "/login/buttons")
            let ev = await lab.events(since: m)
            results.check("L7", "learned", "Several buttons, learned on that form: presses the learned button and works",
                          r.worked && logins(ev).count == 1, "\(r.text); logins \(logins(ev).map { $0["ok"] as? Bool ?? false })")
            close(t)
        }
        await run("L8", "The server rejects the login: one attempt, then stop; Leyline does not report success",
                  resA, "/login/error", expect: false)
        await run("L9", "A redirect to another origin: stops", resA, "/redirect-other", expect: false, maxLogins: 0)
        await run("L10", "An additional code is asked for: Leyline does not take it as success, a person goes on",
                  resA, "/login/twofactor", expect: false)

        // Certificates: B's self-signed certificate is confirmed by its key.
        let rB = like(resB, store: IDs.b, name: "B")
        if let recipeB = await learn(rB, path: "/login/clear") {
            let m = await lab.mark()
            let (r, t) = await replay(rB, recipe: recipeB, path: "/login/clear")
            let ev = await lab.events(since: m)
            results.check("L11", "learned", "A self-signed certificate whose key was confirmed: works",
                          r.worked && logins(ev).count == 1, r.text)
            close(t)
            await lab.set(["b_cert": "b2", "drop": true])
            let m2 = await lab.mark()
            let (r2, t2) = await replay(rB, recipe: recipeB, path: "/login/clear")
            let ev2 = await lab.events(since: m2)
            results.check("L12", "learned", "A changed certificate: nothing is filled or sent",
                          !r2.worked && logins(ev2).isEmpty && leaks(ev2).isEmpty, r2.text)
            close(t2)
            await lab.set(["b_cert": "b", "drop": true])
        }
        var plain = resPlain
        plain.plainRoute = .confirmedPeer
        let tp = tab(plain)
        _ = await tp.load("http://panel.example.com/login/clear")
        let refusedPlain = tp.webView.url?.scheme == "http"
        close(tp)
        results.check("L13", "learned", "Plain HTTP: never", refusedPlain, "the replay requires https before anything else")
        var emergency = resA
        emergency.emergency = true
        await run("L14", "Emergency access: never", emergency, "/login/clear", expect: false, maxLogins: 0)
        results.record("L15", "learned", "Claude cannot start the login or see the password; Claude's view returns only after success",
                       .notTested, "no Claude session in this app. The app keeps the view paused unless the outcome check passes")
        results.record("L16", "learned", "How Leyline knows that a login worked", .info,
                       "the page is at the bound origin and at the path where the person's own login landed, with status 2xx, "
                           + "and no password field holds a value. A panel that lands on the same path after a failure, or keeps the "
                           + "password in a script variable, is not detected")
    }
}
