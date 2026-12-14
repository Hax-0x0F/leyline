import AppKit
import LeylineFFI
import LeylineKit

/// The manual login form, used only when the core's logins cannot be opened
/// for a workspace (no workspace id, or local state that cannot be read;
/// `LoginsHub.unavailableText` says which, in the form's note):
/// the person types a user name and chooses a password, typed at OpenSSH's
/// prompt in the terminal, or one key from their SSH agent. Otherwise
/// `SSHLoginFlow` follows the core's steps, with vaults and the picker.
@MainActor
enum SSHLoginForm {
    /// The popup's choices, in order: password first, then the agent's keys.
    static func methods(agentKeys: [SSHPublicKey]) -> [SSHLoginChoice.Method] {
        [.password] + agentKeys.map { .agentKey($0) }
    }

    /// Which method to preselect: the previous choice, then the agent key
    /// that shared data suggests, then what its method says.
    static func preselected(_ methods: [SSHLoginChoice.Method], target: SshTarget, previous: SSHLoginChoice?) -> Int {
        if let previous, let i = methods.firstIndex(of: previous.method) { return i }
        if let fingerprint = target.suggestedAgentKey,
           let i = methods.firstIndex(where: { if case let .agentKey(k) = $0 { k.fingerprint == fingerprint } else { false } }) {
            return i
        }
        if target.suggestedMethod == .key, methods.count > 1 { return 1 }
        return 0
    }

    static func title(_ method: SSHLoginChoice.Method) -> String {
        switch method {
        case .password: LS("Password, typed in the terminal")
        case let .agentKey(key):
            key.comment.isEmpty ? LSf("Key %@", key.fingerprint) : LSf("Key %@ (%@)", D(key.comment), key.fingerprint)
        }
    }

    /// Notes about what shared data suggests, in words.
    static func notes(target: SshTarget, agentKeys: [SSHPublicKey], agentAvailable: Bool, agentUsable: Bool = true) -> [String] {
        var notes: [String] = []
        switch target.login {
        case .none: break
        case let .unknown(level):
            notes.append(LSf("The suggested login cannot be read (%@), so nothing is suggested.", Format.level(level)))
        case let .personal(slot):
            notes.append(LSf("The workspace suggests your own account, slot “%@”. Without your logins the slot cannot be used: type your user name.", D(slot)))
        case let .shared(vault, localKey):
            if vault { notes.append(LS("The workspace names a password in a vault. Without your logins the vault cannot be used: type the password in the terminal.")) }
            if localKey { notes.append(LS("The workspace asks for your own key: choose it from your SSH agent.")) }
        }
        if target.suggestedMethod == .certificate || target.suggestedMethod == .kerberos {
            notes.append(LS("The workspace names a login method that this form does not offer. Choose a password or a key."))
        }
        if let fingerprint = target.suggestedAgentKey, !agentKeys.contains(where: { $0.fingerprint == fingerprint }) {
            notes.append(LSf("The suggested key %@ is not in your SSH agent.", D(fingerprint)))
        }
        if !agentAvailable {
            notes.append(LS("No SSH agent is available, so only a password can be used."))
        } else if !agentUsable {
            notes.append(LS("The path of your SSH agent’s socket contains a space, a quote, % or ~, which Leyline cannot pass to OpenSSH safely, so its keys cannot be used. Only a password can be used."))
        } else if agentKeys.isEmpty {
            // Where keys come from, as in the picker (issue #94).
            notes.append(SSHLoginFlow.agentText(.available))
        }
        return notes
    }

