import AppKit
import LeylineFFI
import LeylineKit
import Security
import WebKit

/// What a web tab is doing, shown in words.
enum WebState: Equatable {
    /// Waiting for the person to open a plain HTTP or emergency entry.
    case waitingForConsent
    /// Setting up the tab before the first load.
    case preparing
    /// Loading a page.
    case loading
    /// A page is shown.
    case loaded
    /// Leyline did not load the page, and says why. A `hard` stop (a
    /// certificate that changed or is not the expected one) has no way
    /// around it in this version.
    case stopped(String, hard: Bool)

    var isStopped: Bool {
        if case .stopped = self { return true }
        return false
    }

    var isHardStop: Bool {
        if case .stopped(_, true) = self { return true }
        return false
    }
}

/// How the shown page's server proved who it is.
enum WebSecurity: Equatable {
    case none
    /// The system trusts its certificate.
    case system
    /// A person confirmed its certificate's key on this computer.
    case confirmed
    /// Plain HTTP: no identity, nothing encrypted.
    case plain
}

/// One web session in a tab, version 1: a WKWebView with the resource's own
/// store, the content rule against loopback, the system's trust or a
/// certificate key that the person confirmed, a warning before plain HTTP,
/// and only the resource's own origin as the top-level page. Logins from
/// vaults are filled at the bound HTTPS origin by `WebTabFiller`, and the
/// person submits them. Provisional where ADR 0008 is proposed; the README
/// says how.
@MainActor
final class WebTabController: NSViewController, WKNavigationDelegate, WKUIDelegate {
    let workspaceDataID: String
    let file: String
    let target: WebTarget
    let resourceName: String
    let accessName: String
    let origin: WebOrigin
    /// The page that the entry names, or `nil` if it cannot be made.
    let startURL: URL?

    private(set) var state: WebState = .preparing { didSet { stateChanged() } }
    /// What the tab shows while it was restored at launch and nothing is
    /// loaded yet (ADR 0033, section 2).
    let overlay = SessionOverlayHost()
    private(set) var notStarted = false
    private(set) var security: WebSecurity = .none { didSet { updateBar() } }
    /// Called when the state changes, so the tab's symbol can follow.
    var onStateChange: (() -> Void)?

    private(set) var webView: WKWebView?
    /// The workspace, for its `Logins`.
    private(set) weak var workspace: LoadedWorkspace?
    /// Filling logins from vaults (ADR 0004, "Web logins").
    private(set) lazy var filler = WebTabFiller(tab: self)
    /// The key of each own HTTPS origin's certificate that the system
    /// trusts or the person confirmed, from its last connection: HTTP
    /// authentication on that connection fills only for it.
    private var verifiedKeys: [WebOrigin: String] = [:]
    private let container = NSView()
    private let backButton = NSButton()
    private let forwardButton = NSButton()
    private let reloadButton = NSButton()
    private let securityIcon = NSImageView()
    private let addressLabel = NSTextField(labelWithString: "")
    /// The session status line's words around the address (ADR 0033,
    /// section 3): the state with the time connected, then the route and
    /// the encryption.
    private let stateLabel = NSTextField(labelWithString: "")
    private let securityLabel = NSTextField(labelWithString: "")
    private let clock = SessionClock()
    private let messageBar = NSStackView()
    private let messageIcon = NSImageView()
    private let messageLabel = NSTextField(wrappingLabelWithString: "")
    private let messageAction = NSButton(title: "", target: nil, action: nil)
    private let panel = NSStackView()
    private let panelIcon = NSImageView()
    private let panelTitle = NSTextField(wrappingLabelWithString: "")
    private let panelText = NSTextField(wrappingLabelWithString: "")
    private let panelButton = NSButton(title: "", target: nil, action: nil)
    private var observations: [NSKeyValueObservation] = []

    /// This tab in the memory of HTTP logins (Basic, Digest): a login from
    /// a vault answers only this tab, a typed one the tabs of this access
    /// entry, and every lock clears them (`HTTPLoginMemory`; ADR 0004).
    /// WebKit gets each with persistence `.none`, so it keeps none itself
    /// (prototype 4, B7).
    private let httpTab: UInt64
    /// Whether the person agreed to open this entry (plain HTTP or
    /// emergency access), here or in another open tab of the same entry.
    private(set) var consentGiven: Bool
    private var closed = false
    /// A question about a certificate or a login is open.
    private var asking = false
    /// The person is asked to confirm a certificate: WebKit's retries of the
    /// refused connection do not change what the tab says.
    private var awaitingCertificate = false

