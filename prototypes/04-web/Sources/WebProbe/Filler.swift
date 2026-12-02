// Leyline's rules for filling a web login (ADR 0004), as the test app applies
// them. The checks that only the native side can make come first: the frame,
// its origin from WebKit, the page's certificate and the plain HTTP rule. The
// JavaScript checks the origin again, in case the page navigated meanwhile.
import AppKit
import WebKit

struct FillResult {
    var status: String
    var reason: String
    var filled: Bool { status == "filled" }
    var text: String { reason.isEmpty ? status : "\(status): \(reason)" }
}

@MainActor
struct Filler {
    let lab: Lab
    /// Bindings that the person consented to for plain HTTP behind a
    /// confirmed peer. Each key is the whole binding.
    static var plainConsent: Set<String> = []

    static func binding(_ tab: Tab) -> String {
        "\(tab.res.store)|\(tab.res.origin)|proxy:\(tab.res.proxyPort ?? 0)|\(tab.res.plainRoute)"
    }

    /// The checks before any fill. `click` means that the person chose to fill.
    func preflight(_ tab: Tab, frame: WKFrameInfo?, click: Bool, auto: Bool) -> FillResult? {
        if let frame {
            if !frame.isMainFrame { return FillResult(status: "refused", reason: "the field is in a frame (\(originString(frame.securityOrigin)))") }
            let o = originString(frame.securityOrigin)
            if o != tab.res.origin { return FillResult(status: "refused", reason: "the frame's origin is \(o)") }
        }
        guard let url = tab.webView.url else { return FillResult(status: "refused", reason: "no page") }
        let o = "\(url.scheme ?? "")://\(url.host ?? "")" + (url.port.map { ":\($0)" } ?? "")
        if o != tab.res.origin { return FillResult(status: "refused", reason: "the page's origin is \(o)") }
        if auto, tab.res.emergency { return FillResult(status: "refused", reason: "emergency access is never filled by auto") }
        if url.scheme == "http" {
            switch tab.res.plainRoute {
            case .unreadablePeer:
                return FillResult(status: "refused", reason: "plain HTTP with a required peer that cannot be read")
            case .confirmedPeer:
                if !Filler.plainConsent.contains(Filler.binding(tab)) {
                    return FillResult(status: "refused", reason: "plain HTTP: no consent for this exact binding")
                }
            case .localNetwork:
                if !(click || tab.plainClickedThisConnection) {
                    return FillResult(status: "refused", reason: "plain HTTP: needs one click on this connection")
                }
                tab.plainClickedThisConnection = true
            }
        } else {
            let (ok, why) = tab.identityConfirmed()
            if !ok { return FillResult(status: "refused", reason: "identity: \(why)") }
        }
        return nil
    }

    /// Auto: only the top-level page, only a clear form, once per connection.
    func auto(_ tab: Tab, waitMs: Int = 0, click: Bool = false) async -> FillResult {
        if let r = preflight(tab, frame: nil, click: click, auto: true) { return r }
        tab.viewPaused = true
        let r = await tab.js(FillJS.autoFill, [
            "expected": tab.res.origin, "username": lab.info.user, "password": lab.info.password,
            "fillUser": true, "fillPassword": !tab.passwordFilled, "waitMs": waitMs,
        ])
        let res = result(r)
        if res.filled, res.reason.contains("password") { tab.passwordFilled = true }
        return res
    }

    /// Fill here: the field that has focus, in the frame that reported it.
    func here(_ tab: Tab, click: Bool = true) async -> FillResult {
        guard let f = tab.focus else { return FillResult(status: "refused", reason: "no field has focus") }
        if let r = preflight(tab, frame: f.frame, click: click, auto: false) { return r }
        tab.viewPaused = true
        let r = await tab.js(FillJS.fillHere, [
            "expected": tab.res.origin, "username": lab.info.user, "password": lab.info.password,
            "fillPassword": !tab.passwordFilled,
        ], frame: f.frame)
        let res = result(r)
        if res.filled, res.reason == "password" { tab.passwordFilled = true }
        return res
    }

    /// Focuses a field, as a click would. For a field in a frame, the call
    /// runs in that frame, which WebKit names through the agent's messages.
    func focus(_ tab: Tab, id: String, inFrame: Bool = false) async -> Bool {
        tab.focus = nil
        let frame = inFrame ? tab.frames.last { !$0.isMainFrame } : nil
        if inFrame, frame == nil { return false }
        let ok = await tab.js(FillJS.focus, ["id": id], frame: frame) as? Bool ?? false
        try? await Task.sleep(for: .milliseconds(150))
        return ok && tab.focus != nil
    }

    func result(_ any: Any?) -> FillResult {
        let d = any as? [String: Any] ?? [:]
        return FillResult(status: d["status"] as? String ?? "error", reason: d["reason"] as? String ?? "\(String(describing: any))")
    }
}
