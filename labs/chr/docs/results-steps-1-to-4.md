# CHR lab: results of steps 1 to 4

Part of [CHR lab](../README.md).

## Step 4: WireGuard tunnels

This version adds the tunnels, the gateways' firewalls and the observations of
the carrying peer. The guest image was unchanged. It ran on 2026-12-02 over
SSH, on the same host and versions as step 2. The lab was stopped at the
start, and every command below exited with 0.

These commands ran in this order: `preflight`, `status`, `host-hashes`,
`routes-up`, `routes-test`, `down`, `host-hashes`, `faults.sh refusals`, `up`,
`test`, `down`, `status` and `host-hashes`.

| Test | Result |
|---|---|
| `routes-up`: both routers answer with their recorded identity, then the tunnels come up | PASS: about 9 s |
| `routes-test`, on the first run | PASS: 143 PASS, 0 FAIL and 2 NOT TESTED; about 3 min 52 s |
| Check 3 with tunnels: `pc`, `transit` and the gateways have exactly their links, addresses, sorted main routes, rules, forwarding (on only in the gateways), IPv6 off, and nftables rules (only in the gateways, exactly the table above) | PASS |
| R1: with the route on `wg-a`, `pc` sees lab-a with its recorded SSH key and certificate; on `wg-b`, lab-b; on `wg-a` again, lab-a | PASS |
| R3: the site's range is on `gw-a1`'s peer, then on `gw-a2`'s, then on `gw-a1`'s again, each time on exactly one peer | PASS |
| R3 with `gw-a1`, `gw-a2` and `gw-a1` again, and R1 with the route on `wg-b` (`gw-b1`): all three observations name the expected peer and only it | PASS: 4 × 6 checks |
| The gateway forwards only to 192.0.2.1: with a route to 192.0.2.50 through `wg-a`, `pc` does not reach site a's marker, which `gw-a1` itself reaches; `pc` still reaches 192.0.2.1 afterwards | PASS. The drop itself was not counted |
| Check 5 with tunnels: with one router shut down, its tunnel reaches nothing at 192.0.2.1, and the other tunnel still reaches the other router with its identity. Both ways | PASS |
| Check 6: with both of `pc`'s interfaces down, it reaches nothing at 192.0.2.1 and has no route to it; with them up again, it sees lab-a | PASS |
| The checks of steps 2 and 3, again, including the isolation checks with their controls, which now include `pc` reaching 192.0.2.1 through `wg-a` | PASS |
| The trap, and other devices on the LAN | NOT TESTED |
| After `down`: no container; no overlay; `configured.qcow2` of both routers unchanged (size, time and SHA-256); the host's network hashes match those at the start of step 3 | PASS |
| `faults.sh refusals` | PASS: 18 PASS and 0 FAIL |
| Normal lab tests: `up`, `test` and `down` | PASS: 62 PASS, 0 FAIL and 1 NOT TESTED (other devices on the LAN) |
| Several peers with overlapping ranges (R4, R5), old and missing handshakes (R6, R7), and interruptions while a tunnel is up | NOT TESTED: steps 6 and later |

- **Observations:** in each of the four runs, the expected peer grew by 89,232 to 89,420 bytes received and 90,364 to 90,512 bytes sent in `pc`, and its gateway counted 94 packets. Every other peer and gateway grew by 0. The idle run of 12 s showed at most 32 bytes for one peer and no packets, probably a WireGuard keepalive after the earlier traffic, which is sent even with persistent keepalive off. This is not verified.
- **Router log:** RouterOS 7.24.7 logged each failed login with the gateway's address, as the design expected but had not verified.
- **Memory:** `podman stats` showed about 273 MB for the guest's container and 167 to 170 MB for each router.
- **Disk:** the lab used 681 MB before and after, including images. The host had 35 GB free.
- **Left on the host:** the stopped lab with its disks, and the images `leyline-lab-qemu:1`, `leyline-lab-client:1` and `leyline-lab-routes:1`. No container and no untagged image has the lab's id.

## Step 3: links to both routers

This version adds both routers to routes mode, the guest's network and the
client tools in the guest. It ran on 2026-12-02 over SSH, on the same host and
versions as step 2. The lab was stopped at the start.

These commands ran in this order: `preflight`, `status`, `host-hashes`,
`routes-up` (refused the image of step 2), `routes-remove`, `routes-build`,
`routes-check`, `routes-up`, `routes-test`, `down`, `faults.sh refusals`, then
`up`, `test` and `down` three times, and `host-hashes`. The rows below say
which runs failed and why.

