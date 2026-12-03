# CHR lab: guest for prototype 3

Part of [CHR lab](../README.md).

## Guest for prototype 3 (step 1)

**Built and checked once, on 2026-12-02** ([results](results-steps-1-to-4.md#step-1-the-guest-alone)).
This is only step 1 of the
[build order](../../../prototypes/03-same-address/docs/build-order.md#build-order): a
pinned Linux guest, checked alone. `up`, `test` and `reset` never build or
start it, and a lab without its image works as before.

### How it is built

`routes-build` needs no routers. It installs the guest's packages in
`leyline-lab-routes-build`, a container made from the pinned Alpine image, and
packs that system into one initramfs. Then it installs QEMU and socat, which
are only in the image and not in the guest. socat reaches the guest's
[control channel](routes-mode.md#control-channel).

- **Format:** a kernel and one initramfs that holds the whole system. This is the simplest format that fits the design: no disk image, boot loader, root file system or host mount. The boot files are in a read-only container. The kernel unpacks the initramfs into RAM, so every change is gone when the guest stops.
- `guest.sh` is the guest's `/init` and the only program it starts. Podman's `hosts`, `hostname` and `resolv.conf` can describe the host, so they are left out.
- `apk` checks signatures with the keys in the Alpine image. No option turns this off.
- **Record:** the build id, the size and SHA-256 of `vmlinuz` and `initramfs`, and each installed package as `apk list` prints it, which should include its licence. `guest package:` is in the guest and in the image, and `image only:` came with QEMU or socat. `routes-build` prints the record, the image id and its size. Run again, it keeps the image and prints them again, without a download. Builds are not reproducible bit for bit, so the hashes describe one build.
- The image gets its name only in the final `podman commit`, after the container has exited with 0 and its last line says that the build is complete. The commit also adds the build id as the label `leyline.lab.guest-build`, so `routes-up` can check it without starting a container.

| Pin | Licence | Source |
|---|---|---|
| Alpine 3.24.4, by digest | see the record | the lab's existing pin |
| `linux-virt=6.18.66-r0` | GPL-2.0-only | Alpine 3.24 `main` |
| `wireguard-tools-wg=1.0.20260223-r0` | GPL-2.0-only | Alpine 3.24 `main` |
| `iproute2-minimal=7.0.0-r0` | GPL-2.0-or-later | Alpine 3.24 `main` |
| `nftables=1.1.6-r1` | GPL-2.0-or-later | Alpine 3.24 `main` |
| `qemu-system-x86_64=11.0.5-r0`, image only | GPL-2.0-only AND LGPL-2.1-only | Alpine 3.24 `community`; the lab's existing pin |
| `openssh-client-default=10.3_p1-r2`, since step 3 | SSH-OpenSSH | Alpine 3.24 `main`; the pin of the lab's client image. Index checksum `Q1WX6/Yg7cDkKhjVZYe0zNmcosJ1Q=`, 350,772 bytes |
| `sshpass=1.10-r0`, since step 3 | GPL-2.0-or-later | the same; `Q1IEFx+dE00/hpdt6RuEiY2HqC3OU=`, 7,214 bytes |
| `curl=8.23.0-r0`, since step 3 | curl | the same; `Q1k3m4nZR17Catv0Y97/QQ0BpafYA=`, 180,007 bytes |
| `openssl=3.5.10-r0`, since step 3 | Apache-2.0 | the same; `Q1tBD/o3zUrad66V7pR1Xzz/dcS7A=`, 340,446 bytes. It also raises `libcrypto3` and `libssl3` in the guest from 3.5.9 to 3.5.10 |
| `setpriv=2.42.3-r1`, since R12 | GPL-2.0-or-later | Alpine 3.24 `main`, origin util-linux; `Q15taVikiRviTF4a77QNVTyKkQbPI=`, 15,077 bytes. It brings `libcap-ng` 0.8.5-r2 into the guest, which the image already had for QEMU ([download](../../../prototypes/03-same-address/docs/build-order.md#r12-download-to-approve)) |
| `socat=1.8.1.3-r0`, image only, since step 2 | GPL-2.0-only WITH OpenSSL-Exception | Alpine 3.24 `main`; the pin that the lab's QEMU image already has. Index checksum `Q1/YdIkYrnMAZUP+95dWa1p++WT5Q=`, 218,840 bytes |
| `leyline-trap`, from step 5, not in an image yet | Leyline's code (GPL-3.0-or-later), with the permissive crates in [DEPENDENCIES.txt](../p3-tools/DEPENDENCIES.txt) | [p3-tools](../p3-tools/README.md), built where `lab.sh` runs and sent with `routes-build`. SHA-256 `f3461d35ca94ceed61f1a0389a9676298436395dedb5ae3ef72716c4918707c5`, 3,776,328 bytes |
| `leyline-fake-vault`, from step 5, not in an image yet | the same | the same. SHA-256 `dc9278ed9f4265b39194e407f88ee0e5ffa6d086962e26d1715b2254fa668d1c`, 1,616,920 bytes |

The index checksums are apk's own (`Q1` and a base64 SHA-1), read on
2026-12-02 from the `main` index described as `v3.24.4-249-gcfb6d670722`.
The other programs, such as `modprobe`, come with Alpine or as dependencies.
The kernel package also needs an initramfs generator. Alpine should choose
`mkinitfs`, which makes its own initramfs. The guest does not use it.

**Long-term kernel: yes.** Alpine 3.24 has `linux-lts` and `linux-virt` from
the same 6.18.66 source package, and kernel.org lists 6.18.66 as `longterm`.
`linux-virt` is the smaller one, for virtual machines. Its configuration has
WireGuard, TUN and nftables as modules, and the serial console and initramfs
support built in. On 2026-12-02, `routes-check` showed that the running kernel
can create and remove each of them.

### What the check does

`routes-check` starts the guest with KVM, `-nic none` and no disk, in
`leyline-lab-routes-guest` with `--network none`. The guest tries everything by
itself, answers on its serial console and turns itself off. The console was
chosen over virtio-serial because it is built in and needs no agent. Nothing
is sent to the guest. `routes.sh` gives a PASS or FAIL for:

- a clean stop in time, a complete answer and no unexpected lines,
- the build id, the running kernel (`uname -r`) and each pinned package in the guest's own package database,
- at most 768 MiB of memory, no file system mounted from a disk, and only `lo` before and after the checks,
- WireGuard, TUN, network namespaces and nftables. Each one is created, seen, removed and seen to be gone. A module or file name never counts,
- since R12, util-linux's `setpriv`: its version, and the uid, groups and five capability sets of a command it starts as uid 4100 with `CAP_NET_ADMIN` alone, and with no capability,
- the container, which must be gone at the end.

A missing, repeated, changed or unknown answer is a FAIL. After a FAIL, the
command also prints the end of the console and of QEMU's messages, and exits
with an error. QEMU has no fallback from KVM, so it stops if KVM does not work.

| A PASS shows | It does not show |
|---|---|
| this kernel can create and remove a WireGuard interface, a TUN interface, a network namespace and an nftables rule | a tunnel, peer, key or handshake, or any traffic |
| the guest runs alone within these limits, with the pinned packages | enough memory for later steps |
| there is no network card in the guest | isolation from the routers, the host or the LAN |
| | bridges, veth pairs, NAT, connection tracking, forwarding, or moving an interface between namespaces |
| | virtio network cards, links to the routers, or NetBird |

### Limits of the guest

- **Check:** 1 vCPU, 768 MiB for the guest and 960 MiB for its container, no swap, 64 processes and a 1 MB log. No capabilities, a read-only root, and `/dev/kvm` as the only device. The script waits at most 60 s, plus the time that Podman needs. Podman stops the guest after 90 s, even if the script has died.
- **Build:** 1 vCPU, 1 GiB without swap, 128 processes, no log and 15 minutes, also enforced by Podman. The pull of the base image and the commit have no time limit. Showing the record takes at most 30 s, with 64 MiB and no network.
- Before the build, there must be room for 2 GB more, and before the check for 100 MB, under the usual 20 GB and 6 GB limits. Nothing caps or watches the build's disk use while it runs.
- **Only the guest or the routers:** the `routes-build` and `routes-check` commands refuse if any router, wire or client container exists, even a stopped one. `up` removes a leftover guest before it starts the routers. `reset` and `test` refuse until `down` has removed it. The lab's lock stops two commands from running at once.

### Commands for the host

**Each run needs new consent** from the person responsible for the host. Use
the same version of these scripts for every command. A version without the
guest refuses to run while the guest image exists, and its `down` does not
remove the new containers. Stop at the first error and run `status`.

| # | Command | Downloads | Creates | Leaves |
|---|---|---|---|---|
| 1 | `labs/chr/lab.sh preflight` | nothing | nothing | nothing |
| 2 | `labs/chr/lab.sh status` | nothing | nothing | nothing |
| 3 | `labs/chr/lab.sh down` | nothing | nothing | the routers stopped, their disks kept |
| 4 | `labs/chr/lab.sh routes-build` | about 80 MB of Alpine packages and indexes; also the 9 MB base image if it is missing | the build container, then a short container that prints the record | `localhost/leyline-lab-routes:1` (213 MB), and any base image it pulled |
| 5 | `labs/chr/lab.sh routes-check` | nothing | the guest container | nothing new |
| 6 | `labs/chr/lab.sh status` | nothing | nothing | nothing |

- If there is no lab yet, skip steps 2 and 3. Step 4 then also creates `~/leyline-lab`, with its marker and empty directories.
- Step 3 stops running routers. Run it only if that is acceptable. It also removes leftover helper containers.
- The download sizes are estimates from the package index, not measurements. The image size was measured.
- Besides the record, `routes-build` prints a block count from `cpio` and a note from the QEMU package about the `qemu` and `kvm` groups. Both are normal, and the lab changes no group.
- After step 6, `status` should show the guest image and no containers.
- Optional: `labs/chr/lab.sh routes-remove` removes the guest image and any leftover guest containers. It keeps the routers, the other images and the base image. `up` starts the routers again.

**After an interruption,** run `status`, then `down`. `down` or the next
`routes-build` or `routes-check` removes a leftover container. A build that
was cut off has no image name. **One case needs a person:** if Podman itself
is killed, or the host stops, during the commit, an untagged image with this
lab's id could be left. Whether Podman 6.2.0 can leave one is unverified.
`status` shows it as `<none>`, and the other commands except `down` refuse. The lab
never removes it, because it has no exact name. Check its id, then remove it
with `podman rmi --no-prune ID`, without force. Podman's own temporary files
are not checked.

### Changing a pin

The build id covers the pins, the build script and `guest.sh`. If one of them
changes, `routes-build`, `routes-check` and `routes-up` report the old image. With new
consent for the download, run `routes-remove`, `routes-build` and
`routes-check`. The routers keep their disks and identities. A change to the
Alpine or QEMU pin also affects the other images ([Images](../README.md#images)). Never
change the tag while a lab exists.
