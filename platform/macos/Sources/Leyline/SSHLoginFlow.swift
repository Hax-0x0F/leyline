import AppKit
import LeylineFFI
import LeylineKit

/// A string from the logins catalogue, Resources/Logins.xcstrings (EN, PL).
func LL(_ key: String) -> String {
    L10n.bundle.localizedString(forKey: key, value: nil, table: "Logins")
}

/// A formatted string from the logins catalogue.
func LLf(_ key: String, _ args: CVarArg...) -> String {
    String(format: LL(key), locale: L10n.locale, arguments: args)
}

/// One request for a login: which entry, which connection, which target.
struct LoginRequest {
    let logins: Logins
    let resourceFile: String
    let access: String
    let connection: UInt64
    let target: TargetCheck
}

/// How a login flow ended.
enum LoginFlowResult {
    /// One attempt is ready.
    case ready(token: UInt64, attempt: AttemptInfo)
    /// The person cancelled; nothing was sent.
    case cancelled
    /// Auto in a web tab needs the picker, which it does not open by
    /// itself: the tab offers Log In As… with this text. Nothing was sent.
    case pickerNeeded(String)
    /// Nothing is sent, with why in words.
    case refused(String)
}

/// Follows the core's `LoginStep`s for one connection (ADR 0004): confirm a
/// binding with one click, the emergency screen, unlocking a vault, the
/// picker and manual entry. The core decides every step; this only shows
/// them. Every call to `Logins` here runs off the main thread.
@MainActor
enum SSHLoginFlow {
    /// What the person did in the picker.
    enum PickerChoice {
        case vaultEntry(PickerEntry, remember: Bool)
        case key(fingerprint: String, user: String)
        case typedHere(user: String, password: Data)
        case unlock(vault: String)
        case trySameAgain
        /// The person chose to set up the personal login slot that the
        /// workspace asks for, in Settings.
        case setUpSlot(String)
        case cancel
    }

    /// `logInAs`: the person asked for the picker (Log In As…) instead of
    /// letting auto choose; the core then opens it for any entry, also an
    /// emergency one (ADR 0004). `web`: a web tab's login, which is filled
    /// into the page, never typed in a terminal. `autoOnly`: a web tab's
    /// auto, when a page with a login form loads, which never opens the
    /// picker by itself. `rdp`: an RDP tab's login, which goes to its
    /// helper and is never typed in a terminal.
    static func run(_ request: LoginRequest, resourceName: String, accessName: String, agentKeys: [SSHPublicKey],
                    logInAs: Bool = false, web: Bool = false, rdp: Bool = false, autoOnly: Bool = false,
                    window: NSWindow?) async -> LoginFlowResult {
        let logins = request.logins
        let r = request
        let connect: @Sendable () -> LoginStep = {
            logins.connect(resourceFile: r.resourceFile, access: r.access, connection: r.connection, target: r.target)
        }
        let tryAgain: @Sendable () -> LoginStep = {
            logins.tryAgain(resourceFile: r.resourceFile, access: r.access, connection: r.connection, target: r.target)
        }
        let pickerOnRequest: @Sendable () -> LoginStep = {
            logins.logInAs(resourceFile: r.resourceFile, access: r.access, connection: r.connection, target: r.target)
        }
        // The screens name the access entry by its title. An id that is not
        // this request's entry, which the core never sends, is shown as is.
        let shownAccess: (String) -> String = { $0 == r.access ? accessName : D($0) }
        var call = logInAs ? pickerOnRequest : connect
        var given: LoginStep?
        // A few rounds are enough for unlock, confirm and the picker; more
        // means the steps repeat, and the flow stops instead of looping.
        for _ in 0..<16 {
            let step: LoginStep
            if let next = given {
                step = next
                given = nil
            } else {
                step = await offMain(call)
            }
            DebugBridge.log("logins step \(debugName(step))")
            switch step {
            case let .ready(token, attempt):
                return .ready(token: token, attempt: attempt)
            case let .refused(reason):
                return .refused(refusalText(reason))
            case let .confirm(token, summary):
                guard await confirmBinding(summary, resourceName: resourceName, accessName: shownAccess(summary.access),
                                           web: web, window: window) else {
                    return .cancelled
                }
                do { try await offMain { Result { try logins.confirmBinding(token: token) } }.get() } catch {
                    return .refused(LL("Leyline could not save the confirmation on this computer, so it did not connect."))
                }
            case let .confirmEmergency(token, target, port, account, access, binding):
                // On the first use this one screen also shows the binding,
                // and its click confirms both: the core returns the next
                // step, so the screen is never asked again (issue #5).
                guard await confirmEmergency(target: target, port: port, account: account, accessName: shownAccess(access),
                                             binding: binding, resourceName: resourceName, window: window) else {
                    return .cancelled
                }
                switch await offMain({ Result { try logins.confirmEmergencyConnection(token: token) } }) {
                case let .success(next): given = next
                case .failure(LoginsError.LocalState):
                    return .refused(LL("Leyline could not save the confirmation on this computer, so it did not connect."))
                case .failure: return .refused(LL("This step is no longer valid. Connect again."))
                }
            case let .unlock(vault):
                guard await unlock(vault: vault, logins: logins, window: window) else { return .cancelled }
            case let .typePassword(user):
                guard let password = await typePassword(user: user, resourceName: resourceName, web: web, window: window) else {
                    return .cancelled
                }
                given = await offMain {
                    logins.manualLogin(resourceFile: r.resourceFile, access: r.access, connection: r.connection,
                                       target: r.target, user: user, password: password)
                }
                call = tryAgain
            case let .picker(reason, prefill, slot):
                if autoOnly { return .pickerNeeded(pickerText(reason)) }
                switch await picker(reason: reason, prefill: prefill, slot: slot, logins: logins, agentKeys: agentKeys,
                                    resourceFile: r.resourceFile, resourceName: resourceName, accessName: accessName,
                                    web: web, rdp: rdp, window: window) {
                case .cancel: return .cancelled
                case let .setUpSlot(slot):
                    // Nothing was sent. The person connects again after
                    // saving their login in Settings.
                    let current = (window?.windowController as? MainWindowController)?.currentWorkspace
                    SettingsWindowController.shared.setUpSlot(slot, current: current)
                    DebugBridge.log("logins set up slot=\(slot)")
                    return .cancelled
                case .trySameAgain: call = tryAgain
                case let .unlock(vault):
                    guard await unlock(vault: vault, logins: logins, window: window) else { return .cancelled }
                    given = step
                case let .vaultEntry(entry, remember):
                    let field = entry.secretFields.first { $0.lowercased() == "password" } ?? entry.secretFields.first ?? "password"
                    let choice = Choice.vaultEntry(vault: entry.vault, id: entry.id, field: field)
                    call = {
                        logins.choose(resourceFile: r.resourceFile, access: r.access, connection: r.connection,
                                      target: r.target, choice: choice, remember: remember)
                    }
                case let .key(fingerprint, user):
                    call = {
                        logins.manualKey(resourceFile: r.resourceFile, access: r.access, connection: r.connection,
                                         target: r.target, user: user, fingerprint: fingerprint)
                    }
                case let .typedHere(user, password):
                    // Given once; the next round is a person's new attempt.
                    given = await offMain {
                        logins.manualLogin(resourceFile: r.resourceFile, access: r.access, connection: r.connection,
                                           target: r.target, user: user, password: password)
                    }
                    call = tryAgain
                }
            }
        }
        return .refused(LL("Leyline stopped choosing a login because the same steps kept repeating. Nothing was sent."))
    }