| Test | Result |
|---|---|
| `routes-check` with the new image: the four new pins are in the guest's package database | PASS: 22 PASS and 0 FAIL |
| `routes-up`: both routers answer a gateway in the guest with their recorded SSH key and certificate | PASS: after 1 to 15 s; the command took about 10 s |
| `routes-test`, run once after all the fixes below | PASS: 99 PASS, 0 FAIL and 2 NOT TESTED |
| Check 1: the shared namespace has only `lo`, no route, only the four UDP link sockets on 127.0.0.1 and no TCP socket; no QEMU process and no `sleep` has capabilities; each container has its limits, no published port, and `/dev/kvm` as its only added device | PASS |
| Check 3: the guest has exactly the expected namespaces, and each one, including the guest's own, has exactly its links, addresses, main routes, rules, forwarding off, IPv6 off and no nftables rule | PASS |
| A test client runs as `nobody` with no permitted, effective or ambient capabilities | PASS |
| Identities: `gw-a1`, `gw-a2` and `gw-b1` each see their router with the recorded SSH key and certificate | PASS |
| Check 4: each site's gateways and router get that site's marker at 192.0.2.50; the other site's gateways and router get their own marker instead, and `pc` gets none | PASS |
| Check 5 without tunnels: with one router shut down, its gateway reaches nothing at 192.0.2.1, while the other gateway still sees its router; then the router starts again with its identity | PASS, both ways |
| Check 6 without tunnels: `pc` reaches nothing at 192.0.2.1 | PASS. `pc` has no link yet, so this has no control |
| Check 7: 10 echo requests of a random size (1,000 to 1,399 bytes) from each router to its first gateway are counted on its own site's bridge, and none on the other bridge | PASS, both ways |
| Check 2: the host reaches the internet and a listener on its LAN address (controls). `pc`, every gateway, both markers and both routers reach neither. Each namespace with a link reaches its router, and each router fetches its marker, just before and just after these checks | PASS |
| The trap in check 2, check 4 and later steps | NOT TESTED: step 5 adds it |
| Other devices on the LAN | NOT TESTED: the lab never contacts them |
| Reset: a file in the guest and a note on each router are gone after the reset | PASS |
| After `down`: no container; both `routes.qcow2` overlays are gone; `configured.qcow2` and `current.qcow2` of both routers have the same size, time and SHA-256 as at the start | PASS |
| `faults.sh refusals` again, now with the routers in routes mode | PASS: 18 PASS and 0 FAIL |
| Normal lab tests: `up`, `test` and `down` | PASS on the third run: 62 PASS, 0 FAIL and 1 NOT TESTED (other devices on the LAN) |
| The first two runs of the normal `test` | inconclusive, see below |
| The host's network hashes at the end match those at the start | PASS |
| Interruptions of the router start, and of `routes-test` | NOT TESTED in this step |

**Two runs of the normal `test` broke off.** Both times the command on the host
ended without its last lines, while the local SSH client kept waiting. The
host showed no session for it, so the SSH connection had been lost. The host's
journal showed no out-of-memory kill, and its memory pressure was zero. A
200-second SSH connection with keepalives then stayed up. `lab.sh` now sends
SSH keepalives every 15 s and gives up after 4 missed answers. The third run,
with keepalives, passed. The cause of the lost connections is **unverified**.

Faults of the scripts were found on the host and fixed before the results
above. The guest does not load `virtio_net` by itself. A variable had the
wrong case. BusyBox's `setpriv` cannot change the user. `sshpass` needs
`/dev/pts`, which the guest did not mount. The expected order of the
capability lines was wrong, and the guest's own `lo` is off. In the first
complete `routes-test`, every check that needs a router login failed. That run
showed the isolation checks for the routers as PASS without a working control,
so the controls now run just before and after them.

- **Guest image:** build id `3580fd84ee2d761601b8a4d25083c6866726574640e4aae0048b5aa0ed41043a`, image `80a71f8291cb` of 229,266,517 bytes, `initramfs` of 40,925,229 bytes with SHA-256 `d071aa4cc72006cd11989885634f68e6073864831bf0e45ac45c2cfe7dad9b88`. `vmlinuz` is unchanged.
- **Memory:** `podman stats` showed about 260 MB for the guest's container, 167 to 169 MB for each router and 0.3 MB for the namespace owner. The guest saw about 541,000 KiB available of 736,924 KiB.
- **Disk:** the lab used 666 MB before and 681 MB after, including images. The host had 35 GB free before and after.
- **Time:** `routes-test` took about 1 min 40 s.
- **Left on the host:** the stopped lab with its disks, and the images `leyline-lab-qemu:1`, `leyline-lab-client:1` and `leyline-lab-routes:1`. No container and no untagged image has the lab's id.

## Step 2: routes mode without links

This version adds routes mode, socat in the guest image and the image's build
label. It ran on 2026-12-02 over SSH, on the same host and versions as step 1
below: Bazzite 45 (x86-64, kernel 7.3.5, SELinux enforcing), rootless Podman
6.2.0, QEMU 11.0.5 and RouterOS 7.24.7. Every command started with the lab
stopped, unless a row says otherwise.

