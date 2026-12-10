import AppKit
import LeylineFFI
import LeylineKit
import Security
import WebKit

/// The web tab's fill of logins from vaults (ADR 0004, "Web logins"):
/// Leyline fills, the person submits. The core chooses the login and checks
/// the binding, with the tab's confirmed TLS key as the target's identity
/// (`Logins.tlsIdentityConfirmed`); `WebFillRules` say where a value may go;
/// the scripts in Leyline's own content world check the page again just
/// before they put it in. A password crosses into Swift only inside
/// `WebFillDelivery.fill`, for the one call that puts it in the page.
@MainActor
final class WebTabFiller: NSObject {
    private weak var tab: WebTabController?
    let world = WKContentWorld.world(name: WebFillScript.world)
    private(set) var session = WebFillSession()
    /// Claude's view and control of this tab: paused before every fill
    /// until the person resumes them. A seam: no Claude feature reads it yet.
    let claudeView = ClaudeViewGate()
    /// One connection for the tab's life: auto fills a password once in it.
    private var connection: UInt64?
    private var logins: Logins?
    private(set) var focus: (field: FocusedField, frame: WKFrameInfo)?
    /// Frames that are not the top-level page, as their agents said hello;
    /// for the Debug bridge, which focuses fields in them.
    private(set) var childFrames = WebChildFrames<WKFrameInfo>()
    /// A login flow or a fill is running.
    private var busy = false
    /// The person cancelled a step of auto: it stops for this connection.
    private var autoDeclined = false
    /// Auto ran, or said why not, for the page now shown.
    private var autoDoneForPage = false
    /// A filled password, waiting for the page to show how it went.
    private var pending: PendingFill?
    /// A login chosen with Log In As… for a field that Fill Here names next.
    private var staged: (token: UInt64, info: AttemptInfo)?
    private var closed = false

    struct PendingFill {
        let token: UInt64
        let record: UUID
    }

    init(tab: WebTabController) {
        self.tab = tab
        super.init()
    }

    /// Adds the agent and the message handler to a new web view's
    /// configuration, in Leyline's content world only.
    func install(into controller: WKUserContentController) {
        controller.addUserScript(WKUserScript(source: WebFillScript.agent, injectionTime: .atDocumentEnd,
                                              forMainFrameOnly: false, in: world))
        controller.add(WebFillMessages(filler: self), contentWorld: world, name: WebFillScript.handler)
    }

    // MARK: Messages from the agent

    func received(_ message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        let frame = message.frameInfo
        switch type {
        case "focus":
            let field = FocusedField(inputType: body["inputType"] as? String ?? "", targets: body["targets"] as? [String] ?? [],
                                     isMainFrame: frame.isMainFrame, frameOrigin: Self.origin(frame.securityOrigin))
            focus = (field, frame)
            DebugBridge.log("web fill focus type=\(field.inputType) main=\(field.isMainFrame) origin=\(field.frameOrigin?.description ?? "-")")
        case "changed":
            guard frame.isMainFrame else { return }
            Task { await pageChanged(navigated: false) }
        case "blocked":
            tab?.showMessage(LW("Leyline stopped this form from sending the filled login to another origin."))
        case "hello":
            if !frame.isMainFrame { childFrames.hello(frame) }
        default: break
        }
    }

    /// A frame's origin as WebKit names it; `nil` for an opaque one, such
    /// as a sandboxed frame.
    static func origin(_ security: WKSecurityOrigin) -> WebOrigin? {
        let scheme = security.protocol.lowercased()
        guard scheme == "https" || scheme == "http", !security.host.isEmpty else { return nil }
        return WebOrigin(scheme: scheme, host: security.host, port: security.port == 0 ? nil : security.port)
    }

    // MARK: Pages

    /// A new top-level document replaced the page. Its frames load after
    /// this and say hello before the page finishes, so what belonged to the
    /// old page is dropped here, not in `pageFinished`.
    func pageCommitted() {
        focus = nil
        childFrames.pageCommitted()
    }

