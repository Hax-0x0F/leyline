# Signing

How to sign the macOS app with your own identity and bundle id. Where the
values live is in the [README](../README.md#signing).

Your own identity and bundle id never go into the repository. Put them in
`platform/macos/local.env`, which Git ignores:

```sh
cp platform/macos/local.env.example platform/macos/local.env
security find-identity -v -p codesigning   # lists the identities you can use
$EDITOR platform/macos/local.env
```

An environment variable of the same name wins over the file, and
`LEYLINE_SIGN_IDENTITY=-` gives an ad hoc signature for one build. The file
is read as data, not run, and only its three keys are accepted
(`LEYLINE_PROVISIONING_PROFILE` is [below](#quick-unlock-and-the-provisioning-profile)). `run.sh`
stops with a message when the identity is not listed (or is listed twice:
use its hash) or the bundle id is not a reverse-DNS name. It prints only the
kind of identity and the first characters of its hash.

An Apple Development certificate is enough for local builds. `run.sh` signs
the helpers first, then the app, with Hardened Runtime, and checks the result
with `codesign --verify --strict --deep`. It asks for no timestamp, so it
needs no network. A release build also fails if it contains the Debug
automation. Without a provisioning profile the app has no entitlements; `run.sh` says
why next to the signing step.

`scripts/release.sh package` is the signing step of a release. It needs a
Developer ID Application identity. Without one it stops before the build with
exit code 3. With one it builds and signs with a timestamp, then stops with
exit code 3 again: notarisation is not wired yet, so the build is not for
distribution.

## What changes when you start signing

Run once with the old signature, then with the new one, and the person sees:

- **Keychain:** the items (one per location, found by service and account,
  not by bundle id) stay. The first time the new signature reads one, macOS
  asks for the login keychain password for each item. **Always Allow** keeps
  the answer for later builds with the same identity.
- **Local Network:** macOS asks again, and lists Leyline a second time under
  the new bundle id. Later builds keep the answer.
- **Everything kept by bundle id starts empty** under a new id, and the old
  data stays where it was: the SSH known_hosts, confirmed certificate keys
  and note drafts (`~/Library/Application Support/<bundle id>`), website data
  and logins in panels (`~/Library/WebKit/<bundle id>`), and the preferences
  (`~/Library/Preferences/<bundle id>.plist`: automatic lock time, `bw` path,
  open and recent workspaces). Drafts that seem to vanish are in the old
  folder. Copy what you want to keep, or open the old build once more.
- **Ad hoc builds:** each build is a new identity to macOS, so it asks again.
  A stable identity removes this. Quick unlock also needs a profile (below).

CI keeps the ad hoc signature: it has no `local.env`.

## Quick unlock and the provisioning profile

[Quick unlock](../../../docs/adr/0004-secrets.md#decided-on-2026-12-03-quick-unlock-on-macos) keeps a vault's password in a Keychain item
behind Touch ID. Apple's TN3137 ("On Mac keychain APIs and implementations",
read on 2026-12-04) says such an item needs the data protection keychain,
whose access groups come from the program's entitlements, and that "these
entitlements must be authorized by a provisioning profile". A signing
identity alone is not enough.

To build with it, make a macOS App Development provisioning profile for your
bundle id with your Apple Development certificate: in Xcode, or in Certificates,
Identifiers & Profiles on the developer site. A wildcard profile (`*`)
covers the Debug app too; one for an exact id covers only that build. Then
name its file in `local.env`:

```sh
LEYLINE_PROVISIONING_PROFILE="/path/to/Leyline_Development.provisionprofile"
```

`run.sh` decodes it with `security cms -D` and checks that it is for macOS,
that its application identifier covers the build's bundle id, and that it
lists the signing identity's certificate. It then copies it to
`Contents/embedded.provisionprofile` and signs the app, not its helpers,
with two entitlements: `com.apple.application-identifier` (your team id and
the bundle id), which is the app's default keychain access group, and
`com.apple.developer.team-identifier`. A profile for another bundle id is
skipped with a message, and that build has no quick unlock. A profile
without the identity's certificate stops the build. An ad hoc signature
ignores the profile, and a Developer ID build does not use one yet.

The app checks its own application identifier at start. Without it,
**Settings › Vaults** says that this build cannot keep vault passwords
behind Touch ID, and unlocking takes the password. A profile expires after
a year; macOS then refuses to open the app until `run.sh` signs it with a
new one.