    // MARK: Words

    static func debugName(_ step: LoginStep) -> String {
        switch step {
        case .confirm: "confirm"
        case let .confirmEmergency(_, _, _, _, _, binding): "confirm-emergency binding=\(binding != nil)"
        case let .unlock(vault): "unlock vault=\(vault)"
        case let .picker(reason, _, slot): "picker reason=\(reason)" + (slot.map { " slot=\($0)" } ?? "")
        case .typePassword: "type-password"
        case let .refused(reason): "refused reason=\(reason)"
        case let .ready(_, attempt): "ready method=\(attempt.method) delivers=\(attempt.deliversPassword)"
        }
    }

    /// Every code that `Refused` can carry, for the tests.
    static let refusalCodes = [
        "sudo-off", "web-identity-not-confirmed", "web-only-for-a-person", "plain-text-typed-only",
        "opens-outside-leyline", "no-login", "no-such-access", "stopped", "emergency-never-automatic",
        "program-takes-no-password", "host-key-not-confirmed", "not-observed", "needs-person",
        "rdp-identity-not-confirmed",
    ]

    static func refusalText(_ code: String) -> String {
        switch code {
        case "sudo-off": LL("Passwords for sudo are off in this version. Nothing was sent.")
        case "web-identity-not-confirmed":
            LL("A password goes into a page only when the server’s certificate is trusted or you confirmed its key. Leyline does not fill logins over plain HTTP in this version. Nothing was sent.")
        case "web-only-for-a-person": LL("Only you can fill a web login. Nothing was sent.")
        case "rdp-identity-not-confirmed":
            LR("A password goes to an RDP server only after you confirmed its certificate key for this connection. Nothing was sent.")
        case "plain-text-typed-only":
            LL("Telnet is plain text, so Leyline never fills in a login for it: type the login at the device’s prompt.")
        case "opens-outside-leyline":
            LL("This access entry opens outside Leyline, which sends no login: the other application asks for it.")
        case "no-login": LL("This access entry has no login.")
        case "no-such-access": LL("The resource has no such access entry, or its file cannot be read. Nothing was sent.")
        case "stopped":
            LL("This access entry is stopped after a rejected login. Nothing tries it again by itself; choose a login to try again.")
        case "emergency-never-automatic":
            LL("This is emergency access, which is never used automatically. Choose its login yourself with Session › Log In As…")
        case "program-takes-no-password": LL("This program cannot take a password safely, so Leyline sends none.")
        case "host-key-not-confirmed":
            LL("A password goes only to a device whose host key you confirmed for this connection. Nothing was sent.")
        case "not-observed":
            LL("Leyline could not remember this workspace’s emergency access marks on this computer, so it chooses no login. Nothing was sent.")
        case "needs-person": LL("This step needs a person. Nothing was sent.")
        default: LLf("Leyline did not choose a login (%@). Nothing was sent.", code)
        }
    }

    /// Every code that `Picker` can carry, for the tests.
    static let pickerCodes = [
        "stopped", "nothing-to-use", "suggestion-unknown", "slot-not-mapped", "method-not-in-slot",
        "slot-has-no-method", "user-only", "no-user-name", "item-user-differs", "item-missing", "item-deleted",
        "item-ambiguous", "vault-not-mapped", "vault-unavailable", "choose-again", "method-off", "password-only",
        "key-not-in-agent",
        "person-asked", "already-filled",
    ]