    /// Shows the form. Returns the choice, or `nil` if the person cancelled.
    static func ask(target: SshTarget, resourceName: String, accessName: String, previous: SSHLoginChoice?,
                    window: NSWindow?, note: String? = nil) async -> SSHLoginChoice? {
        let socket = SSHLocal.agentSocket
        // An agent that OpenSSH cannot be given is refused here, before any
        // host key is read or confirmed, and its keys are not offered.
        let usable = socket.map(SSHCommand.agentSocketIsUsable) ?? true
        let keys = if let socket, usable { await SSHLocal.agentKeys(socket: socket) } else { [SSHPublicKey]() }
        let methods = methods(agentKeys: keys)

        let user = NSTextField(string: previous?.user ?? target.suggestedUser.map(D) ?? "")
        user.placeholderString = LS("User name")
        user.setAccessibilityLabel(LS("User name"))
        user.setAccessibilityIdentifier("ssh.login.user")
        user.widthAnchor.constraint(greaterThanOrEqualToConstant: 260).isActive = true
        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        for m in methods { popup.addItem(withTitle: title(m)) }
        popup.selectItem(at: preselected(methods, target: target, previous: previous))
        popup.setAccessibilityLabel(LS("Login method"))
        popup.setAccessibilityIdentifier("ssh.login.method")
        let grid = SSHLoginFlow.labelledGrid([
            (LS("User name:"), user),
            (LS("Log in with:"), popup),
        ])

        let alert = NSAlert()
        alert.messageText = LSf("Log in to %@", resourceName)
        // One short paragraph; more only where something needs saying.
        var first = LSf("%@ · %@. Leyline tries this login once.",
                        target.port.map { "\(D(target.host)):\($0)" } ?? D(target.host), accessName)
        if let note { first += " " + note }
        var info = [first]
        if target.emergency {
            alert.alertStyle = .critical
            info.insert(LS("Emergency access. Use it only in an emergency. Your rules may require changing the password after use."), at: 0)
        }
        info += notes(target: target, agentKeys: keys, agentAvailable: socket != nil, agentUsable: usable)
        alert.informativeText = info.joined(separator: "\n\n")
        alert.accessoryView = grid
        alert.addButton(withTitle: LS("Connect"))
        alert.addButton(withTitle: LS("Cancel"))
        alert.window.initialFirstResponder = user
        SSHDebugHooks.loginForm = (user, popup)
        defer { SSHDebugHooks.loginForm = nil }
        while true {
            guard Alerts.index(await Alerts.run(alert, in: window)) == 0 else { return nil }
            let name = user.stringValue
            if sshUserIsValid(user: name) {
                return SSHLoginChoice(user: name, method: methods[max(0, popup.indexOfSelectedItem)])
            }
            let problem = NSAlert()
            problem.messageText = LS("This user name cannot be used")
            problem.informativeText = LS("Type a user name without spaces, control characters or the characters % ' \" ` $ ; & | < > ( ) { } * ? ! ~ [ ] #, and not starting with a hyphen.")
            problem.addButton(withTitle: LS("OK"))
            _ = await Alerts.run(problem, in: window)
        }
    }
}

/// The questions and stops about host keys. **Provisional** until ADR 0008
/// is accepted: trust on first use, and a hard stop when a key changes.
@MainActor
enum SSHHostKeyAlerts {
    /// First use: the fingerprint, and a choice. Cancel is the default, so
    /// the key is trusted only by a deliberate click.
    static func confirmFirstUse(key: SSHPublicKey, matchesExpected: Bool?, addressChanged: Bool, resourceName: String,
                                target: String, window: NSWindow?) async -> Bool {
        let alert = firstUseAlert(key: key, matchesExpected: matchesExpected, addressChanged: addressChanged,
                                  resourceName: resourceName, target: target)
        return Alerts.index(await Alerts.run(alert, in: window)) == 1
    }