    /// A top-level page finished loading.
    func pageFinished() {
        autoDoneForPage = false
        dropStaged()
        Task { await pageChanged(navigated: true) }
    }

    /// What the page shows now: how a filled login went, then auto.
    private func pageChanged(navigated: Bool) async {
        guard !busy, !closed, let tab, tab.state == .loaded, let analysis = await analyse() else { return }
        switch session.seen(analysis, navigated: navigated) {
        case .accepted:
            await finish(.accepted)
        case .formAgain:
            await finish(.unknown)
            autoDoneForPage = true
            tab.showMessage(LW("The login form appeared again, so the server may have rejected the login. Leyline does not fill it again on this connection: choose a login with Log In As…"),
                            logInAs: true)
            return
        case .nothing: break
        }
        guard !autoDeclined, !autoDoneForPage, let web = tab.webView else { return }
        let plan = WebFillRules.auto(page: web.url.flatMap(WebOrigin.init(url:)), bound: tab.origin, analysis: analysis,
                                     passwordFilled: session.passwordFilled)
        DebugBridge.log("web fill auto plan=\(Self.debugName(plan))")
        switch plan {
        case .form:
            autoDoneForPage = true
            guard let chosen = await chooseLogin(logInAs: false, auto: true) else { return }
            await put(plan, token: chosen.token, info: chosen.info, frame: nil)
        case .unclear:
            autoDoneForPage = true
            tab.showMessage(LW("Leyline found login fields that it cannot pick by itself. Click in the field and choose Session › Fill Here."))
        case let .refused(.formSubmitsElsewhere(target)):
            autoDoneForPage = true
            tab.showMessage(LWf("This login form sends to %@, so Leyline does not fill it.", D(target)))
        case .refused(.alreadyFilled):
            // A login form again on this connection: the picker, never auto.
            autoDoneForPage = true
            tab.showMessage(SSHLoginFlow.pickerText("already-filled"), logInAs: true)
        case .refused, .nothing, .userField, .passwordField:
            break
        }
    }

    /// Runs the analysis in the top-level page.
    private func analyse() async -> PageAnalysis? {
        guard let web = tab?.webView else { return nil }
        let result = try? await web.callAsyncJavaScript(WebFillScript.analyse, arguments: [:], in: nil, contentWorld: world)
        return PageAnalysis(result)
    }

    // MARK: Commands

    /// Whether Fill Here can be offered: a field in this tab has focus.
    var canFillHere: Bool { !busy && focus != nil && tab?.state == .loaded }
    var canLogInAs: Bool { !busy && tab?.state == .loaded }

    /// Fill Here: the field that the person clicked in.
    func fillHere() {
        Task { await doFillHere() }
    }

    /// Fill Here in the page's context menu.
    @objc func fillHere(_ sender: Any?) { fillHere() }

    private func doFillHere() async {
        guard !busy, let tab, let web = tab.webView else { return }
        guard let (field, frame) = focus else {
            tab.showMessage(LW("Click in a user name or password field first, then choose Fill Here."))
            return
        }
        // A login chosen with Log In As… is the person's own choice, which
        // may fill again after an earlier fill (ADR 0004).
        let plan = WebFillRules.fillHere(page: web.url.flatMap(WebOrigin.init(url:)), bound: tab.origin, field: field,
                                         passwordFilled: session.refusesPassword(personChoseLogin: staged != nil))
        DebugBridge.log("web fill here plan=\(Self.debugName(plan))")
        switch plan {
        case .userField, .passwordField:
            let chosen: (token: UInt64, info: AttemptInfo)?
            if let staged {
                self.staged = nil
                chosen = staged
            } else {
                chosen = await chooseLogin(logInAs: false, auto: false)
            }
            guard let chosen else { return }
            await put(plan, token: chosen.token, info: chosen.info, frame: frame)
        case let .refused(reason):
            tab.showMessage(Self.refusalText(reason, bound: tab.origin), logInAs: reason == .alreadyFilled)
        case .form, .unclear, .nothing:
            break
        }
    }

