# 0008: Sessions, identity and routes

- Status: proposed
- Date: 2026-12-01
- Updated: 2026-12-02, 2026-12-04, 2026-12-09

## Context

The same private address can belong to different devices. Web panels are a
main way to manage devices, so cookies, certificates and routes matter as much
as SSH host keys. A correct route leads to the right *site*. It does not prove
which *device* answers.

## Decision

### Sessions

- **Identity:** a resource is identified by its UUID, never by its address.
- **Web:** WKWebView on macOS, WebKitGTK in the GNOME shell and Qt WebEngine in the KDE shell ([ADR 0010](0010-qt-shell-for-kde.md)), with certificate trust and a route per resource. **Each resource has its own persistent store by default.** Private CAs and pinned self-signed certificates are supported per resource and port. TLS checks are never turned off globally. Cases that cannot be isolated use a separate browser with the right route, or are refused.
- **Space web store:** a resource can instead use one persistent store shared by the resources of **its own space**, so that a sign-in such as Google's is made once for that space ([ADR 0021](0021-google-sign-in-and-workspace.md)). It is optional, and each user confirms it locally for each resource. **A store is never shared between spaces.** Two resources with the same origin cannot both use it, and resources that need full isolation keep their own store. Within the space, this costs isolation: every resource in the store can use the shared sign-in without a click, and shares third-party cookies and the cache. One command, **Sign out of space**, clears the store.
- **Loopback** (decided on 2026-12-02): WKWebView always connects directly to `127.0.0.1` and `localhost`, and does not use the store's proxy. A plain HTTP page could therefore reach any service that listens on loopback, such as another resource's local tunnel ([prototype 4](../../prototypes/04-web/README.md#what-wkwebview-does-on-macos-272), R1 to R4, on macOS 27.2, checked on 2026-12-02). Two layers guard against it:
  1. **Local tunnels for resources never listen on a loopback port.** The route proxy connects to the SSH channel inside Leyline. This applies in every shell.
  2. **Web tabs get a WebKit content rule that blocks `127.0.0.1`, `::1` and `localhost`.** A resource whose own address is a loopback address therefore cannot open in a web tab.

  Prototype 4 checks whether WebKitGTK and Qt WebEngine also bypass the proxy for loopback, and what replaces the content rule in Qt WebEngine.
- **SSH:** OpenSSH, in the terminal chosen [below](#terminal). Host key checks are strict, the configuration is controlled, and only the chosen login method is tried, with its one key, certificate or ticket ([ADR 0004](0004-secrets.md)). Agent forwarding and Kerberos delegation are off.
- **RDP** (decided on 2026-12-02): **FreeRDP 3 in a helper process**, written in Rust with Leyline's own binding to the part of FreeRDP's C API that it uses. H.264 comes from the same place as the package. If prototype 6 fails, RDP opens in an external program, **for a person only**: Claude neither sees nor controls it. IronRDP was compared and is not pursued. The facts and the decision are in [RDP clients](../rdp-clients.md). **The app opens the TCP connection to the RDP host and hands the connected socket to the helper**, which runs without network access (decided on 2026-12-04). The macOS sandbox profile cannot limit a process to one host. A helper with network access could reach any of them. [Prototype 6](../../prototypes/06-rdp/README.md) checked this on macOS.
- **RouterOS:** WebFig in a web tab is the default, over HTTPS with a verified certificate. Plain HTTP follows the warning rule in [ADR 0004](0004-secrets.md). Leyline never enables a service on a router by itself.
- **WinBox:** an installed copy opens in its own window, after the route and peer checks. Leyline never bundles or copies it. Leyline passes no password, and says that **the router's identity is not confirmed**. An optional SSH tunnel that **ends on the router itself**, with a checked host key, may be added after a prototype. A tunnel through a jump host only fixes the route. Embedding WinBox on Linux is an optional experiment.
- WinBox's terms restrict reverse engineering and redistribution. Ask MikroTik before automating or embedding it, and do not inspect its binary.
- Escape sequences cannot write to the clipboard or open links without consent.
- What Claude can see and control in sessions is in [ADR 0012](0012-shared-views.md).

### Terminal

**macOS: libghostty-vt with Leyline's own drawing** (decided on 2026-12-02).
The rest of this ADR stays proposed. [Prototype 16](../prototypes/12-to-16.md#16-terminal-gates-the-terminal-in-adr-0008)
compared it with SwiftTerm. libghostty-vt passed every automated test, and
SwiftTerm is no longer a candidate on macOS: as shipped, its view is not an
accessibility element, it parses on the main thread, and its API changes in
2.0.

**The manual tests were NOT TESTED.** The user accepted libghostty-vt without
running the tests that need a person or root: a real input method with
candidate windows, dead keys, VoiceOver, two displays with different scaling,
and `fs_usage` ([MANUAL.md](../../prototypes/16-terminal/MANUAL.md)). A failure
found in them later is fixed in Leyline's own code, not by changing the
library. Two other points also stay open: no newer minor version existed to
test against, and the README at the pinned tag still calls the API "in flux",
although its stability page promises a stable C ABI across 1.x.

**What Leyline owns on macOS.** libghostty-vt only parses escape sequences and
keeps the terminal's state. Leyline writes, tests and maintains the rest:
drawing (fonts, attributes, colours and a renderer fast enough for large
windows), the cursor, selection, scrolling, input methods, accessibility and
the PTY. The prototype's minimal view is about 490 lines, or about 800 with
the PTY and the C wrapper, and the gaps that a view for real use must close are
listed in [its README](../../prototypes/16-terminal/docs/findings-by-area.md#what-drawing-it-yourself-needs).
Leyline also feeds the parser off the main thread and in small pieces, sets the
scrollback limit, keeps Kitty graphics media off, and never uses the library's
paste helper for Insert or the account password.

**Version:** libghostty-vt **1.0.2**, from the PGP-signed tag `vt-1.0.2`
(commit `573c4a21e02311ae87844af26b6a7a179f82858e`) and the minisign-signed
release tarballs. It needs **Zig 0.17.x** (`minimum_zig_version = "0.17.0"`),
and the prototype built it with Zig 0.17.1, offline, from those tarballs
([ADR 0007](0007-platforms-and-packaging.md)). With Hardened Runtime, the
prototype linked it statically, because an ad hoc-signed dylib was refused.

**GNOME and KDE: not decided.** libghostty stays the first candidate, with
Leyline's own drawing in each shell, and prototype 16 tests it there. In the
KDE shell, Kwi is also tested as a way to embed it ([ADR 0010](0010-qt-shell-for-kde.md)). **The
fallbacks stay:** VTE in the GNOME shell, and the Konsole KPart or QTermWidget
in the KDE shell ([ADR 0010](0010-qt-shell-for-kde.md)). The first candidate
that passes on a shell is used there.

What libghostty-vt does and does not do, checked on 2026-12-02, is in
[findings](../findings/terminal.md).

### First connection

- Shared data can hold the **expected** SSH host key or TLS identity of an access entry. Leyline compares it with what it receives. A mismatch stops the connection before any secret is used.
- The first time, the user confirms the fingerprint, and Leyline stores this trust **locally**. An expected value in shared data never grants trust. When it changes, Leyline stops and shows the change, and each user confirms it again.
- Without an expected value, the user should compare the fingerprint with the device itself. Accepting it unseen can trust the wrong device.
- A certificate renewal also needs a new confirmation, unless its key or the CA chosen for that resource is what is pinned.
- **A CA for SSH host certificates** (decided on 2026-12-04, not built yet): shared data can suggest a CA's key fingerprint for a space, as it suggests an expected host key. It never grants trust. Each user confirms the CA locally, and that trust covers only the hosts of that space. OpenSSH checks each certificate's validity, principals and host name. A host without a certificate takes the usual path above. A changed CA key stops the connection and needs a new confirmation.

### Network context

Leyline works with any VPN, not one product. The same address can be on a local
network and in one or more VPNs, so Leyline reads the whole local picture
before it connects, and again when the network changes:

- the interfaces, addresses, system routes and routing rules of local networks and VPNs,
- which ranges overlap, and which route the system would use for this target,
- the VPN peer, where there is a check for that VPN. **WireGuard and NetBird come first.** For other VPNs, Leyline checks the system route and interface, and shows the peer as not confirmed. It may not know which VPN owns an interface, and then says so.

It explains the result in plain words, for example: "192.0.2.0/24 is on the
office network and in VPN A. The system would use VPN A." This information
stays on the computer and is never added to shared data. Claude gets only what
concerns a target in its scope, including why a connection was refused.

**Saved local networks:** the user names a network once and confirms it. Later,
Leyline recognises it by several features together: the type of connection,
the address range and the gateway's MAC address. The Wi-Fi name is optional,
because reading it may need another permission. If a feature differs or is
missing, the network is unknown and Leyline asks. **These features help to
avoid mistakes, but can be forged. They never prove which network or device it
is.** Saved networks stay local. Each user maps an external route to a saved
network or a VPN connection.

### Route checks

Leyline checks the route **before every connection, before it fills in a web
login, and again just before a plan runs or a delegated action starts**:

1. **System route:** which interface would carry the traffic to the target. This also depends on routing rules, scoped routes and the connection's own socket settings.
2. **Peer, only within that interface:** for WireGuard, the most specific matching `AllowedIPs` entry and that peer's public key. For NetBird, the selected network and a peer from the expected set, because one network can have several routing peers. A NetBird peer is also identified by its **public key**, and its name is only shown. An old handshake only warns, since an idle tunnel can still work. Prototype 3 must show that these sources match the real traffic.
3. **Local network:** if the route uses one, whether it is the saved network.
4. **Overlaps:** other routes or ranges that include the target, on every local network and VPN.

| Result | What Leyline does |
|---|---|
| The right route is confirmed, with its required peer or local network | Connects. **An overlap alone only gives a warning** |
| It would take the wrong route, peer or local network | Refuses |
| It cannot confirm the route or the required local network, or an overlap leaves the path unclear | Refuses |
| The interface is right and nothing overlaps, but a required peer **cannot be read** | Asks for consent **for each connection**, and only if the device's SSH host key or TLS identity was already confirmed. It shows "peer not confirmed", and checks that identity before it sends a secret. Claude's plans and delegated work are blocked |

- A refusal says what is wrong and what the user could change, for example which VPN overlaps. No secret is read.
- The last row never applies to a first connection, or to a target without a verifiable identity, such as plain HTTP or WinBox.
- A location can have several valid routes, for example a local network or WireGuard. A matching address range does not prove where the computer is.
- Expected networks and peers come from shared data. Each user confirms them locally, like fingerprints, and confirms every change to them. **This includes the removal of a required peer.**
- **A check does not tie the connection to the route or peer that it saw.** Either can change afterwards, and Leyline may not notice. What then keeps a secret from the wrong device is a check of the device's identity, on the same connection and before the secret is sent. Targets without one follow the rules for plain HTTP in [ADR 0004](0004-secrets.md). WinBox has no such check, and the app says so.
- Reading the peer can need extra permissions. On Linux, the kernel's reply about WireGuard peers also includes the interface's private key. **Any process with that right must be treated as able to read the key.** It is therefore a small, separate helper, which returns only public keys, endpoints, ranges, handshake times and counters. Prototype 3 checks the permissions and decides whether to use it. Leyline never reads a VPN app's files or Keychain items to get around a missing permission.

### When a VPN route fails

If a VPN route is refused, or a connection through it fails, Leyline can run a
**simple check** and suggest a likely cause. It works without Claude, and only
where the VPN makes this data available:

1. **This computer:** whether it has a network connection, and whether the VPN and its interface are up.
2. **The peer:** its last handshake or connection state, and whether the connection is direct or relayed. A relay is a VPN's own fallback. It is shown, but is not an error, and the route checks stay the same.
3. **The endpoint:** whether its name resolves, which route the system would use to reach it, and whether it answers a few pings.

- The result keeps **what was found, the likely cause and what is not known** apart. For example: "This computer is online, but the last handshake was 3 hours ago and the endpoint does not answer pings. It may be down, or it may block them." **No answer does not prove that an endpoint is down.** WireGuard does not answer unknown senders, an idle tunnel can have an old handshake, and a relayed peer may have no direct endpoint to check.
- The endpoint comes only from the VPN's state on this computer, **never from shared data**. A pulled change therefore cannot choose where these packets go.
- The check runs once after a failure, with a short time limit, and again only when the user asks. It can be turned off. It never logs in, uses a secret, scans ports, or changes a VPN, route or DNS setting.
- The result never confirms a route or a device, and never makes a refused connection allowed. Leyline can then offer to try again or, if there is one, to use the jump host. **The user decides.**
- The result stays on the computer. If the target is in Claude's scope, Claude can read the result and help to find the cause. It cannot start the check or choose its target.

### Jump hosts

A jump host is a **fallback** for when the normal route, such as a VPN, does not
work. It must be reachable without that route. It is shared data, so one person
can set it up for a team, for example next to the VPN in an `any` route.

- **Leyline never chooses a jump host by itself**, also in an `any` route or when another route fails. The user chooses it and confirms **each connection**, including each reconnection. The choice is never remembered. Making a jump host the normal route is not in the first version.
- **A fallback route is not an emergency account.** The usual account can be used through a jump host. If an access entry is marked `emergency`, its own rules also apply ([ADR 0004](0004-secrets.md)).
- **It only passes the connection on.** SSH to the target stays encrypted from end to end. The jump host and the target each have their own route, host key, account, binding and single login attempt. As long as the target's host key is checked correctly, the jump host does not see the target's password. Agent forwarding, Kerberos delegation and commands on the jump host are off.
- **The route check covers only the way to the jump host.** From there, the jump host chooses the network and the path, and the same address can lead to another device. The target's own identity check therefore always stays. Targets without one follow the rules for plain HTTP, and never get auto.
- **Access to the target gives no access to the jump host.** Claude's grant, plan or delegation for the target only lets its connections pass through. A delegation never confirms such a connection, so delegated work waits for the user to confirm each one. Commands on the jump host need their own grant, or a plan in its own space. A plan shows the jump host, and its route, identity, account and binding are part of the approval. The plan can still change only one space.
- **In another space of the same workspace:** shared data can also name the jump host. As in the same space, this is only a suggestion: each user checks its host key, uses their own login, and confirms the route locally before first use and after every change. **In another workspace:** each user sets it up only on their own computer, so shared data never refers to the other workspace.
- **SSH comes first.** Web and RDP follow, each after its own tests, with a separate tunnel for each resource. A tunnel that other local users or programs can reach is not acceptable just because it listens only on this computer. A local tunnel for a resource never listens on a loopback port ([loopback](#sessions)). Prototype 15 decides how to protect it, also for RDP and other programs that cannot use Leyline's route proxy. WinBox needs its own decision.

With OpenSSH's `-J`, options given on the command line "generally apply to the
destination host and not any specified jump hosts"
([manual](https://man.openbsd.org/ssh.1) and the macOS manual page, checked
2026-12-01). **Leyline must set its strict options for both hosts separately.**

### Switching routes

**Leyline never changes a route or VPN without asking, and that includes
restoring an earlier state.** There is no automatic restore for now.

- Switching is a separate, optional integration, starting with **NetBird**. It comes after its own tests and is not needed for the checks. For WireGuard and other VPNs, Leyline explains the overlap and what could be changed, but the user makes the change.
- Before each change, Leyline shows it exactly, with the Leyline sessions it may interrupt. Other programs may also lose their connection. Claude must include a switch in its plan. Approving the plan is enough for that switch only if its screen shows the exact change. A delegation never covers a switch. Restoring is always asked separately.
- Before a change, Leyline saves the current selection where it survives a crash. It adds and removes only the networks shown. **It never uses a command that replaces the whole selection.** By default, `netbird networks select` does, so adding needs `--append`, and removing uses `deselect`. These calls are not one atomic change, so Leyline reads the state after each one.
- After the last Leyline session that uses the switched route ends, Leyline offers to restore the selection. It also offers this on exit and after a crash. **Restore** is always available. Until then, the app shows that the selection is changed. Leyline may not know whether another program, such as WinBox or a browser, still uses the route, and says so.
- After restoring, it compares the state with the saved one. A list of selected networks may not be enough to restore the default, a partial selection or "all off", or to know how to treat networks added later. If the state changed in the meantime or cannot be restored exactly, Leyline shows the difference and the user decides.
- A per-user lock, shared by every shell and the CLI, prevents two sessions from switching the same route at the same time.

## What acceptance waits for

Loopback, RDP and the macOS terminal were decided on 2026-12-02, and the RDP socket hand-over on 2026-12-04. The rest of this ADR stays proposed.

- **Prototypes that gate acceptance:** [prototype 3](../prototypes.md#3-two-devices-with-the-same-address) must show that the sources for the peer match the real traffic ([route checks](#route-checks)), and checks which permissions the peer check needs, to decide whether the small separate helper is used. Linux and macOS need separate results.
- **Parts that stay off until their own tests pass:**
  - web panels in each engine: [prototype 4](../prototypes.md#4-web-panels). It checks whether WebKitGTK and Qt WebEngine also bypass the proxy for loopback, and what replaces the content rule in Qt WebEngine. On macOS it does not pass yet: WKWebView bypasses the route for loopback (the two layers against it were decided on 2026-12-02), and the tests with Claude and real routes are open.
  - jump hosts, and how a tunnel is protected for web, RDP and other programs: [prototype 15](../prototypes/12-to-16.md#15-jump-hosts-gates-jump-hosts-in-adr-0008). Jump hosts in phase 3 need it (roadmap).
  - the terminal in the GNOME and KDE shells: [prototype 16](../prototypes/12-to-16.md#16-terminal-gates-the-terminal-in-adr-0008). SSH terminals there wait for a pass on their shell. On macOS the user chose libghostty-vt on 2026-12-02, with the manual tests not tested, and no newer minor version was tested.
  - RDP: [prototype 6](../prototypes/6-to-11.md#6-rdp-and-helper-isolation). If it fails, RDP opens in an external program for a person only. On macOS it passed on 2026-12-09, and the maintainer allowed the app to take the helper ([gate](../../prototypes/06-rdp/gate.md)). Lab reruns of the Minimum profile and the outage are open in issue #9. The GNOME and KDE shells wait for their own runs.
  - the space web store in each web engine: [prototype 4](../prototypes.md#4-web-panels) and [prototype 9](../prototypes/6-to-11.md#9-qt-shell-for-kde-gates-adr-0010) for Qt WebEngine.
  - switching routes with NetBird: its own tests in prototype 3.
- **Questions for a maintainer:**
  1. Can a user trust a CA for SSH host certificates? Answered on 2026-12-04: yes, locally and for one space ([First connection](#first-connection)). User certificates are in [ADR 0004](0004-secrets.md).
  2. How are jump hosts used for WinBox? The ADR says WinBox needs its own decision.
  3. Does the maintainer accept the pass criteria for the link profiles (None, Poor, Bad, Minimum and Outage) in prototype 6? Answered on 2026-12-08: yes.
- **Other ADRs:** it depends on [ADR 0010](0010-qt-shell-for-kde.md) (proposed) for the web engines, the fallbacks for the KDE terminal and Kwi. It points to [ADR 0021](0021-google-sign-in-and-workspace.md) (proposed) for the space web store, [ADR 0006](0006-gateway-and-plans.md) for what a plan or delegation may do with a jump host, and [ADR 0007](0007-platforms-and-packaging.md) for building libghostty-vt.
- **Ready now?** No. It waits for prototype 3.