| Test | Result |
|---|---|
| `routes-build` and `routes-up` with the guest image of step 1 report that it has other pins or scripts, and change nothing | PASS |
| `routes-remove`, then `routes-build`: the new record differs from step 1 only by the package `socat=1.8.1.3-r0` under `image only:` | PASS |
| `routes-check` with the new image, twice | PASS: 18 PASS and 0 FAIL each time |
| `routes-up`: the guest answers on the control channel | PASS: after 0 to 1 s; the command took about 3 s |
| `routes-test` | PASS: 18 PASS and 0 FAIL |
| In `routes-test`: the namespace owner has only `lo` and no route; the guest's container uses its namespace; neither main process has capabilities; Podman reports their memory, swap and process limits, a read-only root, no added capability, no published port and no restart policy | PASS |
| In `routes-test`: the namespace owner has only Podman's usual `/dev` entries, and the guest's container has only `/dev/kvm` in addition | PASS |
| In `routes-test`: a request and its exit code (controls); the kernel; only `lo` in the guest; IPv6 off; no forwarding; no disk | PASS |
| In `routes-test`: a file written in the guest is gone after the reset | PASS |
| `faults.sh refusals`: with routes mode running, `up`, `test`, `reset`, `routes-check`, `routes-build` and `routes-remove` refuse and name routes mode; its containers are unchanged; `routes-up` says that it is already running | PASS |
| `faults.sh refusals`: with the routers running, `routes-up`, `routes-reset`, `routes-test`, `routes-build` and `routes-check` refuse and name lab-a | PASS |
| `faults.sh build`: `SIGINT`, `SIGTERM` and `SIGKILL` of `routes-build`, and a lost SSH connection. Each left only the build container, which `down` removed. No guest image and no untagged image was left, and the host's network hashes matched | PASS: 12 checks |
| `faults.sh start`: `SIGINT`, `SIGTERM`, `SIGKILL` and a lost SSH connection at once after the first line of `routes-up`, and `SIGINT`, `SIGKILL` and a lost SSH connection at once after the guest's start. After each, `down` left no container, the images were unchanged, and the hashes matched | PASS: 21 checks |
| `SIGTERM` at once after the guest's start | NOT TESTED: `routes-up` had already ended |
| `SIGKILL` of the guest's QEMU: `routes-test` then refuses, `status` shows the guest as exited, and `down` cleans up with matching hashes | PASS |
| By hand: with a container named `leyline-lab-routes-net` that the lab did not create, `preflight`, `up`, `routes-up`, `routes-build`, `routes-check`, `routes-reset` and `routes-test` refuse and name it; `down` leaves it alone. It was then removed by its exact name, without force | PASS |
| The host's network hashes at the end match those at the start | PASS |
| Normal lab tests afterwards: `up`, `test` and `down` | PASS: 62 PASS, 0 FAIL and 1 NOT TESTED (other devices on the LAN) |
| An interruption during the commit, of `routes-reset`, `routes-test` or `down`, and a killed namespace owner | NOT TESTED |
| The other refusals: this lab's id on another container or image, an untagged image, the marker, unknown files, disk and RAM | NOT TESTED in routes mode |
| `destroy` with routes mode running or stopped | NOT TESTED |
| The host's nftables rules | NOT TESTED: they need root |
| Running directly on the Linux host, without SSH | NOT TESTED |

Faults of the scripts were found on the host and fixed before the results
above. The control channel wrote from a subshell, which cannot use a
coprocess's descriptors, so the first `routes-up` got no answer and stopped
after 60 s. Podman 6.2.0 does not list `--device` in `HostConfig.Devices`, so
the device check now reads `/dev` in the containers. `routes-up` read the
build id from a short container with the guest's name, which clashed with a
running guest, so the id is now an image label. In `faults.sh`, the first runs
did not reach the SSH client, and a 1 s delay let `routes-up` finish before the
signal; those runs counted as NOT TESTED and were repeated.

- **Guest image:** build id `97430a040f34505f85261175e7f7040124afbc62700286951a6045ffa27a3410`. Each build gave the same `vmlinuz` as step 1 and a new `initramfs`. The last one, `088f2e9f7a38`, has 213,516,508 bytes and an `initramfs` of 37,184,502 bytes with SHA-256 `5d629a3d8a5c21a0fbdc14cb1cd6a0aa182a64b97a593417e810241ec6c165dc`.
- **Memory:** `podman stats` showed about 240 MB for the guest's container and 0.3 MB for the namespace owner. The guest saw 736,924 KiB in total and about 557,000 KiB available.
- **Disk:** the lab used 665 MB before and 666 MB after, including images. The host had 35 GB free before and after.
- **Downloads:** six guest builds, about 80 MB each by the estimate. They were not measured.
- **Left on the host:** the stopped lab with its disks, and the images `leyline-lab-qemu:1`, `leyline-lab-client:1` and `leyline-lab-routes:1`. No container and no untagged image has the lab's id.