    /// Log In As…: the picker, then the clear form, else the field that has
    /// focus; else the login waits for Fill Here.
    func logInAs() {
        Task { await doLogInAs() }
    }

    private func doLogInAs() async {
        guard !busy, let tab else { return }
        dropStaged()
        guard let chosen = await chooseLogin(logInAs: true, auto: false), let web = tab.webView else { return }
        let page = web.url.flatMap(WebOrigin.init(url:))
        if let analysis = await analyse() {
            let plan = WebFillRules.auto(page: page, bound: tab.origin, analysis: analysis,
                                         passwordFilled: session.refusesPassword(personChoseLogin: true))
            if case .form = plan {
                await put(plan, token: chosen.token, info: chosen.info, frame: nil)
                return
            }
        }
        if let (field, frame) = focus {
            let plan = WebFillRules.fillHere(page: page, bound: tab.origin, field: field,
                                             passwordFilled: session.refusesPassword(personChoseLogin: true))
            if plan == .userField || plan == .passwordField {
                await put(plan, token: chosen.token, info: chosen.info, frame: frame)
                return
            }
        }
        staged = chosen
        DebugBridge.log("web fill staged")
        tab.showMessage(LW("Click in the field for this login, then choose Session › Fill Here."))
    }

    private func dropStaged() {
        guard let staged, let logins else {
            staged = nil
            return
        }
        self.staged = nil
        let token = staged.token
        Task.detached { logins.cancelAttempt(token: token) }
    }

    // MARK: The login

    /// Confirms the page's TLS key for this connection, then follows the
    /// core's steps: auto, the binding, emergency access, unlocking, the
    /// picker. `auto` never opens the picker by itself.
    private func chooseLogin(logInAs: Bool, auto: Bool) async -> (token: UInt64, info: AttemptInfo)? {
        guard let tab, let workspace = tab.workspace else { return nil }
        let logins: Logins
        switch await LoginsHub.shared.logins(for: workspace, retry: !auto) {
        case let .success(opened): logins = opened
        case let .failure(error):
            tab.showMessage(LoginsHub.unavailableText(error) + " " + LL("Type the login."))
            return nil
        }
        guard let spki = await pageKey() else {
            DebugBridge.log("web fill no identity")
            tab.showMessage(SSHLoginFlow.refusalText("web-identity-not-confirmed"))
            return nil
        }
        return await choose(logins: logins, spki: spki, logInAs: logInAs, auto: auto)
    }

    /// The core's steps with a TLS key already confirmed for the origin.
    private func choose(logins: Logins, spki: String, logInAs: Bool, auto: Bool) async -> (token: UInt64, info: AttemptInfo)? {
        guard let tab else { return nil }
        self.logins = logins
        let connection = self.connection ?? LoginsHub.shared.newConnection()
        self.connection = connection
        let host = tab.origin.host
        let port = UInt16(clamping: tab.origin.port)
        await offMain { logins.tlsIdentityConfirmed(connection: connection, address: host, port: port, spki: spki) }
        let request = LoginRequest(logins: logins, resourceFile: tab.file, access: tab.target.accessId, connection: connection,
                                   target: TargetCheck(address: host, port: port, agentKeys: []))
        busy = true
        defer { busy = false }
        let result = await SSHLoginFlow.run(request, resourceName: tab.resourceName, accessName: tab.accessName, agentKeys: [],
                                            logInAs: logInAs, web: true, autoOnly: auto, window: tab.view.window)
        switch result {
        case let .ready(token, info):
            return (token, info)
        case .cancelled, .typedInTerminal:
            if auto { autoDeclined = true }
            DebugBridge.log("web fill cancelled")
        case let .pickerNeeded(text), let .refused(text):
            tab.showMessage(text, logInAs: true)
        }
        return nil
    }

