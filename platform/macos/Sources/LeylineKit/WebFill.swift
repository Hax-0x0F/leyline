import Foundation

// Filling a web login (ADR 0004, "Web logins"): Leyline fills, the person
// submits. The rules that need no WebKit live here, so they can be tested:
// what the page script found, whether a field may be filled, once per
// connection, and the pause of Claude's view. The core decides the login
// and gives the password only for an origin whose TLS key the tab
// confirmed (`Logins.fillWeb`); these rules decide where it may go.

/// The scripts of the fill. They run in Leyline's own content world, which
/// the page cannot see: its functions, the field that has focus and the
/// message handler. **The page can still read any value that is put into
/// its fields, and send it before anyone submits** (prototype 4, W3, W22).
/// They never click, press Enter or submit a form.
public enum WebFillScript {
    /// The content world's name.
    public static let world = "leyline-fill"
    /// The message handler, in that world only.
    public static let handler = "leyline"

    /// Injected into every frame at the end of each document. Records the
    /// field that has focus and reports it with its form's targets, reports
    /// changes of the top-level page (a login form that a script adds), and
    /// after a fill blocks a submission to another origin by a button. It
    /// cannot stop a script that calls `form.submit()` (prototype 4, W20).
    public static let agent = """
    (() => {
      if (window.__leylineAgent) return;
      window.__leylineAgent = true;
      const post = (m) => { try { window.webkit.messageHandlers.\(handler).postMessage(m); } catch (e) {} };
      \(helpers)
      document.addEventListener('focusin', (e) => {
        const el = e.target;
        window.__leylineFocused = el;
        const input = el instanceof HTMLInputElement;
        post({ type: 'focus', inputType: input ? (el.type || 'text') : (el.tagName || '').toLowerCase(),
               targets: input && el.form ? targets(el.form) : [] });
      }, true);
      document.addEventListener('submit', (e) => {
        if (!window.__leylineGuard) return;
        const f = e.target, b = e.submitter;
        const fa = b && b.getAttribute ? b.getAttribute('formaction') : null;
        const t = origin(fa !== null && fa !== undefined ? fa : (f.getAttribute('action') || document.URL));
        if (t !== location.origin) {
          e.preventDefault();
          e.stopImmediatePropagation();
          post({ type: 'blocked' });
        }
      }, true);
      if (window.top === window) {
        let timer = null;
        const changed = () => { clearTimeout(timer); timer = setTimeout(() => post({ type: 'changed' }), 400); };
        new MutationObserver(changed).observe(document.documentElement, { childList: true, subtree: true,
          attributes: true, attributeFilter: ['style', 'class', 'hidden', 'type', 'disabled'] });
      }
      post({ type: 'hello' });
    })();
    """

