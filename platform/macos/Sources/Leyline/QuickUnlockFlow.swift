import AppKit
import LeylineFFI
import LeylineKit

/// The words of quick unlock (glossary: Quick unlock, PL Szybkie
/// odblokowanie), in `Logins.xcstrings`.
@MainActor
enum QuickUnlockText {
    /// A short code for the Debug log; never a value.
    static func code(_ reason: QuickUnlock.Reason) -> String {
        switch reason {
        case .cancelled: "cancelled"
        case .failed: "failed"
        case .invalidated: "invalidated"
        case .rejected: "rejected"
        case .needsLogin: "needs-login"
        case .mappingChanged: "mapping-changed"
        case .core: "core"
        case .notOffered: "not-offered"
        }
    }

    /// What the unlock screen says after a quick unlock that did not
    /// unlock; nothing after the person cancelled the prompt.
    static func problem(_ reason: QuickUnlock.Reason) -> String? {
        switch reason {
        case .cancelled: nil
        case let .failed(text): LLf("Touch ID did not unlock the vault (%@). Type the password.", text)
        case .invalidated: LL("The kept password can no longer be read: the fingers enrolled on this Mac changed, or it was removed outside Leyline. Leyline deleted it and turned quick unlock off for this vault. Type the password; Leyline then offers to turn it on again.")
        case .rejected: LL("The vault rejected the kept password, so Leyline deleted it and will not try it again. Type the password.")
        case .needsLogin: SSHLoginFlow.unlockText(.NeedsTypedPassword)
        case .mappingChanged: SSHLoginFlow.unlockText(.MappingChanged)
        case let .core(failure): SSHLoginFlow.unlockText(failure)
        case .notOffered: LL("Quick unlock cannot be used now. Type the password.")
        }
    }

    /// What turning it on adds (ADR 0004, *Threats*), shown before the
    /// person confirms with Touch ID.
    static var threats: [String] {
        [
            LL("Leyline keeps the vault’s password in this Mac’s keychain, behind Touch ID, while Leyline runs. You still type it after each start of Leyline and 24 hours after you last typed it."),
            LL("Anyone whose finger is enrolled on this Mac can unlock the vault during your session, or at a locked Mac that unlocks with Touch ID. That includes another person on a shared Mac, and you under pressure."),
            LL("Malware running as you can ask for the password. macOS shows a Touch ID prompt each time, but it can look like Leyline’s."),
            LL("The keychain and Touch ID protect the password, not Leyline. If the fingers on this Mac change, Leyline deletes it and turns quick unlock off."),
        ]
    }

    /// The reason the system's Touch ID prompt shows after the app's name.
    static func unlockReason(_ vault: String) -> String { LLf("unlock %@", SSHLoginFlow.vaultName(vault)) }
    static func turnOnReason(_ vault: String) -> String { LLf("turn on quick unlock for %@", SSHLoginFlow.vaultName(vault)) }
}

/// The screens of quick unlock around the unlock screen and the settings.
@MainActor
enum QuickUnlockFlow {
    /// After a typed unlock worked: quick unlock keeps the password if it is
    /// on, or offers to turn it on again after fingers changed.
    static func afterTypedUnlock(key: String?, vault: String, password: Data, window: NSWindow?) async {
        let quick = QuickUnlockHub.shared
        let after = await quick.typedUnlock(key, password: password)
        switch after {
        case .nothing, .stored:
            return
        case let .notStored(text):
            await notStored(text, window: window)
        case .offerToTurnOnAgain, .fingersChangedSinceTurnedOn:
            guard let key else { return }
            // Fingers changed since it was turned on, in an earlier run:
            // nothing was kept, and it is off now (decided on 2026-12-04).
            let why: String? = after == .fingersChangedSinceTurnedOn
                ? LL("The fingers enrolled on this Mac changed since you turned quick unlock on for this vault, so Leyline did not keep the password and turned quick unlock off.")
                : nil
            guard await confirmTurnOn(vault: vault, again: true, why: why, window: window) else {
                quick.declineTurnOnAgain(key)
                DebugBridge.log("quick unlock not turned on again")
                return
            }
            let after = await quick.turnOnAgain(key, password: password, reason: QuickUnlockText.turnOnReason(vault))
            DebugBridge.log("quick unlock turned on again stored=\(after == .stored)")
            if case let .notStored(text) = after { await notStored(text, window: window) }
        }
    }

    /// What turning quick unlock on adds, then the choice. Cancel is the
    /// default, so it takes a deliberate click; Touch ID follows.
    static func confirmTurnOn(vault: String, again: Bool, why: String? = nil, window: NSWindow?) async -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        let name = SSHLoginFlow.vaultName(vault)
        alert.messageText = again ? LLf("Turn quick unlock on again for %@?", name) : LLf("Turn on quick unlock for %@?", name)
        let last = again ? LL("The fingers enrolled on this Mac now will unlock it.")
            : LL("Leyline keeps the password the next time you type it.")
        alert.informativeText = ([why].compactMap { $0 } + QuickUnlockText.threats + [last]).joined(separator: "\n\n")
        let turnOn = alert.addButton(withTitle: LL("Turn On with Touch ID"))
        let cancel = alert.addButton(withTitle: again ? LL("Not Now") : LL("Cancel"))
        turnOn.keyEquivalent = ""
        cancel.keyEquivalent = "\r"
        turnOn.setAccessibilityIdentifier("quick-unlock.turn-on")
        return Alerts.index(await Alerts.run(alert, in: window)) == 0
    }

    private static func notStored(_ text: String, window: NSWindow?) async {
        DebugBridge.log("quick unlock not stored")
        let alert = NSAlert()
        alert.messageText = LL("Quick unlock")
        alert.informativeText = LLf("Leyline could not keep the password for quick unlock (%@). The vault is unlocked; Leyline tries again the next time you type the password.", text)
        alert.addButton(withTitle: LL("OK"))
        _ = await Alerts.run(alert, in: window)
    }
}