    static func pickerText(_ code: String) -> String {
        switch code {
        case "stopped": LL("The server rejected the last login, and Leyline stopped there.")
        case "nothing-to-use": LL("No login is suggested for this access entry.")
        case "suggestion-unknown": LL("The suggested login cannot be read.")
        case "slot-not-mapped": LL("The workspace asks for your own login; none is set up here.")
        case "method-not-in-slot": LL("Your login for this slot lacks the needed method.")
        case "slot-has-no-method": LL("Your own login has no method set up.")
        case "user-only": LL("Only a user name is suggested; Leyline adds no key or password.")
        case "no-user-name": LL("The vault entry has no user name. Type the login by hand.")
        case "item-user-differs":
            LL("The vault entry is for another user name. Nothing was read.")
        case "item-missing": LL("The vault entry that the login names cannot be found.")
        case "item-deleted": LL("The vault entry that the login names is deleted.")
        case "item-ambiguous": LL("More than one vault entry has this id, so none is used.")
        case "vault-not-mapped": LL("The vault that the login names is not set up on this computer.")
        case "vault-unavailable": LL("The vault cannot be reached now.")
        case "choose-again": LL("This login was emergency access; choose it yourself once.")
        case "method-off": LL("The login method is not available in this version.")
        case "password-only":
            LL("This access entry takes only a password. Nothing was sent.")
        case "key-not-in-agent": LL("The key that the login names is not in your SSH agent.")
        case "person-asked": LL("Choose the login for this connection.")
        case "already-filled":
            LL("Leyline already filled a password on this connection. If the login form appeared again, the server may have rejected it, so Leyline does not fill it again by itself: choose a login.")
        default: LLf("Choose a login (%@).", code)
        }
    }

    static func vaultName(_ vault: String) -> String {
        if vault.hasPrefix("kdbx:") { return LLf("KeePassXC database “%@”", D(String(vault.dropFirst(5)))) }
        if vault.hasPrefix("vaultwarden:") { return LLf("Vaultwarden “%@”", D(String(vault.dropFirst(12)))) }
        return LL("Vaultwarden")
    }

    static func unlockText(_ failure: UnlockFailure) -> String {
        switch failure {
        case .NotMapped: LL("This vault is not set up on this computer.")
        case .NoBwProgram: LL("The bw program is not set.")
        case .WrongPassword: LL("The password or key file is wrong.")
        case .ProgramUnsafe: LL("Other users of this Mac can change the bw program or a folder on its path, so Leyline does not run it.")
        case .Unavailable: LL("The vault helper could not be started, or stopped answering.")
        case let .Refused(code): LLf("The vault refused (%@).", code)
        case .Cancelled: LL("The vaults were locked while unlocking. Nothing is unlocked.")
        case .NeedsTypedPassword: LL("Vaultwarden needs you to log in again, which takes the typed password. Nothing was sent.")
        case .MappingChanged: LL("The vault was set up in another place since its password was kept. Nothing was sent.")
        }
    }

    static func handText(_ failure: HandFailure) -> String {
        switch failure {
        case .UnknownToken: LL("This step is no longer valid. Connect again.")
        case .Locked: LL("The vault was locked before the password was read. Connect again to unlock it. Nothing was sent.")
        case .Missing: LL("The vault entry cannot be read now. Nothing was sent.")
        case .Stale: LL("The login or the workspace changed since it was chosen. Connect again. Nothing was sent.")
        case .Unavailable: LL("The password cannot be reached now. Nothing was sent.")
        case .Socket: LL("Leyline could not prepare the private channel for the password. Nothing was sent.")
        case .NotFilled: LL("The page changed before the password was filled in, so Leyline did not fill it. Check the page and try again.")
        case .AlreadyFilled: pickerText("already-filled")
        case .NotMatched: LR("The server did not present the key that this login was chosen for, so Leyline sent no password.")
        case .Pipe: LR("Leyline could not pass the password to the RDP session. Nothing was sent.")
        }
    }

    /// Untrusted text, with a warning when it was cut or holds characters
    /// that can hide or reorder text.
    static func shown(_ text: ShownText) -> String {
        var line = D(text.text)
        if text.cut { line += "…" }
        if text.suspicious { line += " " + LL("(contains hidden or direction-changing characters)") }
        return line
    }

    // MARK: Screens

    /// After emergency access worked: the reminder that rules may require
    /// changing the password (ADR 0004).
    static func remindEmergency(_ used: EmergencyUseInfo, resourceName: String, window: NSWindow?) async {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = LLf("You used emergency access to %@", resourceName)
        alert.informativeText = LLf("Account %@ at %@, port %@. Leyline recorded this use on this computer. Your rules may require changing the password after use.",
                                    shown(used.account), D(used.address), String(used.port))
        alert.addButton(withTitle: LL("OK"))
        _ = await Alerts.run(alert, in: window)
    }

    /// One screen and one click confirm the binding and the first use on
    /// this target (decided on 2026-12-02).
    static func confirmBinding(_ s: BindingSummary, resourceName: String, accessName: String, web: Bool = false,
                               window: NSWindow?) async -> Bool {
        let alert = bindingAlert(s, resourceName: resourceName, accessName: accessName, web: web)
        return Alerts.index(await Alerts.run(alert, in: window)) == 0
    }

