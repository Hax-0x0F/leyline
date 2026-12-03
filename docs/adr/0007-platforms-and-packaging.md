# 0007: Platforms and packaging

- Status: proposed
- Date: 2026-12-01
- Updated: 2026-12-02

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
- The application ID is the placeholder `dev.leyline.spike`, defined once per platform when the shells are created.

The GNOME and KDE shells are separate packages in every format, on a shared base
([ADR 0010](0010-qt-shell-for-kde.md)). Prototype 7 tests each on its own
desktop, including its web engine and terminal. Installing one must not pull
in the other's toolkit.

## Consequences

Linux can have two installation paths to maintain, and more to test. Security
updates to libraries we bundle become our responsibility.

## What acceptance waits for

- **Prototypes that gate acceptance:** [prototype 7](../prototypes/6-to-11.md#7-linux-packages). The ADR says that how a package is distributed and updated is decided after it. Prototypes.md says that if no candidate passes, the ADR needs a new decision. It tests the candidates in order on clean Fedora, Silverblue and Bazzite GNOME and KDE systems, with SELinux enforcing. The roadmap still lists these Linux test hosts as open.
- **Parts that stay off until their own tests pass:**
  - libghostty-vt packaging, if [prototype 16](../prototypes/12-to-16.md#16-terminal-gates-the-terminal-in-adr-0008) chooses it on a Linux shell: its build and packaging checks, with the pinned Zig and the RPM and the candidates of prototype 7. On macOS it is already chosen ([ADR 0008](0008-sessions-and-routes.md#terminal)).
  - H.264 for RDP in each package: [prototype 6](../prototypes/6-to-11.md#6-rdp-and-helper-isolation) and prototype 7.
- **Questions for a maintainer:**
  1. How are packages distributed and updated on Silverblue and Bazzite? It is decided after prototype 7, and no store is assumed.
  2. Which Fedora releases, CPU architectures and Bazzite desktops are supported? The ADR names none.
  3. Which stable signing identity does the macOS app use? The ADR names two kinds: a self-signed certificate for development builds, and Developer ID with notarization for builds on other people's Macs.
- **Other ADRs:** [ADR 0010](0010-qt-shell-for-kde.md) (proposed) makes the GNOME and KDE shells separate packages, which prototype 7 tests on their own desktops. [ADR 0008](0008-sessions-and-routes.md) (proposed) holds the libghostty-vt decision that the build rules rely on.
- **Ready now?** No. It waits for prototype 7 and the questions above.
