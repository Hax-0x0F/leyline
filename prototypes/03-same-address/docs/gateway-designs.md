# Prototype 3: gateway designs and WireGuard

Part of [Prototype 3: design for two devices with the same address](../README.md).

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
([NetBird](netbird.md#netbird)). Each client runs in its own namespace and uses the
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