    /// The binding screen. Its lines go in the accessory view, never
    /// hyphenated, since they hold ids and fingerprints (issue #4, F5).
    static func bindingAlert(_ s: BindingSummary, resourceName: String, accessName: String, web: Bool = false) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = LLf("Use this login for %@?", resourceName)
        if s.emergency { alert.alertStyle = .critical }
        alert.accessoryView = AlertFacts.view(bindingLines(s, accessName: accessName).map(AlertFacts.Line.text))
        alert.addButton(withTitle: web ? LL("Use and Fill") : LL("Use and Connect"))
        alert.addButton(withTitle: LL("Cancel"))
        return alert
    }

    /// What a login uses, in the person's language: the core gives the
    /// kind as a code and the rest as names and identifiers (#75).
    static func credentialText(_ s: BindingSummary) -> String {
        let value = D(s.credential)
        return switch s.credentialKind {
        case "key": LLf("key %@", value)
        case "certificate": LLf("certificate %@", value)
        case "ticket": LLf("Kerberos ticket %@", value)
        case "slot": LLf("slot %@", value)
        // A vault and its item: product names and identifiers.
        default: value
        }
    }

    /// The binding screen's text, one fact per line.
    static func bindingLines(_ s: BindingSummary, accessName: String) -> [String] {
        let method = s.method == "key" ? LL("Key from your SSH agent") : LL("Password")
        var lines = [
            LLf("Account: %@", shown(s.account)),
            LLf("Method: %@", method),
            LLf("Uses: %@", credentialText(s)),
        ]
        lines += whereLines(s, accessName: accessName)
        lines.append(LL("Leyline remembers this confirmation on this computer for exactly this use. Any change to it asks again."))
        if s.unverifiedTarget { lines.append(LL("The target’s identity cannot be confirmed.")) }
        if s.emergency { lines.insert(LL("Emergency access."), at: 0) }
        return lines
    }

    /// Where the login goes: the protocol, a web entry's address with its
    /// scheme, then the target. A slot's password goes to SSH, web and RDP
    /// entries alike (ADR 0028), so a person sees which one they confirm.
    static func whereLines(_ s: BindingSummary, accessName: String) -> [String] {
        var lines = [LLf("Protocol: %@", Format.accessProtocol(s.protocol))]
        if let origin = s.origin { lines.append(LLf("Web address: %@", D(origin))) }
        lines.append(targetLine(address: s.address, port: s.port, accessName: accessName))
        return lines
    }

    /// The target line: the port as plain digits, never grouped by the
    /// locale ("2222", not "2,222"), and the access entry by its title,
    /// not its id.
    static func targetLine(address: String, port: UInt16, accessName: String) -> String {
        LLf("Target: %@, port %@, access entry %@", D(address), String(port), accessName)
    }

    /// Emergency access: a person confirms every new connection, on a
    /// screen with the target, the account and the mark. Cancel is the
    /// default, so it takes a deliberate click (HIG, Alerts: avoid a
    /// default that confirms what people did not choose deliberately). On
    /// the first use the screen also shows the binding, which the same click
    /// confirms, so there is one screen instead of three (issue #5).
    static func confirmEmergency(target: String, port: UInt16, account: ShownText, accessName: String,
                                 binding: BindingSummary?, resourceName: String, window: NSWindow?) async -> Bool {
        let alert = emergencyAlert(target: target, port: port, account: account, accessName: accessName, binding: binding,
                                   resourceName: resourceName)
        return Alerts.index(await Alerts.run(alert, in: window)) == 0
    }

    /// The emergency screen, its lines in the accessory view like the
    /// binding screen's.
    static func emergencyAlert(target: String, port: UInt16, account: ShownText, accessName: String,
                               binding: BindingSummary?, resourceName: String) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = LLf("Use emergency access to %@?", resourceName)
        alert.accessoryView = AlertFacts.view(emergencyLines(target: target, port: port, account: account,
                                                             accessName: accessName, binding: binding).map(AlertFacts.Line.text))
        let use = alert.addButton(withTitle: LL("Use Emergency Access"))
        let cancel = alert.addButton(withTitle: LL("Cancel"))
        use.keyEquivalent = ""
        cancel.keyEquivalent = "\r"
        return alert
    }

    /// The emergency screen's text, one fact per line, so VoiceOver reads
    /// each one: what the access is first, then the facts in the binding
    /// screen's order (account, method, what it uses, target with its
    /// port), the method and what it uses only on the first use, when the
    /// same click also confirms the binding (issue #4).
    static func emergencyLines(target: String, port: UInt16, account: ShownText, accessName: String,
                               binding: BindingSummary?) -> [String] {
        var lines = [LL("This login is for emergencies. Leyline never uses it by itself, and asks for every new connection."),
                     LLf("Account: %@", shown(account))]
        if let b = binding {
            let method = b.method == "key" ? LL("Key from your SSH agent") : LL("Password")
            lines += [
                LLf("Method: %@", method),
                LLf("Uses: %@", credentialText(b)),
            ]
            lines += whereLines(b, accessName: accessName)
            if b.unverifiedTarget { lines.append(LL("The target’s identity cannot be confirmed.")) }
            lines.append(LL("Leyline remembers which login goes to this target on this computer."))
        } else {
            lines.append(targetLine(address: target, port: port, accessName: accessName))
        }
        lines.append(LL("Leyline records this use on this computer. Your rules may require changing the password after use."))
        return lines
    }

    /// A secure field in an alert, labelled for VoiceOver.
    private static func secureField(_ label: String, identifier: String) -> NSSecureTextField {
        let field = NSSecureTextField(string: "")
        field.placeholderString = label
        field.setAccessibilityLabel(label)
        field.setAccessibilityIdentifier(identifier)
        field.widthAnchor.constraint(greaterThanOrEqualToConstant: 280).isActive = true
        return field
    }

    /// Unlocks a vault with a password typed into a secure field, or, when
    /// quick unlock is ready for it, with Touch ID after the person clicks
    /// **Unlock with Touch ID** (ADR 0004, decided on 2026-12-03). The
    /// bytes go to the core at once, and the field and Leyline's copies are
    /// emptied (best effort).
    static func unlock(vault: String, logins: Logins, window: NSWindow?) async -> Bool {
        let key = await offMain { logins.quickUnlockKey(vault: vault) }
        let quick = QuickUnlockHub.shared
        var problem: String?
        while true {
            // Asked again each time: Touch ID may have become available or
            // not, and the 24 hours may have passed.
            let offer = quick.offer(key)
            let alert = NSAlert()
            alert.messageText = LLf("Unlock %@", vaultName(vault))
            var text = LL("Type the vault’s password. Leyline’s vault helper keeps the vault open until it locks; Leyline keeps nothing of the password.")
            if offer == .touchID {
                text = LL("Type the vault’s password, or use Touch ID. Leyline’s vault helper keeps the vault open until it locks.")
            }
            if let problem { text = problem + "\n\n" + text }
            alert.informativeText = text
            let field = secureField(LL("Vault password"), identifier: "logins.unlock.password")
            field.frame = NSRect(x: 0, y: 0, width: 300, height: 24)
            alert.accessoryView = field
            alert.window.initialFirstResponder = field
            alert.addButton(withTitle: LL("Unlock"))
            if offer == .touchID {
                // Only this click reads the kept password; Leyline never
                // shows the Touch ID prompt by itself.
                alert.addButton(withTitle: LL("Unlock with Touch ID"))
                    .setAccessibilityIdentifier("logins.unlock.touch-id")
            }
            alert.addButton(withTitle: LL("Cancel"))
            let index = Alerts.index(await Alerts.run(alert, in: window))
            if offer == .touchID, index == 1, let key {
                field.stringValue = ""
                let outcome = await quick.unlock(key, reason: QuickUnlockText.unlockReason(vault)) { password in
                    do {
                        try logins.quickUnlock(vault: vault, key: key, password: password)
                        return .success(())
                    } catch let error as UnlockFailure {
                        return .failure(error)
                    } catch {
                        return .failure(.Unavailable)
                    }
                }
                switch outcome {
                case .unlocked:
                    DebugBridge.log("logins unlocked quick")
                    return true
                case let .typePassword(reason):
                    DebugBridge.log("logins quick unlock ended reason=\(QuickUnlockText.code(reason))")
                    problem = QuickUnlockText.problem(reason)
                }
                continue
            }
            guard index == 0 else { return false }
            var password = LoginRules.bytes(field.stringValue)
            field.stringValue = ""
            let result = await unlockTyped(vault: vault, logins: logins, password: password)
            switch result {
            case .success:
                DebugBridge.log("logins unlocked")
                // A typed unlock in this run: quick unlock may keep the
                // password now, and its 24 hours start.
                await QuickUnlockFlow.afterTypedUnlock(key: key, vault: vault, password: password, window: window)
                password.resetBytes(in: 0..<password.count)
                return true
            case let .failure(failure):
                password.resetBytes(in: 0..<password.count)
                DebugBridge.log("logins unlock failed")
                problem = unlockText(failure)
            }
        }
    }

    /// Gives a typed vault password to the core, off the main thread. A
    /// function of its own, so its copies are gone when it returns and the
    /// caller can clear its own (best effort).
    private static func unlockTyped(vault: String, logins: Logins, password: Data) async -> Result<Void, UnlockFailure> {
        await offMain {
            do {
                if vault.hasPrefix("kdbx:") {
                    try logins.unlockKdbx(alias: String(vault.dropFirst(5)), password: password)
                } else {
                    try logins.unlockVaultwarden(password: password)
                }
                return .success(())
            } catch let error as UnlockFailure {
                return .failure(error)
            } catch {
                return .failure(.Unavailable)
            }
        }
    }

    /// The person types the password for this connection only. It is never
    /// saved, and goes to OpenSSH only through the askpass helper.
    static func typePassword(user: String, resourceName: String, web: Bool = false, window: NSWindow?) async -> Data? {
        let alert = NSAlert()
        alert.messageText = LLf("Password for %@ on %@", D(user), resourceName)
        alert.informativeText = LL("For this connection only. Leyline does not save it, and clears it when you disconnect or Leyline locks.")
        let field = secureField(LL("Password"), identifier: "logins.type.password")
        field.frame = NSRect(x: 0, y: 0, width: 300, height: 24)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: web ? LL("Fill") : LL("Connect"))
        alert.addButton(withTitle: LL("Cancel"))
        guard Alerts.index(await Alerts.run(alert, in: window)) == 0 else { return nil }
        let bytes = LoginRules.bytes(field.stringValue)
        field.stringValue = ""
        return bytes
    }

    /// Labels and their controls in a grid as large as it needs: as wide
    /// as its labels need in every language (a fixed width
    /// that suited EN clipped the PL "Nazwa użytkownika:").
    static func labelledGrid(_ rows: [(String?, NSView)]) -> NSGridView {
        let grid = NSGridView(views: rows.map { label, control in
            [label.map { NSTextField(labelWithString: $0) } ?? NSGridCell.emptyContentView, control]
        })
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.layoutSubtreeIfNeeded()
        grid.frame = NSRect(origin: .zero, size: grid.fittingSize)
        return grid
    }

    /// One row of the picker's popup.
    enum PickerRow {
        case entry(PickerEntry, emergency: Bool)
        case key(SSHPublicKey)
        /// The password typed in the picker's Password field, the one way
        /// to type a password (decided on 2026-12-14, issue #89).
        case typedHere
        case unlock(String)
    }

    /// The one line above the picker's fields: why it opened (HIG, Alerts:
    /// informative text as short as possible). "person-asked" says nothing
    /// the title does not, except that emergency access is listed apart
    /// when the picker lists some (issue #89). The other facts go beside
    /// the control they are about, not into a block of text here.
    static func pickerLine(reason: String, emergencyListed: Bool) -> String {
        switch reason {
        case "person-asked": emergencyListed ? LL("Emergency access is listed apart.") : ""
        // The tab says more: there the server may have rejected it.
        case "already-filled": LL("Leyline already filled a password here; it will not do it again.")
        default: pickerText(reason)
        }
    }

    /// Where keys come from, under the pop-up, for SSH when the agent offers
    /// none (issue #94). Not where the access entry takes only a password.
    static func keysNote(reason: String, ssh: Bool, agentKeys: [SSHPublicKey], agent: AgentState) -> String? {
        guard ssh, agentKeys.isEmpty, reason != "password-only" else { return nil }
        return agentText(agent)
    }

    /// Why a typed user name cannot be used, as the field's hint and as the
    /// alert's text.
    static func userNameHint(web: Bool, rdp: Bool) -> String {
        rdp ? LR("Type a user name without control characters, not starting with a hyphen.")
            : web ? LL("Type a user name without control characters.") : LS("Type a user name without spaces, control characters or the characters % ' \" ` $ ; & | < > ( ) { } * ? ! ~ [ ] #, and not starting with a hyphen.")
    }

    /// The SSH agent that the app was started with (`SSHLocal.agentSocket`).
    enum AgentState: Equatable {
        case none
        case unusable
        case available

        @MainActor static var current: AgentState {
            guard let socket = SSHLocal.agentSocket else { return .none }
            return SSHCommand.agentSocketIsUsable(socket) ? .available : .unusable
        }
    }

    /// Why no key is offered, and how to add one. Leyline runs OpenSSH with
    /// `-F /dev/null`, so `~/.ssh/config` (an `IdentityFile`, or an
    /// `IdentityAgent` such as a password manager's) is never read.
    static func agentText(_ agent: AgentState) -> String {
        switch agent {
        case .none:
            LL("No key is offered: Leyline was started without an SSH agent (SSH_AUTH_SOCK).")
        case .unusable:
            LL("No key is offered: the path of the SSH agent’s socket contains a space, a quote, % or ~, which Leyline cannot pass to OpenSSH safely.")
        case .available:
            LL("No keys: the SSH agent is empty, and Leyline does not read ~/.ssh/config. Run ssh-add with your key file in Terminal, then connect again.")
        }
    }

    /// Why Remember is offered or not for the chosen row. The checkbox is
    /// hidden where it cannot be used; this line keeps the reason on screen
    /// (issue #89).
    static func rememberNote(_ row: PickerRow?) -> String {
        switch row {
        case .entry(_, false)?: LL("Leyline then chooses this vault entry first for this access entry, on this computer.")
        case .entry(_, true)?: LL("Emergency access is never remembered.")
        case .typedHere?: LL("A typed password is used for this connection only and never saved.")
        case .key?, .unlock?, nil: LL("Only a vault entry can be remembered.")
        }
    }

    /// What the picker's sheet is made of.
    struct PickerSheet {
        let alert: NSAlert
        let model: PickerModel
        /// `nil` with no unlocked vault: there is nothing to search.
        let search: NSSearchField?
    }

    /// The picker's sheet, with no rows yet (`PickerModel.fill`).
    static func pickerSheet(reason: String, prefill: String?, slot: String?, resourceName: String, accessName: String,
                            web: Bool, rdp: Bool, emergencyListed: Bool, searchable: Bool, agent: AgentState,
                            agentKeys: [SSHPublicKey]) -> PickerSheet {
        let ssh = !web && !rdp
        let alert = NSAlert()
        // No ellipsis: the title names what the sheet is for (issue #89;
        // HIG, Alerts: a title that describes the situation).
        alert.messageText = LLf("Choose a login for %@", resourceName)
        alert.informativeText = pickerLine(reason: reason, emergencyListed: emergencyListed)

        let search = NSSearchField()
        search.placeholderString = LL("Search unlocked vaults")
        search.setAccessibilityLabel(LL("Search unlocked vaults"))
        search.setAccessibilityIdentifier("logins.picker.search")
        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        popup.setAccessibilityLabel(LL("Login"))
        popup.setAccessibilityIdentifier("logins.picker.choice")
        let user = NSTextField(string: prefill.map(D) ?? "")
        user.placeholderString = LL("User name")
        user.setAccessibilityLabel(LL("User name"))
        user.setAccessibilityIdentifier("logins.picker.user")
        let password = secureField(LL("Password"), identifier: "logins.picker.password")
        let remember = NSButton(checkboxWithTitle: LL("Remember for this access entry"), target: nil, action: nil)
        remember.setAccessibilityIdentifier("logins.picker.remember")
        func note(_ text: String, _ identifier: String) -> NSTextField {
            let label = NSTextField(wrappingLabelWithString: text)
            label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            label.textColor = .secondaryLabelColor
            label.preferredMaxLayoutWidth = 320
            label.setAccessibilityIdentifier(identifier)
            return label
        }
        let keys = keysNote(reason: reason, ssh: ssh, agentKeys: agentKeys, agent: agent).map { note($0, "logins.picker.keys") }
        // A web page takes any user name without control characters; OpenSSH
        // has its own rules. An RDP user name goes to the helper as one
        // argument, also as DOMAIN\user or user@domain.
        let valid: (String) -> Bool = if rdp {
            { RDPAddressRule.userIsValid($0) }
        } else if web {
            { !$0.isEmpty && !$0.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) } }
        } else {
            { sshUserIsValid(user: $0) }
        }
        let hint = note(userNameHint(web: web, rdp: rdp), "logins.picker.user-hint")
        let rememberNote = note("", "logins.picker.remember-note")
        let once = note(LLf("%@: Leyline tries the chosen login only once.", accessName), "logins.picker.once")
        for view in [search, popup, user, rememberNote, hint, once] + [keys].compactMap({ $0 }) as [NSView] {
            view.widthAnchor.constraint(greaterThanOrEqualToConstant: 320).isActive = true
        }

        let model = PickerModel(popup: popup, user: user, password: password, remember: remember,
                                rememberNote: rememberNote, userHint: hint)
        model.valid = valid

        // The search goes over unlocked vaults only: with none unlocked it
        // has nothing to find, and is left out. Without a label: its
        // placeholder says what it searches (issue #89; HIG, Search fields).
        var rows: [(String?, NSView)] = searchable ? [(nil, search)] : []
        rows.append((LL("Log in with:"), popup))
        if let keys { rows.append((nil, keys)) }
        rows += [
            (LL("User name:"), user),
            (nil, hint),
            (LL("Password:"), password),
            (nil, remember),
            (nil, rememberNote),
            (nil, once),
        ]
        let grid = labelledGrid(rows)
        model.grid = grid
        alert.accessoryView = grid
        model.connect = alert.addButton(withTitle: web ? LL("Fill") : LL("Connect"))
        alert.addButton(withTitle: LL("Cancel"))
        // The third button, if any: trying the same login again after a
        // stop, or setting up the personal login that is not set up here.
        if reason == "stopped" { alert.addButton(withTitle: LL("Try the Same Login Again")) }
        if let slot, reason == "slot-not-mapped" { alert.addButton(withTitle: LLf("Set Up Your Login for “%@”…", D(slot))) }
        model.alert = alert
        return PickerSheet(alert: alert, model: model, search: searchable ? search : nil)
    }

    /// The picker (glossary: Log In As…): the unlocked vaults' entries, with
    /// emergency access on this resource apart, the agent's keys, and
    /// manual entry. Its search asks the core, off the main thread; locked
    /// vaults are offered for unlocking.
    static func picker(reason: String, prefill: String?, slot: String? = nil, logins: Logins, agentKeys: [SSHPublicKey],
                       resourceFile: String, resourceName: String, accessName: String, web: Bool = false,
                       rdp: Bool = false, window: NSWindow?) async -> PickerChoice {
        let statuses = await offMain { logins.vaultStatuses() }
        let results = await offMain { logins.pickerSearch(resourceFile: resourceFile, query: "", limit: 50) }
        let ssh = !web && !rdp
        let sheet = pickerSheet(reason: reason, prefill: prefill, slot: slot, resourceName: resourceName,
                                accessName: accessName, web: web, rdp: rdp, emergencyListed: !results.emergency.isEmpty,
                                searchable: statuses.contains(where: \.unlocked), agent: ssh ? .current : .available,
                                agentKeys: agentKeys)
        let (alert, model) = (sheet.alert, sheet.model)
        model.fill(results: results, keys: agentKeys,
                   locked: statuses.filter { !$0.unlocked }.map(\.vault))
        sheet.search?.target = model
        sheet.search?.action = #selector(PickerModel.searchChanged(_:))
        model.search = { query in
            let found = await offMain { logins.pickerSearch(resourceFile: resourceFile, query: query, limit: 50) }
            model.fill(results: found, keys: agentKeys, locked: statuses.filter { !$0.unlocked }.map(\.vault))
        }
        // A pop-up button takes focus only with keyboard navigation on, so
        // focus goes to the first field that needs typing (issue #89).
        alert.window.initialFirstResponder = model.firstField(search: sheet.search)
        SSHDebugHooks.picker = model
        defer { SSHDebugHooks.picker = nil }

        while true {
            let index = Alerts.index(await Alerts.run(alert, in: window))
            if index == 2 {
                if let slot, reason == "slot-not-mapped" { return .setUpSlot(slot) }
                return .trySameAgain
            }
            guard index == 0 else { return .cancel }
            let name = model.user.stringValue
            switch model.selected {
            case let .entry(entry, emergency)?:
                return .vaultEntry(entry, remember: model.remember.state == .on && !emergency)
            case let .unlock(vault)?:
                return .unlock(vault: vault)
            case let .key(key)? where model.valid(name):
                return .key(fingerprint: key.fingerprint, user: name)
            case .typedHere? where model.valid(name):
                let bytes = LoginRules.bytes(model.password.stringValue)
                model.password.stringValue = ""
                return .typedHere(user: name, password: bytes)
            case nil:
                // Not a choice; never a silent cancel. The picker stays.
                continue
            default:
                // Connect is dimmed until the name can be used; this stays
                // for a press that gets through anyway.
                let problem = NSAlert()
                problem.messageText = LS("This user name cannot be used")
                problem.informativeText = userNameHint(web: web, rdp: rdp)
                problem.addButton(withTitle: LS("OK"))
                _ = await Alerts.run(problem, in: window)
            }
        }
    }
}

