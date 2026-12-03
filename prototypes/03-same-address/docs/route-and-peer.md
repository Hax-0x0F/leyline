# Prototype 3: reading the route and peer

Part of [Prototype 3: design for two devices with the same address](../README.md).

## Reading the route and peer

"Documented" below means that the source describes the interface. It does not
mean that Leyline can use it in practice. **All permissions need a test** as an
ordinary user and with the smallest extra right.

### Linux

| Question | Interface or command | Documented | Needs a test |
|---|---|---|---|
| Interface, source and next hop | `ip -j route get 192.0.2.1`, or an rtnetlink route request | a lookup returns one route as the kernel sees it. Rules can also use the source address, mark, input interface or user | reading as an ordinary user and in a sandbox; the real socket's source, user and mark |
| Competing routes | `ip -j route show table all`, `ip -j rule show`, rtnetlink notifications | all tables, rules and changes can be read | whether notifications can be missed |
| Kernel WireGuard peer | WireGuard netlink, or `wg show IF allowed-ips`, `latest-handshakes`, `transfer` | the kernel specification requires administrator rights (`uns-admin-perm`) in the user namespace that owns the network namespace. **The same reply includes the private key** | a small privileged helper that returns only public keys, ranges, times and counters |
| Userspace WireGuard peer | its socket in `/var/run/wireguard` | wireguard-go creates the socket with umask 077 | file ownership and permissions with each client |
| NetBird peer and network | the daemon's local socket, or `netbird status --json` and `netbird networks list` | peer details include public keys, and the roles above apply | permissions, the output format, and whether it matches the real traffic |

Never use `wg show IF dump` or `showconf`: they print private keys. Other `wg`
commands print less, but the process can still receive the key.

### macOS

| Question | Interface or command | Documented | Needs a test |
|---|---|---|---|
| Interface and next hop | `route -n get 192.0.2.1`, or a routing socket | `route(8)` describes `get`, says that only the superuser may **change** routes, and allows routes scoped to an interface | reading as an ordinary user and in the app's sandbox; scoped routes and VPN rules |
| Competing routes and changes | `netstat -rn`, `route -n monitor`, `NWPathMonitor` | the tools show routes or route messages; `NWPathMonitor` reports network changes, not a peer | which changes they report |
| VPN state | `scutil --nc`; NetworkExtension for an app's own VPN configuration | `scutil` has commands for VPN connections | what each client exposes. This is not known to show a WireGuard peer |
| `wireguard-go` peer | its local socket, or `wg` | the same socket mode as on Linux, and a `utun` interface | access with the real installation method |
| WireGuard app peer | a packet tunnel provider | no documented way was found for another app to read its peers. This does not show that none exists | if there is no supported way, refuse when a peer is required. Never read the app's files or Keychain items |
| NetBird peer | the daemon's local socket | the daemon checks the caller's identity on macOS too | permissions, and whether the peer matches the traffic |

**If the peer cannot be read, show "not confirmed". Refuse a route that
requires one, except as [ADR 0008](../../../docs/adr/0008-sessions-and-routes.md)
allows: consent for each connection, a device identity that was confirmed
before, no overlap and no plan.** A route name, address range, interface name, VPN status or
successful ping is not a substitute.

### Local networks and the time between check and connection

- **Local network instead of the VPN:** connect `pc` to `site-a` and change the preferred route. The connection may continue only if the person has confirmed that local route and the device identity matches. If only the VPN is allowed, refuse.
- **Another network with the same range:** connect `pc` to the trap's network, with the same range and gateway address. Neither matching address may count as proof. The local network mapping needs its own evidence, and the device identity must still match.
- **Change after the check:** pause between the route check and `connect()`, change the route, then continue. Repeat between `connect()` and login, and during a session. Notifications and a second check shorten the gap but **do not close it**. The device identity on the same connection must be checked before any secret is sent.
- **Binding to an interface** (`SO_BINDTODEVICE` on Linux, `IP_BOUND_IF` on macOS) may help. Its permissions and behaviour with each VPN are **unverified**. It does not select a WireGuard peer or prove which device answers.

**A Linux lab cannot show** macOS route scopes, NetworkExtension behaviour, app
signing or sandbox rules, the WireGuard app, macOS daemon permissions, or
changes after sleep or a network switch.

Test macOS on a separate Mac without real accounts, or in a disposable macOS
virtual machine on Apple silicon. Apple documents such virtual machines. It
also documents a network device that sends frames over a datagram socket
(`VZFileHandleNetworkDeviceAttachment`), which could connect one to a
disposable Linux guest. Do not use a NAT device during tests: it routes traffic
through the host. Use no shared folders, clipboard, Apple Account, real keys or
real VPN profiles. Put the software in before the test. Whether VPN extensions
work in the virtual machine, whether the app can be installed without an
account, and whether the licence allows this use are **unverified**. Reading
routes on an everyday account is still a read of real network data, so it is
not part of this design.