    /// Shared by every script: visibility, the origins a form submits to,
    /// the login form, and setting a value as a person's typing does.
    static let helpers = """
    const visible = (el) => {
      if (!el || !el.isConnected || el.type === 'hidden' || el.disabled || el.readOnly) return false;
      const s = getComputedStyle(el);
      if (s.display === 'none' || s.visibility !== 'visible' || Number(s.opacity) === 0) return false;
      const r = el.getBoundingClientRect();
      return r.width >= 4 && r.height >= 4 && el.getClientRects().length > 0;
    };
    const textTypes = ['text', 'email'];
    const origin = (u) => { try { return new URL(u, document.baseURI).origin; } catch (e) { return 'null'; } };
    const targets = (f) => {
      const t = [origin(f.getAttribute('action') || document.URL)];
      for (const b of f.querySelectorAll('button, input[type=submit], input[type=image]')) {
        if (b.type !== 'submit' && b.type !== 'image') continue;
        const fa = b.getAttribute('formaction');
        if (fa !== null) t.push(origin(fa));
      }
      return [...new Set(t)];
    };
    const passwords = () => [...document.querySelectorAll('input[type=password]')]
      .filter(e => (e.autocomplete || '') !== 'new-password');
    const analyse = () => {
      const all = passwords();
      let vis = all.filter(visible);
      if (vis.length > 1) {
        const current = vis.filter(e => e.autocomplete === 'current-password');
        if (current.length !== 1) return { status: 'unclear', reason: 'several password fields' };
        vis = current;
      }
      if (vis.length === 0 && all.length > 0) return { status: 'unclear', reason: 'hidden password field' };
      let form, pw = null, user = null;
      if (vis.length === 1) {
        pw = vis[0];
        form = pw.form;
        if (!form) return { status: 'unclear', reason: 'password field outside a form' };
        const before = [...form.elements].filter(e => e instanceof HTMLInputElement && textTypes.includes(e.type) &&
          visible(e) && (e.compareDocumentPosition(pw) & Node.DOCUMENT_POSITION_FOLLOWING));
        const named = before.filter(e => e.autocomplete === 'username');
        if (named.length === 1) user = named[0];
        else if (before.length === 1) user = before[0];
        else if (before.length > 1) return { status: 'unclear', reason: 'several user name fields' };
      } else {
        const c = [...document.querySelectorAll('input')].filter(e => textTypes.includes(e.type) && visible(e) &&
          e.form && (e.autocomplete === 'username' || /user|login|email/i.test(e.name + ' ' + e.id)));
        if (c.length === 0) return { status: 'none', reason: '' };
        if (c.length > 1) return { status: 'unclear', reason: 'several user name fields' };
        user = c[0];
        form = user.form;
      }
      if (document.querySelectorAll('form').length > 1) {
        const forms = new Set(all.filter(visible).map(e => e.form));
        if (forms.size > 1) return { status: 'unclear', reason: 'several login forms' };
      }
      return { status: 'clear', reason: '', user, pw, form };
    };
    const setValue = (el, v) => {
      Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set.call(el, v);
      el.dispatchEvent(new Event('input', { bubbles: true }));
      el.dispatchEvent(new Event('change', { bubbles: true }));
    };
    """

    /// What the top-level page shows, for `PageAnalysis`. Reads no value.
    public static let analyse = helpers + """
    const a = analyse();
    const any = [...document.querySelectorAll('input[type=password]')];
    return { status: a.status, reason: a.reason, hasUser: !!a.user, hasPassword: !!a.pw,
             passwordField: any.some(visible), passwordHasValue: any.some(e => e.value !== ''),
             targets: a.form ? targets(a.form) : [], origin: location.origin, top: window.top === window };
    """

    /// Auto, in the top-level page only. Arguments: `expected` (the bound
    /// origin), `user`, `password` (empty when only the user name is
    /// filled), `fillUser`, `fillPassword`. It checks the page again, since
    /// it may have changed after the analysis.
    public static let fill = helpers + """
    if (window.top !== window) return { status: 'refused', reason: 'frame' };
    if (location.origin !== expected) return { status: 'refused', reason: 'origin' };
    const a = analyse();
    if (a.status !== 'clear') return { status: 'refused', reason: 'changed' };
    for (const t of targets(a.form)) if (t !== expected) return { status: 'refused', reason: 'form' };
    if (fillPassword && !a.pw) return { status: 'refused', reason: 'changed' };
    const user_ = fillUser && a.user;
    if (user_) setValue(a.user, user);
    if (fillPassword) { setValue(a.pw, password); window.__leylineGuard = true; }
    return { status: 'filled', user: !!user_, password: !!fillPassword };
    """

    /// Fill here, in the frame that reported the focus. Arguments:
    /// `expected` (the bound origin), `value`, `kind` (`user` or
    /// `password`).
    public static let fillHere = helpers + """
    const el = window.__leylineFocused;
    if (!el || !el.isConnected || document.activeElement !== el) return { status: 'refused', reason: 'focus' };
    if (location.origin !== expected) return { status: 'refused', reason: 'origin' };
    if (!(el instanceof HTMLInputElement) || !visible(el)) return { status: 'refused', reason: 'field' };
    if (el.form) for (const t of targets(el.form)) if (t !== expected) return { status: 'refused', reason: 'form' };
    if (kind === 'password') {
      if (el.type !== 'password') return { status: 'refused', reason: 'field' };
      setValue(el, value);
      window.__leylineGuard = true;
      return { status: 'filled' };
    }
    if (!textTypes.includes(el.type)) return { status: 'refused', reason: 'field' };
    setValue(el, value);
    return { status: 'filled' };
    """
}

