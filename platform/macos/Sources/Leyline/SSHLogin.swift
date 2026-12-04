import AppKit
import LeylineFFI
import LeylineKit

/// The manual login form, used only when the core's logins cannot be opened
/// for a workspace (no workspace id, or local state that cannot be read):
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
            notes.append(LSf("The workspace suggests your own account (slot “%@”). Slots are not set up yet: type your user name.", D(slot)))
        case let .shared(vault, localKey):
            if vault { notes.append(LS("The workspace names a password in a vault. Vaults are not available yet: type the password in the terminal.")) }
            if localKey { notes.append(LS("The workspace asks for your own key: choose it from your SSH agent.")) }
        }
        if target.suggestedMethod == .certificate || target.suggestedMethod == .kerberos {
            notes.append(LS("The workspace names a login method that is not available yet. Choose a password or a key."))
        }
        if let fingerprint = target.suggestedAgentKey, !agentKeys.contains(where: { $0.fingerprint == fingerprint }) {
            notes.append(LSf("The suggested key %@ is not in your SSH agent.", D(fingerprint)))
        }
        if !agentAvailable {
            notes.append(LS("No SSH agent is available, so only a password can be used."))
        } else if !agentUsable {
            notes.append(LS("The path of your SSH agent’s socket contains a space, a quote, % or ~, which Leyline cannot pass to OpenSSH safely, so its keys cannot be used. Only a password can be used."))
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
        user.widthAnchor.constraint(greaterThanOrEqualToConstant: 300).isActive = true
        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        for m in methods { popup.addItem(withTitle: title(m)) }
        popup.selectItem(at: preselected(methods, target: target, previous: previous))
        popup.setAccessibilityLabel(LS("Login method"))
        popup.setAccessibilityIdentifier("ssh.login.method")
        let grid = NSGridView(views: [
            [NSTextField(labelWithString: LS("User name:")), user],
            [NSTextField(labelWithString: LS("Log in with:")), popup],
        ])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.frame = NSRect(x: 0, y: 0, width: 420, height: 56)

        let alert = NSAlert()
        alert.messageText = LSf("Log in to %@", resourceName)
        var info = [LSf("%@ · %@. Leyline tries this one login once. If the server rejects it, nothing else is tried.",
                        target.port.map { "\(D(target.host)):\($0)" } ?? D(target.host), accessName)]
        if target.emergency {
            alert.alertStyle = .critical
            info.insert(LS("Emergency access. Use it only in an emergency. Your rules may require changing the password after use."), at: 0)
        }
        if let note { info.append(note) }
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
        let alert = NSAlert()
        alert.alertStyle = addressChanged ? .critical : .warning
        // A changed host or port is not a first connection: say what changed.
        alert.messageText = addressChanged ? LSf("The address of %@ changed", resourceName) : LSf("Trust the host key of %@?", resourceName)
        let intro = addressChanged
            ? LSf("You confirmed a host key for this access entry at another address. The workspace now points it to %@. Trust this key only if you know why the address changed, and compare the fingerprint with the device itself.", target)
            : LSf("This is the first connection to %@ from this computer. Compare the fingerprint with the device itself before you trust it.", target)
        var text = [intro, keyLines(key).joined(separator: "\n") + "\n" + key.fingerprint]
        switch matchesExpected {
        case true?: text.append(LS("It is one of the fingerprints that the workspace expects. That alone does not prove which device answers."))
        case false?, nil: text.append(LS("The workspace lists no expected fingerprint for this access entry."))
        }
        text.append(LS("Leyline keeps the key in its own list on this computer, never in your ~/.ssh/known_hosts, and stops if it ever changes."))
        alert.informativeText = text.joined(separator: "\n\n")
        alert.addButton(withTitle: LS("Cancel"))
        alert.addButton(withTitle: LS("Trust and Connect"))
        return Alerts.index(await Alerts.run(alert, in: window)) == 1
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

    static func noteTexts(_ strength: KeyStrength) -> [String] {
        strength.notes.map {
            switch $0 {
            case .rsaBelow2048: LS("RSA keys shorter than 2048 bits are weak by current standards. You can still connect, and the device’s owner can replace the key with a longer one.")
            case .dsa: LS("DSA is an old algorithm that current standards no longer allow for new signatures.")
            case .sha1Signature: LS("This key is signed with SHA-1, which current standards no longer allow for signatures.")
            }
        }
    }

    /// A hard stop: only OK.
    static func stop(title: String, text: String, window: NSWindow?) async {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: LS("OK"))
        _ = await Alerts.run(alert, in: window)
    }
}

/// What the Debug bridge can reach in the login form while it is open.
@MainActor
enum SSHDebugHooks {
    static var loginForm: (user: NSTextField, method: NSPopUpButton)?
    /// The picker (Log In As…) while it is open.
    static var picker: PickerModel?
}
