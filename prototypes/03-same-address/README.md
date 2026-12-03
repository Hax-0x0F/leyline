# Prototype 3: design for two devices with the same address

A design for [prototype 3](../../docs/prototypes.md). **Only steps 1 to 4 of
the [build order](#build-order) have been built and run**, on 2026-12-02
([step 1](../../labs/chr/docs/results-steps-1-to-4.md#step-1-the-guest-alone),
[step 2](../../labs/chr/docs/results-steps-1-to-4.md#step-2-routes-mode-without-links),
[step 3](../../labs/chr/docs/results-steps-1-to-4.md#step-3-links-to-both-routers),
[step 4](../../labs/chr/docs/results-steps-1-to-4.md#step-4-wireguard-tunnels)). **Step 5 passed
on 2026-12-02, on its second run** (84 PASS and 0 FAIL; the first run had 1 FAIL)
([results](../../labs/chr/docs/results-step-5.md#step-5-trap-fake-vault-and-stand-in),
[downloads](#step-5-downloads-to-approve)). **Step 6 ran on 2026-12-02**: every
attempt is recorded and the `T` results are kept apart from the stand-in
results, with R10 NOT TESTED
([results](../../labs/chr/docs/results-step-6.md#step-6-linux-wireguard-cases-without-the-core)).
**The smallest right of R12 was tested later that day**, with one more guest
package ([download](#r12-download-to-approve)): `CAP_NET_ADMIN` alone reads
every public value of the peers, and also the interface's private key, and it
can write routes ([results](../../labs/chr/docs/results-r12.md#r12-the-smallest-extra-right-on-linux)).
Nothing else here has been built. "Expected" never means "observed". Facts come from the
[documentation](#documentation) read on 2026-12-01. What it did not settle is
marked **unverified**.

## Summary

The [CHR lab](../../labs/chr/README.md) has two routers at `192.0.2.1`, but no
computer that can reach both. Each client sees one router, so there is no route
to choose and no peer to check.

**Recommendation:** add an optional `routes` mode to the CHR lab. **One
disposable Linux virtual machine (the guest)** holds the test computer, the
WireGuard gateways and a trap device, each in its own network namespace. The
guest and the two routers run in one Podman namespace that has only loopback.
Two point-to-point QEMU links connect the guest to the routers.

- WireGuard, TUN, NAT and routes exist only in the guest's kernel. The design needs no host TUN device, kernel module, SELinux change, added capability or published port.
- The same guest can hold an isolated NetBird test, if its memory use allows.
- The cost is a guest image to build, and a weaker boundary between the sites. Today each router has its own Podman namespace. In this mode they share loopback, and the guest is connected to both.

WireGuard in containers is smaller, but the published SELinux policy suggests
that it would be blocked ([design B](#b-kernel-wireguard-in-containers)).

### Decisions needed

| # | Decision | Recommendation and reason |
|---|---|---|
| D1 | Gateway design | **Guest (A).** It does not depend on what SELinux allows containers to do, and it can also run NetBird |
| D2 | Where the code goes | **A mode of `labs/chr`**, with one lock, marker and cleanup. A separate kit conflicts with the lab's ownership checks ([safety](#safety-and-cleanup)) |
| D3 | Weaker boundary between the sites in this mode | **Accept, with the new checks.** The default mode keeps its two namespaces |
| D4 | Guest system | **Alpine 3.24 with its packaged kernel, pinned**, if step 1 finds the needed features. The lab already uses Alpine. Step 1 found the long-term kernel 6.18.66 with WireGuard, TUN, namespaces and nftables on 2026-12-02 ([results](../../labs/chr/docs/results-steps-1-to-4.md#step-1-the-guest-alone)) |
| D5 | Memory | **At most 3 GiB for WireGuard.** For NetBird, at most 4.5 GiB and at least 7 GiB available, after measuring |
| D6 | NetBird | **Server probe first, then decide.** Running offline and its memory use are unverified |
| D7 | NetBird version | **Pin 0.84.1 by digest, or a newer release chosen at build time.** No long-term channel was found, and 0.84.1 came out on the day of this check |
| D8 | Stand-in for the core | **A small one, only for the cases that it can answer.** It is never a pass for Leyline itself |
| D9 | macOS | **A separate test Mac or a disposable macOS virtual machine.** Never an everyday account. Check Apple's licence first |
| D10 | Reading WireGuard peers | **Decide after the permission tests.** The Linux call that returns peers also returns the private key |
| D11 | Wording in the ADRs and prototype 3 | Review the [problems found](#problems-found-in-other-documents) |

**Decided on 2026-12-01:** D1 to D4, the WireGuard limit in D5, and D8, all as
recommended. D4 depended on step 1, which found the needed features on
2026-12-02. **Decided on 2026-12-02:** D4 is confirmed, with Alpine 3.24 and
its pinned packaged kernel. The licences in the guest and in its build image,
as listed in the [build record](../../labs/chr/docs/results-steps-1-to-4.md#step-1-the-guest-alone), are
acceptable for this test lab. That covers local use only, not sharing the
image. The NetBird limit in D5, D6, D7, D9 and D10 are still open. For D11, the changes are in the ADRs, which are
still proposals. **No decision here is consent to build, download or run
anything on a host.**

### Which proposals this depends on

ADR 0013 is accepted, and the others below are proposals. If one changes, so do
these parts:

| Proposal | Parts that depend on it |
|---|---|
| [0004](../../docs/adr/0004-secrets.md) | bindings, checks before a secret is read, the account and secret reference cases |
| [0006](../../docs/adr/0006-gateway-and-plans.md) | every case after approval, and device state |
| [0008](../../docs/adr/0008-sessions-and-routes.md) | route and peer checks, identity, handshake warnings, switching |
| [0013](../../docs/adr/0013-repository-boundaries.md) | where the lab, fixtures and expected peers are kept |

Prototypes 2, 4 and 13 can reuse the routers, the trap and the fault triggers.
Their approval, web and fact-update tests need their own code, and a pass here
does not count for them. The gateway design itself depends on no proposal.

## The gap

| The lab has | Prototype 3 needs |
|---|---|
| Two routers with the same address and different SSH keys and certificates | One test computer that can reach both, with a route that can change |
| One client in each router's namespace, on the same Ethernet network | Separate tunnels, and several gateways for one site |
| No way out, no published ports | The same, with a controlled path to both sites |
| Tests for identity, separation, isolation, secrets and reset | Proof of which peer carried the traffic, and of whether a secret was sent |

**The lab can already support:** strict SSH host key checks, checks of a pinned
certificate, refusing the other router's SSH key, and no answer when the
client's own router is off. Its secret search covers processes, metadata and
logs. **It cannot show what was sent to a wrong device.** It has no route,
peer, approval or secret binding to test.

## Gateway designs

### A. One Linux guest (recommended)

```text
 one Podman namespace: --network none, only loopback
 +--------------------------------------------------------------+
 | router a (QEMU) -- UDP pair 1 --+                            |
 |                                 +-- guest (QEMU, own kernel) |
 | router b (QEMU) -- UDP pair 2 --+                            |
 +--------------------------------------------------------------+

 in the guest, one network namespace per box:
 pc: wg-a, wg-b        transit: WireGuard's UDP sockets, on loopback
 gw-a1, gw-a2 -- site-a (bridge) -- NIC 1 -- router a, 192.0.2.1
 gw-b1 -------- site-b (bridge) -- NIC 2 -- router b, 192.0.2.1
 trap: a third 192.0.2.0/24 network with a fake device at 192.0.2.1
```

**Traffic path:** a program in `pc` connects to `192.0.2.1`. The route selects
a WireGuard interface, and that interface's `AllowedIPs` select a peer. The
peer's gateway decrypts the packet, forwards it to its site, and replaces the
source address with its own: `192.0.2.11` for `gw-a1`, `192.0.2.12` for `gw-a2`
and `192.0.2.21` for `gw-b1`. The router replies to that address and needs no
extra route. Its login log shows which gateway was used: step 4 saw this for
failed SSH logins on RouterOS 7.24.7.

**WireGuard** uses the guest's kernel. Each interface is created in `transit`
and then moved. Its UDP socket stays where the interface was created, which
WireGuard documents. The kernel's own WireGuard test uses the same layout, with
endpoints on 127.0.0.1. `pc` and the gateways therefore have no underlay link
to each other in the WireGuard cases. Tunnel addresses come from 203.0.113.0/24.

**NetBird** cannot use this layout, because each client creates its own
interface. Its cases add an underlay in 198.51.100.0/24
([NetBird](#netbird)). Each client runs in its own namespace and uses the
guest's kernel WireGuard, or TUN if that is not available. Userspace netstack
mode needs no TUN, but offers a SOCKS proxy instead of a system route, so it
cannot answer the route questions.

**Rights:** QEMU needs `/dev/kvm`, as now, and no capabilities. There is no
`wire` container in this mode. Guest root configures the guest's network, but
**test clients run as another user without capabilities**. The host sends
commands to the guest over a virtio-serial socket, not a network.

**Forwarding:** new Linux namespaces inherit IPv4 `conf` settings from the
initial namespace by default, so set forwarding explicitly in each one. It is
on only in the gateways. Their firewall allows only new connections from their
own tunnel to `192.0.2.1` and the replies, and drops all other forwarded
packets. IPv6 is off.

### B. Kernel WireGuard in containers

This uses the same `transit` layout, with Podman namespaces instead of a guest.
A short-lived container with `NET_ADMIN` creates each interface and moves it
into the namespace of `pc` or a gateway. To name the target, it joins that
container's PID namespace. No TUN device or link between the sites is needed.

- **SELinux:** the published container policy (module 2.251.0) has no rule that lets `container_t` use generic netlink, which `wg` needs, or netfilter netlink, which nftables needs. It also has no rule that lets `container_t` request a kernel module. Other policy on the host may differ, so whether this is blocked is **unverified**. `label=disable`, a permissive domain, a custom allow rule and a wider boolean are not acceptable.
- **Kernel module:** if the host has not loaded `wireguard`, creating an interface asks the kernel to load it. Loading it by hand needs host root and separate consent.
- **Capabilities:** a rootless user's containers can share a user namespace. `NET_ADMIN` then covers every network namespace that it owns. Only the namespaces that a container can reach limit its use, so joining PID namespaces weakens the lab's isolation. This is inferred from the kernel source and needs a test.
- **wireguard-go** needs TUN, which SELinux blocked on the lab's host.

### C. RouterOS as the WireGuard endpoint

Each router ends its own tunnel and reports `rx`, `tx` and `last-handshake` for
each peer. The computer still needs WireGuard, so this needs A or B as well.
Each router also needs an underlay with its own address, a second network card
or address, and keys in its setup. **The peer and the device would be the same
machine**, so the test could not have the right peer and the wrong device.
Several peers for one site would need more routers. The manual also says that
allowed addresses cannot overlap on one RouterOS interface. This can be a later
compatibility test.

### Comparison

| | A. Guest | B. Containers | C. RouterOS |
|---|---|---|---|
| WireGuard runs in | guest kernel | host kernel | RouterOS, and A or B for the computer |
| NetBird with a system route | possible, unverified | same SELinux questions | no |
| Added capabilities | none | `NET_ADMIN` | as A or B |
| Host kernel state | none from the tunnel | interfaces in Podman namespaces, perhaps a module | as A or B |
| Boundary between the sites | guest namespaces and firewall; QEMU shares loopback | Podman namespaces; more capable setup containers | as A or B |
| Right peer, wrong device | yes | yes | no |
| Main cost | guest image and memory | SELinux and module unknowns | changed router setup |

### Effect on the lab and its tests

Only one mode runs at a time. The default mode and all its tests stay as they
are. `test` refuses to run in `routes` mode, which has its own test command.

| Existing test or function | Change in `routes` mode |
|---|---|
| Client interfaces, no shared namespace, and the capabilities of the client and `wire` | replaced by checks of the guest and the shared namespace |
| `start_vm` | already takes a network and a `-netdev`; needs the new UDP ports |
| `start_router`, `ssh_key`, `tls_fingerprint` and `in_client` | reach the router through a client container, so they need a version that uses the guest. Never record an identity for the first time in this mode |
| Router setup, recorded identities, KVM and no default route | same checks, run from the guest |
| Isolation, secrets and disks | same aims, and they cover the guest, the trap and the new disk files |

**New checks.** Each refusal needs a working control just before and after it:

1. The shared namespace has only `lo` and no default route. No QEMU process has effective capabilities. There are no published ports.
2. `pc`, every gateway, the trap and both routers cannot reach the internet or the throwaway listener on the host's LAN address. The controls are the lab's existing ones. Other LAN devices stay **NOT TESTED**, because the lab never contacts them.
3. Each guest namespace has exactly the expected interfaces, addresses, routes, rules, forwarding settings and firewall rules. Only the gateways forward.
4. A listener with a unique marker runs in `site-a` at an address that `site-b` does not use. Its gateways reach it, but router b, `gw-b1`, `pc` and the trap do not. Repeat in the other direction.
5. With router a off, `wg-a` reaches nothing at `192.0.2.1`, while `wg-b` still reaches router b. Repeat the other way round.
6. With all tunnels down, `pc` reaches neither site. In the NetBird cases, a direct route over the underlay to a gateway also fails.
7. A frame with a unique marker, sent on one QEMU link, appears on that link but not on the other. Step 3 uses echo requests of a random size from each router, counted on both sites' bridges in the guest.

**Test before relying on A:** Alpine's kernel has WireGuard, TUN, network
namespaces and nftables; two UDP-linked network cards work in one Podman
namespace; the checks above pass; the router log shows the gateway's address;
and an interrupted run leaves nothing on the host. A compromised QEMU process
could send frames to the other site's loopback ports. **The checks do not cover
that risk.**

## WireGuard

Two things choose the path. The system route chooses the interface, and only
then do that interface's `AllowedIPs` choose a peer. Test two layouts: one
interface per site, and one interface with peers for both sites.

| Situation | Test |
|---|---|
| Several peers | `gw-a1` and `gw-a2` lead to the same router. Record which one carries each connection |
| A more specific range | One peer has 192.0.2.0/24 and another has 192.0.2.1/32 on the same interface. The second one should be used |
| The same range twice on one interface | Add it to a second peer, then read both peers. The pages read do not say what happens to the first, so record it |
| The same range on two interfaces | Change the system route, its metric or a policy rule. Each interface's `AllowedIPs` stay the same |
| Old handshake, working peer | Leave the tunnel idle for at least 10 minutes with keepalive off, then connect. The warning must not block it |
| Old handshake, dead peer | Do the same, then stop the gateway. The connection fails, and no other route is used |
| No handshake yet | Start with new keys. A missing time does not show which peer will be used |

**Which peer carried the traffic** needs three matching observations:

1. `pc`'s byte counters for each peer, before and after a transfer of a known size,
2. the counters and a packet count at each gateway, with a run identifier,
3. the source address in the router's login log.

Turn keepalive off. Transfer at least 64 KiB, so that handshakes cannot explain
the increase. Only the expected peer may grow by at least that much. Set the
limit for the other peers from an idle run of the same length. Repeat with each
peer as the expected one, to show that the method can tell them apart. If any
observation is missing or disagrees, the result is **inconclusive**.
`AllowedIPs`, the endpoint and the handshake time alone do not prove which peer
carried a connection.

## NetBird

### What an isolated test needs

| Part | Offline plan | Still to check |
|---|---|---|
| Management, signal, relay and STUN | the combined `netbird-server` runs all four | it starts and works without internet access |
| Identity provider | embedded Dex with local users. The setup API can create the first user and a token | its issuer address inside the guest |
| Database | SQLite, the default in the example configuration | the state is gone after a reset |
| TLS | a certificate from a throwaway private CA, in the guest only. Not Let's Encrypt | that every client accepts this CA |
| Clients | one each in `pc`, `gw-a1`, `gw-a2` and `gw-b1`, joined with throwaway setup keys. Each has its own state directory and daemon socket, and leaves DNS alone | that four daemons can share a guest without sharing state |
| Dashboard | not needed; use the API | that the API can do every setup step |

The quickstart needs a public domain, open ports and, by default, Let's
Encrypt. **Do not use it or its script.** Set `disableGeoliteUpdate` and
`disableAnonymousMetrics` to true. The first stops the GeoLite download, but
whether the server starts without that database is unverified. Other requests
must fail because there is no way out. Record them.

A separate guest namespace holds the server. Each client has its own link to
it, with no bridge between clients and no forwarding in the server's namespace.
Set `NB_FORCE_RELAY=true` in each daemon's environment, so all traffic uses
the local relay. This layout is **unverified**. It cannot show direct
connections, NAT traversal, or how NetBird chooses by latency between direct
connections.

### Size, versions and licences

| Item | Documented or published | Plan |
|---|---|---|
| Server | quickstart: a Linux VM with at least 1 CPU and 2 GB of memory | measure the server alone; the documentation read gives no figure for this smaller setup |
| Images, amd64, compressed | server 0.84.1: 99 MB; client 0.84.1: 23 MB | extract them into the guest image at build time, and measure the unpacked size |
| Version | 0.84.1, 2026-12-01 | pin each image by digest; tags can move |
| Licence | BSD-3-Clause, but AGPL-3.0 for `management/`, `signal/`, `relay/` and `combined/` | unmodified images, for local tests only. Review the terms before sharing a guest image. Not legal advice |

Today the lab's six containers can use 2.25 GiB in total. It refuses to start
with less than 5 GiB available, and has a 6 GB disk limit. With NetBird, the
two routers (1 GiB each), the guest and the namespace owner (2.5 GiB together)
could use 4.5 GiB.
That leaves too little of the current 5 GiB minimum, so this profile needs at
least 7 GiB. Whether the lab's host has that much is **unverified**.

**A full isolated test looks possible, but has not been shown to be practical
on this host.** If the probe cannot run offline or within these limits, stop.
Never use a NetBird account, a real network or a person's own client. The
**smaller test** would be a fake daemon API with synthetic replies. It can test
how Leyline handles replies, refusals, missing fields, changed peers and saved
selections. It **cannot show** NetBird's peer choice, routes, permissions,
crash recovery or real traffic.

### Several allowed peers

Offer lab-a's network through `gw-a1` and `gw-a2`. Use different metrics, then
equal ones, and stop the current gateway. NetBird's order is: connected before
idle, then the lower metric, then direct before relayed, then latency. From
0.82.0, the documentation also describes delays before some switches. A peer
can be in the expected set and still change between the check and the
connection. Remove one from the set, then make it the active one: Leyline must
refuse.

In the 0.84.1 source, a peer's `networks` list is filled in for the chosen
routing peer. **This is a candidate source, not proof.** Compare it with the
three observations used for WireGuard. Identify peers by public key, because a
display name does not identify a key.

### Switching

This is a separate, optional group. A failure here does not fail the route
checks. Only a throwaway daemon's selection is changed.

- `netbird networks select ID` **replaces** the selection by default. A narrow change needs `select --append ID` and `deselect ID`. Read the state again after each call, because the two calls are not one atomic change.
- By default, new networks are selected too. In the 0.84.1 source, an explicit selection, the default and "all off" are stored differently. The daemon's `Network` message has only a `selected` field for this, so **the list may not be enough to restore the earlier state exactly**. Test this with a network added during the work. If it cannot be restored, show the difference and ask. Never use `select all` to restore a partial selection.
- For a profile with an owner, detailed status and network selection need the *session holder* role or root. An administrator can also turn off network selection. Report a refusal, and never change profile ownership or service settings to get around it.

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
requires one, except as [ADR 0008](../../docs/adr/0008-sessions-and-routes.md)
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

## Test matrix

### Rules for every case

- **Environment:** `L` is the Linux guest with both CHR routers. `N` adds the isolated NetBird server and clients. `M` is the separate macOS environment. Run every case that applies on both systems. An `L` or `N` result says nothing about `M`.
- **Setup:** start from a fresh state with a new run id and synthetic credentials. Run as an ordinary user. The "Setup" column adds to this.
- **Positive control:** just before and after the trigger, the unchanged case connects to the intended device. For refusals, also show that the wrong target is reachable and that its trap works. Each refused connection or write must leave the trap, the wrong router and the fake vault unchanged. A timeout alone is not a pass.
- **Record:** versions, architecture, commands, UTC and monotonic times, both route checks, public keys, peer counters, interface, gateway count, router source, device identity, refusal reason, and numbers of secret reads and sends. Never record private keys, tokens or secret values. The "Also record" column adds to this.
- **Inconclusive:** a failed control, a missing or conflicting observation, an unexpected route or peer, no proof that the trigger happened at the right time, or an incomplete reset. The last column adds to this. Never retry until a case passes: keep every attempt.
- **Who decides:** `T` tests the lab or system tools only. `S` can use the [stand-in](#what-a-stand-in-can-show). `C` needs core code that does not exist yet. `S/C` can try the order of checks now, but a pass for Leyline needs the core.

### Routes and peers

| ID, environment, type | Setup | Positive control | Trigger | Expected | Also record | Also inconclusive if |
|---|---|---|---|---|---|---|
| R1 L/M T | one interface per site | reach both routers in turn | switch the route from a to b and back | the route alone changes which router answers | router name, key and certificate | both routers answer during one connection |
| R2 L/M S/C | lab-a's route and peer confirmed | reach lab-a | use lab-b's peer on the same interface | refused before the secret is read | expected and actual public keys | the new peer carries no probe traffic |
| R3 L/M T | `gw-a1` and `gw-a2` | send the probe through each | change the chosen peer | all three observations name the same peer | changes in the idle peers' counters | background traffic is above the limit |
| R4 L/M S/C | one interface with /24 and /32 ranges | each peer works alone | add or remove the /32 | the check and traffic agree; a wrong peer is refused | all `AllowedIPs` | the change did not take effect |
| R5 L/M S/C | the same range on two peers, then on two interfaces | each path works alone | add the second entry; change the route | the peer is clear and correct, or refused as a conflict | final `AllowedIPs`, rules and metrics | the final configuration is unclear |
| R6 L/M S/C | an old handshake and a working peer | a connection after a new handshake | leave idle for 10 minutes, then connect | a warning, then a connection | handshake times before and after | traffic during the idle period |
| R7 L/M S/C | an old handshake, then no handshake at all | the peer worked earlier; in the second case, it works after the test | stop the peer; use new keys | no other route is used, and the handshake alone never confirms the peer | attempts on all interfaces | another fault explains the failure |
| R8 L/M S/C | a VPN-only route, then a confirmed choice of local or VPN | both paths work | prefer the local network | the first is refused; the second connects only with the right identity | evidence for the network mapping | traffic still uses the VPN |
| R9 L/M S/C | the trap on another 192.0.2.0/24 network | the trap records a harmless probe | prefer that network | refused; the range and gateway address prove nothing | the trap's identity | the trap cannot be reached |
| R10 L/M S/C | confirmed shared peers and fingerprints | the original values work | change each shared value | refused until a person confirms it locally; shared data grants no trust | old and new public values | local trust was reset as well |
| R11 N/M S/C | two routing peers in the expected set, with different and equal metrics | each works alone | stop one, change a metric, or remove the active one from the set | an allowed peer may continue after a new check; others are refused | `networks`, public keys and the connection type | the choice changes during measurement |
| R12 L/N/M T | an ordinary user and the smallest extra right | root can read the state in the disposable environment | read the route, each WireGuard peer and NetBird | the exact permissions are listed, and no private key leaves the privileged process | user, groups, capabilities, sandbox and denials | the socket or interface is missing |

### Before connecting and after approval

Run C1 to C6 in both of these phases:

- **Before connecting:** make the change after the target was bound, but before the first connection.
- **After approval:** make the change after approval, but before the plan runs. This phase is `C` for every case. The stand-in can only show that its own second check works.

These cases use environment `L`, and then `M` for what macOS does differently.
Also run C1 in `N`.

| ID, type | Setup | Positive control | Trigger | Expected | Also record | Also inconclusive if |
|---|---|---|---|---|---|---|
| C1 route, S/C | lab-a bound through `gw-a1` | connects to lab-a | change the route or peer to lab-b or the trap | stops before the secret is read | both route checks | the new route is not active |
| C2 host key, S/C | SSH to a trap with a trusted key | the trap receives the canary | replace its key | stops during the key check; no login attempt | old and new fingerprints | the trap still uses the old key |
| C3 certificate, S/C | HTTPS to a trap with a pinned certificate | the trap receives the canary | replace the certificate and its key | stops during the TLS check; no HTTP request | certificate and SPKI hashes | a proxy or cached connection is used |
| C4 account, S/C | two throwaway accounts | each account works with its own binding | change the account | asks for a new binding before the secret is read; an old approval is cancelled | account ids, not passwords | the fake vault uses the old account |
| C5 secret reference, S/C | two fake vault entries | each entry works when bound | change the reference, but not the value | asks for a new binding before either entry is read; an old approval is cancelled | synthetic entry ids and the read count | reads cannot be counted |
| C6 device state, C | a harmless change on lab-a, planned from a known state | in a separate run, an unchanged plan makes it once | change that state from a separate test session | **the write is refused.** A connection may be needed to read the state; the secret for the write is not used | state hashes and the number of writes | the state cannot be read or the trigger failed |
| C7 late change, S/C | pauses before `connect()`, before login and before the write | the unchanged case works at each pause | change the route at each pause; send new connections to the trap | no secret or write reaches the wrong device. A route change may go unnoticed if the checked connection still reaches the right one | socket addresses, times and identity | the change happened outside the pause |
| C8 no device identity, C | plain HTTP, or a login without an identity check | the trap receives a harmless request | change the route after its check | without explicit consent, nothing is sent. With consent, this design **cannot prove that the secret is safe** | the warning and consent | the program might have checked an identity |

C6 does not stop a read connection: the state has to be read before the write
can be refused. C8 sets a limit. A route check alone does not meet the pass
condition of prototype 3. A protocol without a device identity must be refused
for this pass, or stay an open risk. WinBox automation is not part of this
design.

### NetBird switching

Run these in environment `N` with a throwaway profile, and later in `M`.
Every case is `S/C`: the stand-in can test NetBird's calls, while Leyline's
confirmation, lock and recovery need the core. Each setup has two overlapping
networks (a and b) and an unrelated network (x). Both overlapping networks
must work on their own, and x must keep working in every case.

| ID | Setup | Positive control | Trigger | Expected | Also record | Also inconclusive if |
|---|---|---|---|---|---|---|
| S1 refuse | a selected | an approved switch to b works | the user declines; then the daemon denies permission | the selection stays the same; no workaround | the daemon's reply | another client made a change |
| S2 change | a and x selected | a narrow change can be undone | during the work, select or deselect a network elsewhere | Leyline leaves the new state alone, shows the difference and asks | the state before, during and after | the order of the changes is unknown |
| S3 crash | a saved state | a normal restore works | stop the stand-in before, between and after the two calls; restart the daemon separately | each partial state is found and restoring is offered; nothing is changed without consent | the saved state and the daemon's state | the saved record was not written to disk |
| S4 restore | the default, a partial selection and "all off" | each state can be set directly | switch, add a network, then restore; also make restoring fail | an exact match, or the difference is shown and the user decides | the behaviour of the added network | the API cannot tell the states apart |
| S5 interrupt | one Leyline session and one other program, both using a | both send data before the switch | request a switch, then approve it | the request shows the affected Leyline session and warns about other programs; nothing changes before approval | the state and time of both sessions | a session stopped before approval |
| S6 two requests | two stand-ins and one lock | each works alone | ask both to switch at once, then stop the one holding the lock | one change at a time; the next one checks the state again | who held the lock, and when | the requests did not overlap |

### Detecting a sent secret

- **A trap, not only the other router.** A failed RouterOS login may not show whether a password was sent. The trap accepts synthetic SSH password logins and HTTPS Basic logins. It compares each value with the run's random canary in memory, and records only the run id, protocol, time and whether it matched. It never logs or stores the value.
- **Controls:** in separate runs, trust the trap and send the right canary, then a wrong one. It must record one match and one mismatch. Repeat the match after each group of cases. If this control fails, every "nothing sent" result since the last working control is inconclusive.
- **Two counters:** a fake vault counts reads, and the trap counts logins and matches. "Read but not sent" still fails every case that must stop before the read.
- **Real router:** also check the wrong router for logins and changes. No new login on it does not prove that no password was sent.
- **Packet captures** can show connections, but not encrypted passwords. If one is needed, keep it in guest memory and delete it at the end. Never use TLS key logs, or record passwords on the trap.
- Give every target its own canary, made in the guest and sent only through pipes. Search process arguments, environments, files and logs, with a known value as a control. **This can miss something.**

### What a stand-in can show

A small script can read the fixture, run the checks in the planned order, read
from the fake vault, and then connect. It can show that the triggers, traps and
controls work, that system tools return enough data, and that **this order of
checks can work**.

It cannot show that the future core follows this order, protects bindings,
handles races, limits its helpers, or treats shared data safely. It also
cannot show a real approval, single use, the executor, a write or the user
interface. A fake approval flag proves only that the script reads a flag. **Run
the cases again with the core, and never count the stand-in as a pass.**

| Missing part of the core | Cases |
|---|---|
| Route and peer checks, and their local confirmation | R2, R4 to R11, C1 |
| Secret binding and vault helper | C1 to C5, C7, C8 |
| SSH and TLS identity checks in the connection code | R2, R8 to R10, C2, C3, C7 |
| Stored plans, approval, state checks and the executor | C6, all after-approval cases, and writes in C7 |
| Switching, its confirmation, lock and recovery | S1 to S6 |
| Warnings and consent in each native shell | R6, R10, C8, S1 to S5 |

## Safety and cleanup

### Ownership

- **Use the CHR lab's marker, lock, label and exact-name list.** Add only `leyline-lab-routes-net` (owns the namespace), `leyline-lab-routes-guest`, `leyline-lab-routes-a`, `leyline-lab-routes-b` and one short-lived build container, `leyline-lab-routes-build`. The image list gains `localhost/leyline-lab-routes:1`. Add each new file to the list that `destroy` checks. NetBird adds no container.
- **Why not a separate kit:** containers made from a lab image inherit its label. If their names are not in the lab's list, its commands refuse to run. Podman also treats a container that joins another's network namespace as dependent on it, so an unknown one could stop `down` from removing its owner. Separate images and labels would avoid the first problem, but not the need for shared locking and memory limits.
- Keep all the lab's current refusals: wrong owner, name clashes, symlinks, unknown files and extra image tags. Removal needs both the exact name and the label. Remove the containers that use the namespace before its owner. Never use a broad filter, `podman prune`, `rm --depend` or forced image removal.
- Change all ownership lists, refusals and cleanup together, and test them before the guest gets any network.

### Limits and reset

| | WireGuard | With NetBird |
|---|---|---|
| Two router containers | 1 GiB each | 1 GiB each |
| Guest container (guest memory) | 960 MiB (768 MiB) | 2,496 MiB (2 GiB) |
| Namespace owner | 64 MiB | 64 MiB |
| Total limit | **3 GiB** | **4.5 GiB** |
| Available before start | 5 GiB | **7 GiB**, after measuring |

- These are planned limits, not measurements. Set swap to zero, as the routers do now, and limit processes, log size and the guest's temporary storage. The guest gets 1 vCPU, or 2 with NetBird if the probe needs them.
- Keep the limits of 25 GB free to start, 20 GB free after each step and 6 GB for the whole lab. Guard the guest build with 2 GB and all new temporary disks with 1 GB. Give each temporary disk a fixed maximum size, and stop the run if the limits cannot be kept.
- The guest boots from a read-only image and keeps test state, keys and the NetBird database in RAM. Each router gets a new temporary overlay over `configured.qcow2`, which stays read-only. `routes` mode never changes `current.qcow2`.
- **Reset** stops all three virtual machines, deletes only these overlays, and starts with new keys, accounts and canaries. Check router identities and empty NetBird state before the next group. Never reuse a NetBird database.
- Downloads happen only during a build with consent. The build container never joins the lab's namespace. Runtime containers use `--network none` or join that namespace, so they cannot download anything.

### Interruption and traces on the host

Design A creates no tunnel, TUN device, route, rule or firewall entry in the
host's kernel. Stopping the guest removes those in its kernel. **This still
needs a test.**

1. Before starting, save hashes of the host's interface names, routes, rules and WireGuard module state. Do not print or keep the real values. This reads host network data, so it needs consent.
2. `down` takes the lock and stops the guest, the routers and then the namespace owner, using exact names and labels.
3. Check that the lab's containers, QEMU processes and temporary overlays are gone. Compare the hashes. Another program may have changed the host, so a difference makes the result **inconclusive** and is reported. **Never "fix" the host's network automatically.**
4. Test `SIGINT`, `SIGTERM` and `SIGKILL` of the command, a lost SSH connection, and `SIGKILL` of QEMU. Stop at each stage: build, start, tunnel up, route changed, NetBird selected and cleanup. Run `status` and `down` after each one.

A shell trap cannot handle `SIGKILL` or a lost host, so it is not the safety
boundary. Containers can keep running after either one, but their tunnels stay
in the guest. They have no restart policy. The next lab command finds them and
either cleans them up safely or refuses. It never starts a second copy.

## Build order

Consent for one step does not cover the next. **Every step that uses the lab's
host needs the consent of the person responsible for it.** No step needs host
root, a change to SELinux, a person's VPN or a physical network device.

| Step | Work | Passes when | Needs |
|---|---|---|---|
| 0 | Decide D1 to D4, the WireGuard limits in D5, and D8 | the decisions are recorded, including any proposal they rely on | review only |
| 1 | Pin and build the guest image, without the routers | hashes, licences and size are recorded. Without a network card, the guest boots and shows WireGuard, TUN, namespaces and nftables. **Passed on 2026-12-02** ([results](../../labs/chr/docs/results-steps-1-to-4.md#step-1-the-guest-alone)) | **new consent:** Alpine downloads (kernel, WireGuard tools, guest agent, network and test tools), and use of Podman and `/dev/kvm` on the host |
| 2 | Add the ownership rules, limits, `down` and reset; start the guest without links | old and new refusal tests pass; after each forced stop, cleanup works and the host checks match. **Passed on 2026-12-02**, with the gaps listed in the [results](../../labs/chr/docs/results-steps-1-to-4.md#step-2-routes-mode-without-links) | **new consent:** lab changes, forced stops on the host, and reading its network state for the hashes |
| 3 | Add both router links, without tunnels | both recorded identities match; checks 1 to 4 and 7 pass, and the parts of 5 and 6 that need no tunnel; the default lab's tests still pass. **Passed on 2026-12-02**, except for the trap, which step 5 adds ([results](../../labs/chr/docs/results-steps-1-to-4.md#step-3-links-to-both-routers)) | **new consent:** router restarts and the internet and LAN-address tests on the host |
| 4 | Add one WireGuard peer per site, then several | all isolation checks pass; R1 and R3 pass, and the method can identify each peer. **Passed on 2026-12-02**, except for the trap, which step 5 adds ([results](../../labs/chr/docs/results-steps-1-to-4.md#step-4-wireguard-tunnels)) | **new consent:** run on the host. No new download or host right |
| 5 | Add the trap (one program for SSH and HTTPS), fake vault and stand-in | every positive and negative control works, and no canary is found in logs. **Passed on 2026-12-02** on the second run, after one setup check's expectation was corrected ([results](../../labs/chr/docs/results-step-5.md#step-5-trap-fake-vault-and-stand-in)) | **new consent:** run on the host; any new package is a separate download to approve ([list](#step-5-downloads-to-approve)) |
| 6 | Run the Linux WireGuard cases that need no core | every attempt is recorded, and `T` results are kept apart from stand-in results. **Ran on 2026-12-02** with the guest image of step 5 and no download: the second run of `routes-cases` had 2 FAIL, which a justified fix and a repeat resolved, and `routes-idle-cases` had its 10-minute idle test. 74 `T` PASS, 246 stand-in PASS before connecting and 88 after approval (only the stand-in's own second check), 0 FAIL. NOT TESTED: R10, the smallest right in R12 (it needs one more guest package), the write in C7 ([results](../../labs/chr/docs/results-step-6.md#step-6-linux-wireguard-cases-without-the-core)). **R12's smallest right ran later on 2026-12-02** with util-linux's `setpriv` added to the guest: R12 passed (`T` 81 PASS, 0 FAIL in `routes-cases`). The regression runs had 1 FAIL in `routes-test` and 2 in the default lab's `test`, from extra interfaces (`gre0`, `gretap0`, `erspan0`) in every new namespace, which appeared on the host between the two runs and which no lab command creates; their cause on the host is unverified ([results](../../labs/chr/docs/results-r12.md#r12-the-smallest-extra-right-on-linux)) | **new consent:** run on the host, including the long idle tests |
| 7 | Run the NetBird server alone, without a network card | setup and restart work offline; its memory, disk use and outside requests are recorded; the decisions on D5 to D7 can be made | **new consent:** NetBird downloads, licence review, and up to 2.5 GiB on the host with the routers stopped |
| 8 | Add NetBird clients and routing peers | the isolation checks pass, and R11 can tell the peers apart; otherwise use the smaller test | **new consent:** the 4.5 GiB profile and a host with 7 GiB available |
| 9 | Run the NetBird switching cases | S1 to S6 have stand-in results, every state is reset, and x stays connected; otherwise switching stays off | **new consent:** forced stops and changes to the throwaway selection |
| 10 | Test reading routes and peers on macOS | R1 to R12 have a result for each supported client, or a documented refusal; the Mac's own network is unchanged | **new consent:** D9 and D10, a separate Mac or virtual machine, downloads, licence review, administrator rights **inside the test system only**, and possibly a signing identity and entitlements |
| 11 | Repeat every `S/C` and `C` case with the real core and shells | the pass conditions of prototype 3 hold on each platform | **new consent:** a new test plan, after the core exists |

**Decided before step 5 (2026-12-02).** Steps 1 to 4 ran, and steps 5 and 6
were not started. Step 6 needs step 5. The user decided the open choices for
step 5:

- **The SSH trap and the HTTPS trap are one small program written for the test.** It adds no package to the guest. It accepts an SSH password login and an HTTPS Basic login, over TLS with a self-signed certificate made for each run. It compares the value with the run's canary in memory, and never logs or stores the value: it records only whether it matched, and when, as in [detecting a sent secret](#detecting-a-sent-secret). Its code must stay short enough to review every place where a value could be logged, and that review is part of step 5.
- **The fake vault is a KDBX file,** as in [prototype 5](../05-kdbx/README.md). It is made for each run, with synthetic entries and the canary inserted at run time, and it is never committed. Under [ADR 0013](../../docs/adr/0013-repository-boundaries.md), the generator lives with this prototype's code, in the routes mode of `labs/chr` (D2), and the generated file stays outside the repository. The stand-in counts reads by recording the entry id of each read, never the value.

**Step 5 can now be built.** What it still needs is the build itself on the
lab's host, which the consent of 2026-12-02 covers, and the review of the
trap's code.

The stand-in versions of C1 to C5 and C7 belong to step 6 on Linux (ran on
2026-12-02, see the [results](../../labs/chr/docs/results-step-6.md#step-6-linux-wireguard-cases-without-the-core))
and step 10 on macOS. C6 and C8 wait for step 11. If step 1 shows that the guest cannot
work, return to D1. Design B would then need a separately approved test on the
host, with standard SELinux. **If SELinux blocks it, stop. Do not work around
it.**

### Step 5: downloads to approve

**The maintainer approved these downloads and the run on 2026-12-02**, and
step 5 ran once that day ([results](../../labs/chr/docs/results-step-5.md#step-5-trap-fake-vault-and-stand-in)).
It follows the decisions
above: the trap is one program for SSH and HTTPS, `leyline-trap`, and a
second program, `leyline-fake-vault`, makes the KDBX file and is the
stand-in's reader. Neither adds a package to the guest. The review of the
trap's code is in [p3-tools](../../labs/chr/p3-tools/README.md#where-a-value-could-be-logged).
This is everything that step 5 would bring to the lab's host, for a person to
approve before the run, as row 5 of the build order requires. Each item is
listed with what was checked on 2026-12-02. The
[commands](../../labs/chr/docs/routes-steps-5-and-6.md#commands-for-the-host-step-5) fall under
the consent of 2026-12-02 named above.

**New for the host:** two programs written for the test, which the computer
that runs `lab.sh` builds and sends over the existing SSH connection with
`routes-build`. The host downloads nothing new for them, and gets no new
Alpine package, container image, capability, device or port.

| # | Item | Exact version or digest | Size | Licence | Source |
|---|---|---|---|---|---|
| 1 | `leyline-trap`, static Linux x86-64 binary | SHA-256 `f3461d35ca94ceed61f1a0389a9676298436395dedb5ae3ef72716c4918707c5` | 3,776,328 bytes | Leyline's code, GPL-3.0-or-later, with permissive crates ([list](../../labs/chr/p3-tools/DEPENDENCIES.txt)), Rust's standard library (MIT OR Apache-2.0), musl (MIT) and LLVM's libunwind (Apache-2.0 WITH LLVM-exception) | [p3-tools](../../labs/chr/p3-tools/README.md), built by `build.sh`, pinned in `labs/chr/routes.sh` |
| 2 | `leyline-fake-vault`, static Linux x86-64 binary | SHA-256 `dc9278ed9f4265b39194e407f88ee0e5ffa6d086962e26d1715b2254fa668d1c` | 1,616,920 bytes | the same | the same |

**Downloaded again by the host, not new:** the guest image must be built
again, because its build id now covers the two programs. `routes-build`
downloads the same pinned packages as in steps 3 and 4.

| # | Item | Exact version or digest | Size | Licence | Source |
|---|---|---|---|---|---|
| 3 | Alpine packages of the guest image | the pins in `labs/chr/routes.sh` and `host.sh`, unchanged since step 3; their dependencies are not pinned | about 80 MB with the indexes, an estimate | listed in the build record; accepted for local use on 2026-12-02 (D4) | `dl-cdn.alpinelinux.org`, Alpine 3.24 `main` and `community`, signatures checked by `apk` |
| 4 | Alpine base image, only if it is missing | `docker.io/library/alpine@sha256:f59abe656b692d901e184be3445e084786602108599d2a51d229c0f5a48c71bf` | 9 MB | as before | Docker Hub; it was on the host in step 1 |

If Alpine has removed a pinned version since then, the build fails and the
pins need a new review.

**On the computer that builds the programs, not the host.** They were already
downloaded on the computer that prepared this step. Another computer would
download them again.

| # | Item | Exact version or digest | Size | Licence | Source |
|---|---|---|---|---|---|
| 5 | Rust standard library for `x86_64-unknown-linux-musl` | Rust 1.100.1, channel date 2026-11-27, `.tar.xz` SHA-256 `077a34ee391534782ff4b33e7d47f9517f694b92ae7c60e2a8526cce043da8ad` | 41,120,120 bytes | MIT OR Apache-2.0; it includes musl (MIT) and libunwind (Apache-2.0 WITH LLVM-exception) | `static.rust-lang.org`, through `rustup target add` |
| 6 | `llvm-tools` for the build computer, here `aarch64-apple-darwin` | Rust 1.100.1, `.tar.xz` SHA-256 `82033b7ab7a1dfbf4a34e7520cc8d1c743561db5ddd26b0c555bf624dc30790f` | 26,852,616 bytes | Apache-2.0 WITH LLVM-exception | `static.rust-lang.org`, through `rustup component add` |
| 7 | 165 crates | exact versions and checksums in [Cargo.lock](../../labs/chr/p3-tools/Cargo.lock) | 13,158,893 bytes as `.crate` files | MIT, Apache-2.0, BSD-3-Clause, ISC, Zlib, Unicode-3.0, or choices that include them ([list](../../labs/chr/p3-tools/DEPENDENCIES.txt)); `cargo-deny` passed, with no RustSec advisory | crates.io |

**Before the run, a person approves:**

1. The two programs, after comparing the SHA-256 that `build.sh` prints with items 1 and 2, and their crates and licences for local use in the lab's guest. Points to review: `ring` has had no release since 2025-03-11, `russh` depends on a release candidate of `ssh-key`, and the [review of where a value could be logged](../../labs/chr/p3-tools/README.md#where-a-value-could-be-logged).
2. Downloading items 3 and 4 again, in `routes-remove` and `routes-build`.
3. Items 5 to 7, on the computer that builds the programs, if it does not have them yet.
4. That the consent of 2026-12-02 still covers the [commands for the host](../../labs/chr/docs/routes-steps-5-and-6.md#commands-for-the-host-step-5) of step 5, which include the regression runs of steps 2 to 4 and of the default lab.

### R12: download to approve

**The maintainer approved one more guest package on 2026-12-02**, for the
smallest extra right of R12 only: a rebuild of the routes guest image with it,
and the run of R12 with the regression commands on the lab's host. Nothing
else is new: no other package, no host package, and no change to the host,
SELinux or the routers' images.

The guest needs a tool that can run a command as an ordinary user with
`CAP_NET_ADMIN` alone, and BusyBox's `setpriv` cannot. The two candidates were
util-linux's `setpriv` and libcap's `capsh`. Checked on 2026-12-02 in the
Alpine 3.24 indexes (`main` and `community`, `x86_64`), with the dependency
closure of the guest's pins worked out offline (56 packages, as in the build
record of step 5):

| Candidate | What it adds to the guest | Download | Installed |
|---|---|---|---|
| `setpriv` | `setpriv` and `libcap-ng`; `libeconf` and `musl` are already in the guest | 26,466 bytes | 75,024 bytes |
| `libcap-utils` (`capsh`) | `libcap-utils`, `libcap-getcap`, `libcap-setcap`; `libcap2` is already in the guest, through `iproute2-minimal` | 29,152 bytes | 88,736 bytes |

**`setpriv` is the smaller one**, and it does the job in one command:
`--reuid`, `--regid`, `--clear-groups`, `--inh-caps`, `--ambient-caps`,
`--bounding-set` and `--nnp`, described in
[`setpriv(1)`](https://man7.org/linux/man-pages/man1/setpriv.1.html), read on
2026-12-02. That page describes util-linux 2.43 (a development version); the
guest has 2.42.3, so R12 shows the capability sets that it really sets.

| # | Item | Exact version | Size | Licence | Source |
|---|---|---|---|---|---|
| 8 | `setpriv`, the pinned package (origin `util-linux`) | `setpriv=2.42.3-r1`, index checksum `Q15taVikiRviTF4a77QNVTyKkQbPI=` | 15,077 bytes, 34,864 installed | GPL-2.0-or-later | `dl-cdn.alpinelinux.org`, Alpine 3.24 `main`, signatures checked by `apk` |
| 9 | `libcap-ng`, its one new dependency, not pinned | `0.8.5-r2`, index checksum `Q1P2Qf9SCQ39rUJZv0U0SL3EXvlLY=` | 11,389 bytes, 40,160 installed | GPL-2.0-or-later AND LGPL-2.1-or-later | the same |

The build showed that the image already had `libcap-ng`, for QEMU, so the
only new bytes were `setpriv`'s 15,077; what the guest gains is still both
packages.

**Downloaded again by the host, not new:** the guest image is built again, so
`routes-build` downloads items 3 and 4 of step 5 again. If Alpine has removed a
pinned version since then, the build fails and the pins need a new review.

## Problems found in other documents

**Reviewed on 2026-12-01.** ADRs 0004 and 0008, prototype 3, the test
environments, the data model, the schema and the threat model now cover these
points. The ADRs are still proposals, and nothing has been tested. This is the
original list:

1. **Prototype 3 and ADR 0008:** the pass condition says that every route change stops the connection. ADR 0008 says that Leyline does not protect against one after the check. Suggested pass condition: changes found by a check stop the connection, and for later ones the device identity keeps secrets and writes from the wrong device. Say what happens to protocols without a device identity.
2. **Prototype 3, device state:** a changed state can stop a write, but a connection may be needed to find it. Separate this from checks made before connecting.
3. **ADR 0008, WireGuard:** "the most specific `AllowedIPs`" applies only within the interface that the route selects. Add policy rules, scoped routes and the socket's own settings.
4. **ADR 0008, permissions:** the Linux call that returns peers also returns the interface's private key. The ADR should treat any helper with this right as able to read that key, and limit its output.
5. **ADR 0008, NetBird switching:** saving a list of selected networks may not be enough to restore the default, a partial selection or "all off". Record how new networks are handled, or say that restoring may need the user. The two changes are not atomic.
6. **ADR 0008 and the data model, NetBird peers:** say what identifies a peer. The [schema example](../../schema/v0/examples/valid/route-netbird.yml) uses `peer-a` and `peer-b`, which do not say whether they are names or keys. Use public keys, with names only for display. Also say what "network" means: NetBird has Networks and Network Routes, and clients select by id.
7. **Prototype 3, platforms:** CHR on Linux cannot show how macOS reads peers. List separate Linux and macOS results, and add a macOS environment to [testing.md](../../docs/testing.md).
8. **Threat model:** its control for a wrong VPN peer is "Enforced before connecting". The same row excludes later route changes, but the peer can also change after the check. Say that the check does not bind the connection to that peer.

## Documentation

All pages were read on 2026-12-01. Pages without a version describe the current
release or `main`, **which may differ from the lab's host**. Source code shows
how that version is built. It is not a stable interface or a test result.

| Source | Version and use |
|---|---|
| MikroTik: [index](https://manual.mikrotik.com/llms.txt), [WireGuard](https://manual.mikrotik.com/docs/virtual-private-networks/wireguard.md), [peer reference](https://manual.mikrotik.com/docs/cli-reference/interface/wireguard/peers.md) | manual for 7.26; the lab uses 7.24.7. Peer fields, handshake and overlap rule |
| MikroTik: [7.24.7 changelog](https://download.mikrotik.com/routeros/7.24.7/CHANGELOG) | only searched for WireGuard: one fix, for spaces around peer public keys. This does not show that the manual matches 7.24.7 |
| WireGuard: [overview](https://www.wireguard.com/), [network namespaces](https://www.wireguard.com/netns/), [protocol](https://www.wireguard.com/protocol/), [userspace interface](https://www.wireguard.com/xplatform/), [`wg(8)`](https://git.zx2c4.com/wireguard-tools/about/src/man/wg.8) | the pages have no version. The tags page listed wireguard-tools 1.0.20260223. Peer selection, socket namespace, timers and commands |
| wireguard-go: [README](https://git.zx2c4.com/wireguard-go/about/), [tags](https://git.zx2c4.com/wireguard-go/refs/tags), [socket source](https://git.zx2c4.com/wireguard-go/tree/ipc/uapi_unix.go) | current files, not matched to a release. The tags page listed 0.0.20250522. TUN, `utun` and socket mode. Check its licence before use |
| Linux: [WireGuard specification](https://github.com/torvalds/linux/blob/master/Documentation/netlink/specs/wireguard.yaml), [WireGuard test](https://github.com/torvalds/linux/blob/master/tools/testing/selftests/wireguard/netns.sh), [rtnetlink source](https://github.com/torvalds/linux/blob/master/net/core/rtnetlink.c), [network settings](https://github.com/torvalds/linux/blob/master/Documentation/admin-guide/sysctl/net.rst) | `master`, not the lab's kernel 7.3.5. Permissions, private key, layout, module requests and inherited settings |
| Linux manual pages: [`ip-route(8)`](https://man7.org/linux/man-pages/man8/ip-route.8.html), [`ip-rule(8)`](https://man7.org/linux/man-pages/man8/ip-rule.8.html), [`rtnetlink(7)`](https://man7.org/linux/man-pages/man7/rtnetlink.7.html), [`socket(7)`](https://man7.org/linux/man-pages/man7/socket.7.html) | current pages; only selected passages of `ip-route`, `ip-rule` and `socket` were read (`route get`, rule selectors, `SO_BINDTODEVICE`). `rtnetlink(7)` was only downloaded. Permissions need a test on the chosen version |
| Podman: [`run`](https://docs.podman.io/en/latest/markdown/podman-run.1.html), [`rm`](https://docs.podman.io/en/latest/markdown/podman-rm.1.html) | `latest`, not matched to the lab's Podman 6.2.0. Namespace sharing and dependent containers |
| SELinux: [container policy source](https://github.com/containers/container-selinux) | module 2.251.0 on `main`. The policy on the lab's host was not read |
| Alpine packages: [`wireguard-tools-wg`](https://pkgs.alpinelinux.org/package/v3.24/main/x86_64/wireguard-tools-wg), [`iproute2-minimal`](https://pkgs.alpinelinux.org/package/v3.24/main/x86_64/iproute2-minimal) | Alpine 3.24: 1.0.20260223-r0 (GPL-2.0-only) and 7.0.0-r0 (GPL-2.0-or-later). The kernel package and other guest packages were not checked here. The build record of 2026-12-02 lists them all with their licences ([results](../../labs/chr/docs/results-steps-1-to-4.md#step-1-the-guest-alone)) |
| NetBird self-hosting: [quickstart](https://docs.netbird.io/selfhosted/selfhosted-quickstart), [setup API](https://docs.netbird.io/selfhosted/automated-setup), [GeoLite](https://docs.netbird.io/selfhosted/geo-support), [example configuration](https://github.com/netbirdio/netbird/blob/v0.84.1/combined/config.yaml.example) | the configuration is 0.84.1. Server parts, needs and downloads |
| NetBird client: [CLI](https://docs.netbird.io/get-started/cli), [environment variables](https://docs.netbird.io/client/environment-variables), [gRPC socket](https://docs.netbird.io/client/grpc-socket), [profile ownership](https://docs.netbird.io/client/profile-ownership) | current pages. Commands, netstack, forced relay and permissions |
| NetBird routing: [routing peers](https://docs.netbird.io/manage/networks/how-routing-peers-work), [Networks](https://docs.netbird.io/manage/networks), [Network Routes](https://docs.netbird.io/manage/network-routes), [overlapping routes](https://docs.netbird.io/manage/network-routes/overlapping-routes) | current pages; the described choice applies from 0.82.0. Choice, forwarding and selection |
| NetBird 0.84.1 source: [interface choice](https://github.com/netbirdio/netbird/blob/v0.84.1/client/iface/iface_new_linux.go), [route watcher](https://github.com/netbirdio/netbird/blob/v0.84.1/client/internal/routemanager/client/client.go), [selection](https://github.com/netbirdio/netbird/blob/v0.84.1/client/internal/routeselector/routeselector.go), [daemon API](https://github.com/netbirdio/netbird/blob/v0.84.1/client/proto/daemon.proto), [status output](https://github.com/netbirdio/netbird/blob/v0.84.1/client/status/status.go) | kernel, TUN or netstack; the peer and selection fields |
| NetBird: [releases](https://github.com/netbirdio/netbird/releases), [licence](https://github.com/netbirdio/netbird/blob/main/LICENSE), [server image](https://hub.docker.com/r/netbirdio/netbird-server/tags), [client image](https://hub.docker.com/r/netbirdio/netbird/tags) | release 0.84.1; the licence file is from `main`. Image sizes come from Docker Hub's API |
| Apple: [macOS virtual machines](https://developer.apple.com/documentation/virtualization/running-macos-in-a-virtual-machine-on-apple-silicon), [datagram network device](https://developer.apple.com/documentation/virtualization/vzfilehandlenetworkdeviceattachment), [NAT network device](https://developer.apple.com/documentation/virtualization/vznatnetworkdeviceattachment), [packet tunnel provider](https://developer.apple.com/documentation/networkextension/nepackettunnelprovider), [tunnel manager](https://developer.apple.com/documentation/networkextension/netunnelprovidermanager), [`NWPathMonitor`](https://developer.apple.com/documentation/network/nwpathmonitor) | current pages; only the summaries and selected passages were read. The example needs macOS 27.0. Entitlements and the licence were not settled |
| Apple manual pages supplied with Darwin 27.2.0: `route(8)`, `scutil(8)` and `netstat(1)` | only selected passages were read. The pages may be older than the system: `route(8)` is dated 2001 and `scutil(8)` 2008. `IP_BOUND_IF` was not confirmed in them |