/// The picker's popup and the fields that depend on its choice.
@MainActor
final class PickerModel: NSObject, NSTextFieldDelegate {
    let popup: NSPopUpButton
    let user: NSTextField
    let password: NSSecureTextField
    let remember: NSButton
    /// Says why Remember is on or off.
    let rememberNote: NSTextField
    /// Says why the typed user name cannot be used.
    let userHint: NSTextField
    /// Whether a typed user name can be used for this kind of tab.
    var valid: (String) -> Bool = { _ in true }
    /// The sheet's Connect or Fill.
    weak var connect: NSButton? { didSet { update() } }
    /// The sheet and its grid, laid out again when a row shows or hides.
    weak var alert: NSAlert?
    weak var grid: NSGridView?
    private(set) var rows: [SSHLoginFlow.PickerRow?] = []
    var search: ((String) async -> Void)?
    private var pending: Task<Void, Never>?

    init(popup: NSPopUpButton, user: NSTextField, password: NSSecureTextField, remember: NSButton,
         rememberNote: NSTextField = NSTextField(labelWithString: ""),
         userHint: NSTextField = NSTextField(labelWithString: "")) {
        self.popup = popup
        self.user = user
        self.password = password
        self.remember = remember
        self.rememberNote = rememberNote
        self.userHint = userHint
        super.init()
        popup.target = self
        popup.action = #selector(choiceChanged(_:))
        user.delegate = self
    }