    /// The first-use alert. The first sentence is the informative text; the
    /// key, its fingerprint and the rest follow in the accessory view, in
    /// reading order, so the fingerprint is never hyphenated (issue #4, F5).
    static func firstUseAlert(key: SSHPublicKey, matchesExpected: Bool?, addressChanged: Bool, resourceName: String,
                              target: String) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = addressChanged ? .critical : .warning
        // A changed host or port is not a first connection: say what changed.
        alert.messageText = addressChanged ? LSf("The address of %@ changed", resourceName) : LSf("Trust the host key of %@?", resourceName)
        alert.informativeText = addressChanged
            ? LSf("You confirmed a host key for this access entry at another address. The workspace now points it to %@. Trust this key only if you know why the address changed, and compare the fingerprint with the device itself.", target)
            : LSf("This is the first connection to %@ from this computer. Compare the fingerprint with the device itself before you trust it.", target)
        var facts = keyLines(key).map(AlertFacts.Line.text)
        facts.append(.exact(key.fingerprint, label: LS("Fingerprint")))
        switch matchesExpected {
        case true?: facts.append(.text(LS("It is one of the fingerprints that the workspace expects. That alone does not prove which device answers.")))
        case false?, nil: facts.append(.text(LS("The workspace lists no expected fingerprint for this access entry.")))
        }
        facts.append(.text(LS("Leyline keeps the key in its own list on this computer, never in your ~/.ssh/known_hosts, and stops if it ever changes.")))
        alert.accessoryView = AlertFacts.view(facts)
        alert.addButton(withTitle: LS("Cancel"))
        alert.addButton(withTitle: LS("Trust and Connect"))
        return alert
    }

    /// The facts of a changed key: each key's type and size directly above
    /// its fingerprint, then the key's weak-key notes, worded for a stop.
    static func changedFacts(confirmed: SSHPublicKey, offered: SSHPublicKey) -> [AlertFacts.Line] {
        stopKeyFacts(confirmed, title: "Confirmed key: %@", fingerprintLabel: LS("Fingerprint of the confirmed key"))
            + stopKeyFacts(offered, title: "Offered key: %@", fingerprintLabel: LS("Fingerprint of the offered key"))
    }

    /// The facts of a key that the workspace does not expect: the key, and
    /// each expected fingerprint on its own line. Expected values are shared
    /// data, so they are made safe first.
    static func notExpectedFacts(key: SSHPublicKey, expected: [String], confirmedBefore: Bool) -> [AlertFacts.Line] {
        stopKeyFacts(key, title: confirmedBefore ? "Confirmed key: %@" : "Offered key: %@",
                     fingerprintLabel: confirmedBefore ? LS("Fingerprint of the confirmed key") : LS("Fingerprint of the offered key"))
            + [.text(LS("Fingerprints that the workspace expects:"))]
            + expected.map { .exact(D($0), label: LS("Expected fingerprint")) }
    }

    /// One key on a hard stop (issue #4, GUI round 5b F-HK2): its type and
    /// size, its fingerprint right below, and only then its notes, so the
    /// line and the value it describes stay together. The notes never
    /// suggest connecting: the stop offers only OK.
    static func stopKeyFacts(_ key: SSHPublicKey, title: String, fingerprintLabel: String) -> [AlertFacts.Line] {
        let label = key.strength.map { LSf(title, strengthText($0)) } ?? LSf(title, D(key.type))
        let notes = key.strength.map { noteTexts($0, onStop: true) } ?? []
        return [.text(label), .exact(key.fingerprint, label: fingerprintLabel)] + notes.map(AlertFacts.Line.text)
    }

    /// The key's type and size, then a note for a weak key (issue #48).
    /// The notes only inform: nothing here blocks a connection.
    static func keyLines(_ key: SSHPublicKey, title: String = "Key: %@") -> [String] {
        guard let strength = key.strength else { return [LSf(title, D(key.type))] }
        return [LSf(title, strengthText(strength))] + noteTexts(strength)
    }

    /// "1024-bit RSA" ("RSA 1024-bitowy"): the size as plain digits, never
    /// grouped by the locale, and the algorithm's name, which is the same in
    /// every language. The adjective needs no plural form.
    static func strengthText(_ strength: KeyStrength) -> String {
        LSf("%@-bit %@", String(strength.bits), strength.algorithm.name)
    }

    /// `onStop`: the note sits on a hard stop, so it does not say that the
    /// person can still connect. DSA and SHA-1 notes say nothing about
    /// connecting and read the same in both places.
    static func noteTexts(_ strength: KeyStrength, onStop: Bool = false) -> [String] {
        strength.notes.map {
            switch $0 {
            case .rsaBelow2048 where onStop:
                LS("RSA keys shorter than 2048 bits are weak by current standards. The device’s owner can replace the key with a longer one.")
            case .rsaBelow2048: LS("RSA keys shorter than 2048 bits are weak by current standards. You can still connect, and the device’s owner can replace the key with a longer one.")
            case .dsa: LS("DSA is an old algorithm that current standards no longer allow for new signatures.")
            case .sha1Signature: LS("This key is signed with SHA-1, which current standards no longer allow for signatures.")
            }
        }
    }

    /// A hard stop: only OK. `facts` go in the accessory view, never
    /// hyphenated.
    static func stop(title: String, text: String, facts: [AlertFacts.Line] = [], window: NSWindow?) async {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = title
        alert.informativeText = text
        if !facts.isEmpty { alert.accessoryView = AlertFacts.view(facts) }
        alert.addButton(withTitle: LS("OK"))
        _ = await Alerts.run(alert, in: window)
    }
}

