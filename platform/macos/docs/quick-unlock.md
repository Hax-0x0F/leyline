# macOS: quick unlock

Part of [Leyline for macOS](../README.md).

Quick unlock ([glossary](../../../docs/glossary/data.md#quick-unlock)) unlocks
a vault with Touch ID, as
[ADR 0004](../../../docs/adr/0004-secrets.md#decided-on-2026-12-03-quick-unlock-on-macos)
decided it on 2026-12-03. The vault's own password, as the person typed it,
waits in a Keychain item behind Touch ID while the app runs. A click on
**Unlock with Touch ID** reads it and hands it to the core as a typed password
goes, through `quick_unlock`
([FFI: Logins](../../../core/crates/leyline-ffi/README.md#logins)). The core
still holds no vault password after unlocking.

## What it needs

- **A Mac with Touch ID.** Without it, Settings show nothing about quick
  unlock and the unlock screen has only the password field.
- **A build signed with a provisioning profile.** Apple's TN3137 says an item
  protected with biometrics needs the data protection keychain, whose access
  groups come from entitlements that "must be authorized by a provisioning
  profile". [Signing](signing.md#quick-unlock-and-the-provisioning-profile)
  says how to give `run.sh` one. The app checks its own
  `com.apple.application-identifier` entitlement (`BuildSigning`). Ad hoc
  builds, CI and an identity without a profile have none: Settings say that
  this build cannot keep vault passwords behind Touch ID, and unlocking takes
  the password as before.

## How each rule is kept

The rules are in LeylineKit's `QuickUnlock`, and the app gives it the Keychain
store and Touch ID (`QuickUnlockKeychain.swift`).

| Rule (ADR 0004) | Where |
|---|---|
| The vault's own password, never a derived key or the `bw` session key | The shell keeps the bytes of the typed unlock that worked; the core never returns a password |
| One item per vault, named by its local mapping, never by an alias | The core's `quick_unlock_key`: a digest of the KDBX file and key file, or the `bw` server and account. `quick_unlock` refuses another item's name (`MappingChanged`) before any helper starts |
| Data protection keychain, `WhenPasscodeSetThisDeviceOnly`, not synchronised, `.biometryCurrentSet` only | `QuickUnlockKeychain.write`; no passcode, user presence or companion flag, an empty fallback title and a reuse time of 0 |
| Only after a person's click on **Unlock with Touch ID** | The unlock screen is the only caller of `QuickUnlock.unlock`, from that button. Offering, typed unlocks and Settings never read an item. Reconnects, background reads, connectors and Claude have no path to it |
| Written only after a typed unlock in the same run, never written over | `typedUnlock`. An item that exists is kept, so a typed password never binds fingers enrolled since |
| Deleted at start and when the app quits | `QuickUnlockHub.shared.start()` and `quit()` in `AppDelegate`; also on logout |
| 24 hours after the last typed unlock, fixed | `QuickUnlock.limit`, on `CLOCK_MONOTONIC`, which counts sleep; a quick unlock does not extend it |
| A rejected stored password: one attempt, then the item goes | `WrongPassword` deletes the item; it is never tried again |
| Changed fingers | The item is gone (`errSecItemNotFound`): Leyline deletes it, says why, turns quick unlock off for the vault and asks for the password, then offers to turn it on again with Touch ID |
| Fingers changed between runs (decided on 2026-12-04) | Turning it on records `LAContext.domainState.biometry.stateHash` in a Keychain record of its own (`Leyline quick unlock enrolment`), which the deletion at start leaves. Before a later run writes the item, `typedUnlock` compares it: if it differs or is missing, no item is written, quick unlock is turned off, and the same offer as after a change within a run says why. Apple: `stateHash` "will change" when fingers are added or removed (read on 2026-12-04, macOS 15 and later) |
| Touch ID not available now | The password field only; the item stays |
| KDBX with a hardware key gets none | No such vault can be unlocked: keepass-rs is built without challenge-response, and a mapping has no field for a key |
| `bw login` always needs typing | `quick_unlock` never logs in: a logged-out `bw` gets nothing and the person types (`NeedsTypedPassword`) |
| Off by default, per vault, local | `LeylineQuickUnlockVaults` in the app's preferences holds the item keys of vaults that have it on. Turning it off, remapping or removing a vault deletes the item |
| On: the threats, then Touch ID | `QuickUnlockFlow.confirmTurnOn`, with Cancel as the default, then a Touch ID check. The item is written at the vault's next typed unlock |

Locks follow ADR 0004's table: the idle time, **Lock**, screen lock and sleep
keep the items within their 24 hours. Logout, quitting and a crash delete them.

## Screens

- **The unlock screen** keeps its secure field. When the vault has an item
  that can be used now, it adds **Unlock with Touch ID** between **Unlock**
  and **Cancel** (HIG, *Managing accounts*: "Always identify the authentication
  method"). **Unlock** stays the default, so Return after typing uses the
  typed password. A failed quick unlock returns to the field with the reason.
- **Turning it on** in Settings, and the offer after fingers changed, list
  what it adds (ADR 0004, *Threats*), with **Cancel** or **Not Now** as the
  default.
- **Settings › Vaults** has a group **Quick unlock** with a switch for each
  vault that a quick unlock can open, titled by the vault (HIG, *Toggles*:
  "Use the switch style only in a list row"). The HIG advises against an
  app's own biometric opt-in. ADR 0004 says why this one is needed.

HIG source: the local copy, release 2026-09-27 (Apple's pages of 2026-09-12):
`managing-accounts.md` and `toggles.md`.

## Tests

`Tests/LeylineKitTests/QuickUnlockTests.swift` checks every rule above with a
store in memory and fake Touch ID. `KeychainGuardTests` checks that creating
the Keychain store or Touch ID in a test run stops it, and that quick unlock
in tests has neither. Debug launches with `--logins-state`, which every UI
loop uses, get no items and no Touch ID. The core's side is in
`leyline-core`'s `tests/vault_helpers.rs` and `leyline-ffi`'s `tests/logins.rs`.

## Not tested yet

Nothing here has run with a GUI, a provisioning profile or Touch ID: no agent
session has them. No UI loop can press a finger. Check by hand:

1. Build with a profile ([Signing](signing.md#quick-unlock-and-the-provisioning-profile)). Settings › Vaults shows **Quick unlock** with a switch per mapped vault. An ad hoc build shows the note instead.
2. Turn it on for a KDBX vault: the threats appear, Cancel is the default, then a Touch ID prompt. Cancel the prompt: the switch stays off.
3. Lock the vault, then connect: the unlock screen has no Touch ID button until a password was typed in this run. Type it, lock, connect again: the button is there.
4. Press **Unlock with Touch ID**: one system prompt, without a password button, then the vault is unlocked. Cancel it instead: the field comes back and the item stays.
5. Check that `SecItemAdd` gives no `errSecMissingEntitlement` with the profile, and that the prompt never offers the login password.
6. Quit and start again: the first unlock takes the password. Crash the app (`kill -9`) and start: the same.
7. Add or remove a finger in System Settings, then press the button: Leyline says the fingers changed, the switch is off, and after typing it offers to turn it on again. Check which `OSStatus` macOS gives. Leyline expects `errSecItemNotFound`. Another code keeps the item and asks for the password each time, which is safe but not the decided path.
8. Turn it on, quit, add a finger, start: after the typed unlock Leyline says the fingers changed since quick unlock was turned on, keeps no item and offers to turn it on again. Check that `stateHash` is the same in two runs with no change, so the check does not fire every run.
9. Change the KDBX password in KeePassXC, then quick unlock: one failure, the item goes, the field asks for the new password.
10. Remap the vault in Settings: the switch is off.
11. A Vaultwarden account after `bw logout` in Leyline's `bw` folder: quick unlock sends nothing and asks for the password.
12. Close the lid with an external display and no Touch ID keyboard: no button, and after opening the lid the button is back. Check whether Settings still show the group while the lid is closed.
13. Wait 24 hours (or move the clock in a Debug build): the password is required.
14. Screen lock and sleep keep the items. Log out and log in: the password.
15. VoiceOver, keyboard only, Polish text, light and dark appearance, Increase Contrast, for the unlock screen, the threats alert and the Settings group.