    func controlTextDidChange(_ obj: Notification) { update() }

    /// Whether the chosen row can be used as the fields are now.
    var canConnect: Bool {
        switch selected {
        case .entry?, .unlock?: true
        case .key?, .typedHere?: valid(user.stringValue)
        case nil: false
        }
    }

    /// Shows only what can be used with the chosen row: Connect dimmed
    /// until the user name can be used (HIG, Entering data), Remember only
    /// for a vault entry, and why a typed name is refused.
    func update() {
        connect?.isEnabled = canConnect
        let typing: Bool = switch selected {
        case .key?, .typedHere?: true
        default: false
        }
        var changed = show(userHint, typing && !user.stringValue.isEmpty && !valid(user.stringValue))
        changed = show(remember, remember.isEnabled) || changed
        guard changed, let grid else { return }
        grid.layoutSubtreeIfNeeded()
        grid.setFrameSize(grid.fittingSize)
        alert?.layout()
    }

    /// Shows or hides a view and its grid row; whether that changed.
    private func show(_ view: NSView, _ shown: Bool) -> Bool {
        let row = grid?.cell(for: view)?.row
        let was = !(row?.isHidden ?? view.isHidden)
        view.isHidden = !shown
        row?.isHidden = !shown
        return was != shown
    }

    var selected: SSHLoginFlow.PickerRow? {
        let i = popup.indexOfSelectedItem
        return rows.indices.contains(i) ? rows[i] : nil
    }