    /// The page's key, if the system trusts its certificate or the person
    /// confirmed it, the workspace expects it (when it lists keys), and the
    /// page is at the bound origin. The trust that WebKit reports is the
    /// one of the connection that served the page (prototype 4, W24).
    private func pageKey() async -> String? {
        guard let tab, let web = tab.webView, let url = web.url, WebOrigin(url: url) == tab.origin,
              tab.origin.scheme == "https", let trust = web.serverTrust else { return nil }
        let box = TrustBox(trust: trust)
        let (trusted, key) = await Task.detached { () -> (Bool, String?) in
            (SecTrustEvaluateWithError(box.trust, nil), Self.leafKey(box.trust))
        }.value
        return tab.allowedKey(systemTrusted: trusted, key: key, port: tab.origin.port)
    }

    /// The SPKI hash of a trust's leaf certificate, without evaluating it.
    nonisolated static func leafKey(_ trust: SecTrust) -> String? {
        let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first
        return leaf.flatMap { CertificateKey.spkiHash(certificateDER: SecCertificateCopyData($0) as Data) }
    }

    // MARK: Filling

    /// Puts the login where `plan` says. A password goes only through the
    /// core's `fillWeb`, into `inject`; a user name alone needs no secret,
    /// and its attempt is dropped (nothing was sent).
    private func put(_ plan: WebFillPlan, token: UInt64, info: AttemptInfo, frame: WKFrameInfo?) async {
        guard let tab, let logins else { return }
        // Claude's view and control stop before filling (ADR 0004).
        claudeView.pauseBeforeFill()
        DebugBridge.log("web claude paused")
        guard let spki = await pageKey() else {
            await offMain { logins.cancelAttempt(token: token) }
            tab.showMessage(SSHLoginFlow.refusalText("web-identity-not-confirmed"))
            return
        }
        busy = true
        defer { busy = false }
        guard plan.password else {
            let filled = await inject(plan, user: info.user, password: "", frame: frame, spki: spki)
            await offMain { logins.cancelAttempt(token: token) }
            DebugBridge.log("web fill filled=\(filled) user=\(plan.user) password=false")
            return
        }
        guard info.deliversPassword else {
            await offMain { logins.cancelAttempt(token: token) }
            return
        }
        let sink = WebFillDelivery { [weak self] password in
            await self?.inject(plan, user: info.user, password: password, frame: frame, spki: spki) ?? false
        }
        let result: Result<Void, Error> = await offMainThread { Result { try logins.fillWeb(token: token, sink: sink) } }
        switch result {
        case .success:
            session.filledPassword()
            let record = SessionRecord(start: Date(), workspaceID: tab.workspaceDataID, resourceID: tab.target.resourceId,
                                       accessID: tab.target.accessId, account: info.user, method: .filledPassword,
                                       keyFingerprint: nil, emergency: info.emergency)
            SSHLocal.sessionLog.started(record)
            pending = PendingFill(token: token, record: record.id)
            DebugBridge.log("web fill filled=true user=\(plan.user) password=true emergency=\(info.emergency)")
        case let .failure(error):
            DebugBridge.log("web fill failed \((error as? HandFailure).map { "\($0)" } ?? "error")")
            let failure = error as? HandFailure
            tab.showMessage(failure.map(SSHLoginFlow.handText) ?? LL("The password cannot be reached now. Nothing was sent."),
                            logInAs: failure == .AlreadyFilled)
        }
    }

    /// The last checks and the fill, on the main thread: the tab is open,
    /// the page is still at the bound origin with the same key, and the
    /// script checks the page itself again.
    private func inject(_ plan: WebFillPlan, user: String, password: String, frame: WKFrameInfo?, spki: String) async -> Bool {
        guard !closed, let tab, let web = tab.webView, let url = web.url, WebOrigin(url: url) == tab.origin,
              let trust = web.serverTrust, Self.leafKey(trust) == spki else {
            DebugBridge.log("web fill refused reason=changed")
            return false
        }
        let expected = tab.origin.description
        let result: Any?
        do {
            switch plan {
            case let .form(fillUser, fillPassword):
                result = try await web.callAsyncJavaScript(WebFillScript.fill, arguments: [
                    "expected": expected, "user": user, "password": password, "fillUser": fillUser, "fillPassword": fillPassword,
                ], in: nil, contentWorld: world)
            case .userField, .passwordField:
                result = try await web.callAsyncJavaScript(WebFillScript.fillHere, arguments: [
                    "expected": expected, "value": plan == .passwordField ? password : user,
                    "kind": plan == .passwordField ? "password" : "user",
                ], in: frame, contentWorld: world)
            default:
                return false
            }
        } catch {
            DebugBridge.log("web fill script failed")
            return false
        }
        let status = (result as? [String: Any])?["status"] as? String
        if status != "filled" {
            DebugBridge.log("web fill refused reason=page-\((result as? [String: Any])?["reason"] as? String ?? "?")")
        }
        return status == "filled"
    }