/// What the analysis script found in the top-level page. Never a value.
public struct PageAnalysis: Equatable, Sendable {
    public enum Status: String, Sendable {
        /// No login form.
        case none
        /// Exactly one login form, with its fields.
        case clear
        /// Fields that Leyline cannot pick by itself: several forms or
        /// password fields, a hidden field, a field outside a form.
        case unclear
    }

    public var status: Status
    public var reason: String
    public var hasUser: Bool
    public var hasPassword: Bool
    /// Whether any password field is visible, also an unclear one.
    public var passwordField: Bool
    /// Whether any password field has a value.
    public var passwordHasValue: Bool
    /// The origins that the login form submits to, by its action and its
    /// buttons' `formaction`.
    public var targets: [String]
    /// The page's origin, as the page itself reports it.
    public var origin: String
    /// Whether the script ran in the top-level page.
    public var top: Bool

    public init(status: Status, reason: String = "", hasUser: Bool = false, hasPassword: Bool = false,
                passwordField: Bool = false, passwordHasValue: Bool = false, targets: [String] = [],
                origin: String, top: Bool = true) {
        self.status = status
        self.reason = reason
        self.hasUser = hasUser
        self.hasPassword = hasPassword
        self.passwordField = passwordField
        self.passwordHasValue = passwordHasValue
        self.targets = targets
        self.origin = origin
        self.top = top
    }

    /// From the script's result; `nil` if it is not one.
    public init?(_ any: Any?) {
        guard let d = any as? [String: Any], let raw = d["status"] as? String, let status = Status(rawValue: raw),
              let origin = d["origin"] as? String else { return nil }
        self.init(status: status, reason: d["reason"] as? String ?? "", hasUser: d["hasUser"] as? Bool ?? false,
                  hasPassword: d["hasPassword"] as? Bool ?? false, passwordField: d["passwordField"] as? Bool ?? false,
                  passwordHasValue: d["passwordHasValue"] as? Bool ?? false,
                  targets: d["targets"] as? [String] ?? [], origin: origin, top: d["top"] as? Bool ?? false)
    }
}

/// The field that has focus, as the agent reported it, with the frame that
/// WebKit named for the message.
public struct FocusedField: Equatable, Sendable {
    /// The input's type (`text`, `email`, `password`, …) or another
    /// element's tag.
    public var inputType: String
    /// The origins its form submits to; empty outside a form.
    public var targets: [String]
    /// Whether WebKit says the message came from the top-level page.
    public var isMainFrame: Bool
    /// The frame's origin, from WebKit; `nil` if it has none.
    public var frameOrigin: WebOrigin?

    public init(inputType: String, targets: [String], isMainFrame: Bool, frameOrigin: WebOrigin?) {
        self.inputType = inputType
        self.targets = targets
        self.isMainFrame = isMainFrame
        self.frameOrigin = frameOrigin
    }
}

/// Why Leyline does not fill.
public enum WebFillRefusal: Equatable, Sendable {
    /// Plain HTTP: no identity. ADR 0004 allows a password there only after
    /// route and peer checks, which are not built yet.
    case plainHTTP
    /// The page is not at the bound origin (scheme, host and port).
    case notTheBoundOrigin
    /// Auto fills only the top-level page.
    case frame
    /// Fill here: the field is in a frame of another origin.
    case frameOfAnotherOrigin
    /// The form submits to another origin.
    case formSubmitsElsewhere(String)
    /// A password was already filled on this connection: the picker.
    case alreadyFilled
    /// Fill here: the focused element is not a user name or password field.
    case notALoginField(String)