## Step 1: the guest alone

This version adds the guest. It ran on 2026-12-02 over SSH, on Bazzite 45
(x86-64, kernel 7.3.5, SELinux enforcing) with rootless Podman 6.2.0, QEMU
11.0.5 and RouterOS 7.24.7. The lab already existed. It was stopped and had its
disks and its two images, but no guest image. The pinned Alpine image was
already on the host, so no base image was pulled. Stub programs were used
earlier to test the shell logic on another computer.

These commands ran in this order, and each exited with 0: `preflight`,
`status`, `routes-build`, `routes-check`, `status`, `routes-build`, `up`,
`test`, `down`, `status`, `preflight`, and `routes-build` twice more. `down` was not run
at the start, because `status` showed no containers.

| Test | Result |
|---|---|
| `routes-build` without a guest image: downloads, `apk` with its signature checks, every pin found in the record, the record and the image printed, the name given only after the build | PASS: 12 s |
| `routes-build` with the image: says that it is kept, prints the same record, image id and size, and downloads nothing | PASS |
| `routes-build` with a bad signature, a missing pin or a version that Alpine has removed | NOT TESTED |
| `routes-check`: all 18 checks, from the clean stop and the complete answer to the removed container | PASS: 18 PASS and 0 FAIL, in about 4 s |
| `routes-check` failing: the report with the end of the console, a guest that does not stop, and the 60 s and 90 s limits | NOT TESTED |
| `status` after the guest steps shows the guest image and no containers | PASS |
| With the guest image: `up`, `test`, `down`, `status` and `preflight`. `test`, including its metadata search, had 62 PASS, 0 FAIL and 1 NOT TESTED (other devices on the LAN) | PASS |
| After `down`: no container has the lab's id, and the only images with it are the three named lab images | PASS |
| No QEMU process after `down` | NOT TESTED: not checked separately |
| `lab.sh`, which now also sends `routes.sh` and `guest.sh` | PASS, in every command above |
| `routes-remove`, and reporting an image with old pins or scripts | NOT TESTED |
| Interrupting `routes-build` or `routes-check`, also during the commit | NOT TESTED |
| Refusing the guest next to the routers, and the routers next to the guest | NOT TESTED |
| An existing lab without the guest image: `preflight` and `status` | PASS |
| An existing lab without the guest image: every other command | NOT TESTED |
| Every refusal: an extra tag, untagged and intermediate images, extra containers, networks, name clashes, the marker, unknown files, the lock, disk and RAM | NOT TESTED |
| Running directly on the Linux host, without SSH | NOT TESTED |
| Anything else | NOT TESTED |

The guest's record:

| Item | Value |
|---|---|
| Build id | `e43103f0d06a71055e5a47266f8d2100d1d21d681599317b55b6f354081e5628` |
| `vmlinuz` | 12,669,952 bytes, SHA-256 `04e2d225fdda3a038485197df63e668c2d44adcd1cb596eece1d305ed4f1ec30` |
| `initramfs` | 37,183,534 bytes, SHA-256 `c4718d750576bff54d3795b2300dcfaca9573ab7916943b4e4d9e441ade49168` |
| Image | `0bc1dbe39fc2`, 212,965,125 bytes |
| Running kernel | `6.18.66-0-virt` |

- **Packages:** the record has 42 guest packages and 43 that are only in the image, each with its licence. Alpine chose `mkinitfs` for the kernel, as expected. The guest's `apk-tools` is 3.0.9, from the base image, not 3.0.11 from the index. Licences other than GPL-2.0 and permissive ones include GPL-3.0-or-later (`readline` and parts of `libelf` in the guest, `gdbm` and parts of `libdw` in the image only), BSD-4-Clause (`libsasl`, image only) and a bare `GPL` (`vde2-libs`, image only). Whether that matters is a decision for the user.
- **Memory:** the guest saw 736,924 KiB in total and 549,896 KiB available. During `test`, `podman stats` showed 167 and 169 MB for the routers, and at most 1.3 MB for each client or wire.
- **Disk:** the lab used 452 MB before and 665 MB after, including images. The host had 35 GB free before and after.
- **Time:** `up` took 24 s and `test` 2 min 13 s. A router answered SSH and HTTPS 6 to 15 s after it started.
- **Left on the host:** the stopped lab with its disks, and the images `leyline-lab-qemu:1`, `leyline-lab-client:1` and `leyline-lab-routes:1`. No container has the lab's id, and no untagged image has it.
