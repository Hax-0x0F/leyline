# 0007: Platforms and packaging

- Status: proposed
- Date: 2026-12-01

## Context

The first targets are macOS, Fedora, Fedora Silverblue and
Bazzite. Linux gets a full native package instead of Flatpak, because
host connectors, WinBox and the sandbox do not fit inside one.

Silverblue and Bazzite are image-based. Bazzite has KDE images based on
Kinoite and GNOME images based on Silverblue. Its
[documentation](https://docs.bazzite.gg/Installing_and_Managing_Software/rpm-ostree/)
(checked 2026-12-01) supports layering a local RPM, but calls layering a
**last resort**: it needs a reboot, can block updates and rebases, and a local
RPM does not update itself. The Fedora Silverblue documentation could not be
read during this research.

## Decision

- **Fedora:** an RPM is the native package.
- **Silverblue and Bazzite:** the choice waits for prototype 7. It compares, in this order:
  1. a self-contained build installed under the user's home directory, from the same build as the RPM,
  2. the same RPM layered with `rpm-ostree`, with a documented update and removal path,
  3. a custom image that includes the RPM, for users who already maintain one.
- Distrobox is not the default, because it adds a boundary between the app and host programs, sockets and the sandbox. Homebrew is recommended by Bazzite for command-line tools, so it may suit the CLI.
- Do not assume which libraries an image includes. Every candidate is tested on clean GNOME and KDE images, including WebKitGTK, VTE, libadwaita, `bubblewrap`, `socat`, the seccomp filter and SELinux in enforcing mode. The app never asks users to weaken SELinux.
- **macOS:** no App Sandbox, Hardened Runtime on, and a **stable signing identity**, because an ad hoc identity can make the Keychain ask again after updates. Development builds start by testing a self-signed certificate. Builds for other people's Macs use Developer ID with notarization.
- Releases are published with checksums. The app does not update itself in the MVP.
- The application ID is the placeholder `dev.leyline.spike`, defined once per platform when the shells are created.

The GNOME and KDE shells are separate packages on a shared base
([ADR 0010](0010-qt-shell-for-kde.md)). Prototype 7 tests each on its own
desktop, including its web engine and terminal. Installing one must not pull
in the other's toolkit.

## Consequences

Linux has at least two installation paths to test. Security updates to
libraries we bundle become our responsibility.
