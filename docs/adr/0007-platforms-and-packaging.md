# 0007: Platforms and packaging

- Status: proposed
- Date: 2026-12-01
- Updated: 2026-12-02, 2026-12-04

## Context

The first targets are macOS, Fedora, Fedora Silverblue and
Bazzite. Every Linux package must support all of Leyline, including host
connectors, WinBox, route checks and the sandbox for Claude Code.

Silverblue and Bazzite are image-based. Bazzite has KDE images based on
Kinoite and GNOME images based on Silverblue. Its
[documentation](https://docs.bazzite.gg/Installing_and_Managing_Software/rpm-ostree/)
(checked 2026-12-01) supports layering a local RPM, but calls layering a
**last resort**: it needs a reboot, can block updates and rebases, and a local
RPM does not update itself. The Fedora Silverblue documentation could not be
read during this research.

Bazzite's [overview](https://docs.bazzite.gg/Installing_and_Managing_Software/software-intro/)
(checked 2026-12-02) recommends Flatpak for most graphical applications. After
its own portal and Flatpak, it lists Homebrew, mainly for command-line tools,
then containers such as Distrobox, AppImage and layering.

By default, a Flatpak has no access to the network, to processes outside its
sandbox or to most host files. It also cannot use "nonstandard network socket
types" ([permissions](https://docs.flatpak.org/en/latest/sandbox-permissions.html),
checked 2026-12-02). Some of this can be allowed. According to a summary of the
[command reference](https://docs.flatpak.org/en/latest/flatpak-command-reference.html),
`flatpak-spawn --host` runs a command on the host **outside the sandbox**. The
exact text was not read. These pages do not show whether route and peer checks
or Claude Code's sandbox work from a Flatpak.

## Decision

- **Fedora:** an RPM is the native package.
- **Silverblue and Bazzite:** prototype 7 tests these in order, and **the first one that passes is used**:
  1. Flatpak,
  2. AppImage,
  3. Distrobox, or a similar container,
  4. Homebrew,
  5. the RPM layered with `rpm-ostree`, as a last resort, with a documented update and removal path.
- After Flatpak, this order differs from Bazzite's. The CLI can be packaged differently, for example with Homebrew, if it passes its own tests.
- **A package must support every feature in its phase,** or it fails. Leyline never weakens Claude Code's sandbox or another safeguard to make a package pass.
- **If a Flatpak can run host commands, it is only a way to install the app, not a security boundary.** Its permissions are kept to what the tests need, and the app says this clearly. Leyline's own rules apply in every package.
- How a package is distributed and updated is decided after prototype 7. No store is assumed.
- Do not assume which libraries an image includes. Each candidate that is tested runs on clean GNOME and KDE images, including WebKitGTK, the terminal library, libadwaita, `bubblewrap`, `socat`, the seccomp filter and SELinux in enforcing mode. The app never asks users to weaken SELinux.
- **macOS:** no App Sandbox, Hardened Runtime on, and a **stable signing identity**, because an ad hoc identity can make the Keychain ask again after updates. Development builds start by testing a self-signed certificate. Builds for other people's Macs use Developer ID with notarization.
- **libghostty-vt**, if prototype 16 chooses it ([ADR 0008](0008-sessions-and-routes.md#terminal)): each release needs one exact Zig minor version, 0.17 for 1.0. Fedora does not package libghostty-vt, and ships Zig 0.16.0 in Fedora 43 and Rawhide (checked 2026-12-02). Leyline would therefore build it from the signed source and dependency tarballs, offline, with a pinned Zig, and bundle it on every platform. Its security updates then become ours.
- Releases are published with checksums. The app does not update itself in the MVP.
- The application ID is defined once per platform. On macOS it is `LEYLINE_BUNDLE_ID` in the person's `local.env`, read by `scripts/signing.sh`, with the placeholder `com.example.leyline` for CI and local builds ([macOS shell](../../platform/macos/README.md#signing)), and `scripts/release.sh package` stops at the placeholder.

The GNOME and KDE shells are separate packages in every format, on a shared base
([ADR 0010](0010-qt-shell-for-kde.md)). Prototype 7 tests each on its own
desktop, including its web engine and terminal. Installing one must not pull
in the other's toolkit.

## Consequences

Linux can have two installation paths to maintain, and more to test. Security
updates to libraries we bundle become our responsibility.

## Decided on 2026-12-04: macOS distribution before Developer ID

Proposed and accepted by the maintainer on 2026-12-04. The rest of this ADR
stays proposed. It changes one bullet of the Decision: "Builds for other
people's Macs use Developer ID with notarization". That bullet stays as the
target. This section says what ships until the Apple Developer Program is
worth paying for. The maintainer chose to wait for it until the project takes
off.

- **Signing:** one stable, self-signed code signing certificate, kept by the
  maintainer on one Mac. Hardened Runtime on, no entitlements, no
  provisioning profile. A stable certificate keeps the Keychain's answers
  across updates, as the Decision asks. The certificate's name is in
  `LEYLINE_RELEASE_SIGN_IDENTITY` in `platform/macos/local.env`, never in the
  repository.
- **No profile, so no quick unlock for other people.** A biometry-protected
  item needs a provisioning profile, and a development profile lists the
  maintainer's devices. Notarization does not change that. The app already
  hides quick unlock without the application-identifier entitlement
  ([quick unlock](../../platform/macos/docs/quick-unlock.md#what-it-needs)).
  Vault passwords are typed. The reasons are in the
  [finding](../findings/macos-distribution.md).
- **Artifact:** `Leyline-<version>-macos.zip`, made by `ditto -c -k
  --keepParent`, and a file with its SHA-256. `scripts/release.sh package
  --unnotarized` builds both from the commit tagged for the release.
- **Release notes:** they tell a person to check the SHA-256, then to remove
  the quarantine themselves, with **Open Anyway** in System Settings or
  `xattr`. The steps are not confirmed against Apple's current page yet.
  Note of 2026-12-10: on macOS 27 the downloaded release is reported as
  damaged and System Settings offers no **Open Anyway**, so the release notes
  give `xattr` only
  ([finding](../findings/macos-distribution.md#gatekeeper-calls-a-downloaded-unnotarized-app-damaged)).
- **Not claimed:** the checksum tells a person the zip is the one the
  maintainer built. It does not tell them who the maintainer is. A
  self-signed certificate proves nothing to Gatekeeper, and the release notes
  say so.

When Developer ID is bought:

- The identity becomes a Developer ID Application certificate, with a
  timestamp, which `signing.sh` already does.
- A Developer ID provisioning profile authorizes
  `com.apple.application-identifier`, and quick unlock works for everyone.
  `signing.sh` says "a Developer ID profile is not wired yet" and needs that
  step.
- Notarization becomes optional for quick unlock and still removes the
  quarantine steps. `release.sh package` stops with exit 3 until it is wired.
- The Keychain asks again once, because the signing identity changes.

## What acceptance waits for

- **Prototypes that gate acceptance:** [prototype 7](../prototypes/6-to-11.md#7-linux-packages). The ADR says that how a package is distributed and updated is decided after it. Prototypes.md says that if no candidate passes, the ADR needs a new decision. It tests the candidates in order on clean Fedora, Silverblue and Bazzite GNOME and KDE systems, with SELinux enforcing. The roadmap still lists these Linux test hosts as open.
- **Parts that stay off until their own tests pass:**
  - libghostty-vt packaging, if [prototype 16](../prototypes/12-to-16.md#16-terminal-gates-the-terminal-in-adr-0008) chooses it on a Linux shell: its build and packaging checks, with the pinned Zig and the RPM and the candidates of prototype 7. On macOS it is already chosen ([ADR 0008](0008-sessions-and-routes.md#terminal)).
  - H.264 for RDP in each package: [prototype 6](../prototypes/6-to-11.md#6-rdp-and-helper-isolation) and prototype 7.
- **Questions for a maintainer:**
  1. How are packages distributed and updated on Silverblue and Bazzite? It is decided after prototype 7, and no store is assumed.
  2. Which Fedora releases, CPU architectures and Bazzite desktops are supported? The ADR names none.
  3. Which stable signing identity does the macOS app use? Answered on 2026-12-04: one stable self-signed certificate until Developer ID ([above](#decided-on-2026-12-04-macos-distribution-before-developer-id)).
- **Other ADRs:** [ADR 0010](0010-qt-shell-for-kde.md) (proposed) makes the GNOME and KDE shells separate packages, which prototype 7 tests on their own desktops. [ADR 0008](0008-sessions-and-routes.md) (proposed) holds the libghostty-vt decision that the build rules rely on.
- **Ready now?** No. It waits for prototype 7 and the questions above.