    // MARK: HTTP authentication

    /// Prepares a login from a vault for Leyline's own window for HTTP
    /// authentication (Basic, Digest): the bound HTTPS origin only, a
    /// password once per connection, with the key that this tab confirmed
    /// for the connection that asked. Nil means the person types it.
    func httpLogin(space: URLProtectionSpace, key: String?) async -> (token: UInt64, info: AttemptInfo)? {
        guard let tab, !busy, !autoDeclined, !session.passwordFilled, let key,
              space.protocol?.lowercased() == "https",
              WebOrigin(scheme: "https", host: space.host, port: space.port) == tab.origin,
              let workspace = tab.workspace,
              case let .success(logins) = await LoginsHub.shared.logins(for: workspace) else { return nil }
        guard let chosen = await choose(logins: logins, spki: key, logInAs: false, auto: true) else { return nil }
        guard chosen.info.deliversPassword else {
            await offMain { logins.cancelAttempt(token: chosen.token) }
            return nil
        }
        return chosen
    }

    /// Fills the password of `chosen` into the window's secure field.
    func fillHTTPLogin(_ chosen: (token: UInt64, info: AttemptInfo), into field: NSSecureTextField) async -> Bool {
        guard let logins, let tab else { return false }
        claudeView.pauseBeforeFill()
        DebugBridge.log("web claude paused")
        let sink = WebFillDelivery { [weak field] password in
            guard let field else { return false }
            field.stringValue = password
            return true
        }
        let token = chosen.token
        let result: Result<Void, Error> = await offMainThread { Result { try logins.fillWeb(token: token, sink: sink) } }
        guard case .success = result else {
            DebugBridge.log("web http login fill failed")
            return false
        }
        session.filledPassword(httpLogin: true)
        let record = SessionRecord(start: Date(), workspaceID: tab.workspaceDataID, resourceID: tab.target.resourceId,
                                   accessID: tab.target.accessId, account: chosen.info.user, method: .filledPassword,
                                   keyFingerprint: nil, emergency: chosen.info.emergency)
        SSHLocal.sessionLog.started(record)
        pending = PendingFill(token: token, record: record.id)
        DebugBridge.log("web http login filled emergency=\(chosen.info.emergency)")
        return true
    }

    /// The server answered a top-level request of the bound origin: a
    /// filled HTTP login worked unless it asks again. A filled form is
    /// judged by the page that follows, in `pageChanged`, since a rejected
    /// form often comes back with 200.
    func httpAnswer(status: Int) {
        guard session.httpAnswered(status: status) == .accepted else { return }
        Task { await finish(.accepted) }
    }

    /// The server asked again after a filled HTTP login, or the person
    /// cancelled the window.
    func httpLoginEnded(rejected: Bool) {
        guard session.awaitingHTTPLogin else { return }
        Task { await finish(rejected ? .rejected : .unknown) }
    }

    // MARK: Results

    private func finish(_ result: LoginResult) async {
        guard let pending, let logins, let tab else { return }
        self.pending = nil
        session.resultRecorded()
        let token = pending.token
        let record = await offMain { try? logins.finishAttempt(token: token, result: result) }
        SSHLocal.sessionLog.ended(pending.record, at: Date(), result: result == .accepted ? "accepted" : "not-accepted")
        DebugBridge.log("logins recorded result=\(result) stopped=\(record?.stopped ?? false) nothing-sent=\(record?.nothingSent ?? false)")
        if let used = record?.emergencyUse {
            await SSHLoginFlow.remindEmergency(used, resourceName: tab.resourceName, window: tab.view.window)
        }
    }

