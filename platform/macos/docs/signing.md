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
is read as data, not run, and only those two keys are accepted. `run.sh`
stops with a message when the identity is not listed (or is listed twice:
use its hash) or the bundle id is not a reverse-DNS name. It prints only the
kind of identity and the first characters of its hash.

An Apple Development certificate is enough for local builds. `run.sh` signs
the helpers first, then the app, with Hardened Runtime, and checks the result
with `codesign --verify --strict --deep`. It asks for no timestamp, so it
needs no network. A release build also fails if it contains the Debug
automation. The app has no entitlements file; `run.sh` says why next to the
signing step.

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
  A stable identity removes this, and later Touch ID
  ([#1](https://github.com/Hax-0x0F/leyline/issues/1)) needs it.

CI keeps the ad hoc signature: it has no `local.env`.