/// Lines in an alert that a person compares character by character, such as
/// fingerprints and item ids (issue #4, F5). NSAlert hyphenates its
/// informative text when it is narrow, so `SHA256:…` showed a `-` that is
/// not in the key. These lines go in the accessory view instead, with
/// hyphenation off: a line breaks only at a space or between characters,
/// never with an added mark, and an exact value has its own monospaced line.
/// The accessory is wide enough for a fingerprint on one line, which also
/// makes the alert as wide as the web certificate alert. HIG, Alerts: an
/// accessory view only if necessary; here exact text needs it.
@MainActor
enum AlertFacts {
    enum Line: Equatable {
        /// A sentence or a fact.
        case text(String)
        /// A value compared character by character, and what it is, for
        /// VoiceOver.
        case exact(String, label: String)
    }

    /// Fits a 50-character fingerprint in the monospaced body font.
    static let width: CGFloat = 410

    /// One line as it is drawn: the same characters, hyphenation off.
    static func attributed(_ line: Line) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.hyphenationFactor = 0
        style.usesDefaultHyphenation = false
        let size = NSFont.smallSystemFontSize
        switch line {
        case let .text(text):
            style.lineBreakMode = .byWordWrapping
            return NSAttributedString(string: text, attributes: [
                .font: NSFont.systemFont(ofSize: size), .paragraphStyle: style, .foregroundColor: NSColor.labelColor,
            ])
        case let .exact(value, _):
            // Between any two characters if it must wrap, never at a mark.
            // The body size, not the alert's small text: a person compares
            // it character by character (issue #75).
            style.lineBreakMode = .byCharWrapping
            return NSAttributedString(string: value, attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular), .paragraphStyle: style,
                .foregroundColor: NSColor.labelColor,
            ])
        }
    }

    /// The accessory view: one selectable label per line, so VoiceOver
    /// reads each fact on its own and a person can copy a fingerprint.
    static func view(_ lines: [Line]) -> NSView {
        let labels = lines.map { line -> NSTextField in
            let label = NSTextField(wrappingLabelWithString: "")
            label.attributedStringValue = attributed(line)
            label.isSelectable = true
            label.preferredMaxLayoutWidth = width
            label.widthAnchor.constraint(equalToConstant: width).isActive = true
            if case let .exact(_, name) = line { label.setAccessibilityLabel(name) }
            return label
        }
        let stack = NSStackView(views: labels)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 0, left: leadingInset, bottom: 0, right: 0)
        stack.setFrameSize(NSSize(width: width + leadingInset, height: stack.fittingSize.height))
        return stack
    }

    /// NSAlert centres its accessory view 16 points from the window's edge,
    /// and a label's text sits 2 points inside its frame, while the informative
    /// text starts 20 points in: 6 points of padding on the left bring the
    /// facts to the same edge (measured on the laid-out alert in
    /// HostKeyAlertTests; before it they started 6 to 12 points left of it).
    /// HIG, Alerts: keep the content aligned.
    static let leadingInset: CGFloat = 6
}

/// What the Debug bridge can reach in the login form while it is open.
@MainActor
enum SSHDebugHooks {
    static var loginForm: (user: NSTextField, method: NSPopUpButton)?
    /// The picker (Log In As…) while it is open.
    static var picker: PickerModel?
}