    func fill(results: PickerResults, keys: [SSHPublicKey], locked: [String]) {
        let menu = NSMenu()
        rows = []
        // A section header is enabled by default, and with
        // `autoenablesItems` off it stays so: VoiceOver could choose it.
        // Disabled, it is read as a heading and cannot be chosen (HIG,
        // Pop-up buttons; Menus: group related items).
        func header(_ title: String) {
            let item = NSMenuItem.sectionHeader(title: title)
            item.isEnabled = false
            menu.addItem(item)
            rows.append(nil)
        }
        func add(_ title: String, _ row: SSHLoginFlow.PickerRow, enabled: Bool = true) {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.isEnabled = enabled
            menu.addItem(item)
            rows.append(row)
        }
        func entryTitle(_ e: PickerEntry) -> String {
            let who = e.user.map { SSHLoginFlow.shown($0) } ?? LL("no user name")
            var title = LLf("%@ — %@ (%@)", SSHLoginFlow.shown(e.title), who, SSHLoginFlow.vaultName(e.vault))
            if e.deleted { title += " — " + LL("deleted") }
            return title
        }
        if !results.entries.isEmpty {
            header(LL("Vault entries"))
            for e in results.entries { add(entryTitle(e), .entry(e, emergency: false), enabled: !e.deleted) }
        }
        if !results.emergency.isEmpty {
            header(LL("Emergency access"))
            for e in results.emergency { add(entryTitle(e), .entry(e, emergency: true), enabled: !e.deleted) }
        }
        if !locked.isEmpty {
            header(LL("Locked vaults"))
            for v in locked { add(LLf("Unlock %@…", SSHLoginFlow.vaultName(v)), .unlock(v)) }
        }
        if !keys.isEmpty {
            header(LL("Keys in your SSH agent"))
            for k in keys { add(SSHLoginForm.title(.agentKey(k)), .key(k)) }
        }
        // One way to type a password, after a separator and without a
        // header, which read like a third choice (issue #89).
        if !rows.isEmpty {
            let line = NSMenuItem.separator()
            line.isEnabled = false
            menu.addItem(line)
            rows.append(nil)
        }
        add(LL("Type a password"), .typedHere)
        menu.autoenablesItems = false
        popup.menu = menu
        if let first = usableRow(near: 0) { popup.selectItem(at: first) }
        choiceChanged(nil)
    }