    /// A stable name, for the debug log.
    public var code: String {
        switch self {
        case .plainHTTP: "plain-http"
        case .notTheBoundOrigin: "not-the-bound-origin"
        case .frame: "frame"
        case .frameOfAnotherOrigin: "frame-of-another-origin"
        case .formSubmitsElsewhere: "form-submits-elsewhere"
        case .alreadyFilled: "already-filled"
        case .notALoginField: "not-a-login-field"
        }
    }
}

/// What may be filled, before the core is asked for the login.
public enum WebFillPlan: Equatable, Sendable {
    /// Auto: the clear form's user name field, password field or both.
    case form(user: Bool, password: Bool)
    /// Fill here: the focused field takes the user name.
    case userField
    /// Fill here: the focused field takes the password.
    case passwordField
    /// Auto found fields it cannot pick by itself: the person clicks in a
    /// field and chooses Fill Here.
    case unclear
    /// No login form.
    case nothing
    case refused(WebFillRefusal)

    /// Whether a user name goes into the page.
    public var user: Bool {
        switch self {
        case let .form(user, _): user
        case .userField: true
        default: false
        }
    }

    /// Whether a password goes into the page.
    public var password: Bool {
        switch self {
        case let .form(_, password): password
        case .passwordField: true
        default: false
        }
    }
}

/// Where a login may go (ADR 0004, "Web logins"). The core then checks the
/// route, identity and binding, and the scripts check the page again just
/// before they fill.
public enum WebFillRules {
    /// Auto: only clearly found, visible login fields, in the top-level
    /// page, at the bound origin, in a form that submits to the same
    /// origin; a password once per connection.
    public static func auto(page: WebOrigin?, bound: WebOrigin, analysis: PageAnalysis, passwordFilled: Bool) -> WebFillPlan {
        if bound.scheme != "https" || page?.scheme != "https" { return .refused(.plainHTTP) }
        guard page == bound, origin(analysis.origin) == bound else { return .refused(.notTheBoundOrigin) }
        guard analysis.top else { return .refused(.frame) }
        switch analysis.status {
        case .none: return .nothing
        case .unclear: return .unclear
        case .clear: break
        }
        if let other = analysis.targets.first(where: { origin($0) != bound }) { return .refused(.formSubmitsElsewhere(other)) }
        if analysis.hasPassword {
            return passwordFilled ? .refused(.alreadyFilled) : .form(user: analysis.hasUser, password: true)
        }
        return analysis.hasUser ? .form(user: true, password: false) : .nothing
    }

    /// Fill here: the field that the person clicked in. The same checks,
    /// except that it may be in a frame whose origin is exactly both the
    /// top-level page's origin and the bound origin (decided on
    /// 2026-12-02). Never a frame of any other origin.
    public static func fillHere(page: WebOrigin?, bound: WebOrigin, field: FocusedField, passwordFilled: Bool) -> WebFillPlan {
        if bound.scheme != "https" || page?.scheme != "https" { return .refused(.plainHTTP) }
        guard page == bound else { return .refused(.notTheBoundOrigin) }
        guard field.frameOrigin == bound else {
            return .refused(field.isMainFrame ? .notTheBoundOrigin : .frameOfAnotherOrigin)
        }
        if let other = field.targets.first(where: { origin($0) != bound }) { return .refused(.formSubmitsElsewhere(other)) }
        switch field.inputType {
        case "password": return passwordFilled ? .refused(.alreadyFilled) : .passwordField
        case "text", "email": return .userField
        default: return .refused(.notALoginField(field.inputType))
        }
    }

    /// An origin as the page or a form names it: `https://host:port`, or
    /// `null` for an opaque one.
    static func origin(_ text: String) -> WebOrigin? {
        URL(string: text).flatMap(WebOrigin.init(url:))
    }
}

