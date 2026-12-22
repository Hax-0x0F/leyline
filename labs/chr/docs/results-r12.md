# CHR lab: results of R12

Part of [CHR lab](../README.md).

## Results

### R12: the smallest extra right on Linux

**Ran on 2026-12-02, over SSH: R12 passed, with every result of the smallest
extra right observed, and the regression runs had 3 FAIL** (1 in
`routes-test`, 2 in the default lab's `test`), all from extra interfaces in
new namespaces on the host, recorded and not fixed ([below](#the-fails-of-the-regression-runs-extra-interfaces-in-new-namespaces)). The guest image was built again with one more package,
util-linux's `setpriv` 2.42.3-r1, under the maintainer's consent of that day
([download](../../../prototypes/03-same-address/docs/build-order.md#r12-download-to-approve)).
Same host and versions as step 6: Bazzite 45 (x86-64, kernel 7.3.5, SELinux
enforcing), rootless Podman 6.2.0, QEMU 11.0.5 and RouterOS 7.24.7. The lab
was stopped at the start. No command was refused in a way that points to
SELinux. Its audit log was not read. The test needed no other new right.

**Every attempt**, with the times of the host (UTC). There was one attempt of
each command:

| # | Command | Time | Result |
|---|---|---|---|
| 1 | `preflight`, `status`, `host-hashes` | 20:49:19 to 20:49:21 | PASS: 35 GB free, no container, the lab's 689 MB |
| 2 | `routes-remove`, `routes-build` | 20:49:25 to 20:49:44 | PASS. Build id `7dd2b33febc2b3bbabed0f0ab5fd94005c923fa3e155ab9c59383419fc8c124e`, image `57f77c32a806` of 237,141,039 bytes (62,372 more than step 5's). `initramfs` 43,365,033 bytes, SHA-256 `7a21aa9334916c7c4b6fa4e9b5325b9306d203ee8ff9a926d21bc3f7c2cba191`; `vmlinuz` and the two programs unchanged. The record has 58 guest packages and 40 only in the image: `setpriv` is new, and `libcap-ng` 0.8.5-r2 moved from the image only (QEMU needs it) into the guest |
| 3 | `routes-check` | 20:49:44 to 20:49:49 | **PASS: 29 PASS, 0 FAIL**, the guest without a network card as before. New: `setpriv from util-linux 2.42.3`, and the two sets of capabilities below, already in the guest alone |
| 4 | `routes-up`, `routes-cases` | 20:50:03 to 21:02:55 | **PASS, exit 0**: `T` 81 PASS, 0 FAIL, 1 NOT TESTED (step 6: 61 PASS, 2 NOT TESTED; 20 checks are new); stand-in before connecting 204 PASS, 2 NOT TESTED; stand-in after approval 88 PASS; common 32 PASS, 2 NOT TESTED. About 12 min 34 s |
| 5 | `routes-test` | 21:03:09 to 21:06:51 | **1 FAIL**: 142 PASS, 1 FAIL, 2 NOT TESTED. The FAIL is "the shared namespace has only lo", see below. It ended with "FAILED. Still running", so routes mode stayed up until row 6 reset it |
| 6 | `routes-trap-test` | 21:06:51 to 21:08:59 | **PASS**: 84 PASS, 0 FAIL |
| - | diagnostic, not a result: reads over SSH outside `lab.sh` and its lock, with routes mode up: `podman exec --user nobody` in the shared namespace for `/sys/class/net`, `/proc/net/dev`, `fb_tunnels_only_for_init_net` (absent there) and the ifindex of `gre0` and `erspan0`, and `podman ps`; then `host-hashes` | between 21:08:59 and 21:09:33 | the links listed below; the hashes were the same as at the start |
| 7 | `down`, `host-hashes`, then the default lab: `up`, `test`, `down`, `status`, `host-hashes` | 21:09:33 to 21:12:20 | **`test` had 2 FAIL**: 60 PASS, 2 FAIL, 1 NOT TESTED. The FAILs are "client a (and b) has only lo and its own virtual Ethernet pair", see below. `test` ended with "FAILED. Still running", and the next `down` stopped the containers. `status` shows the three images and no container |

`faults.sh refusals` and `routes-idle-cases` were not run: the brief named
the other commands for this guest change. `routes-idle-cases` uses the helper,
whose two commands moved into `/run/p3/peers.sh`, and `routes-cases` used that
helper throughout.

#### The smallest extra right

Root in the guest started each command in `pc` with
`setpriv --reuid=4100 --regid=4100 --clear-groups --nnp` and, for the
capability, `--inh-caps=-all,+net_admin --ambient-caps=-all,+net_admin
--bounding-set=-all,+net_admin`, or `-all` in all three for the control. **The
sets the command saw** (from `/proc/self/status`, as uid, gid, groups, then
`CapInh`, `CapPrm`, `CapEff`, `CapBnd`, `CapAmb`, `NoNewPrivs`):

```text
capped   4100 4100 4100 0000000000001000 0000000000001000 0000000000001000 0000000000001000 0000000000001000 1
uncapped 4100 4100 4100 0000000000000000 0000000000000000 0000000000000000 0000000000000000 0000000000000000 1
```

`0x1000` is bit 12, `CAP_NET_ADMIN`, and nothing else. The gate passed, so
every result below counts.

| Read or write | uid 4100, `CAP_NET_ADMIN` alone | uid 4100, no capability (control) |
|---|---|---|
| `wg show wg-a transfer`, `latest-handshakes`, `allowed-ips` | **works**: 2 lines each, no private key in them | refused: `Unable to access interface: Operation not permitted`, exit 1, no output |
| `wg show wg-a dump` | **works, and its first line holds the interface's private key** (3 lines; equal to the key in `/run/wg`, compared in the guest) | refused, as above |
| `wg show wg-a private-key` | **works: the interface's private key** (compared in the guest) | refused, as above |
| `wg show interfaces` | `wg-a wg-b` | `wg-a wg-b` |
| `ip route get 192.0.2.1` | `192.0.2.1 dev wg-a src 203.0.113.1 uid 4100` | the same |
| `ip rule show`, `ip route show table all`, `ip -d link show wg-a` | 3 rules, 10 routes, the link's kind `wireguard` | the same counts |
| `ls /run/wg`, the directory of the key files | `Permission denied` (no `CAP_DAC_OVERRIDE`) | `Permission denied` |
| **write:** `ip route add 198.51.100.77/32 dev wg-a table 250` | **works**: the route was there; root removed it at once, and table 250 was empty afterwards | refused: `RTNETLINK answers: Operation not permitted`, exit 2 |
| the helper's query (`/run/p3/peers.sh`) | **works**: 11 lines (5 `allowed`, 3 `handshake`, 2 `iface`, 1 `now`), the same as root's answer apart from the time, gw-a1's public key in 3 lines, **no private key** | only `now` and the two `iface` lines, then `Operation not permitted`; no private key |

**What this shows.** On this kernel (6.18.66) and `wireguard-tools` 1.0.20260223,
`CAP_NET_ADMIN` alone is enough to read every public value that the helper
needs, and the helper's answer under it is the same as under root. **The same
right also returns the interface's private key** (`dump`, `private-key`), so
it is not a right that reads only public values: the helper still has to be
the only holder, and still has to keep the key out of its answer. **It also
allows writes** to the network state of its namespace, shown here by one route.
What protects the key files on disk is ordinary file permissions, not the
capability. Without the capability, the same uid reads routes, rules and
interface names, and nothing of the peers.

No private key left the guest: every output went to a file that only root
could read, and only counts, exit codes and comparisons were printed. The
canary search and the reset at the end of `routes-cases` passed as in step 6.

#### The FAILs of the regression runs: extra interfaces in new namespaces

`routes-test` found `erspan0`, `gre0` and `gretap0` next to `lo` in the shared
namespace, and the default lab's `test` found more than `lo` and the virtual
Ethernet pair in both clients' namespaces. That check does not print the links,
and the clients are gone, so that these were the same devices is an inference. In the shared namespace, a read with no change showed
`gre0` with ifindex 2 and `erspan0` with 4: they were there from the
namespace's start, right after `lo`. These are the fallback devices that the
kernel puts into every new network namespace while its GRE modules are
loaded. **The lab did not cause them**, as far as can be seen: the default
lab does not use the guest image at all, rootless Podman cannot load a module,
and no lab command creates a GRE link. `host-hashes` gave the same `links`
hash at the start (20:49:21), in the middle (21:09:34) and at the end
(21:12:20), so whatever changed on the host did so before the run started. In step 6 at about 15:00 the same checks
passed, so the change happened on the host between the two runs.
**Unverified:** that a GRE module is loaded on the host. The lab only reads
its own namespaces, and this was not looked up. Nothing was "fixed". The
checks stay as they are, and these runs stay FAILs.

#### Host, memory, disk

- **Host:** `host-hashes` at the end matched the start for all six parts, `links`, `routes4`, `routes6`, `rules4`, `rules6` and `wireguard`.
- **Memory:** `podman stats` showed about 273 MB for the guest's container and 167 MB for each router, as in step 6.
- **Disk:** the lab used 689 MB before and after, including images. The host had 35 GB free before and after.
- **Downloads:** the pinned Alpine packages of the guest image again, with `setpriv` and, now in the guest, `libcap-ng`.
- **Left on the host:** the stopped lab with its disks, and the images `leyline-lab-qemu:1`, `leyline-lab-client:1` and `leyline-lab-routes:1` (`57f77c32a806`). No container.

#### NOT TESTED

R12 for NetBird (step 8) and macOS (step 10). A helper started by a service
manager or with file capabilities (`setcap`) instead of `setpriv`. Whether a
narrower mechanism than `CAP_NET_ADMIN` (for example a seccomp or LSM filter on
the generic netlink command) could keep the private key from the helper.
Interruptions of the new part of R12.
