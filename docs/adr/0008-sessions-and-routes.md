# 0008: Sessions, identity and routes

- Status: proposed
- Date: 2026-12-01

## Context

The same private address can belong to different devices. Web panels are the
most used protocol, so cookies, certificates and routes matter as much as SSH
host keys.

## Decision

- **Identity:** a resource is identified by its UUID, never by its address.
- **Web:** WKWebView on macOS, WebKitGTK in the GNOME shell and Qt WebEngine in the KDE shell ([ADR 0010](0010-qt-shell-for-kde.md)), with a separate persistent store, certificate trust and route per resource. Private CAs and pinned self-signed certificates are supported per resource and port. TLS checks are never turned off globally. Separate cookies do not fix routing, so each session also needs its own proxy or a verified route. Cases that cannot be isolated use a separate browser with the right route, or are refused.
- **SSH:** OpenSSH, with SwiftTerm on macOS, VTE in the GNOME shell and a terminal chosen by prototype 9 in the KDE shell, strict host key checks, controlled configuration and only the chosen agent key. Agent forwarding is off.
- **RDP:** FreeRDP and IronRDP are compared in a helper process. If neither passes, RDP opens in an external program.
- **WinBox:** an external program. Leyline checks the target and route but passes no password.
- **Terminal and screen content is never sent to Claude automatically.** The user selects a part and sees a preview first.
- Escape sequences cannot write to the clipboard or open links without consent.

### Routes

- A route is a named, descriptive object: direct, through another resource as a jump host, or over an external network that must already be up. Each user maps an external route to a local check.
- Leyline checks the route before connecting and **refuses when it cannot confirm it**. A per-user lock, shared by every shell and the CLI, stops two sessions from changing a shared route at the same time. It cannot stop a change made outside Leyline, so the target's identity is checked as well.
- The MVP does not switch VPN routes. A NetBird or WireGuard integration needs its own ADR, and it must restore the earlier state.
