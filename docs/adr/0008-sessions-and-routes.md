# 0008: Sessions, identity and routes

- Status: proposed
- Date: 2026-12-01

## Context

The same private address can belong to different devices. Web panels are a
main way to manage devices, so cookies, certificates and routes matter as much
as SSH host keys. A correct route leads to the right *site*. It does not prove
which *device* answers.

## Decision

### Sessions

- **Identity:** a resource is identified by its UUID, never by its address.
- **Web:** WKWebView on macOS, WebKitGTK in the GNOME shell and Qt WebEngine in the KDE shell ([ADR 0010](0010-qt-shell-for-kde.md)), with a separate persistent store, certificate trust and route per resource. Private CAs and pinned self-signed certificates are supported per resource and port. TLS checks are never turned off globally. Cases that cannot be isolated use a separate browser with the right route, or are refused.
- **SSH:** OpenSSH, with SwiftTerm on macOS, VTE in the GNOME shell and a terminal chosen by prototype 9 in the KDE shell. Host key checks are strict, the configuration is controlled, and only the chosen login method is tried, with its one key, certificate or ticket ([ADR 0004](0004-secrets.md)). Agent forwarding and Kerberos delegation are off.
- **RDP:** FreeRDP and IronRDP are compared in a helper process. If neither passes, RDP opens in an external program.
- **RouterOS:** WebFig in a web tab is the default, over HTTPS with a verified certificate. Plain HTTP follows the warning rule in [ADR 0004](0004-secrets.md). Leyline never enables a service on a router by itself.
- **WinBox:** an installed copy opens in its own window, after the route and peer checks. Leyline never bundles or copies it. Leyline passes no password, and says that **the router's identity is not confirmed**. An optional SSH tunnel that **ends on the router itself**, with a checked host key, may be added after a prototype. A tunnel through a jump host only fixes the route. Embedding WinBox on Linux is an optional experiment.
- WinBox's terms restrict reverse engineering and redistribution. Ask MikroTik before automating or embedding it, and do not inspect its binary.
- Escape sequences cannot write to the clipboard or open links without consent.
- What Claude can see and control in sessions is in [ADR 0012](0012-shared-views.md).

### First connection

- Shared data can hold the **expected** SSH host key or TLS identity of an access entry. Leyline compares it with what it receives. A mismatch stops the connection before any secret is used.
- The first time, the user confirms the fingerprint, and Leyline stores this trust **locally**. An expected value in shared data never grants trust. When it changes, Leyline stops and shows the change, and each user confirms it again.
- Without an expected value, the user should compare the fingerprint with the device itself. Accepting it unseen can trust the wrong device.
- A certificate renewal also needs a new confirmation, unless its key or the CA chosen for that resource is what is pinned.

### Routes

Leyline checks the route **before every connection, and again just before a
plan runs**:

1. **System route:** which interface would carry the traffic to the target.
2. **Peer:** which peer would carry it. For WireGuard, this is the most specific matching `AllowedIPs` entry and the peer's public key. For NetBird, it is the selected network and a peer from the expected set, because one network can have several routing peers. An old handshake only warns, since an idle tunnel can still work.
3. **Conflicts:** another active route for the same address.

- A location can have several valid routes, for example a local network or WireGuard. A matching address range does not prove where the computer is.
- If Leyline cannot confirm the route, **it does not connect**, and no secret is read. Expected networks and peers come from shared data. Each user confirms them locally, like fingerprints, and maps each external route to a local network connection.
- Leyline does not protect against a route that changes outside it after the check. The device identity check is what protects secrets. WinBox has no such check, and the app says so.
- Reading the peer may need extra permissions, for example with WireGuard on macOS. Prototype 3 decides how to do this.

### Switching routes

- Switching is a separate, optional integration, starting with **NetBird**. It comes after its own tests and is not needed for the checks.
- Leyline shows the exact change and the Leyline sessions it may interrupt, and switches only **after the user confirms**. Claude must include the switch in its plan. Other programs may also lose their connection.
- It saves the earlier selection, adds and removes only the networks shown, verifies the result, and tries to restore the earlier state when the work ends. If that state changed in the meantime, or restoring fails, Leyline shows the difference and leaves the decision to the user. After a crash, it offers to restore it.
- A per-user lock, shared by every shell and the CLI, prevents two sessions from switching the same route at the same time.