    /// The tab closed: an answer not seen yet is unknown, and the
    /// connection ends.
    func tabClosed() {
        guard !closed else { return }
        closed = true
        dropStaged()
        guard let logins else { return }
        let (pending, connection) = (pending, connection)
        self.pending = nil
        if let pending { SSHLocal.sessionLog.ended(pending.record, at: Date(), result: "closed") }
        Task.detached {
            if let pending { logins.cancelAttempt(token: pending.token) }
            if let connection { logins.disconnect(connection: connection) }
        }
    }

    // MARK: Words

    static func refusalText(_ reason: WebFillRefusal, bound: WebOrigin) -> String {
        switch reason {
        case .plainHTTP: LW("Leyline does not fill logins over plain HTTP in this version: type the login.")
        case .notTheBoundOrigin:
            LWf("Leyline fills this login only in a page of %@.", D(bound.description))
        case .frame, .frameOfAnotherOrigin:
            LW("This field is in a frame from another origin, and Leyline never fills one.")
        case let .formSubmitsElsewhere(target):
            LWf("This login form sends to %@, so Leyline does not fill it.", D(target))
        case .alreadyFilled:
            SSHLoginFlow.pickerText("already-filled")
        case .notALoginField:
            LW("Leyline fills only a user name or password field.")
        }
    }

    static func debugName(_ plan: WebFillPlan) -> String {
        switch plan {
        case let .form(user, password): "form user=\(user) password=\(password)"
        case .userField: "user-field"
        case .passwordField: "password-field"
        case .unclear: "unclear"
        case .nothing: "nothing"
        case let .refused(reason): "refused reason=\(reason.code)"
        }
    }

    #if DEBUG
    var debugState: String {
        "password-filled=\(session.passwordFilled) awaiting=\(session.awaitingResult) claude-paused=\(claudeView.paused) staged=\(staged != nil)"
    }
    #endif
}

extension WebTabFiller: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool { canFillHere }
}

/// The agent's messages, held weakly: WebKit keeps its handler.
@MainActor
private final class WebFillMessages: NSObject, WKScriptMessageHandler {
    weak var filler: WebTabFiller?

    init(filler: WebTabFiller) { self.filler = filler }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        filler?.received(message)
    }
}

/// The core's `WebFillSink`: it gets the password on the worker thread that
/// called `fillWeb`, makes it the string that WebKit or the field needs,
/// and runs `put` on the main thread, waiting for its answer.
///
/// **Best effort:** the bytes and the string are released when `fill`
/// returns and are never kept, logged or shown; Swift's copies, WebKit's and
/// the page's cannot be cleared by Leyline. After 30 seconds without an
/// answer it says filled, so the attempt is recorded rather than lost: the
/// page may still get the value.
final class WebFillDelivery: WebFillSink, @unchecked Sendable {
    private let put: @MainActor @Sendable (String) async -> Bool

    init(put: @escaping @MainActor @Sendable (String) async -> Bool) {
        self.put = put
    }

    func fill(password: Data) -> Bool {
        let text = String(decoding: password, as: UTF8.self)
        let answer = FillAnswer()
        let done = DispatchSemaphore(value: 0)
        let put = put
        Task { @MainActor in
            answer.set(await put(text))
            done.signal()
        }
        if done.wait(timeout: .now() + 30) == .timedOut { return true }
        return answer.value
    }
}

private final class FillAnswer: @unchecked Sendable {
    private let lock = NSLock()
    private var filled = false

    func set(_ value: Bool) {
        lock.lock()
        filled = value
        lock.unlock()
    }

    var value: Bool {
        lock.lock()
        defer { lock.unlock() }
        return filled
    }
}

/// Runs blocking work on a thread of its own, not Swift's cooperative pool:
/// `fillWeb` waits there for the main thread to fill the page.
func offMainThread<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
    await withCheckedContinuation { continuation in
        Thread.detachNewThread { continuation.resume(returning: work()) }
    }
}
