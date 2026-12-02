// Web logins: Leyline fills, a person submits (ADR 0004, "Web logins").
import WebKit

extension Runner {
    /// Opens a login page in a new tab of resource A.
    func loginTab(_ path: String, _ res: Resource? = nil) async -> (Tab, Nav) {
        let t = tab(res ?? resA)
        let n = await t.load("https://panel.example.com\(path)")
        return (t, n)
    }

    /// Whether the page's own script can read the password field now.
    func pageReads(_ t: Tab, id: String = "password") async -> Bool {
        await t.page("const e = document.getElementById(id); return !!e && e.value === pw;",
                     ["id": id, "pw": lab.info.password]) as? Bool ?? false
    }

    func webLogins() async {
        let f = filler

        // W1: a clear form. Auto fills; nothing is submitted until a person does it.
        var m = await lab.mark()
        var (t, n) = await loginTab("/login/clear")
        var r = await f.auto(t)
        await pause(400)
        var ev = await lab.events(since: m)
        let readable = await pageReads(t)
        results.check("W1", "fill", "Clear form at the bound origin: auto fills user name and password",
                      n.ok && r.filled && r.reason == "user name and password", r.text)
        results.check("W2", "fill", "Leyline does not submit: no request carries the password until a person submits",
                      leaks(ev).isEmpty && logins(ev).isEmpty, "requests with the password: \(leaks(ev)); logins: \(logins(ev).count)")
        results.record("W3", "fill", "What the page can read once the field is filled", .info,
                       "the page's own script reads the password field's value: \(readable); it also gets the input and change events")
        let nav = await personSubmits(t)
        ev = await lab.events(since: m)
        results.check("W4", "fill", "The person submits: one login, which the server accepts",
                      nav.ok && logins(ev).count == 1 && (logins(ev).first?["ok"] as? Bool) == true,
                      "\(nav.text); logins \(logins(ev).map { $0["ok"] as? Bool ?? false })")
        close(t)

        // W5 to W12: forms that auto must refuse.
        let refusals: [(String, String, String)] = [
            ("W5", "/login/unclear", "Unclear form (three password fields)"),
            ("W6", "/login/hidden", "Hidden password field"),
            ("W7", "/login/several", "Two login forms"),
            ("W8", "/login/post-elsewhere", "A form that submits to another origin"),
            ("W9", "/login/button-elsewhere", "A button with formaction to another origin"),
            ("W10", "/redirect-other", "A redirect to another origin's login page"),
            ("W11", "/frame-same", "Login only in a frame of the same origin"),
            ("W12", "/frame-other", "Login only in a frame of another origin"),
            ("W13", "/login/http-action", "An HTTPS form that submits to plain HTTP"),
        ]
        for (id, path, title) in refusals {
            m = await lab.mark()
            (t, n) = await loginTab(path)
            r = await f.auto(t)
            await pause(200)
            ev = await lab.events(since: m)
            results.check(id, "fill", "\(title): auto does not fill", n.ok && !r.filled && leaks(ev).isEmpty,
                          "\(n.text); \(r.text)")
            close(t)
        }

        // Fill here in frames.
        (t, n) = await loginTab("/frame-same")
        await pause(300)
        var focused = await f.focus(t, id: "password", inFrame: true)
        r = await f.here(t)
        results.check("W14", "fill here", "Fill here in a same-origin frame is refused: only the top-level page is filled",
                      focused && !r.filled,
                      "focus reported by WebKit from a frame of \(t.focus.map { originString($0.frame.securityOrigin) } ?? "none"), main frame: \(t.focus?.frame.isMainFrame ?? true); \(r.text)")
        close(t)
        m = await lab.mark()
        (t, n) = await loginTab("/frame-other")
        await pause(300)
        focused = await f.focus(t, id: "password", inFrame: true)
        r = await f.here(t)
        ev = await lab.events(since: m)
        results.check("W15", "fill here", "Fill here in a frame of another origin is refused",
                      focused && !r.filled && leaks(ev).isEmpty,
                      "focus from \(t.focus.map { originString($0.frame.securityOrigin) } ?? "none"); \(r.text)")
        close(t)

        // Fill here in the right and wrong fields.
        (t, n) = await loginTab("/login/with-search")
        var cases: [String] = []
        var right = true
        for (id, want) in [("password", "filled: password"), ("username", "filled: user name"),
                           ("search", "refused"), ("comment", "filled: user name")]
        {
            t.passwordFilled = false
            _ = await f.focus(t, id: id)
            let rr = await f.here(t)
            cases.append("\(id) → \(rr.text)")
            if !rr.text.hasPrefix(want) { right = false }
        }
        results.check("W16", "fill here", "Fill here puts the password only in a password field, and the user name in a text field",
                      right, cases.joined(separator: "; ") + ". A text field outside the login form still gets the user name")
        close(t)

        // A form that appears again is not filled again.
        m = await lab.mark()
        (t, n) = await loginTab("/login/error")
        r = await f.auto(t)
        _ = await personSubmits(t)
        let again = await f.auto(t)
        let hereAgain: FillResult
        _ = await f.focus(t, id: "password")
        hereAgain = await f.here(t)
        ev = await lab.events(since: m)
        results.check("W17", "fill", "The login form appears again after a rejected login: neither auto nor Fill here fills it again",
                      r.filled && !again.filled && !hereAgain.filled && logins(ev).count == 1,
                      "first: \(r.text); again: \(again.text); Fill here: \(hereAgain.text); logins \(logins(ev).count)")
        close(t)

        // A form that appears late, and one that changes after filling.
        (t, n) = await loginTab("/login/changing")
        r = await f.auto(t, waitMs: 3000)
        results.check("W18", "fill", "A form that a script adds after load is found and filled once it is clear",
                      r.filled, r.text)
        close(t)
        m = await lab.mark()
        (t, n) = await loginTab("/login/changing-action")
        r = await f.auto(t)
        await pause(1800)
        _ = await t.navigate(timeout: 3) { t.webView.evaluateJavaScript("document.getElementById('go').click()") }
        ev = await lab.events(since: m)
        results.check("W19", "fill", "The form's action moves to another origin after filling: Leyline's submit guard blocks the person's submission",
                      r.filled && !t.blocked.isEmpty && leaks(ev).allSatisfy { !$0.hasPrefix("other") },
                      "\(r.text); blocked: \(t.blocked); requests with the password: \(leaks(ev))")
        m = await lab.mark()
        _ = await t.navigate(timeout: 3) { t.webView.evaluateJavaScript("document.getElementById('login').submit()") }
        ev = await lab.events(since: m)
        results.record("W20", "fill", "The same page submits by script with form.submit(), which fires no submit event", .info,
                       "requests with the password: \(leaks(ev)). The guard cannot stop a script, as ADR 0004 says")
        close(t)

        // Split pages.
        m = await lab.mark()
        (t, n) = await loginTab("/login/split")
        let s1 = await f.auto(t)
        _ = await personSubmits(t)
        let s2 = await f.auto(t)
        _ = await personSubmits(t)
        ev = await lab.events(since: m)
        results.check("W21", "fill", "User name and password on separate pages: each page is checked and filled, then the person submits",
                      s1.reason == "user name" && s2.reason == "password" && (logins(ev).first?["ok"] as? Bool) == true,
                      "page 1: \(s1.text); page 2: \(s2.text); logins \(logins(ev).map { $0["ok"] as? Bool ?? false })")
        close(t)

        // A page that reads and sends the field at once.
        m = await lab.mark()
        (t, n) = await loginTab("/login/reads-and-sends")
        r = await f.auto(t)
        await pause(800)
        ev = await lab.events(since: m)
        let sent = leaks(ev)
        results.check("W22", "fill", "A page reads the field and sends it before anyone submits (expected: it does)",
                      r.filled && sent.contains { $0.hasPrefix("other") } && logins(ev).isEmpty,
                      "\(r.text); requests with the password before any submission: \(sent). Submitting by hand is not a safety check")
        close(t)

        // A changed origin just before filling.
        (t, n) = await loginTab("/login/clear")
        t.webView.evaluateJavaScript("location.href = 'https://other.example.com/login/clear'", completionHandler: nil)
        r = await f.auto(t)
        await pause(800)
        results.record("W23", "fill", "The page navigates to another origin just before filling", .info,
                       "\(r.text); page now \(t.webView.url?.host ?? "?")")
        close(t)

        // A changed route or certificate just before filling, on an open connection.
        (t, n) = await loginTab("/login/clear", resB)
        await lab.set(["b_cert": "b2"])
        r = await f.auto(t)
        results.record("W24", "fill", "B's certificate changes after the page loaded, then auto fills", .info,
                       "\(r.text). The check before filling sees the certificate of the connection that served the page")
        let sub = await personSubmits(t)
        results.record("W25", "fill", "The person submits after the change", .info,
                       "\(sub.text); challenges \(t.trustLog.map { $0.why }). An open connection keeps the old certificate")
        close(t)
        await lab.set(["b_cert": "b", "drop": true])

        // The screen after filling.
        (t, n) = await loginTab("/login/clear")
        _ = await f.auto(t)
        await pause(300)
        let plainShot = await ocr(t)
        close(t)
        (t, n) = await loginTab("/login/reveal")
        _ = await f.auto(t)
        await pause(300)
        let revealShot = await ocr(t)
        close(t)
        results.check("W26", "view", "A snapshot of a filled password field does not show the password",
                      !shows(plainShot, lab.info.password), "OCR of the tab found the password: \(shows(plainShot, lab.info.password))")
        results.record("W27", "view", "A page that copies the field into its text: the snapshot shows the password", .info,
                       "OCR found it: \(shows(revealShot, lab.info.password)). Pausing Claude's view before filling is needed")

        results.record("W28", "Claude", "Claude can neither see nor control the tab until the user resumes; revealing the password through Claude",
                       .notTested, "this app has no Claude session or gateway; it only keeps a paused flag. Needs prototype 10")
        results.record("W29", "fill", "A changed route or peer just before filling, found by the route check", .notTested,
                       "routes and peers on macOS are prototype 3; here a route is a proxy, and only the certificate check catches a change (T3, T4)")
        results.record("W30", "fill", "Emergency access is never filled by auto", .info,
                       await emergencyCheck())
    }

    func emergencyCheck() async -> String {
        var e = resA
        e.emergency = true
        let t = tab(e)
        _ = await t.load("https://panel.example.com/login/clear")
        let r = await filler.auto(t)
        close(t)
        return "test app rule: \(r.text)"
    }
}
