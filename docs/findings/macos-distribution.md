# macOS distribution

What macOS needs to protect a Keychain item with Touch ID, and what it does
with an app that is not notarized. [ADR 0007](../adr/0007-platforms-and-packaging.md#decided-on-2026-12-04-macos-distribution-before-developer-id)
says how Leyline ships because of this (decided on 2026-12-04).

## Biometry-protected items need a provisioning profile

A Keychain item protected with Touch ID must live in the data protection
keychain. That keychain takes its access groups from the program's code
signing entitlements, and "these entitlements must be authorized by a
provisioning profile". The program needs an app-like bundle to embed the
profile in. Apple lists "protecting an item with biometrics (Touch ID and
Face ID)" among the features that require the data protection keychain.

A signing identity alone is not enough, whatever kind it is. Without a
profile the app cannot claim `com.apple.application-identifier`, so
`SecItemAdd` into the data protection keychain fails.

- Evidence: Apple's [TN3137](https://developer.apple.com/documentation/technotes/tn3137-on-mac-keychains), "On Mac keychain APIs and implementations", fetched on 2026-12-04 from its documentation data. Written for macOS 15 and later and read on macOS 27.2.1. The build side is `platform/macos/scripts/signing.sh`, and the app's own check is `BuildSigning` in `platform/macos/Sources/Leyline/QuickUnlockKeychain.swift:194`.
- Confidence: confirmed (2026-12-04) for the profile requirement. That `SecItemAdd` fails without it has never run in Leyline: [Quick unlock](../../platform/macos/docs/quick-unlock.md#not-tested-yet) lists it as a manual check.

## Restricted entitlements are what a profile authorizes

On macOS, an app that claims no restricted entitlement needs no profile, even
on the App Store. A restricted entitlement must be authorized by a profile,
which acts as an allowlist. Because `com.apple.application-identifier` is
restricted, other developers cannot impersonate an app to steal its Keychain
items. macOS supports profiles for the App Store and for Developer
ID. A Developer ID profile applies to all devices and expires far in the
future. Development profiles list devices and last about a year.

So a build for other people needs a Developer ID profile, which needs the
Apple Developer Program. A development profile lists the maintainer's
devices and does not run elsewhere.

- Evidence: Apple's [TN3125](https://developer.apple.com/documentation/technotes/tn3125-inside-code-signing-provisioning-profiles), "Inside Code Signing: Provisioning Profiles", fetched on 2026-12-04. Read on macOS 27.2.1.
- Confidence: confirmed (2026-12-04)

## Notarization does not decide Touch ID

Apple describes notarization as a malware scan after which the notary service
publishes a ticket that Gatekeeper finds. Neither Apple page ties the ticket,
or the lack of one, to Keychain access groups or biometry. What gates
biometry is the profile above. A notarized app without a profile cannot use a
biometry-protected item, and an app with a profile does not need to be
notarized to use one.

That a Touch ID check through `LAContext` alone, with no Keychain-bound
secret, is not an option is decided in [ADR 0004](../adr/0004-secrets.md#decided-on-2026-12-03-quick-unlock-on-macos).

- Evidence: Apple's [Notarizing macOS software before distribution](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution), fetched on 2026-12-04, and the two notes above. This is an absence in the pages, backed by their description of what each mechanism covers. Apple DTS answers on the developer forums agree, but were not re-read for this finding.
- Confidence: likely (2026-12-04)

## Gatekeeper and an unnotarized app: the steps are not confirmed

Apple's notarization page says that on macOS 10.14 and later Gatekeeper looks
for the ticket when a user first runs software, and that it shows what it
learned in the first launch dialog. On this Mac (macOS 27.2.1) `spctl --assess
--type execute` rejects a fresh, ad hoc signed Leyline build. The signed
release build is expected to be rejected the same way, because the check is
about notarization and not about who signed.

What a person must then do is **not confirmed**. Apple's page for it, "Safely
open apps on your Mac" (`support.apple.com/102445`), answered HTTP 429 to
every request on 2026-12-04, and so did the macOS User Guide page. The
release notes template uses two steps: **Open Anyway** in System Settings ›
Privacy & Security, and `xattr -dr com.apple.quarantine` in Terminal. The
second works by mechanism: Gatekeeper's check applies to files with the
quarantine attribute, and removing it removes the check. The first is Apple's
documented path as the maintainer knows it. Whether Control-click › Open
still bypasses the dialog, and where **Open Anyway** shows on macOS 27, was
not checked. The template does not rely on Control-click.

- Evidence: `spctl --assess` on `scripts/release.sh package --unnotarized --dry-run` output, 2026-12-04, macOS 27.2.1. The macOS Sequoia 15, Tahoe 26 and 27 release notes on developer.apple.com, read on 2026-12-04, say nothing about a change in how Gatekeeper treats an unnotarized app. They only add `spctl --purge`.
- Confidence: unknown (2026-12-04). Before the first release, read Apple's page and run the steps on a Mac that downloads the zip, as the template says them.