    init(workspace: LoadedWorkspace, file: String, target: WebTarget, resourceName: String, accessName: String,
         consented: Bool = false) {
        workspaceDataID = workspace.dataID
        self.workspace = workspace
        self.file = file
        self.target = target
        self.resourceName = resourceName
        self.accessName = accessName
        let scheme = target.scheme == .https ? "https" : "http"
        origin = WebOrigin(scheme: scheme, host: target.host, port: target.port.map(Int.init))
        startURL = Self.url(origin: origin, path: target.path)
        httpTab = WebLogins.memory.open(.init(workspace: workspaceDataID, resource: target.resourceId, access: target.accessId))
        consentGiven = consented || !(target.scheme == .http || target.emergency)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// The entry's page from the core's parts. It must have the same origin,
    /// or it is not used.
    static func url(origin: WebOrigin, path: String) -> URL? {
        let text = origin.description + path
        let url = URL(string: text) ?? URL(string: text, encodingInvalidCharacters: true)
        guard let url, WebOrigin(url: url) == origin else { return nil }
        return url
    }

    /// Whether this tab needs a click before it loads: plain HTTP (ADR 0004,
    /// prototype 4) or emergency access.
    var needsConsent: Bool { !consentGiven }

    // MARK: View

    override func loadView() {
        let root = NSView()
        func barButton(_ button: NSButton, _ symbol: String, _ label: String, _ id: String, _ action: Selector) {
            button.bezelStyle = .accessoryBarAction
            button.isBordered = true
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            button.imagePosition = .imageOnly
            button.toolTip = label
            button.target = self
            button.action = action
            button.setAccessibilityLabel(label)
            button.setAccessibilityIdentifier(id)
        }
        barButton(backButton, "chevron.backward", LW("Back"), "web.back", #selector(goBack(_:)))
        barButton(forwardButton, "chevron.forward", LW("Forward"), "web.forward", #selector(goForward(_:)))
        barButton(reloadButton, "arrow.clockwise", LW("Reload Page"), "web.reload", #selector(reloadOrStop(_:)))
        securityIcon.setContentHuggingPriority(.required, for: .horizontal)
        securityIcon.setAccessibilityElement(true)
        securityIcon.setAccessibilityRole(.image)
        securityIcon.setAccessibilityIdentifier("web.security")
        addressLabel.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        addressLabel.textColor = .secondaryLabelColor
        addressLabel.lineBreakMode = .byTruncatingMiddle
        addressLabel.isSelectable = true
        addressLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        // The address takes the rest of the bar, so the buttons stay at its
        // leading edge.
        addressLabel.setContentHuggingPriority(.init(1), for: .horizontal)
        addressLabel.setAccessibilityLabel(LW("Address"))
        addressLabel.setAccessibilityIdentifier("web.address")

        for (label, id) in [(stateLabel, "web.state"), (securityLabel, "web.encryption")] {
            label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            label.lineBreakMode = .byTruncatingTail
            label.isSelectable = true
            label.setAccessibilityIdentifier(id)
        }
        // The state is read first; the words after the address give way to
        // it in a narrow tab, and their help tag keeps them whole.
        securityLabel.setContentCompressionResistancePriority(.defaultLow + 1, for: .horizontal)
        securityLabel.textColor = .secondaryLabelColor
        let bar = NSStackView(views: [backButton, forwardButton, reloadButton, securityIcon, stateLabel, addressLabel, securityLabel])
        bar.orientation = .horizontal
        bar.distribution = .fill
        bar.alignment = .centerY
        bar.spacing = 6
        bar.setCustomSpacing(10, after: reloadButton)
        bar.edgeInsets = NSEdgeInsets(top: 5, left: 10, bottom: 5, right: 12)
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.setHuggingPriority(.defaultHigh, for: .vertical)
        bar.setAccessibilityElement(true)
        bar.setAccessibilityRole(.toolbar)
        bar.setAccessibilityLabel(LW("Page"))
        bar.setAccessibilityIdentifier("web.bar")

        // A message about something Leyline stopped, such as a page of
        // another origin or a download; the page stays.
        messageIcon.image = NSImage(systemSymbolName: "hand.raised.fill", accessibilityDescription: nil)
        messageIcon.contentTintColor = .systemOrange
        messageIcon.setContentHuggingPriority(.required, for: .horizontal)
        messageLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        messageLabel.setAccessibilityIdentifier("web.message")
        // The message takes the bar's free width; its width comes from the
        // bar, never from its own text.
        messageLabel.setContentHuggingPriority(.init(1), for: .horizontal)
        let dismiss = NSButton()
        barButton(dismiss, "xmark", LW("Hide Message"), "web.message.hide", #selector(hideMessage(_:)))
        dismiss.isBordered = false
        // Log In As… where a message says to choose a login.
        messageAction.bezelStyle = .accessoryBarAction
        messageAction.controlSize = .small
        messageAction.title = LL("Log In As…")
        messageAction.target = self
        messageAction.action = #selector(logInAs(_:))
        messageAction.setContentCompressionResistancePriority(.required, for: .horizontal)
        messageAction.setAccessibilityIdentifier("web.message.logInAs")
        messageAction.isHidden = true
        messageBar.setViews([messageIcon, messageLabel, messageAction, dismiss], in: .leading)
        messageBar.orientation = .horizontal
        messageBar.distribution = .fill
        messageBar.alignment = .centerY
        messageBar.spacing = 6
        messageBar.edgeInsets = NSEdgeInsets(top: 4, left: 12, bottom: 4, right: 8)
        messageBar.isHidden = true
        messageBar.setAccessibilityElement(true)
        messageBar.setAccessibilityRole(.group)
        messageBar.setAccessibilityLabel(LW("Message"))

        let line = NSBox()
        line.boxType = .separator
        let top = NSStackView(views: [bar, messageBar, line])
        top.orientation = .vertical
        top.alignment = .width
        top.spacing = 0
        top.translatesAutoresizingMaskIntoConstraints = false
        top.setHuggingPriority(.defaultHigh, for: .vertical)

        // The panel that takes the page's place: the plain HTTP warning, or
        // why nothing is shown.
        panelIcon.symbolConfiguration = .init(pointSize: 32, weight: .regular)
        panelIcon.setAccessibilityElement(false)
        panelTitle.font = .systemFont(ofSize: NSFont.systemFontSize + 4, weight: .semibold)
        panelTitle.alignment = .center
        panelTitle.setAccessibilityIdentifier("web.panel.title")
        panelText.alignment = .center
        panelText.textColor = .secondaryLabelColor
        panelText.setAccessibilityIdentifier("web.panel.text")
        panelButton.bezelStyle = .push
        panelButton.target = self
        panelButton.action = #selector(panelAction(_:))
        panelButton.setAccessibilityIdentifier("web.panel.button")
        panel.setViews([panelIcon, panelTitle, panelText, panelButton], in: .center)
        panel.orientation = .vertical
        panel.alignment = .centerX
        panel.spacing = 10
        panel.translatesAutoresizingMaskIntoConstraints = false
        panel.setAccessibilityElement(true)
        panel.setAccessibilityRole(.group)
        panel.setAccessibilityIdentifier("web.panel")

        container.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(top)
        root.addSubview(container)
        root.addSubview(panel)
        overlay.install(in: root, over: container)
        overlay.model.connect = { [weak self] in self?.open() }
        overlay.model.close = { [weak self] in
            guard let self else { return }
            NSApp.sendAction(#selector(MainWindowController.closeTab(_:)), to: nil, from: self)
        }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: root.topAnchor),
            top.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            top.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            container.topAnchor.constraint(equalTo: top.bottomAnchor),
            container.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            container.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            container.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            panel.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            panel.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            panel.leadingAnchor.constraint(greaterThanOrEqualTo: container.leadingAnchor, constant: 24),
            panel.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -24),
        ])
        // The panel's text is 440 points wide, or narrower in a narrow
        // window; its width never depends on the text.
        for label in [panelTitle, panelText] {
            let preferred = label.widthAnchor.constraint(equalToConstant: 440)
            preferred.priority = .defaultHigh
            NSLayoutConstraint.activate([
                preferred,
                label.widthAnchor.constraint(lessThanOrEqualTo: container.widthAnchor, constant: -48),
            ])
        }
        view = root
        stateChanged()
    }

    /// Names this tab in the Debug bridge's list of open alerts.
    var alertOwner: String { "\(resourceName) / \(accessName)" }

    /// Opens the entry: the warning first, if it needs one, then the page.
    /// The tab was restored at launch: it shows what it is and Connect, and
    /// loads nothing until the person asks.
    func restored() {
        notStarted = true
        state = .preparing
        updateOverlay()
    }

    private func updateOverlay() {
        let model = overlay.model
        model.name = resourceName
        model.address = startURL.map { D($0.absoluteString) } ?? ""
        model.phase = notStarted ? .notConnected : .hidden
        model.message = nil
        model.connectTitle = L("Connect")
        model.canConnect = true
        overlay.update()
    }

    func open() {
        notStarted = false
        updateOverlay()
        guard state == .preparing || state.isStopped, !state.isHardStop else { return }
        if needsConsent && webView == nil {
            state = .waitingForConsent
            return
        }
        Alerts.task(owner: alertOwner) { [self] in await load() }
    }

    /// Reached only through a person's action: `open()`, the panel's consent
    /// and Try Again, Reload after a stop, and a confirmed certificate. A
    /// restored tab loads nothing.
    private func load() async {
        ReachabilityCenter.shared.personConnects(to: target.host)
        guard let startURL else {
            state = .stopped(LW("Leyline cannot make an address from this access entry’s URL, so it does not open it."), hard: false)
            return
        }
        state = .preparing
        if webView == nil {
            let rule: WKContentRuleList
            do { rule = try await WebLocal.loopbackRule() } catch {
                // No rule, no page: loopback must never be reachable.
                state = .stopped(LW("Leyline could not set up its block of addresses on this computer, so it does not open web pages."), hard: true)
                return
            }
            makeWebView(rule: rule)
        }
        hideMessage(nil)
        state = .loading
        webView?.load(URLRequest(url: startURL))
    }

    private func makeWebView(rule: WKContentRuleList) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = WebLocal.store(workspace: workspaceDataID, resource: target.resourceId)
        configuration.userContentController.add(rule)
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        // The user agent is WebKit's own: Leyline never changes it (ADR 0021).
        filler.install(into: configuration.userContentController)
        let web = LeylineWebView(frame: .zero, configuration: configuration)
        web.filler = filler
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsBackForwardNavigationGestures = true
        web.translatesAutoresizingMaskIntoConstraints = false
        web.setAccessibilityIdentifier("web.view")
        container.addSubview(web)
        NSLayoutConstraint.activate([
            web.topAnchor.constraint(equalTo: container.topAnchor),
            web.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            web.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            web.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        webView = web
        observations = [
            web.observe(\.canGoBack) { [weak self] _, _ in MainActor.assumeIsolated { self?.updateBar() } },
            web.observe(\.canGoForward) { [weak self] _, _ in MainActor.assumeIsolated { self?.updateBar() } },
            web.observe(\.isLoading) { [weak self] _, _ in MainActor.assumeIsolated { self?.updateBar() } },
            web.observe(\.url) { [weak self] _, _ in MainActor.assumeIsolated { self?.urlChanged() } },
        ]
        view.window?.makeFirstResponder(web)
    }

    /// Wrapping labels need the width that they got to know their height.
    override func viewDidLayout() {
        super.viewDidLayout()
        // Their widths come from constraints, so this cannot feed back.
        for label in [panelText, panelTitle, messageLabel] where label.preferredMaxLayoutWidth != label.frame.width && label.frame.width > 0 {
            label.preferredMaxLayoutWidth = label.frame.width
            label.invalidateIntrinsicContentSize()
        }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        if let webView, !panelShown { view.window?.makeFirstResponder(webView) }
    }

    /// The symbol for the tab.
    var symbol: String { state.isHardStop ? "exclamationmark.octagon" : "globe" }

    private var panelShown: Bool { !panel.isHidden }

    private func stateChanged() {
        guard isViewLoaded else { return }
        switch state {
        case .waitingForConsent:
            let plain = target.scheme == .http
            showPanel(symbol: "exclamationmark.triangle.fill", tint: .systemOrange,
                      title: plain ? LW("This panel uses plain HTTP") : LW("This is emergency access"),
                      text: consentText, button: plain ? LW("Open Anyway") : LW("Open"))
        case .preparing, .loading, .loaded:
            hidePanel()
        case let .stopped(reason, hard):
            // The SSH tab's symbol and colour for a connection that failed.
            showPanel(symbol: hard ? "xmark.octagon.fill" : SSHTabController.failedSymbol, tint: .systemRed,
                      title: hard ? LW("Leyline stopped") : LW("The page is not shown"), text: reason,
                      button: hard ? nil : LW("Try Again"))
        }
        updateBar()
        onStateChange?()
        DebugBridge.log("web state \(debugState)")
    }

    private var consentText: String {
        var parts: [String] = []
        if target.emergency {
            parts.append(LW("This access entry is for emergencies only. Open it only when the usual way does not work."))
        }
        if target.scheme == .http {
            let host = origin.host.contains(":") ? "[\(origin.host)]" : origin.host
            parts.append(LWf("Anyone on the network between this Mac and %@ can read and change what is sent, including a login that you type. Leyline does not fill in logins here.", D(host)))
            parts.append(LW("Leyline asks again each time you open this tab."))
        }
        return parts.joined(separator: "\n\n")
    }

    private func showPanel(symbol: String, tint: NSColor, title: String, text: String, button: String?) {
        panelIcon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        panelIcon.contentTintColor = tint
        panelTitle.stringValue = title
        panelText.stringValue = text
        panelButton.title = button ?? ""
        panelButton.isHidden = button == nil
        panelButton.keyEquivalent = state == .waitingForConsent ? "" : "\r"
        // Prominent for the likely action; not for Open Anyway, which a
        // person takes against the warning about plain HTTP (HIG, Buttons:
        // not the prominent style for a risky action).
        if #available(macOS 26.0, *) {
            panelButton.tintProminence = state == .waitingForConsent && target.scheme == .http ? .automatic : .primary
        }
        panel.setAccessibilityLabel(title)
        panel.isHidden = false
        webView?.isHidden = true
        if button != nil { view.window?.makeFirstResponder(panelButton) }
    }

    private func hidePanel() {
        panel.isHidden = true
        webView?.isHidden = false
    }

    @objc private func panelAction(_ sender: Any?) {
        switch state {
        case .waitingForConsent:
            consentGiven = true
            DebugBridge.log("web consent given")
            Alerts.task(owner: alertOwner) { [self] in await load() }
        case .stopped(_, false):
            Alerts.task(owner: alertOwner) { [self] in await load() }
        default: break
        }
    }

    private func updateBar() {
        guard isViewLoaded else { return }
        let web = webView
        backButton.isEnabled = web?.canGoBack ?? false
        forwardButton.isEnabled = web?.canGoForward ?? false
        let loading = web?.isLoading ?? false
        reloadButton.isEnabled = web != nil && !state.isHardStop && state != .waitingForConsent
        let reloadLabel = loading ? LW("Stop Loading") : LW("Reload Page")
        reloadButton.image = NSImage(systemSymbolName: loading ? "xmark" : "arrow.clockwise", accessibilityDescription: reloadLabel)
        reloadButton.toolTip = reloadLabel
        reloadButton.setAccessibilityLabel(reloadLabel)
        let shown = web?.url.map { D($0.absoluteString) } ?? startURL.map { D($0.absoluteString) } ?? D(origin.description)
        addressLabel.stringValue = shown
        addressLabel.toolTip = shown
        updateLine()
        let (symbol, tint, label): (String, NSColor, String) = switch security {
        case .system: ("lock.fill", .secondaryLabelColor, LW("Encrypted. The system trusts the certificate."))
        case .confirmed: ("lock.badge.checkmark", .secondaryLabelColor, LW("Encrypted. You confirmed the certificate’s key on this computer."))
        case .plain: ("lock.open.fill", .systemOrange, LW("Not encrypted: plain HTTP."))
        case .none: ("globe", .tertiaryLabelColor, LW("No page is shown."))
        }
        securityIcon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        securityIcon.contentTintColor = tint
        securityIcon.toolTip = label
        securityIcon.setAccessibilityLabel(label)
    }

    private func updateLine() {
        clock.update(connected: state == .loaded || (state == .loading && clock.connectedAt != nil)) { [weak self] in
            self?.updateLine()
        }
        // Over a tab that loaded nothing, the line says the state only.
        let idle = notStarted || state == .waitingForConsent || state.isStopped
        let word = if state.isHardStop { LS("Stopped") } else if idle || state == .preparing { LS("Not connected") }
            else if clock.connectedAt == nil { LS("Connecting…") } else { LS("Connected") }
        let since = clock.connectedAt.map { SessionLine.duration(since: $0) }
        stateLabel.stringValue = [word, since].compactMap { $0 }.joined(separator: " · ")
        let encryption: String? = switch security {
        case .system, .confirmed: LS("Encrypted (HTTPS)")
        case .plain: LS("Not encrypted (HTTP)")
        case .none: nil
        }
        securityLabel.stringValue = idle ? "" : [LS("Direct"), encryption].compactMap { $0 }.joined(separator: " · ")
        securityLabel.toolTip = securityLabel.stringValue
        addressLabel.isHidden = idle
        securityIcon.isHidden = idle
        for button in [backButton, forwardButton, reloadButton] { button.isHidden = notStarted }
    }

    private func urlChanged() {
        if let url = webView?.url, url.scheme?.lowercased() == "http" { security = .plain }
        updateBar()
    }

    // MARK: Messages

    /// A message about the page, with Log In As… when it says to choose a
    /// login.
    func showMessage(_ text: String, logInAs: Bool = false) {
        messageAction.isHidden = !logInAs
        messageLabel.stringValue = text
        messageBar.setAccessibilityLabel(text)
        messageBar.isHidden = false
        NSAccessibility.post(element: messageBar, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        DebugBridge.log("web message \(text.debugDescription)")
    }

    @objc private func hideMessage(_ sender: Any?) {
        messageBar.isHidden = true
    }

    // MARK: Commands

    @objc func goBack(_ sender: Any?) { webView?.goBack() }
    @objc func goForward(_ sender: Any?) { webView?.goForward() }

    @objc func reloadOrStop(_ sender: Any?) {
        if webView?.isLoading == true { stopLoading(sender) } else { reloadPage(sender) }
    }

    @objc func reloadPage(_ sender: Any?) {
        guard !state.isHardStop, state != .waitingForConsent else { return }
        if state.isStopped || webView?.url == nil {
            Alerts.task(owner: alertOwner) { [self] in await load() }
            return
        }
        hideMessage(nil)
        webView?.reload()
    }

    @objc func stopLoading(_ sender: Any?) { webView?.stopLoading() }

    /// Session › Fill Here, and the page's context menu: the login goes
    /// into the field that the person clicked in.
    @objc func fillHere(_ sender: Any?) { filler.fillHere() }

    /// Session › Log In As…: the picker, then the fill.
    @objc func logInAs(_ sender: Any?) {
        hideMessage(nil)
        filler.logInAs()
    }

    var canGoBack: Bool { webView?.canGoBack ?? false }
    var canGoForward: Bool { webView?.canGoForward ?? false }
    var isLoading: Bool { webView?.isLoading ?? false }
    var canReload: Bool { !state.isHardStop && state != .waitingForConsent && state != .preparing }

    /// The tab is gone: stop the page and forget the logins typed for it.
    func tabClosed() {
        guard !closed else { return }
        closed = true
        observations = []
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView?.uiDelegate = nil
        webView?.removeFromSuperview()
        webView = nil
        WebLogins.memory.close(tab: httpTab)
        filler.tabClosed()
        DebugBridge.log("web tab closed")
    }

    // MARK: Navigation

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 preferences: WKWebpagePreferences) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
        if action.shouldPerformDownload {
            showMessage(LW("Downloads are not available in this version, so Leyline did not download the file."))
            return (.cancel, preferences)
        }
        // Frames may show other origins; the content rule still blocks
        // loopback in them. Only the top-level page is held to the origin.
        guard action.targetFrame?.isMainFrame ?? true else { return (.allow, preferences) }
        // After a hard stop, nothing loads in this tab.
        if state.isHardStop { return (.cancel, preferences) }
        let url = action.request.url
        if let url, WebOriginRule.allows(url, target: origin) { return (.allow, preferences) }
        refusedNavigation(url)
        return (.cancel, preferences)
    }

    private func refusedNavigation(_ url: URL?) {
        let shown = url.map { D($0.absoluteString) } ?? "?"
        if let host = url?.host(percentEncoded: false), webHostIsLoopback(host: host) {
            showMessage(LWf("Leyline blocked %@: web tabs never open addresses on this computer.", shown))
        } else {
            showMessage(LWf("This tab shows only %@. Leyline did not open %@.", D(origin.description), shown))
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        let attachment = (response.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition")?
            .lowercased().hasPrefix("attachment") ?? false
        if !response.canShowMIMEType || attachment {
            if response.isForMainFrame {
                showMessage(LW("Downloads are not available in this version, so Leyline did not download the file."))
            }
            return .cancel
        }
        if let http = response.response as? HTTPURLResponse, let url = http.url, WebOrigin(url: url) == origin {
            filler.httpAnswer(status: http.statusCode)
        }
        return .allow
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        if state != .loading && !state.isHardStop && !awaitingCertificate { state = .loading }
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        filler.pageCommitted()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if !state.isStopped { state = .loaded }
        if webView.url?.scheme?.lowercased() == "http" { security = .plain }
        if state == .loaded { filler.pageFinished() }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        failed(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        failed(error)
    }

    private func failed(_ error: Error) {
        // Leyline already said why it stopped, or waits for the person.
        guard !state.isStopped, !awaitingCertificate else { return }
        let ns = error as NSError
        DebugBridge.log("web load failed domain=\(ns.domain) code=\(ns.code)")
        let interrupted = (ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled)
            || (ns.domain == "WebKitErrorDomain" && (ns.code == 102 || ns.code == 104))
        if interrupted {
            // Stopped by the person, by Leyline's rule for origins or by the
            // content rule: the page that was shown stays.
            let shown = webView?.url.map { $0.absoluteString != "about:blank" } ?? false
            state = shown ? .loaded : .stopped(LW("Leyline did not open this page."), hard: false)
            return
        }
        state = .stopped(LWf("%@ cannot be reached: %@ Check that the device is on and that the network or VPN to it works, then try again.",
                             D(origin.description), ns.localizedDescription), hard: false)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        state = .stopped(LW("The page stopped working."), hard: false)
    }

    // MARK: New windows and the page's own dialogs

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        // No new windows: a page of the resource's origin opens in this tab.
        if let url = action.request.url, WebOriginRule.allows(url, target: origin), url.absoluteString != "about:blank" {
            webView.load(action.request)
        } else {
            refusedNavigation(action.request.url)
        }
        return nil
    }

    private func pageAlert(_ frame: WKFrameInfo, _ text: String) -> NSAlert {
        let alert = NSAlert()
        let from = WebOrigin(url: frame.request.url ?? URL(fileURLWithPath: "/")).map { D($0.description) } ?? D(origin.description)
        alert.messageText = LWf("The page at %@ says:", from)
        // Page text, made safe and kept short.
        alert.informativeText = String(D(text).prefix(2000))
        return alert
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {
        let alert = pageAlert(frame, message)
        alert.addButton(withTitle: LW("OK"))
        _ = await Alerts.run(alert, in: view.window)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool {
        let alert = pageAlert(frame, message)
        alert.addButton(withTitle: LW("OK"))
        alert.addButton(withTitle: LW("Cancel"))
        return Alerts.index(await Alerts.run(alert, in: view.window)) == 0
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo) async -> String? {
        let alert = pageAlert(frame, prompt)
        let field = NSTextField(string: defaultText ?? "")
        field.frame = NSRect(x: 0, y: 0, width: 280, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: LW("OK"))
        alert.addButton(withTitle: LW("Cancel"))
        alert.window.initialFirstResponder = field
        return Alerts.index(await Alerts.run(alert, in: view.window)) == 0 ? field.stringValue : nil
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo) async -> [URL]? {
        // A file that the person chooses to upload, such as a firmware image.
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        panel.canChooseFiles = true
        guard let window = view.window else { return nil }
        return await panel.beginSheetModal(for: window) == .OK ? panel.urls : nil
    }

    // MARK: Certificates and HTTP logins

    func webView(_ webView: WKWebView, respondTo challenge: URLAuthenticationChallenge) async
        -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let space = challenge.protectionSpace
        let host = space.host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        // Only the resource's own origins get Leyline's rules. Any other
        // host or port keeps the system's checks and gets no login.
        let own = WebOriginRule.allowed(for: origin)
        switch space.authenticationMethod {
        case NSURLAuthenticationMethodServerTrust:
            guard own.contains(WebOrigin(scheme: "https", host: host, port: space.port)), let trust = space.serverTrust else {
                return (.performDefaultHandling, nil)
            }
            return await checkCertificate(trust, host: host, port: space.port)
        case NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest:
            let scheme = space.protocol?.lowercased() ?? "http"
            guard own.contains(WebOrigin(scheme: scheme, host: host, port: space.port)) else { return (.rejectProtectionSpace, nil) }
            return await httpLogin(challenge)
        default:
            // Client certificates, NTLM and Kerberos are not offered in
            // version 1.
            return (.rejectProtectionSpace, nil)
        }
    }

    private func checkCertificate(_ trust: SecTrust, host: String, port: Int) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let box = TrustBox(trust: trust)
        // The system's evaluation can use the network: off the main thread.
        let (trusted, key) = await Task.detached { () -> (Bool, String?) in
            let trusted = SecTrustEvaluateWithError(box.trust, nil)
            let leaf = (SecTrustCopyCertificateChain(box.trust) as? [SecCertificate])?.first
            let key = leaf.flatMap(CertificateKey.spkiHash(certificate:))
            return (trusted, key)
        }.value
        let alias = CertificateAlias.make(workspace: workspaceDataID, resource: target.resourceId, access: target.accessId, host: host, port: port)
        let store = WebLocal.certificates
        let decision = CertificateDecision.decide(systemTrusted: trusted, offered: key, confirmed: store.key(for: alias),
                                                  expected: target.expectedTlsSpki,
                                                  systemTrustedBefore: store.systemTrusted(for: alias))
        DebugBridge.log("web certificate port=\(port) system=\(trusted) decision=\(Self.debugName(decision))")
        let place = D(WebOrigin(scheme: "https", host: host, port: port).description)
        let own = WebOrigin(scheme: "https", host: host, port: port)
        verifiedKeys[own] = decision.allows ? key : nil
        switch decision {
        case .system:
            security = .system
            // Remembered, so a later certificate that the system does not
            // trust is not asked about as a first use. A failed write only
            // loses that warning.
            if !store.systemTrusted(for: alias) {
                do { try store.markSystemTrusted(alias) } catch {
                    DebugBridge.log("web certificate system mark not saved")
                }
            }
            return (.performDefaultHandling, nil)
        case .confirmed:
            security = .confirmed
            return (.useCredential, URLCredential(trust: trust))
        case let .firstUse(key, matches), let .systemTrustLost(key, matches):
            let trustedBefore = if case .systemTrustLost = decision { true } else { false }
            // The question waits for the person: this connection is
            // refused, and the page loads again after a confirmation.
            if !asking {
                asking = true
                awaitingCertificate = true
                state = .stopped(LWf("Waiting for you to confirm the certificate of %@.", place), hard: false)
                Alerts.task(owner: alertOwner) { [self] in
                    defer { asking = false }
                    let confirmed = await confirmCertificate(key: key, matchesExpected: matches, place: place,
                                                             trustedBefore: trustedBefore)
                    awaitingCertificate = false
                    if confirmed {
                        do {
                            try WebLocal.certificates.confirm(key, for: alias)
                            DebugBridge.log("web certificate confirmed \(key)")
                            await load()
                        } catch {
                            state = .stopped(LW("Leyline could not save the confirmed key, so it did not open the page."), hard: false)
                        }
                    } else {
                        state = .stopped(LWf("You did not trust the certificate of %@, so Leyline did not open the page.", place), hard: false)
                    }
                }
            }
            return (.cancelAuthenticationChallenge, nil)
        case let .notExpected(key, expected, confirmedBefore):
            let text = confirmedBefore
                ? LWf("Leyline stopped: the certificate key that you confirmed for %@, %@, is not one that the workspace expects now (%@). Another device may be answering at this address. Nothing was sent.",
                      place, key, expected.map(D).joined(separator: ", "))
                : LWf("Leyline stopped: %@ presents a certificate with key %@, which is not one that the workspace expects (%@). Nothing was sent.",
                      place, key, expected.map(D).joined(separator: ", "))
            hardStop(title: LW("The certificate is not the expected one"), text: text)
            return (.cancelAuthenticationChallenge, nil)
        case let .changed(confirmed, offered):
            let text = LWf("Leyline stopped: the certificate of %@ changed, and the system does not trust the new one. You confirmed key %@; the server now presents %@. Another device may be answering at this address. Nothing was sent, and this version offers no way to accept the new key.",
                           place, confirmed, offered)
            hardStop(title: LW("The certificate changed"), text: text)
            return (.cancelAuthenticationChallenge, nil)
        case .unreadable:
            state = .stopped(LWf("Leyline could not read the certificate of %@, so it did not open the page.", place), hard: false)
            return (.cancelAuthenticationChallenge, nil)
        }
    }

    /// `key` if it may be the identity of this entry's origin on `port`: the
    /// system trusts it, or the person confirmed it here, and the workspace
    /// expects it when it lists keys. The same decision as for loading.
    func allowedKey(systemTrusted: Bool, key: String?, port: Int) -> String? {
        let alias = CertificateAlias.make(workspace: workspaceDataID, resource: target.resourceId, access: target.accessId,
                                          host: origin.host, port: port)
        let decision = CertificateDecision.decide(systemTrusted: systemTrusted, offered: key,
                                                  confirmed: WebLocal.certificates.key(for: alias), expected: target.expectedTlsSpki,
                                                  systemTrustedBefore: WebLocal.certificates.systemTrusted(for: alias))
        return decision.allows ? key : nil
    }

    private func hardStop(title: String, text: String) {
        guard !state.isHardStop else { return }
        webView?.stopLoading()
        state = .stopped(text, hard: true)
        Task { await SSHHostKeyAlerts.stop(title: title, text: text, window: view.window) }
    }

    /// A certificate that the system does not trust, with no confirmed key:
    /// its key, and a choice. Cancel is the default. `trustedBefore`: the
    /// system trusted a certificate here before, so this is a change, not
    /// a first use.
    private func confirmCertificate(key: String, matchesExpected: Bool?, place: String,
                                    trustedBefore: Bool) async -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = trustedBefore ? LWf("Trust the changed certificate of %@?", resourceName)
                                          : LWf("Trust the certificate of %@?", resourceName)
        var text = [Self.untrustedText(place: place, trustedBefore: trustedBefore), key]
        switch matchesExpected {
        case true?: text.append(LW("It is one of the keys that the workspace expects. That alone does not prove which device answers."))
        case false?, nil: text.append(LW("The workspace lists no expected key for this access entry."))
        }
        text.append(LW("Leyline keeps the key on this computer, for this access entry only, and stops if the certificate ever changes to one that the system does not trust."))
        alert.informativeText = text.joined(separator: "\n\n")
        alert.addButton(withTitle: LW("Cancel"))
        alert.addButton(withTitle: LW("Trust and Open"))
        return Alerts.index(await Alerts.run(alert, in: view.window)) == 1
    }

    /// The first paragraph of the question about a certificate that the
    /// system does not trust.
    static func untrustedText(place: String, trustedBefore: Bool) -> String {
        trustedBefore
            ? LWf("The system trusted the certificate of %@ before, and does not trust the one it presents now. The certificate may have expired or been replaced, or another device may be answering at this address. Compare the fingerprint of its key with the device itself before you trust it.", place)
            : LWf("The system does not trust the certificate of %@. It may be self-signed or from a private CA. Compare the fingerprint of its key with the device itself before you trust it.", place)
    }

    private static func loginKey(_ space: URLProtectionSpace) -> String {
        [space.protocol ?? "", space.host.lowercased(), String(space.port), space.realm ?? "", space.authenticationMethod].joined(separator: "\u{0}")
    }

    private func httpLogin(_ challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let key = Self.loginKey(challenge.protectionSpace)
        if challenge.previousFailureCount == 0, let known = WebLogins.memory.login(tab: httpTab, space: key) {
            return (.useCredential, known)
        }
        let rejected = challenge.previousFailureCount > 0
        WebLogins.memory.forget(tab: httpTab, space: key)
        if rejected { filler.httpLoginEnded(rejected: true) }
        guard !asking else { return (.cancelAuthenticationChallenge, nil) }
        asking = true
        defer { asking = false }
        // A login from a vault for the bound HTTPS origin, filled into
        // Leyline's own window; the person confirms it (ADR 0004). After a
        // rejection, or anywhere else, the person types it.
        let space = challenge.protectionSpace
        let verified = verifiedKeys[WebOrigin(scheme: "https", host: space.host, port: space.port)]
        let vault = rejected ? nil : await filler.httpLogin(space: space, key: verified)
        let filler = filler
        let prefill = vault.map { chosen in
            WebLoginSheet.Prefill(user: chosen.info.user) { field in await filler.fillHTTPLogin(chosen, into: field) }
        }
        guard let (user, password) = await WebLoginSheet.ask(space: space, origin: origin, resourceName: resourceName,
                                                              suggestedUser: target.suggestedUser, rejected: rejected,
                                                              prefill: prefill, window: view.window) else {
            DebugBridge.log("web http login cancelled")
            filler.httpLoginEnded(rejected: false)
            return (.cancelAuthenticationChallenge, nil)
        }
        // `.none`: never in a credential store of WebKit or the system.
        let credential = URLCredential(user: user, password: password, persistence: .none)
        // A login offered from a vault counts as one even if the person
        // typed over it: it answers this connection only.
        WebLogins.memory.keep(credential, source: vault == nil ? .typed : .vault, tab: httpTab, space: key)
        DebugBridge.log("web http login given rejected=\(rejected) vault=\(vault != nil)")
        return (.useCredential, credential)
    }

    static func debugName(_ decision: CertificateDecision) -> String {
        switch decision {
        case .system: "system"
        case .confirmed: "confirmed"
        case .firstUse: "first-use"
        case .systemTrustLost: "system-trust-lost"
        case .notExpected: "not-expected"
        case .changed: "changed"
        case .unreadable: "unreadable"
        }
    }

    var debugState: String {
        let name: String = switch state {
        case .waitingForConsent: "consent"
        case .preparing: "preparing"
        case .loading: "loading"
        case .loaded: "loaded"
        case let .stopped(_, hard): hard ? "stopped-hard" : "stopped"
        }
        let security: String = switch self.security {
        case .none: "none"
        case .system: "system"
        case .confirmed: "confirmed"
        case .plain: "plain"
        }
        return "state=\(name) security=\(security) url=\((webView?.url?.absoluteString ?? "-").debugDescription)"
    }
}

/// A server trust, passed to the task that evaluates it.
struct TrustBox: @unchecked Sendable {
    let trust: SecTrust
}

/// The native form for HTTP authentication (Basic or Digest): ADR 0004's
/// manual entry. The person types the login; it goes to WebKit with
/// persistence `.none` and stays in memory only (`HTTPLoginMemory`).
@MainActor
enum WebLoginSheet {
    /// A login from a vault: its user name, and the fill of its password
    /// into the secure field.
    struct Prefill {
        let user: String
        let fill: (NSSecureTextField) async -> Bool
    }

    /// How long Leyline keeps the login, by where it comes from
    /// (`HTTPLoginMemory`): a typed one for the open tabs of the access
    /// entry, one from a vault for this tab only.
    static func keeping(_ source: HTTPLoginMemory<URLCredential>.Source) -> String {
        switch source {
        case .typed:
            LW("Leyline keeps the login in memory while a tab of this access entry is open, and forgets it when Leyline locks.")
        case .vault:
            LW("Leyline keeps a login from your vault in memory for this tab only, and forgets it when the tab closes, when the vault locks or when Leyline locks.")
        }
    }

    static func ask(space: URLProtectionSpace, origin: WebOrigin, resourceName: String, suggestedUser: String?,
                    rejected: Bool, prefill: Prefill? = nil, window: NSWindow?) async -> (String, String)? {
        let alert = NSAlert()
        let place = D(WebOrigin(scheme: space.protocol ?? origin.scheme, host: space.host, port: space.port).description)
        alert.messageText = LWf("Log in to %@", resourceName)
        var text: [String] = []
        if rejected { text.append(LW("The server rejected the login. Check the user name and password.")) }
        text.append(LWf("%@ asks for a user name and password.", place))
        if let realm = space.realm, !realm.isEmpty {
            text.append(LWf("The server calls this area “%@”. This is the server’s own text.", String(D(realm).prefix(200))))
        }
        if !space.receivesCredentialSecurely {
            alert.alertStyle = .warning
            text.append(LW("This login is sent without encryption, so anyone on the network can read it."))
        }
        text.append(keeping(prefill == nil ? .typed : .vault))
        alert.informativeText = text.joined(separator: "\n\n")

        let user = NSTextField(string: suggestedUser.map(D) ?? "")
        user.placeholderString = LW("User name")
        user.setAccessibilityLabel(LW("User name"))
        user.setAccessibilityIdentifier("web.login.user")
        user.contentType = .username
        let password = NSSecureTextField(string: "")
        password.placeholderString = LW("Password")
        password.setAccessibilityLabel(LW("Password"))
        password.setAccessibilityIdentifier("web.login.password")
        password.contentType = .password
        let stack = NSStackView(views: [user, password])
        stack.orientation = .vertical
        stack.spacing = 8
        stack.frame = NSRect(x: 0, y: 0, width: 260, height: 56)
        for field in [user, password] { field.widthAnchor.constraint(equalToConstant: 260).isActive = true }
        alert.accessoryView = stack
        alert.addButton(withTitle: LW("Log In"))
        alert.addButton(withTitle: LW("Cancel"))
        alert.window.initialFirstResponder = user.stringValue.isEmpty ? user : password
        if let prefill {
            // The vault entry's own user name, with its password filled in:
            // the person checks the window and logs in.
            user.stringValue = D(prefill.user)
            user.isEditable = false
            if await prefill.fill(password) {
                password.isEditable = false
                alert.informativeText = LW("Leyline filled in this login from your vault. Check the server and the account, then log in.")
                    + "\n\n" + alert.informativeText
                alert.window.initialFirstResponder = alert.buttons.first
            }
        }
        WebDebugHooks.loginForm = (user, password)
        defer { WebDebugHooks.loginForm = nil }
        guard Alerts.index(await Alerts.run(alert, in: window)) == 0 else {
            password.stringValue = ""
            return nil
        }
        let login = (prefill?.user ?? user.stringValue, password.stringValue)
        // The field's copy; WebKit keeps the credential for the tab.
        password.stringValue = ""
        return login
    }
}

/// What the Debug bridge can reach in the HTTP login form while it is open.
@MainActor
enum WebDebugHooks {
    static var loginForm: (user: NSTextField, password: NSSecureTextField)?
}

/// The HTTP logins of every open web tab, in memory only; see
/// `HTTPLoginMemory` for who gets which. `LoginsHub` clears them when
/// Leyline or a vault locks.
@MainActor
enum WebLogins {
    static var memory = HTTPLoginMemory<URLCredential>()
}

/// The web view, with Fill Here in its context menu when a field has focus.
final class LeylineWebView: WKWebView {
    weak var filler: WebTabFiller?

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        // HIG, Context menus: an unavailable item is hidden, not dimmed; the
        // command is always in Session too.
        guard let filler, filler.canFillHere else { return }
        let item = NSMenuItem(title: LW("Fill Here"), action: #selector(WebTabFiller.fillHere(_:)), keyEquivalent: "")
        item.target = filler
        item.setAccessibilityIdentifier("web.menu.fillHere")
        menu.insertItem(item, at: 0)
        menu.insertItem(.separator(), at: 1)
    }
}