/// One connection's fills: a password once, and then what the next page
/// shows says how it went. A login form that appears again may mean that
/// the server rejected the login, which Leyline cannot always tell, so it
/// counts as unknown and is not filled again.
public struct WebFillSession: Equatable, Sendable {
    public private(set) var passwordFilled = false
    /// A filled password waits for the page to show how it went.
    public private(set) var awaitingResult = false
    /// The waiting password went into Leyline's window for HTTP
    /// authentication, whose answer is the server's status. A form's answer
    /// is the page that follows, never the status: a server shows a
    /// rejected form again with 200.
    public private(set) var awaitingHTTPLogin = false

    public enum Seen: Equatable, Sendable {
        /// Nothing to say yet.
        case nothing
        /// A page without a password field: the login is taken as accepted.
        case accepted
        /// An empty password field again: unknown, treated as rejected.
        case formAgain
    }

    public init() {}

    /// A password was filled: into the page, or with `httpLogin` into the
    /// window for HTTP authentication.
    public mutating func filledPassword(httpLogin: Bool = false) {
        passwordFilled = true
        awaitingResult = true
        awaitingHTTPLogin = httpLogin
    }

    /// Whether a password may not go in again on this connection: auto, or
    /// Fill Here with the login auto would choose, fill once; a login that
    /// the person chose with Log In As… may fill again (ADR 0004). The core
    /// applies the same rule to every fill.
    public func refusesPassword(personChoseLogin: Bool) -> Bool {
        passwordFilled && !personChoseLogin
    }

    /// The answer was recorded some other way (the tab closed).
    public mutating func resultRecorded() {
        awaitingResult = false
        awaitingHTTPLogin = false
    }

    /// The server answered a top-level request of the bound origin. Only a
    /// filled HTTP login is accepted by it, unless the server asks again
    /// (401); a filled form waits for the page that follows (`seen`).
    public mutating func httpAnswered(status: Int) -> Seen {
        guard awaitingResult, awaitingHTTPLogin, status != 401 else { return .nothing }
        resultRecorded()
        return .accepted
    }

    /// A page was seen after the fill: `navigated` when a top-level page
    /// finished loading, else a change in the same page.
    public mutating func seen(_ analysis: PageAnalysis, navigated: Bool) -> Seen {
        guard awaitingResult else { return .nothing }
        if analysis.passwordField && !analysis.passwordHasValue {
            resultRecorded()
            return .formAgain
        }
        if navigated && !analysis.passwordField {
            resultRecorded()
            return .accepted
        }
        return .nothing
    }
}

/// The frames below the top-level page whose agents said hello, newest
/// last, for the Debug bridge, which focuses fields in them. A new page
/// clears them when it commits, never when it finishes: a frame's agent
/// says hello before the top-level page's own load ends (GUI #4, F3).
public struct WebChildFrames<Frame> {
    public private(set) var frames: [Frame] = []
    /// At most this many are kept, the oldest dropped first.
    public static var limit: Int { 8 }

    public init() {}

    public mutating func hello(_ frame: Frame) {
        frames.append(frame)
        if frames.count > Self.limit { frames.removeFirst() }
    }

    /// A new top-level document replaced the page.
    public mutating func pageCommitted() { frames = [] }

    public var last: Frame? { frames.last }
}

/// Claude's view and control of a tab (ADR 0004, ADR 0012): they stop
/// before Leyline fills a login and stay paused until the person resumes
/// them. **A seam:** the web tab has no Claude feature yet, so nothing
/// reads this; when Claude can see or control a tab, it must ask here
/// first.
public final class ClaudeViewGate: @unchecked Sendable {
    private let lock = NSLock()
    private var isPaused = false

    public init() {}

    /// Whether Claude's view and control are paused.
    public var paused: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isPaused
    }

    /// Before a fill.
    public func pauseBeforeFill() {
        lock.lock()
        isPaused = true
        lock.unlock()
    }

    /// Only a person's own command resumes them; nothing else does.
    public func resumeByPerson() {
        lock.lock()
        isPaused = false
        lock.unlock()
    }
}