    /// The first usable row at or after `index`, else before it.
    func usableRow(near index: Int) -> Int? {
        let usable = { (i: Int) in self.rows[i] != nil && self.popup.menu?.item(at: i)?.isEnabled == true }
        return rows.indices.first { $0 >= index && usable($0) } ?? rows.indices.last { $0 < index && usable($0) }
    }

    @objc func choiceChanged(_ sender: Any?) {
        // A header or a disabled row is never the choice: the next usable
        // row is, so Connect always has one.
        if selected == nil || popup.selectedItem?.isEnabled == false,
           let usable = usableRow(near: max(popup.indexOfSelectedItem, 0)) {
            popup.selectItem(at: usable)
        }
        let row = selected
        // A vault entry is used with its own user name only (decided on
        // 2026-12-02); manual entry is for another name.
        if case let .entry(e, _)? = row {
            user.stringValue = e.user.map { D($0.text) } ?? ""
            user.isEnabled = false
        } else {
            user.isEnabled = true
        }
        var typedHere = false
        if case .typedHere? = row { typedHere = true }
        password.isEnabled = typedHere
        if !typedHere { password.stringValue = "" }
        var canRemember = false
        if case .entry(_, false)? = row { canRemember = true }
        remember.isEnabled = canRemember
        if !canRemember { remember.state = .off }
        let note = SSHLoginFlow.rememberNote(row)
        let grew = rememberNote.stringValue != note
        rememberNote.stringValue = note
        update()
        // A note of another length changes the sheet's height too.
        if grew, let grid {
            grid.layoutSubtreeIfNeeded()
            grid.setFrameSize(grid.fittingSize)
            alert?.layout()
        }
    }

    /// The field that gets focus when the picker opens: the search when
    /// there is something to search, else the user name if it is empty,
    /// else the password for a typed password.
    func firstField(search: NSSearchField?) -> NSView {
        if let search { return search }
        if user.isEnabled, user.stringValue.isEmpty { return user }
        if case .typedHere? = selected { return password }
        return popup
    }

    @objc func searchChanged(_ sender: NSSearchField) {
        let query = sender.stringValue
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            await self?.search?(query)
        }
    }
}

extension SSHLoginFlow.PickerRow: Equatable {
    static func == (a: Self, b: Self) -> Bool {
        switch (a, b) {
        case let (.entry(x, ex), .entry(y, ey)): x == y && ex == ey
        case let (.key(x), .key(y)): x == y
        case (.typedHere, .typedHere): true
        case let (.unlock(x), .unlock(y)): x == y
        default: false
        }
    }
}
