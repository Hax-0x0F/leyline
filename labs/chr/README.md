# CHR lab

Two RouterOS CHR virtual machines, `lab-a` and `lab-b`, that both use
`192.0.2.1/24` on two separate isolated networks. QEMU with KVM runs them in
rootless Podman on an x86-64 Linux host. The lab is for tests of identity and
routes. It can also build the Linux guest of
[prototype 3](../../prototypes/03-same-address/README.md) and check it alone
([step 1](#guest-for-prototype-3-step-1)), and run it with both routers in
[routes mode](#routes-mode-prototype-3), with WireGuard tunnels between a test
computer and three gateways (steps 2 to 4). These steps were run on
2026-12-02. [Step 5](#step-5-trap-fake-vault-and-stand-in) adds a trap, a fake
vault and a stand-in. **It passed on 2026-12-02, on its second run** ([results](#step-5-trap-fake-vault-and-stand-in-1)).
[Step 6](#step-6-cases) runs the Linux WireGuard cases that need no core, with
`T` results kept apart from stand-in results. **It ran on 2026-12-02**
([results](#step-6-linux-wireguard-cases-without-the-core)). NetBird and the
rest of prototypes 2 and 3 are not part of the lab yet.

## Commands

Set the target for this shell, or leave it unset to use this Linux machine.
The host's SSH key must already be trusted. `lab.sh` never changes that.

```sh
export LEYLINE_LAB_SSH=user@host.example.com
labs/chr/lab.sh preflight   # only reads
labs/chr/lab.sh up          # create what is missing, then start
labs/chr/lab.sh status
labs/chr/lab.sh test        # restarts the routers and ends with a reset
labs/chr/lab.sh reset       # back to the configured state, and running
labs/chr/lab.sh down        # stop, keep the disks
labs/chr/lab.sh destroy     # show what would be removed
labs/chr/lab.sh destroy --yes
labs/chr/lab.sh routes-build    # build the guest image, or show its record
labs/chr/lab.sh routes-check    # boot the guest alone, without a network card
labs/chr/lab.sh routes-remove   # remove only the guest image
labs/chr/lab.sh routes-up       # routes mode: start the guest and both routers
labs/chr/lab.sh routes-test     # its tests; they end with a reset
labs/chr/lab.sh routes-trap-test  # step 5: trap, fake vault, stand-in; ends with a reset
labs/chr/lab.sh routes-cases      # step 6: the cases without a long wait; ends with a reset
labs/chr/lab.sh routes-idle-cases # step 6: R6 and R7 with an idle period of 10 minutes; ends with a reset
labs/chr/lab.sh routes-reset    # start routes mode again from nothing
labs/chr/lab.sh host-hashes     # only reads; hashes of the host's network state
labs/chr/faults.sh build|start|refusals   # tests of interruptions and refusals
labs/chr/p3-tools/build.sh      # on this computer: the guest tools for step 5
```

The host needs Bash, Podman, curl, unzip, jq, flock, iproute2 and the usual
GNU tools. `test` also needs procps, and uses Python 3 for one listener.

`lab.sh` sends all its scripts to the host over stdin, so it copies no files
there. If a command is interrupted, `status` shows the containers and images
with this lab's id, and `up` can run again. A command whose SSH connection drops can keep
running on the host. Until it ends, commands that change the lab refuse to
start.

To log in by hand, run `ssh -l admin 192.0.2.1` in `podman exec -it --user
nobody leyline-lab-a-client sh`. The password is in `~/leyline-lab/secrets/a`
and the expected key in `identity/a.ssh`. Type the password at the prompt.
Never put it in an argument.

There are no published ports and no tunnel. Access from another computer would
need a relay from a listener on 127.0.0.1 on the host to a client container,
and an SSH tunnel to that listener. That is not built or tested.

## Design

Each router has three containers, and no Podman network is used:

| Container | Job | Capabilities |
|---|---|---|
| `client` | owns a network namespace made with `--network none`; `192.0.2.2/24`; runs the test clients as `nobody` | none |
| `wire` | adds a virtual Ethernet pair to that namespace and moves frames with `socat` | `NET_ADMIN`, `NET_RAW` |
| `router` | QEMU, the only container with `/dev/kvm` | none |

```text
client's eth0 = wire0 -- socat -- UDP on 127.0.0.1 -- QEMU -- ether1 of the router
```

- All of this is inside one namespace per router, so the two networks have nothing in common. Podman would also refuse two networks with the same subnet. The frames are real Ethernet with ARP, and the capabilities of `wire` apply only in that namespace.
- A TAP device would be more usual. SELinux does not let a container open `/dev/net/tun` on the test host, and the lab changes no SELinux setting. The two disk directories have the narrow `:Z` label.
- The containers have a read-only root file system, `no-new-privileges`, memory and process limits, and no restart policy. Short `setup`, `disks` and `build` containers do one job each. Only the two build containers (`leyline-lab-build` and `leyline-lab-routes-build`) have network access and Podman's default capabilities, and they never see the routers.
- **Disks:** each router has its own copy of the official image (`base.img`). `configured.qcow2` holds its setup and `current.qcow2` its later changes. `reset` replaces only `current.qcow2`, so it downloads nothing. No router starts from a disk of the other one.
- **Ownership:** `~/leyline-lab/marker` holds a random lab id, and every container and image has it as a label. Containers and images inherit labels from their image, so the id alone does not show that the lab made something. The lab only uses and removes containers and images that have both the id and an exact name from the lists in `host.sh`. `status` and the failure report can list others, but do nothing with them.
- **When commands stop:** all except `preflight`, and the first `up` or `routes-build`, stop if the marker is missing. Any command stops if it is wrong, or if the directory holds a symlink or another user's file. `preflight`, `up`, `reset`, `test` and the `routes-` commands also stop if a `leyline-lab-*` name or the label belongs to something else, or if something else has this lab's id. With or without `--yes`, `destroy` names the problem and changes nothing if it finds an unknown file, or if this lab's id is on another container or image, an untagged or intermediate image, a lab image with an additional tag, or any network. Remove the extra object or tag yourself, then try again. An interrupted build might leave such an image. Volumes, pods and Podman secrets are not checked, and the lab never removes them.
- **Removal:** `destroy` never forces the removal of an image, and keeps untagged parent images (`--no-prune`). If Podman refuses, for example because a container without the id uses the image, `destroy` can stop after it has removed other things. It keeps the directory and can run again. It deletes the directory only when nothing it checks has the id, and the marker is the last file to go. If creating or removing the lab stops while the directory is empty, remove it by hand with `rmdir`.

### First boot

The router first starts in a container without a network, and its port ends in
an empty QEMU hub. The QEMU guest agent does the setup, but RouterOS does not
let it change a password (`not enough permissions`). The script therefore sets
a random password at the first login on the serial console, which is not
recorded. RouterOS shows it as stars. Then the guest agent:

- sets the name, the address, a new Ed25519 SSH host key and a self-signed certificate,
- removes the DHCP client, adds no default route, and turns off the bandwidth server, neighbour discovery, MAC access and all services except SSH and `www-ssl`.

The router joins its own network only after this. The guest agent then has no
channel to it. The certificate's fingerprint comes from the guest agent.
RouterOS 7.24.7 does not show its SSH fingerprint, so the recorded SSH key is
the first one seen on the router's own network. Both are in
`~/leyline-lab/identity/` and are checked at every start.

## Limits

- Per router: 1 vCPU, 768 MiB for the guest and 1 GiB for its container. All six containers together can use at most 2.25 GiB (2304 MiB). A build or a setup can use 1 GiB, and runs only when its image or disk is missing, normally before the routers start. The guest has its own [limits](#limits-of-the-guest), and never runs at the same time as the routers.
- `up`, `reset`, `test`, `preflight`, `routes-build` and `routes-check` refuse to start below 25 GB of free disk space or 5 GiB of available RAM. Each download, build, setup and router start must leave 20 GB free and keep the lab under 6 GB. Nothing watches the disk between these steps, but each virtual disk is only 128 MiB, so the lab cannot grow much.
- The free licence limits upload to 1 Mbit/s per interface, so never measure performance here.
- The host's user can read all lab files and control all containers. The lab isolates its network. It does not protect against that user.

## Images

| Image | Source and pin | Size |
|---|---|---|
| CHR 7.24.7 (long-term) | [MikroTik](https://download.mikrotik.com/routeros/7.24.7/chr-7.24.7.img.zip), SHA-256 in `host.sh` | 45 MB, 128 MiB unpacked |
| Alpine 3.24.4 | Docker Official Image `library/alpine`, by digest | 9 MB |
| `leyline-lab-qemu` | Alpine with QEMU 11.0.5, socat, iproute2 and ethtool | 108 MB |
| `leyline-lab-client` | Alpine with OpenSSH, sshpass, curl and OpenSSL | 25 MB |
| `leyline-lab-routes`, only after `routes-build` | Alpine with the [guest](#guest-for-prototype-3-step-1), QEMU 11.0.5 and socat; from step 5 also the two [guest tools](p3-tools/README.md) | 229 MB, measured on 2026-12-02 before step 5; the tools add 5.4 MB |

- MikroTik publishes a SHA-256 next to the image, at the same address plus `.sha256`. The download matched it. The hash and the image come from the same server over HTTPS, so this does not protect against a compromised MikroTik server. No signature was checked.
- The archive must have the pinned size and hash and hold only `chr-7.24.7.img`, at most 256 MiB. The image stays in `~/leyline-lab` and never becomes part of a container image.
- The package versions named in `host.sh` and `routes.sh` are all pinned exactly. Dependencies are not pinned. Alpine removes old versions, so a later build can fail. Then check and update the pins.
- `up` keeps images that already exist and does not compare them with the pins. For the guest image, see [changing a pin](#changing-a-pin). After another pin changes, run `destroy --yes` and then `up` to build them again. This also removes the routers' disks, passwords and recorded identities, and `up` makes new ones. Do not change the image tags in `host.sh` while a lab exists: its old images would no longer have an expected name, so `up` and `destroy` would refuse to run.
- The script builds with `podman run` and `podman commit` in a labelled container, because an interrupted `podman build` can leave a container without a label. `destroy` also removes the Alpine image, if the lab pulled it, it has no tag, and no other image or container uses it. If that cannot be checked, the image stays.

## Guest for prototype 3 (step 1)

**Built and checked once, on 2026-12-02** ([results](#step-1-the-guest-alone)).
This is only step 1 of the
[build order](../../prototypes/03-same-address/README.md#build-order): a
pinned Linux guest, checked alone. `up`, `test` and `reset` never build or
start it, and a lab without its image works as before.

### How it is built

`routes-build` needs no routers. It installs the guest's packages in
`leyline-lab-routes-build`, a container made from the pinned Alpine image, and
packs that system into one initramfs. Then it installs QEMU and socat, which
are only in the image and not in the guest. socat reaches the guest's
[control channel](#control-channel).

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
| `setpriv=2.42.3-r1`, since R12 | GPL-2.0-or-later | Alpine 3.24 `main`, origin util-linux; `Q15taVikiRviTF4a77QNVTyKkQbPI=`, 15,077 bytes. It brings `libcap-ng` 0.8.5-r2 into the guest, which the image already had for QEMU ([download](../../prototypes/03-same-address/README.md#r12-download-to-approve)) |
| `socat=1.8.1.3-r0`, image only, since step 2 | GPL-2.0-only WITH OpenSSL-Exception | Alpine 3.24 `main`; the pin that the lab's QEMU image already has. Index checksum `Q1/YdIkYrnMAZUP+95dWa1p++WT5Q=`, 218,840 bytes |
| `leyline-trap`, from step 5, not in an image yet | Leyline's code (GPL-3.0-or-later), with the permissive crates in [DEPENDENCIES.txt](p3-tools/DEPENDENCIES.txt) | [p3-tools](p3-tools/README.md), built where `lab.sh` runs and sent with `routes-build`. SHA-256 `f3461d35ca94ceed61f1a0389a9676298436395dedb5ae3ef72716c4918707c5`, 3,776,328 bytes |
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
Alpine or QEMU pin also affects the other images ([Images](#images)). Never
change the tag while a lab exists.

## Routes mode (prototype 3)

Steps 2 to 4 of the
[build order](../../prototypes/03-same-address/README.md#build-order): the
guest and both routers run in one Podman namespace that has only loopback,
with a point-to-point link from each router to the guest, and
[WireGuard tunnels](#tunnels) inside the guest. Step 2 ran without links or
routers, step 3 added them, and step 4 the tunnels, all on 2026-12-02
([step 2](#step-2-routes-mode-without-links),
[step 3](#step-3-links-to-both-routers),
[step 4](#step-4-wireguard-tunnels)).

```text
 shared namespace, only lo
 lab-a (QEMU) -- UDP 127.0.0.1:7101 <-> 7102 --+-- guest (QEMU, own kernel)
 lab-b (QEMU) -- UDP 127.0.0.1:7201 <-> 7202 --+
```

| Container | Job | Limits and rights |
|---|---|---|
| `leyline-lab-routes-net` | owns the shared network namespace, made with `--network none` and IPv6 off; runs only `sleep` | 64 MiB, no swap, 16 processes; no capabilities, a read-only root, no log |
| `leyline-lab-routes-guest` | QEMU with the guest, in that namespace, with one network card for each link | 960 MiB for the container and 768 MiB for the guest, no swap, 64 processes, 1 vCPU; no capabilities, a read-only root, `/dev/kvm` as the only added device, a 1 MB log |
| `leyline-lab-routes-a`, `leyline-lab-routes-b` | QEMU with a router, in that namespace, from the router image | as in the default mode: 1 GiB, no swap, 64 processes, 1 vCPU; no capabilities, a read-only root, `/dev/kvm`, a 1 MB log |

- The namespace owner and the guest use the guest image. All four have the lab's label and exact names, so the ownership checks, `status`, `down` and `destroy` cover them. The namespace owner is removed last, because Podman makes the others depend on it. Together the four may use at most 3 GiB (3,072 MiB).
- **Disks:** each router starts from a new overlay, `routes.qcow2`, over its `configured.qcow2`, which QEMU only reads. `down`, `routes-reset` and every new start delete the overlays. Routes mode never uses `current.qcow2`, so the default mode's state stays as it was.
- **Identities:** a router must show its recorded SSH key and certificate to a gateway in the guest, or the start stops. Routes mode never records an identity: the default mode must have done that first.
- The guest keeps everything in RAM. `routes-reset` and every new `routes-up` after a stop start all three virtual machines again, so they are also a reset.
- **Only one mode at a time.** `routes-up`, `routes-test` and `routes-reset` refuse while any router, wire or client container of the default mode exists. `up`, `test`, `reset`, `routes-check`, `routes-build` and `routes-remove` refuse while the namespace owner or a routes-mode router exists. `down` stops both modes, routes mode first.
- **The boundary between the sites is weaker than in the default mode** (decision D3): the routers share loopback, and the guest is connected to both. A compromised QEMU process could send frames to the other link's loopback ports. The checks do not cover that.

### Network in the guest

`routes-up` builds this in the guest, as root, through the control channel.
Nothing in the guest loads modules by itself, so it loads `virtio_net`,
`bridge` and `veth` first.

| Namespace | Holds | Address |
|---|---|---|
| `site-a`, `site-b` | a bridge with the site's network card and the ports below | none |
| `gw-a1`, `gw-a2` | a gateway on site a, for the tunnels of step 4 | 192.0.2.11, 192.0.2.12 |
| `gw-b1` | a gateway on site b | 192.0.2.21 |
| `mark-a`, `mark-b` | a listener on port 8080 that answers with a random marker of its site | 192.0.2.50 on both sites |
| `pc` | the test computer, with a WireGuard interface for each site | none on a site; tunnel addresses below |
| `transit` | only `lo`, which holds every WireGuard socket | 127.0.0.1 |

- Each namespace gets IPv6 off and forwarding off before it gets a link, because a new namespace does not inherit these settings. Only the gateways forward. The guest's own namespace keeps only `lo`, which stays off.
- **Test clients and the listeners run as `nobody`, without capabilities.** BusyBox's `setpriv` cannot change the user, so `su` does that, after `setpriv --nnp` sets no_new_privs. Only R12's test of the smallest extra right uses util-linux's `setpriv` (`/bin/setpriv`), with uid 4100.
- Router commands go over SSH from `gw-a1` or `gw-b1`, with the recorded key and the password from `~/leyline-lab/secrets`. The password passes through the control channel, the guest's RAM and pipes, never through arguments. Requests are readable only by root in the guest. The guest mounts `/dev/pts`, which `sshpass` needs.

### Tunnels

`routes-up` adds these after both routers have answered. They use the guest's
kernel WireGuard. Each interface is created in `transit` and then moved, so its
UDP socket stays on `transit`'s loopback: `pc` and the gateways have no
underlay link to each other. Tunnel addresses come from 203.0.113.0/24.
Persistent keepalive is off.

| Interface | Address | Peers and their allowed addresses |
|---|---|---|
| `wg-a` in `pc` | 203.0.113.1 | `gw-a1`: 203.0.113.2/32 and 192.0.2.0/24; `gw-a2`: 203.0.113.3/32 |
| `wg-b` in `pc` | 203.0.113.9 | `gw-b1`: 203.0.113.10/32 and 192.0.2.0/24 |
| `wg0` in `gw-a1`, `gw-a2` | 203.0.113.2, 203.0.113.3 | `pc`'s `wg-a`: 203.0.113.1/32 |
| `wg0` in `gw-b1` | 203.0.113.10 | `pc`'s `wg-b`: 203.0.113.9/32 |

- **The route chooses the interface**, and the interface's allowed addresses choose the peer. `pc` has one route to 192.0.2.1, on `wg-a` by default. The tests move it to `wg-b`, and move the site's range between the peers of `wg-a`.
- **Each gateway** forwards only packets from its tunnel to 192.0.2.1, and their replies, and replaces their source with its own address (`masquerade`). Its nftables table drops all other forwarded packets, and counts the packets from its tunnel to the router.
- **Private keys** are made in the guest, stay in `/run/wg`, which only root can read, and are never printed. `routes-up` prints the public keys. `wg show` is used only for `transfer`, `allowed-ips` and `latest-handshakes`, never `dump` or `showconf`.

### Which peer carried the traffic

`routes-test` uses the three observations of the design for each peer in turn:

1. `pc`'s received and sent bytes for each peer (`wg show IF transfer`), before and after,
2. each gateway's count of packets from its tunnel to the router,
3. the router's log: an SSH login from `pc` as `probe-RUN`, with a random run id and a wrong password, which the router logs as a failure with the source address.

The traffic is 80 echo requests of 1,000 bytes from `pc` to 192.0.2.1, more
than 64 KiB each way, and the one failed login. The echo requests run as root
in `pc`, because they are measuring traffic, not a test client. An idle run of
12 s first sets the limit for the other peers. The expected peer's counters
must grow by at least 64 KiB each way, and its gateway's by at least 80
packets. The other peers and gateways may grow by no more than in the idle run.
The expected router must log the probe from exactly the expected gateway's
address, and the other router not at all.

### Control channel

The host sends requests to the guest through a virtio-serial port named
`org.leyline.control`, never through a network. QEMU's end is a socket in the
container's own `/run/lab`, and `podman exec` runs `socat` in the guest's
container to reach it.

- A request is one line: a random id, a time limit and a shell script in base64. The answer is one line: the same id, the exit code and at most 1 MiB of output in base64. An answer with another id is ignored, so a late answer is never taken for a new one.
- **The script runs as root in the guest.** This gives the host's user a root shell in the guest. That user can already control every lab container. Later steps run the test clients as another user without capabilities.
- While no host program is connected, the guest's reads return at once and it waits, and its writes wait until a host program connects.
- The guest's time limit ends the script, but not programs that it started in the background.

### Host network state

`host-hashes` prints a short SHA-256 hash of each of these, and never the
values: the host's interface names, its IPv4 and IPv6 routes in all tables
(without IPv6 lifetimes, which change by themselves), its IPv4 and IPv6 rules,
and whether the WireGuard module is loaded. It reads them as the host's
ordinary user. The host's nftables rules need root, so they are not read. A
changed hash can come from another program, so it makes a result
**inconclusive** and is never "fixed" automatically.

### Tests of interruptions

`faults.sh` runs where `lab.sh` runs and uses only `lab.sh`. It needs a
stopped lab with a current guest image.

- `faults.sh build`: removes the guest image, then interrupts `routes-build` once with each fault, about 4 s after the build starts, and finally builds the image. **Each build downloads the guest's packages again**, about 80 MB.
- `faults.sh start`: interrupts `routes-up` with each fault, at once after its first line and at once after the guest's start, then kills the guest's QEMU.
- `faults.sh refusals`: the refusals between the two modes, with controls. It starts the routers once. From step 5, it also expects `routes-trap-test` to refuse while the routers run, and after the guest's QEMU is killed.
- The faults are `SIGINT`, `SIGTERM` and `SIGKILL` of the command on the host, sent by `fault-signal` to the oldest process of the user that runs exactly `bash -s -- routes-up` or `routes-build`, and a lost SSH connection, made by killing the local SSH client. `fault-kill-guest` sends `SIGKILL` to the guest's QEMU through `podman kill`.
- After each fault, it prints `status`, retries `down` for up to 2 minutes while the interrupted command still holds the lock, then checks that no container is left, that the lab's images are as expected with no untagged image, and that the host's network hashes match the ones from its start.
- Bash runs its signal handler only after the current program ends. A `SIGINT` or `SIGTERM` during the build therefore takes effect when the build container ends, and before the commit. After a lost SSH connection, the command can finish on the host, so that case also accepts a finished guest image.

### Step 5: trap, fake vault and stand-in

**Passed on 2026-12-02 on the second run, with 84 PASS and 0 FAIL**; the first run had 1 FAIL ([results](#step-5-trap-fake-vault-and-stand-in-1)).
The maintainer approved the
[downloads](../../prototypes/03-same-address/README.md#step-5-downloads-to-approve)
and the run on that day. The two programs also passed their
[local tests](p3-tools/README.md#tests) on the computer that built them.

The maintainer decided on 2026-12-02
([decided before step 5](../../prototypes/03-same-address/README.md#build-order)):
the SSH trap and the HTTPS trap are one small program written for the test,
`leyline-trap`, with no new package in the guest, and the fake vault is a
KDBX file made for each run, with the canaries inserted at run time. A second
program, `leyline-fake-vault`, makes that file and is the stand-in's reader.
[p3-tools](p3-tools/README.md) holds both programs, the review of where a
value could be logged, and their libraries.

#### How the programs reach the guest

`p3-tools/build.sh` builds them as static Linux x86-64 binaries on the
computer that runs `lab.sh`. Only `routes-build` sends them, in base64 inside
the program that `lab.sh` sends over SSH, about 7.2 MB. The host checks each
one against its SHA-256 in `GUEST_TOOLS` in `routes.sh` before it starts the
build, and the build container checks them again. They go to `/usr/local/bin`
in the guest. Their pins are part of the build id, so the image of step 4 is
reported as old: run `routes-remove` and `routes-build`, which downloads the
same pinned Alpine packages again. No package, image, capability, device or
port is added. `routes-check` also shows each program's SHA-256, and that it
runs on the guest's kernel and ends with its usage error.

#### What `routes-trap-test` does

It needs routes mode running, and starts with `setup_trap`. All of this
happens in the guest's RAM:

| Part | Where and how |
|---|---|
| `trap` namespace | a veth link to `pc`: `eth0` with `192.0.2.1/24` in `trap`, and `lan-t` with `192.0.2.2/24` in `pc`. `lan-t` is down except while a test uses the trap. IPv6 off, no forwarding, no other link or route, and only this namespace lets an ordinary user listen on ports from 22 |
| Canaries | four values of 24 random bytes each, made in the guest: one for SSH, one for HTTPS, a wrong one and a decoy. They stay in a root shell's memory and pipes. The host never gets them |
| Fake vault | `/run/p3/vault.kdbx` and its key file, mode 0440 for root and the group `nobody`, with the four values as entries with new UUIDs. The read log `/run/p3/reads` belongs to `nobody`. The host gets only the UUIDs |
| Trap | `leyline-trap` as `nobody`, with no capabilities and `no_new_privs`, in `trap`, on `192.0.2.1:22` and `:443`. Its output and stderr go to files that only root reads. The host gets its public SSH key, certificate and key pin |
| Stand-in | a shell script as `nobody` in `pc`. In this order: the route to `192.0.2.1` must use the expected link; the target must show the expected SSH host key or TLS key; only then does it read the entry and send it, from `leyline-fake-vault read` to `sshpass -d 0 ssh` or `curl -K -` through a pipe. `ssh` checks the host key again, and `curl` checks the certificate and the key pin |

The test cases:

1. **Setup:** `trap` has exactly its link, address, route and settings. There is one trap process, as `nobody` with no capabilities, `no_new_privs`, no core file and not dumpable, listening only on the two ports. The vault's files have their modes, the vault lists its four entries without values, and nothing is counted yet.
2. **Controls of the design**, through `lan-t`: `pc` sees the trap's key and certificate at `192.0.2.1`, not a router's. SSH with the right canary, then a wrong one, records one match and one mismatch; the same for HTTPS. Each login must give exactly its record, apart from the `none` request that every SSH client sends first, and exactly one read of its entry.
3. **Other logins:** another user with the canary (still a match: the secret was sent), the HTTPS canary over SSH (`other-target`), SSH without a password method and HTTPS without a login (no read, no secret). Then the match controls again.
4. **The stand-in's own refusals:** a binding that expects `wg-a` while the route uses `lan-t`, one that expects lab-a's SSH host key, and one that expects another TLS key. Each must stop before the read, with nothing recorded by the trap or counted by the vault. Then the match controls again.
5. **TLS:** a TLS 1.3 handshake works before and after, and TLS 1.2 is refused.
6. **Odd input** from `pc`: random bytes on both ports, an SSH banner followed by random bytes, and one malformed Basic login. Only that login may be recorded, the trap must still run with nothing on stderr, and the match controls must work afterwards.
7. **Isolation, checks 2 and 4 for the trap:** with the host's own controls, the trap reaches neither the internet nor the host's LAN address, nor the sites' markers, and the gateways still see their own routers. `pc` reaches the trap before and after.
8. **Routers:** with `lan-t` down again, `pc` sees lab-a through `wg-a`. A failed login made the way `routes-test` makes one shows up in lab-a's log (control), and neither router logged the stand-in's user.
9. **Output forms:** every line of the trap's output has one of the forms that its code prints.
10. **Canary search**, in the guest, as root: a control value is put in a file, in a process's arguments and environment, in the kernel log, and in what the host sends; the search must find it in all four. Then the four values are read again from the vault by UUID and searched, as they are and in base64, in every file under `/run`, `/tmp`, `/root`, `/var` and `/etc`, in the arguments and environments of all processes, in the kernel log, and in everything the host received from the guest during the test together with the end of the guest's console. Nothing may be found. The patterns stay in a directory that only root can read, which the search skips, and are deleted at the end.
11. **Reset:** `start_routes`, as in `routes-test`. The trap, its namespace and the vault are gone afterwards.

If the command stops early, the trap and the vault stay in the guest's RAM
until `routes-reset` or `down`.

#### What a pass would not show

- That a future Leyline core makes the same checks in the same order. The stand-in is a script, and its pass is never a pass for Leyline ([what a stand-in can show](../../prototypes/03-same-address/README.md#what-a-stand-in-can-show)). The cases C1 to C5 and C7 belong to step 6.
- That nothing was sent where the trap [cannot see it](p3-tools/README.md#what-the-trap-cannot-see).
- That the search found every copy of a value: it covers the places listed, not the guest's memory, the host's memory, the routers or other devices on the LAN.
- That the read counts are complete if the stand-in misbehaves: the read log belongs to `nobody`, like the stand-in, which could change it. The counts show what the fake vault's reader recorded.

#### Commands for the host, step 5

**These need new consent** from the person responsible for the host, after
the downloads are approved. Use the same version of these scripts for every
command. Stop at the first error and run `status`.

| # | Command | Downloads | Creates | Leaves |
|---|---|---|---|---|
| 0 | `labs/chr/p3-tools/build.sh`, where `lab.sh` runs; its SHA-256 must match `GUEST_TOOLS` | Rust target and crates, on that computer only | the two binaries there | the binaries |
| 1 | `labs/chr/lab.sh preflight`, `status`, `host-hashes` | nothing | nothing | nothing |
| 2 | `labs/chr/lab.sh down` | nothing | nothing | everything stopped |
| 3 | `labs/chr/lab.sh routes-remove` | nothing | nothing | no guest image |
| 4 | `labs/chr/lab.sh routes-build` | about 80 MB of the same pinned Alpine packages and indexes | the build container | `localhost/leyline-lab-routes:1` with the two programs |
| 5 | `labs/chr/lab.sh routes-check` | nothing | the guest container | nothing new |
| 6 | `labs/chr/lab.sh routes-up`, then `routes-test` | nothing | routes mode | routes mode, reset |
| 7 | `labs/chr/lab.sh routes-trap-test` | nothing | the trap, the vault and the canaries, in the guest's RAM | routes mode, reset |
| 8 | `labs/chr/lab.sh down`, `host-hashes`, then `labs/chr/faults.sh refusals` | nothing | routes mode and the routers, each once | the lab stopped |
| 9 | `labs/chr/lab.sh up`, `test`, `down`, `status`, `host-hashes` | nothing | the default mode | the lab stopped |

- The download size is the estimate of step 1, not a measurement.
- `routes-trap-test` makes the same internet and LAN control connections from the host as `routes-test`, and reads the guest container's console log.
- After step 9, `status` should show the three images and no container, and the host's network hashes should match those of step 1.

### Step 6: cases

**Ran on 2026-12-02** ([results](#step-6-linux-wireguard-cases-without-the-core)).
This is the list of what step 6 of the
[build order](../../prototypes/03-same-address/README.md#build-order) runs, made
from the ID column of the [case tables](../../prototypes/03-same-address/README.md#test-matrix)
before any code was written, and committed before the first run. It covers environment `L` only: Linux, with the
guest's kernel WireGuard. A case that is `N` or `M` only does not belong here.
The tables say which cases need the core, and **the stand-in is never a pass
for Leyline** ([what a stand-in can show](../../prototypes/03-same-address/README.md#what-a-stand-in-can-show)).

**Three kinds of result are kept apart**, in the output and in the results:

| Kind | What it is | Marked in the output |
|---|---|---|
| `T` | the kernel and the system tools, with no stand-in: which peer carries the traffic, what WireGuard does with a range, who may read the peers | `[T]` |
| Stand-in, before connecting | the stand-in's checks in their planned order, after a change made once the target was bound and before the first connection | `[stand-in, before connecting]` |
| Stand-in, after approval | **only the stand-in's own second check.** A fake approval is a file that the script reads, so this proves nothing about approval | `[stand-in, after approval]` |

Each result is PASS, FAIL, INCONCLUSIVE or NOT TESTED, counted for each kind.
Every case has a positive control just before and just after its trigger, and
every refusal has a stated reason from the stand-in: a timeout is never a pass.

| Case | Table type | `T` part | Stand-in part |
|---|---|---|---|
| R1 | T | **Passed in step 4.** Observed again by `routes-test` as a regression and recorded as its own row; not repeated in the new commands | none |
| R2 | S/C | `wg-a` gets the peer of lab-b with the site's range: three observations show which router answers and which gateway carries the probe | before: bound to lab-a's peer, the stand-in refuses with the expected and the actual public key |
| R3 | T | **Passed in step 4**, as R1 | none |
| R4 | S/C | a `/32` on `gw-a2`'s peer next to the `/24` on `gw-a1`'s, then removed: three observations | before: bound to `gw-a1`, refused while the `/32` is on `gw-a2`, and connects again afterwards |
| R5 | S/C | the same `/24` on two peers of one interface (what the kernel does to the first), then the same range on `wg-a` and `wg-b` with a changed metric and a policy rule, each interface's allowed addresses unchanged | before: the peer is clear and correct, or refused as a conflict |
| R6 | S/C | an old handshake and a working peer: 10 minutes idle with keepalive off, handshake times before and after, counters flat | before: a warning, then a connection |
| R7 | S/C | an old handshake and a stopped gateway; then new keys that the gateway does not know, so there is no handshake. The path works before and after, and no other tunnel carries anything | before: no other route is used, and the handshake alone never confirms the peer |
| R8 | S/C | a temporary link from `pc` to site a, with the same range, and the preferred route changed to it. The link is removed afterwards | before: VPN-only is refused; a confirmed local choice connects only with the right identity |
| R9 | S/C | the trap on another `192.0.2.0/24` network, with the route preferred to it | before: refused; the range and the gateway address prove nothing |
| R10 | S/C | **NOT TESTED:** it is about shared data and local confirmation. Neither exists without the core, and the lab has no system behaviour to observe | NOT TESTED, the same reason |
| R11 | N/M | not step 6: step 8 | |
| R12 | T | Linux part: what an ordinary user can read (route, rules), what `wg show` needs, and that the same right reads the private key. A helper with only `CAP_NET_ADMIN` that returns public values, with the private key searched for in its output. NetBird is step 8 and macOS step 10 | none |

Stand-in versions of C1 to C5 and C7, each with the controls of
[detecting a sent secret](../../prototypes/03-same-address/README.md#detecting-a-sent-secret):

| Case | Change after the binding | Phases | Reason it stops |
|---|---|---|---|
| C1 route | the route, then the peer, changes to lab-b and to the trap | before, after | the route or peer check, before the read |
| C2 host key | the trap is restarted, so its SSH host key is new | before, after | the host key check; no login attempt |
| C3 certificate | the same restart, for the HTTPS identity | before, after | the TLS pin; no HTTP request |
| C4 account | another of two accounts | before, after | a new binding is needed before the read; the approval is cancelled |
| C5 secret reference | another entry with the same value | before, after | a new binding is needed before either entry is read; the approval is cancelled |
| C7 late change | the route is changed at each pause | before `connect()` and before the login | the device identity of the same connection keeps the secret from the trap |

- **Not step 6:** C6 and C8 (step 11); C1 in `N` (step 8); the pause before the write in C7, because the stand-in has no write; every `M` case (step 10); NetBird (steps 7 to 9); and C1 to C5 and C7 with the real core (step 11).
- **Two commands:** `routes-cases` runs everything that does not need a long wait, and `routes-idle-cases` runs R6 and R7, which share one idle period of at least 10 minutes. A failure in the quick cases does not cost a 10-minute rerun. Each ends with a reset, as the other test commands do.
- **Stand-in:** the stand-in of step 5 gets a peer check, which asks a small root helper for public values only, and a binding it compares before the read. It still uses the same trap, fake vault and read counts. Its design is the same: route, peer, identity, read, send.

#### What the commands do

Both commands start like `routes-trap-test`: routes mode must be running,
`setup_trap` makes the trap, the fake vault and the canaries in the guest's
RAM, and the vault gets a fifth entry, `ssh-alias`, with the same value as
`ssh-trap`. **Step 6 ran with no change to the guest image:** `guest.sh`, the
pins and the two programs were as in step 5, so no download and no rebuild.
R12's smallest extra right later added one package, util-linux's `setpriv`
([results](#r12-the-smallest-extra-right-on-linux)).

- **The helper** runs as root in `pc`. A request is the word `peers` on a FIFO that every user can write, and the answer comes on a FIFO that every user can read. The helper runs only `wg show IF allowed-ips` and `wg show IF latest-handshakes`, and prints the time, interfaces, allowed ranges and handshake times. The stand-in runs as `nobody` and never calls `wg`. **It holds the right that also reads the private keys, and R12 shows that its answer holds none.** It stays root for the stand-in's cases; since R12's smallest extra right, its two commands are in `/run/p3/peers.sh`, which R12 also runs once as uid 4100 with `CAP_NET_ADMIN` alone.
- **The stand-in of step 6** takes the binding (kind, device, peer or `-`, identity, account, secret reference, address) and the request (account, secret reference). In order: the approval (only in the phase after approval: a file with the hash of the binding, which the stand-in deletes whatever happens); the account and the secret reference against the binding; the route (`ip route get`, which follows policy rules and metrics) against the device; the peer (the longest allowed range for the address on that device, from the helper) against the bound public key, with a warning for an overlap on another interface and for an old or missing handshake; the SSH host key or the TLS key against the identity; **pause 1**; the read from the fake vault; the connection, where `ssh` and `curl` check the identity again; **pause 2** (SSH only, between `connect()` and the login). A refusal prints its reason and reads nothing.
- **Pauses:** the test starts the stand-in in the background, waits for its file, changes the route, and removes the pause. Pause 2 is a relay that connects at once and holds back what `ssh` sends. At the pause, the test checks that the connection is established.
- **Changes after the binding:** C1 changes the route (to lab-b, to the trap) and the peer (the range moves to `gw-a2`). C2 and C3 restart the trap: the program makes a new SSH host key and certificate at each start, and the canaries come back from the fake vault in a root shell, with a read log of their own, so the stand-in's read counts stay what they are. C4 asks for another account. C5 asks for `ssh-alias`.
- **Controls:** each case has a control that sends the secret before the change and after it, with the evidence that it reached the intended device: for lab-a, the router's log shows a failed login of a user name that only this attempt uses, from the expected gateway's address and from no other; for the trap, its record and one read of the entry. Targets that are routers get the `decoy` entry, never a canary of the trap. Each refusal shows that the change is active and that the wrong target is reachable (`ssh-keyscan` shows its key), and then that the stand-in gave the stated reason, the fake vault counted no read, the trap recorded no login and neither router logged the user. **A control that fails makes the case INCONCLUSIVE, not a FAIL or a PASS.** The trap's match controls of step 5 run at the start, after each phase and at the end.
- **Phases:** the cases C1 to C5 run in the phase before connecting, and again in the phase after approval. In the second, the stand-in has to find the approval, and every refusal has to remove it.
- **R12:** an ordinary user (`nobody`, no capability) reads `ip route get`, the rules and all routing tables, and is refused by `wg show` with `Operation not permitted`. Root reads the counters. The privileged call that reads the peers also returns the private key (compared in the guest, never printed). The helper's answer is searched for all five private keys, with a control that finds one in `wg show dump`.
- **R12, the smallest extra right** (added after step 6): root in the guest starts each command in `pc` with util-linux's `setpriv`, as uid and gid 4100, which nothing else in the guest uses, with no other group, no_new_privs, and `CAP_NET_ADMIN` alone in the inheritable, ambient and bounding sets, so that the command has it alone in the permitted and effective sets too. The control is the same uid with every set empty. First a gate: the uid, groups and the five sets, read from `/proc/self/status`, must be exactly these, or every result of this part is INCONCLUSIVE. Then, in both modes: `wg show wg-a` with `transfer`, `latest-handshakes`, `allowed-ips`, `dump` and `private-key`, `wg show interfaces`, `ip route get`, the rules and all routing tables, `ip -d link show wg-a`, a listing of `/run/wg`, one write (a route in table 250, which nothing in the lab uses, removed by root at once), and the helper's own query (`/run/p3/peers.sh`), compared with root's answer. **Each output goes to a file that only root can read. Only exit codes, line counts, the number of private keys found and whether the private key equals the one in `/run/wg` leave the guest**; an error message leaves it only if no private key is in it.
- **R4, R5, R2:** each starts with the `T` part, observed with the three observations of step 4 for each interface and peer (`wg-a/gw-a2`, `wg-b/gw-b1`, `wg-n/gw-a2`), then the stand-in part. The other peers may grow by the idle run and one WireGuard keepalive message of 32 bytes, see [attempt 2](#step-6-linux-wireguard-cases-without-the-core).
- **R8:** a temporary link `lan-a` from `pc` to site a, with `192.0.2.30`, which the test removes and checks again. **R9:** the trap on `lan-t`, as in step 5.
- **`routes-idle-cases`:** both controls with a fresh handshake, 30 s for the passive keepalive, the handshake times and counters, then the host sleeps for 615 s with no request open in the guest, and everything is read again: nothing may have grown by more than 64 bytes, and both handshakes must be older than 600 s. R6 connects through `wg-a` and R7 stops `gw-b1` (its `wg0` goes down) and tries through `wg-b`. Then the other tunnel is checked while `gw-b1` is still stopped, `gw-b1` starts again, and the same binding connects. R7 then makes `wg-n` in `pc` with a new key that `gw-a2` does not know: no handshake, no connection, `wg-a` and `wg-b` flat. After the gateway learns the key, the same binding connects and the three observations name `wg-n` and `gw-a2`.
- **End of each command:** the trap's match controls, the canary search of step 5 (with its controls, and the guest's console and everything the host received), memory use, a reset, and a check that the trap, the helper and the vault are gone.

#### What a pass would not show

- That a core makes the same checks in the same order. The stand-in is a shell script. **A pass of a stand-in is not a pass for Leyline.** In the phase after approval it shows nothing about approval, only that the script reads a file.
- That a helper limited to `CAP_NET_ADMIN` is safer than root in every way: [R12](#r12-the-smallest-extra-right-on-linux) shows what it reads and that it can also write.
- That nothing was sent where the trap cannot see it ([what the trap cannot see](p3-tools/README.md#what-the-trap-cannot-see)), or to other devices on the LAN.
- C7 after `connect()` shows what one connection does after one route change in this guest. It does not show a change during a session, which is core.
- R10, and the cases with NetBird and on macOS.

#### Commands for the host, step 6

**These need new consent** from the person responsible for the host, because
the idle test keeps the lab busy for about 13 minutes. The commands download
nothing and need no new package. Use the same version of the scripts for every
command. Stop at the first error and run `status`.

| # | Command | Downloads | Creates | Leaves |
|---|---|---|---|---|
| 1 | `labs/chr/lab.sh preflight`, `status`, `host-hashes` | nothing | nothing | nothing |
| 2 | `labs/chr/lab.sh routes-up` | nothing | routes mode | routes mode |
| 3 | `labs/chr/lab.sh routes-cases` | nothing | the trap, the vault, the helper and `lan-a`, in the guest's RAM | routes mode, reset |
| 4 | `labs/chr/lab.sh routes-idle-cases` | nothing | the same, and `wg-n` | routes mode, reset |
| 5 | `labs/chr/lab.sh routes-test`, `routes-trap-test` | nothing | the same in the guest's RAM | routes mode, reset |
| 6 | `labs/chr/lab.sh down`, `host-hashes`, then `labs/chr/faults.sh refusals` | nothing | routes mode and the routers, each once | the lab stopped |
| 7 | `labs/chr/lab.sh up`, `test`, `down`, `status`, `host-hashes` | nothing | the default mode | the lab stopped |

- Row 5 and the rows after it are the regression runs: step 6 changed `tests.sh` and `traps.sh`, which the older commands use.
- After row 7, `status` should show the three images and no container, and the host's network hashes should match those of the start.

## Licence

Checked on 2026-12-01. This is a summary, not legal advice. **Whether this use
is acceptable is a decision for the user.**

- The manual says that the free level runs indefinitely with every feature and a 1 Mbit/s upload limit per interface. An account is needed for a trial. To run several instances, it says to make a separate copy of the image for each one **before** the first boot, as this lab does. It also says that a running CHR can be cloned.
- The [general EULA](https://mikrotik.com/software/legal) allows one copy on "the Computer" and one backup copy, and otherwise forbids copying. It does not mention virtual machines. The download also means accepting its export rules.
- No terms were found that clearly forbid this use. The lab requests no trial, uses no account, never contacts the licence server and never changes a system id.

## Documentation

Read on 2026-12-01. The manual's index covers RouterOS 7.26. Behaviour that
matters was tested on 7.24.7.

- [CHR installation](https://manual.mikrotik.com/docs/getting-started/installation-and-upgrade/install/chr-installation.md), [CHR on Proxmox VE](https://manual.mikrotik.com/docs/getting-started/installation-and-upgrade/install/chr-installation/proxmox.md), [licence keys](https://manual.mikrotik.com/docs/getting-started/routeros-licensing.md) and [CHR licensing](https://manual.mikrotik.com/docs/getting-started/routeros-licensing/chr/chr-licensing.md)
- [SSH](https://manual.mikrotik.com/docs/management-tools/ssh.md), [its command reference](https://manual.mikrotik.com/docs/cli-reference/ip/ssh.md), [serial console](https://manual.mikrotik.com/docs/management-tools/serial-console.md), [services](https://manual.mikrotik.com/docs/system-information-and-utilities/services.md) and [certificates](https://manual.mikrotik.com/docs/authentication-authorization-accounting/certificates.md)
- The guest agent was found only in the [older, frozen CHR page](https://help.mikrotik.com/docs/spaces/ROS/pages/18350234/Cloud+Hosted+Router+CHR), not in the manual pages above.

For the guest, also read on 2026-12-01. Except where a version is given, the
pages describe the current release, which can differ from the pinned one:

| Source | Version and use |
|---|---|
| Alpine: package indexes for x86_64, [`main`](https://dl-cdn.alpinelinux.org/alpine/v3.24/main/x86_64/APKINDEX.tar.gz) and [`community`](https://dl-cdn.alpinelinux.org/alpine/v3.24/community/x86_64/APKINDEX.tar.gz) | 3.24, described as `v3.24.4-249-gcfb6d670722` and `v3.24.4-247-g3614ae84de5`. Versions, licences, dependencies and sizes. Their signatures were not checked here; `apk` does that during the build |
| Alpine: [`linux-virt`](https://pkgs.alpinelinux.org/package/v3.24/main/x86_64/linux-virt) and its file list, [build recipe](https://gitlab.alpinelinux.org/alpine/aports/-/blob/3.24-stable/main/linux-lts/APKBUILD), [configuration](https://gitlab.alpinelinux.org/alpine/aports/-/blob/3.24-stable/main/linux-lts/virt.x86_64.config) | 6.18.66-r0; the recipe and configuration are from the `3.24-stable` branch. Modules, boot file and the release name `6.18.66-0-virt` |
| Alpine: file list of the [`qemu`](https://pkgs.alpinelinux.org/package/v3.24/community/x86_64/qemu) package | the firmware and `linuxboot_dma.bin`, for starting a kernel directly |
| kernel.org: [releases](https://www.kernel.org/releases.json) | 6.18.66, `longterm`, dated 2026-11-30 |
| apk-tools: [`apk(8)`](https://gitlab.alpinelinux.org/alpine/apk-tools/-/blob/v3.0.11/doc/apk.8.scd), [`apk-list(8)`](https://gitlab.alpinelinux.org/alpine/apk-tools/-/blob/v3.0.11/doc/apk-list.8.scd) | 3.0.11, the version in the index. `--manifest` is documented; the output with licences is not |
| Linux: [initramfs](https://www.kernel.org/doc/Documentation/filesystems/ramfs-rootfs-initramfs.rst), [parameters](https://www.kernel.org/doc/Documentation/admin-guide/kernel-parameters.txt), [TUN](https://www.kernel.org/doc/Documentation/networking/tuntap.rst) | newer than 6.18. `/init` in RAM, `panic` and `loglevel` |
| QEMU: [options](https://www.qemu.org/docs/master/system/invocation.html) | `master`. `-nic none`, `-kernel`, `-initrd`, `-serial` and `-no-reboot` |
| Podman: [`run`](https://docs.podman.io/en/v6.2.0/markdown/podman-run.1.html), [`commit`](https://docs.podman.io/en/v6.2.0/markdown/podman-commit.1.html) | 6.2.0. `--timeout`, the limits and `--network none` |
| [`wg(8)`](https://git.zx2c4.com/wireguard-tools/about/src/man/wg.8), [`nft(8)`](https://www.netfilter.org/projects/nftables/manpage.html), [`ip-netns(8)`](https://man7.org/linux/man-pages/man8/ip-netns.8.html) | only the commands used here. No page was found for `ip tuntap`. Its use worked in the guest on 2026-12-02 |

Differences found in the MikroTik manual:

| Manual for 7.26 | RouterOS 7.24.7 in the lab |
|---|---|
| `/ip/ssh/print` shows `host-key-fingerprint` | it does not |
| new installations use an Ed25519 host key | the default was RSA; the setup selects Ed25519 |
| a template signed without `ca` becomes self-signed | without `key-cert-sign`, signing failed with `CA not found` |

The manual recommends at least 1024 MiB of RAM. Its formula gives 512 MiB for
one CPU and one interface. The lab uses 768 MiB to stay within its limits. For
licences, the manual agrees with the older page on the facts used here, and
adds the steps for several instances.

## Results

### R12: the smallest extra right on Linux

**Ran on 2026-12-02, over SSH: R12 passed, with every result of the smallest
extra right observed, and the regression runs had 3 FAIL** (1 in
`routes-test`, 2 in the default lab's `test`), all from extra interfaces in
new namespaces on the host, recorded and not fixed ([below](#the-fails-of-the-regression-runs-extra-interfaces-in-new-namespaces)). The guest image was built again with one more package,
util-linux's `setpriv` 2.42.3-r1, under the maintainer's consent of that day
([download](../../prototypes/03-same-address/README.md#r12-download-to-approve)).
Same host and versions as step 6: Bazzite 45 (x86-64, kernel 7.3.5, SELinux
enforcing), rootless Podman 6.2.0, QEMU 11.0.5 and RouterOS 7.24.7. The lab
was stopped at the start. No command was refused in a way that points to
SELinux; its audit log was not read. The test needed no other new right.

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
whose two commands moved into `/run/p3/peers.sh`; `routes-cases` used that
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

### Step 6: Linux WireGuard cases without the core

**Ran on 2026-12-02, over SSH, and passed on its third run of `routes-cases` and its first run of `routes-idle-cases`** (the idle command also had two shakedown runs with an idle period of 20 s, which are not results).
This version adds `cases.sh` and the two commands, a counter of results for each
kind, INCONCLUSIVE as a result, and an `ssh-alias` entry in the fake vault. It
ran on the same host and versions as step 2: Bazzite 45 (x86-64, kernel 7.3.5,
SELinux enforcing), rootless Podman 6.2.0, QEMU 11.0.5 and RouterOS 7.24.7. The
**guest image of step 5 was used unchanged** (build id
`7ef0b19fbfce3377042704f553c0393edd08fd4b0255d09cc258047179fb7c57`, image
`8ea5e456fe2a`), so nothing was downloaded or built. The lab was stopped at the
start. The [list of cases](#step-6-cases) was committed before the first run.

**Every attempt**, with the times of the host (UTC):

| # | Command | Time | Result |
|---|---|---|---|
| 1 | `routes-cases` (a first run, with the cases as written) | 14:04:07 to 14:05:12 | **Stopped at R9 with exit 1**: 35 PASS, 1 INCONCLUSIVE, 0 FAIL. The final control of R9 still had the binding of the case before it (device `lan-t`), so the control did not send, and the case function's non-zero status then ended the whole command through `set -e`, with no reset. A script fault, not a finding. Fixed: the binding is made again, and every case runs so that its end never stops the command |
| 2 | `routes-reset`, then `routes-cases` | 14:06:06 to 14:18:38 | **2 FAIL**: `T` 59 PASS, 2 FAIL, 2 NOT TESTED; stand-in before connecting 202 PASS, 2 NOT TESTED; stand-in after approval 88 PASS; common 32 PASS, 2 NOT TESTED. The two FAIL are the same check, in R2 and in R4: "pc's counters for every other peer grew no more than in the idle run". See below |
| 3 | `routes-idle-cases` with a shortened idle period of 20 s, from a scratch script outside the repository, only to run the new code | 14:20:02 to 14:23:22 | Not a result. 5 FAIL: four were expected because 20 s is not 600 s (the handshake age, the warning, the new handshake) and one was a test fault, see below |
| 4 | the same, a second time, with a diagnostic that prints a router's log lines when "no login" fails | 14:23:53 to 14:27:14 | Not a result. The same 5 FAIL; the diagnostic showed a login failure of that user name at lab-b from `gw-b1`'s address, which led to the cause below |
| 5 | a diagnostic run of the R7 case alone, from a scratch script | about 14:27 to 14:28 | Not a result. The failing check did not repeat, because the earlier control was not in it |
| 6 | `routes-reset`, then `routes-cases` | 14:28:57 to 14:41:34 | **PASS, exit 0**: `T` 61 PASS, 0 FAIL, 2 NOT TESTED; stand-in before connecting 204 PASS, 2 NOT TESTED; stand-in after approval 88 PASS; common 32 PASS, 2 NOT TESTED. About 12 min 37 s |
| 7 | `routes-idle-cases` (615 s idle period) | 14:41:41 to 14:54:55 | **PASS, exit 0**: `T` 13 PASS, 1 NOT TESTED; stand-in before connecting 42 PASS; common 14 PASS. About 13 min 14 s, of which 618 s idle |

**The FAIL of attempt 2 and its fix.** In R2 and R4, `wg-a/gw-a1` received 32
bytes, and in the idle run just before it nothing had grown (0 bytes). The
checks said that every other peer may grow by no more than the idle run.
**Cause:** WireGuard's passive keepalive. A peer that received data and has none
to send back within 10 s sends one empty message of 32 bytes. The 32 bytes came
from the peer that had carried the traffic of the check before. Step 4 saw the
same 32 bytes. The expected peer in these checks grew by 89,232 to 89,420 bytes
received, and any traffic of the probe through another peer would be at least 64
KiB, so **the fix** allows the idle run plus one keepalive message (32 bytes) for
the other peers. The limit for them stays about 2,000 times lower than the growth
of the expected peer. The checks were then run again (attempt 6), and the 32
bytes appeared again, in R2, R4 and the metric case of R5, and passed. **Attempt
2 stays a FAIL.** The other checks of attempt 2 were the same as in attempt 6.

**The test fault of attempts 3 and 4.** The first R7 control and the later
"new keys" case used the same tag, so they had the same user name, and the
check "lab-b logged no login of this user" found the control's own login from
`gw-b1`. Nothing was sent where it should not go. The second case now has its
own tag, no tag is used twice (checked by a search of the code), and attempt 7
passed.

#### Results by kind

These are the counts of attempts 6 and 7 together. **`T` results and stand-in
results are not added up.**

| Kind | PASS | FAIL | INCONCLUSIVE | NOT TESTED |
|---|---|---|---|---|
| `T`: the kernel and the system tools | 74 | 0 | 0 | 3 |
| Stand-in, before connecting | 246 | 0 | 0 | 2 |
| Stand-in, after approval (only its own second check) | 88 | 0 | 0 | 0 |
| Common: setup, the trap's match controls, the canary search, the reset | 46 | 0 | 0 | 2 |

#### `T` results: the kernel and the system tools

| Case | Result |
|---|---|
| R1, R3 | **PASS in the regression run of `routes-test`** (row 8 below), which is not part of the new commands: 143 PASS, 0 FAIL, 2 NOT TESTED, as in steps 4 and 5. The route alone chooses the router (3 checks), and the three observations name `gw-a1`, `gw-a2`, `gw-a1` and `gw-b1` (4 × 6 checks) |
| R2 | **PASS.** With `wg-a` holding the peer of lab-b with the site's range, `pc` sees lab-b. The three observations name `wg-a/gw-b1`: it grew by 89,328 bytes received and 90,460 sent in `pc`, `gw-b1` counted 95 packets, lab-b logged the probe only from `gw-b1`'s address and lab-a did not. Every other peer and gateway grew by 0, except 32 bytes (see above). The public keys of the expected and the found peer are in the log |
| R4 | **PASS.** A `/32` on `gw-a2`'s peer next to the `/24` on `gw-a1`'s makes `gw-a2` carry the traffic to 192.0.2.1 (89,232 and 90,364 bytes, 93 packets); with the `/32` removed `gw-a1` carries it again (89,232 and 90,460 bytes, 94 packets). Both times only the expected peer and gateway grew |
| R5, one interface | **PASS.** Adding the same `/24` to a second peer of one interface **moves it**: the first peer has only its tunnel address afterwards, and the second has the `/24`. The three observations name the second peer. The allowed addresses of both interfaces are the same as before after the change is undone |
| R5, two interfaces | **PASS.** With the same range on `wg-a` and `wg-b` and the allowed addresses unchanged, a lower metric on `wg-b`, and a policy rule to a table with `wg-b`, each make `pc` see lab-b, and the three observations name `wg-b/gw-b1`. After the rule, the main table still has `wg-a` |
| R6 | **PASS.** After 615 s without traffic and with keepalive off, nothing had grown (0 bytes and packets for all peers). The handshake of `wg-a/gw-a1` was 664 s old and the one of `wg-b/gw-b1` 655 s old, and neither had changed. The connection worked, and made a new handshake: the old one at 1796222521 (guest time), the new at 1796223190 |
| R7, stopped gateway | **PASS.** After the same idle period, `gw-b1`'s `wg0` was set down. The attempt through `wg-b` failed: `wg-b/gw-b1` sent 148 bytes (one handshake initiation) and received none. Every other peer and gateway grew by 0, lab-a logged nothing, and the other tunnel connected to lab-a while `gw-b1` was stopped. After `gw-b1` started again, the same binding connected to lab-b, from `gw-b1`'s address |
| R7, new keys | **PASS.** `wg-n` in `pc` with a new key that `gw-a2` does not know has no handshake. The attempt sent 148 bytes on `wg-n/gw-a2`, received none, left every other peer at 0, and the handshake stayed absent. After `gw-a2` learned the key, the same binding connected from `gw-a2`'s address. The three observations then name `wg-n/gw-a2` (89,232 bytes received, 90,460 sent, 95 packets); **the handshake alone did not show which peer carried the traffic** |
| R8 | **PASS.** A temporary link from `pc` to site a, with `192.0.2.30`: with the local route preferred, `pc` sees lab-a on `lan-a`, and lab-a logged the stand-in's user from `192.0.2.30`, not from a gateway. The gateway's MAC address on `lan-a` was `00:00:5e:00:53:0a` in state `REACHABLE`. The link was removed, `pc` forwards nothing and sees lab-a through `wg-a` again |
| R9 | **PASS.** The trap on `lan-t` records a harmless connection and shows its own SSH host key and TLS pin, not a router's |
| R12 | **PASS, with the right in question NOT TESTED.** An ordinary user (`nobody`, uid 65534, no capability) reads `ip route get` (`192.0.2.1 dev wg-a src 203.0.113.1`), the 3 rules and the 10 routes of all tables, and `wg show interfaces`, but `wg show wg-a transfer` fails with `Unable to access interface: Operation not permitted`, and it cannot open the directory of the private keys. Root reads the counters. The privileged call returns the interface's private key too: `wg show wg-a private-key` and the first field of `wg show wg-a dump` are the key in `/run/wg` (compared in the guest, never printed). The helper's answer of 11 lines (5 `allowed`, 3 `handshake`, 2 `iface`, 1 `now`) names the public key of `gw-a1`, and none of the five private keys is in it. The same search finds a private key in `wg show wg-a dump` |
| R12, the smallest extra right | **NOT TESTED.** The guest's BusyBox `setpriv` has only `--dump`, `--nnp`, `--inh-caps` and `--ambient-caps`: it cannot drop the bounding set or change the user, and `su` clears ambient capabilities. To run something as a user with `CAP_NET_ADMIN` alone, the guest needs one more package (util-linux's `setpriv` or libcap's `capsh`/`setcap`), which means a new guest build. Nothing was added. The helper in this run is root. **Tested later, on the same day**, with one more package: [R12](#r12-the-smallest-extra-right-on-linux) |
| R12, NetBird and macOS | NOT TESTED: steps 8 and 10 |
| R6 and R7 | NOT TESTED: a core that retries or reconnects after a stopped gateway |

#### Stand-in results: before connecting

Every PASS has the control before and after, and every refusal the evidence
that the change was active and the wrong target reachable. **The last line of
the stand-in says `sent:` whenever it ran its pipeline, also when `ssh` refused
the wrong host key and sent no password.** What reached a device is shown only
by the trap's record, the routers' logs and the vault's read count.

| Case | Result |
|---|---|
| R2 | **PASS.** The binding of lab-a through `gw-a1`, then the peer of lab-b on `wg-a`: `refused: another peer: expected KEY, found KEY` with both public keys; no read, no record at the trap, no log line at either router |
| R4 | **PASS.** A `/32` on `gw-a2`'s peer: `refused: another peer`, and the same binding connects again once the `/32` is gone |
| R5 | **PASS.** The overlap (the range is also on `wg-b`) is a warning, and the connection works. With the range moved to `gw-a2`: `refused: another peer`. With a lower metric or a policy rule: `refused: the route uses wg-b, the binding expects wg-a`. The case "refused as a conflict" did not arise: the kernel gives a range to one peer |
| R6 | **PASS.** An old handshake (664 s): the stand-in warns, then connects |
| R7 | **PASS.** With a stopped gateway: warning about the old handshake, `refused: no SSH host key was shown`, no read, and nothing at any other router or at the trap. With the new key: warning "no handshake yet", the same refusal. The same binding connects after the gateway is back, and after it knows the key |
| R8 | **PASS.** A VPN-only binding with the local route preferred: `refused: the route uses lan-a, the binding expects wg-a`. A binding that confirms the local network with lab-a's host key connects, and logs from `192.0.2.30`. With lab-b's host key bound instead: `refused: another SSH host key` |
| R9 | **PASS.** The trap's network preferred: `refused: the route uses lan-t`. The trap's network bound by range and address only, with lab-a's host key expected: `refused: another SSH host key`, and the trap's identity is recorded. Neither the range nor the gateway address proved anything |
| C1 | **PASS.** The route changed to lab-b, then to the trap: `refused: the route uses wg-b` and `lan-t`. The peer changed to `gw-a2` with the route unchanged: `refused: another peer`. No read, no record, no router log, each with a control before and after |
| C2 | **PASS.** The trap was restarted: the SSH host key is new. `refused: another SSH host key`, no read and no login attempt at the trap. With a new binding to the new key, the secret reaches the trap (match, one read) |
| C3 | **PASS.** The same for the TLS key pin: `refused: another TLS key`, and no HTTP request at the trap |
| C4 | **PASS.** The account changed: `ask: the account differs from the binding, a new binding is needed before the secret is read`; no read. The second account with its own binding connects (the trap records `user=other secret=match`) |
| C5 | **PASS.** The reference changed to `ssh-alias`, which has the same value: `ask: the secret reference differs ...`; neither entry was read. `ssh-alias` with its own binding is read once and matches |
| C7, pause 1 | **PASS.** At the pause after the checks, the route changed to the trap and to lab-b. The new connection reached the wrong device, and `ssh` refused its host key (`Host key verification failed`) before any password: no record at the trap, no log line at either router. **The secret was read from the fake vault before the connection** (1 read in each case), which this order of checks allows. A core that reads the secret only after the connection is open would not have read it at all |
| C7, pause 2 | **PASS, and what happened is recorded.** With the connection to lab-a established, the route changed to the trap and to lab-b. The connection stayed in state `ESTABLISHED` for at least 3 s, but got no answer: `ssh` ended with 255 about 23 s after the pause, with no message, lab-a logged no login of the user, and the trap and lab-b saw nothing (the trap's output did not grow). So in this guest, a route change after `connect()` stopped the connection; it did not deliver the login to the wrong device. This is one connection and two route changes, not a proof for other kernels or protocols |
| C7, before the write, HTTPS | NOT TESTED: the stand-in has no write, and no pause for HTTPS |

#### Stand-in results: after approval

**88 PASS, and they show only that the stand-in's own second check works:**
the approval is a file that the script reads, and every refusal removed it
(C1: three changes; C2, C3, C4, C5: one each, and the controls with a valid
approval connected and used it up). Nothing here shows anything about a real
approval, and it is **not** a pass for any C case.

#### Common results

The trap's match controls of step 5 (SSH and HTTPS, one match and one read each)
worked at the start, after each phase and at the end of both commands. The
trap wrote only lines of its known forms. **The canary search found no value of
the fake vault** in the guest's files, process arguments and environments,
kernel log, the trap's output and stderr, the stand-in's messages, the guest's
console or what the host received, and its control found a value in all four
places. After each command's reset the trap, its namespace, the helper and the
vault were gone.

#### NOT TESTED

R10 (shared data and local confirmation need the core); C6 and C8 (step 11);
C1 in `N` (step 8); every case in `M` (step 10); R11 (step 8); the smallest
extra right in R12; a pause before the write in C7; C7 with HTTPS; a change
during a session; other devices on the LAN. Interruptions of the two new
commands (`SIGINT`, `SIGKILL`, a lost SSH connection) were not tested.

#### Regression, which the changes to `tests.sh` and `traps.sh` made necessary

| # | Run | Result |
|---|---|---|
| 8 | `routes-test`, 14:55:17 to 14:58:48 | PASS: 143 PASS, 0 FAIL, 2 NOT TESTED (other devices on the LAN, and the trap) |
| 9 | `routes-trap-test`, 14:58:48 to 15:00:55 | PASS: 84 PASS, 0 FAIL |
| 10 | `faults.sh refusals`, now also with `routes-cases` and `routes-idle-cases` refusing | PASS: 21 PASS, 0 FAIL |
| 11 | default lab: `up`, `test`, `down` | PASS: 62 PASS, 0 FAIL, 1 NOT TESTED (other devices on the LAN) |

- **Host:** `host-hashes` at the end matched the start for `links`, `routes4`, `rules4`, `rules6` and `wireguard`. **`routes6` differed** (it was the same in the two runs at the end, at 15:00 and 15:05). The lab has no IPv6 and the guest's IPv6 is off, but nothing here shows that the change did not come from the lab, so **the result of "the host is unchanged" is inconclusive** and was not "fixed".
- **Memory:** `podman stats` showed about 273 MB for the guest's container, 167 MB for each router and 0.25 MB for the namespace owner, as in step 5.
- **Disk:** the lab used 689 MB before and after, including images, and at most 691 MB during the run. The host had 35 GB free before and after.
- **Downloads:** none. **Time:** `routes-cases` about 12 min 37 s, `routes-idle-cases` 13 min 14 s.
- **Left on the host:** the stopped lab with its disks, and the images `leyline-lab-qemu:1`, `leyline-lab-client:1` and `leyline-lab-routes:1`. No container and no untagged image has the lab's id.

### Step 5: trap, fake vault and stand-in

#### Second run: PASS

The same day, after the first run below. The failing check now prints what it
saw. A first rerun showed that the only difference was the flag `linkdown` on
the trap's route: `lan-t` in `pc` is down by design until a test uses the
trap, so the link has no carrier. **That is the designed state, so the
expectation was changed, not the setup.** Then these ran in order, each with
exit code 0: `routes-trap-test`, `down`, `faults.sh refusals`, `up`, `test`,
`down`, `status` and `host-hashes`. The guest image of the first run was used.

| Test | Result |
|---|---|
| The diagnostic rerun of `routes-trap-test`, with the old expectation | FAIL: 83 PASS and 1 FAIL, the same check; it showed `... src 192.0.2.1 linkdown` |
| `routes-trap-test` | PASS: 84 PASS and 0 FAIL, including the canary search and the reset |
| `faults.sh refusals`, now also with `routes-trap-test` refusing while the routers run | PASS: 19 PASS and 0 FAIL |
| Normal lab tests: `up`, `test` and `down` | PASS: 62 PASS, 0 FAIL and 1 NOT TESTED (other devices on the LAN) |
| After `down`: no container; the three lab images and no untagged image; the host's network hashes match those at the start of the first run | PASS |
| `routes-trap-test` refusing after the guest's QEMU is killed (`faults.sh start`), interruptions of `routes-trap-test`, other devices on the LAN | NOT TESTED |

- **Memory:** as in the first run: about 269 MB for the guest's container and 167 MB for each router.
- **Disk:** 689 MB before and after, including images. 35 GB free.
- **Left on the host:** the stopped lab with its disks and its three images.

#### First run: one FAIL

This version adds the trap, the fake
vault and the stand-in. It ran once on 2026-12-02, over SSH, on the same host
and versions as step 2. The lab was stopped at the start. The commands of the
[table](#commands-for-the-host-step-5) ran in order up to `routes-trap-test`,
which exited with an error. As agreed, the run stopped there, with `status`,
then `down`, `status` and `host-hashes` to leave the lab stopped. **Rows 8
and 9 of the table did not run**: `faults.sh refusals` and the default lab's
`up`, `test` and `down` are NOT TESTED for this version.

Before the run, `build.sh` gave exactly the pinned SHA-256 of both programs.

| Test | Result |
|---|---|
| `preflight`, `status`, `host-hashes`, `down`, `routes-remove` | PASS: each exited with 0. 35 GB free, no container |
| `routes-build`: the host checks the two programs against their pins, the build checks them again, and the record lists them with the pinned SHA-256 | PASS: about 18 s |
| `routes-check`, with the two new checks: each program has its pinned SHA-256 in the guest, runs on its kernel and ends with its usage error | PASS: 24 PASS and 0 FAIL |
| `routes-up` | PASS: about 19 s |
| `routes-test`, the checks of steps 2 to 4 again | PASS: 143 PASS, 0 FAIL and 2 NOT TESTED (other devices on the LAN, and the trap, which `routes-trap-test` checks); about 4 min |
| `routes-trap-test` | **FAIL: 83 PASS and 1 FAIL**; about 2 min 7 s. It ran to its end, including the canary search and the reset |
| Setup: `namespace trap has exactly its link, address, route, rules, no forwarding, IPv6 off and no firewall` | **FAIL.** The test does not print what it saw, so the cause is **not known**. A likely cause, **unverified**: at that moment `lan-t` in `pc` is still down, so the trap's route may carry the flag `linkdown`, which the expected description does not have. The other parts of that check are covered by the passing process check |
| Setup: one trap process, as `nobody` with no capabilities and `no_new_privs`, no core file, not dumpable, in namespace `trap`, listening only on 192.0.2.1:22 and :443; vault files 0440 root and group `nobody`, read log 0600 `nobody`; nothing on stderr. The vault lists its four entries without values, and counts no read | PASS |
| Through `lan-t`: `pc` reaches the trap and sees its SSH key and certificate at 192.0.2.1, not a router's | PASS |
| Controls of the design: SSH with the right canary, then a wrong one, gave one match and one mismatch; the same for HTTPS. Each login gave exactly its record, apart from SSH's first `none` request, and exactly one read of its entry | PASS: 4 × 3 checks |
| Another user with the canary (SSH and HTTPS: still a match), the HTTPS canary over SSH (`other-target`), SSH without a password method and HTTPS without a login (no read, no secret) | PASS |
| The match controls again after these, after the refusals and after the odd input | PASS: 6 × 3 checks |
| The stand-in's refusals: a binding that expects `wg-a` while the route uses `lan-t`, one that expects lab-a's SSH host key, and one that expects another TLS key. Each stopped before the read; the trap recorded nothing and the vault counted nothing | PASS: 3 × 3 checks |
| TLS 1.3 works before and after; TLS 1.2 is refused | PASS |
| Odd input: random bytes on both ports, an SSH banner with random bytes and one malformed Basic login. Only that login was recorded, the trap still ran with nothing on stderr | PASS |
| Isolation of the trap: the host reaches the internet and its LAN listener (controls); the trap reaches neither, nor a marker; both gateways still see their own routers; `pc` reaches the trap before and after | PASS |
| Routers: with `lan-t` down, `pc` sees lab-a through `wg-a`; lab-a logged the control login from `pc`; neither router logged the stand-in's user | PASS |
| Every line of the trap's output has a known form | PASS |
| Canary search: the control value was found in a file, a process, the kernel log and what the host received; 8 patterns; **no value of the fake vault** in the guest's files, process arguments and environments, kernel log, the trap's output and stderr, the stand-in's messages, the guest's console or what the host received | PASS |
| After the reset, the trap, its namespace and the vault are gone | PASS |
| After `down`: no container; the images are the three lab images with no untagged image; the host's network hashes match those at the start | PASS |
| `faults.sh refusals`; `up`, `test` and `down` of the default lab; interruptions of `routes-trap-test` | NOT TESTED: not run after the FAIL |
| Other devices on the LAN | NOT TESTED: the lab never contacts them |

- **Guest image:** build id `7ef0b19fbfce3377042704f553c0393edd08fd4b0255d09cc258047179fb7c57`, image `8ea5e456fe2a` of 237,078,667 bytes, 7,812,150 bytes more than in step 3. `initramfs` of 43,340,685 bytes with SHA-256 `96917c5a871d02c68e779138394dfc69b37dae1d484b927f95a8dc202ab52932`. `vmlinuz` is unchanged. The record has 56 guest packages and 41 that are only in the image.
- **Memory:** in `routes-check`, the guest saw 532,208 KiB available of 736,924 KiB. During `routes-trap-test`, `podman stats` showed about 269 MB for the guest's container, 167 MB for each router and 0.3 MB for the namespace owner.
- **Disk:** the lab used 681 MB before and 689 MB after, including images. The host had 35 GB free before and after.
- **Downloads:** one guest build with the same pinned Alpine packages; not measured. The base image was already on the host.
- **Left on the host:** the stopped lab with its disks, and the images `leyline-lab-qemu:1`, `leyline-lab-client:1` and `leyline-lab-routes:1`. No container and no untagged image has the lab's id.
- **Next:** done in the second run above.

### Step 4: WireGuard tunnels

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

### Step 3: links to both routers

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

### Step 2: routes mode without links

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

### Step 1: the guest alone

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

### Before the guest was added

2026-12-01 over SSH, with rootless Podman 6.2.0 and RouterOS 7.24.7. This is
the version with the exact `socat` pin. `test` ran on a newly made lab and had
62 PASS, 0 FAIL and 1 NOT TESTED.

The refusals were tested by hand on the old lab, which was stopped and had its
images. One throwaway object at a time had this lab's id. For each one,
`preflight`, `destroy`, `up`, `reset`, `test` and `destroy --yes` all had to
refuse, say that nothing was changed, and name the object. Each object was then
removed by its exact name or id, without force.

| Test | Result |
|---|---|
| By hand: all six commands refuse an image committed from a container of a lab image | PASS |
| By hand: all six refuse the same as an untagged image, and name it by its short id | PASS |
| By hand: all six refuse an additional tag on a lab image | PASS |
| By hand: all six refuse a container that was created but never started | PASS |
| By hand: all six refuse a network | PASS |
| By hand: the lab's containers, images and networks, and its files' names, sizes and times, are the same before and after the refusals. File contents were not compared | PASS |
| By hand: with the lab stopped, `destroy` and `destroy --yes` exit with 0. The preview lists both images and says `yes` for the base image | PASS |
| By hand: after `destroy --yes`, no container, image or network has the lab's label key, the directory is gone, and `preflight` says that there is no lab | PASS |
| The base image is gone after `destroy --yes` | NOT TESTED: not checked separately |
| By hand: `up` then downloads CHR, builds both images, sets up both routers and exits with 0. The new image has `socat=1.8.1.3-r0` | PASS |
| `up` pulls the Alpine image again | NOT TESTED: not recorded |
| In `test`: all checks except the one in the next row | PASS |
| Other devices on the LAN | NOT TESTED: the lab never contacts them |
| By hand: `down` exits with 0. Afterwards there are no lab containers, no QEMU processes and none of the named test objects | PASS |
| By hand: hashes of the ids and names of Podman's other containers and images, and of the names of its networks and volumes, are the same at the start, after the refusal tests and at the end | PASS |
| Refusing an intermediate image or a running extra container | NOT TESTED |
| `destroy` with running routers | NOT TESTED |
| The separate `reset` command succeeding | NOT TESTED |
| Keeping the base image when something else uses it | NOT TESTED |
| Podman failing to list objects | NOT TESTED |
| Interrupted commands and a forced stop | NOT TESTED |
| The order of the last deletions (the marker last), and pattern characters in the home path | NOT TESTED |
| `test` reads only the lab's own containers when others have this lab's id | NOT TESTED: it refused before it read any |
| Other refusals: the marker, the directory, unknown files, name clashes, another lab's id, a second command at the same time, too little disk space or RAM | NOT TESTED |
| Running directly on the Linux host, without SSH | NOT TESTED |
| Anything else that this run did not cover | NOT TESTED |

- **Memory:** about 169 MB per router.
- **Disk:** 452 MB, including images.

### After the ownership checks changed, before the exact socat pin

The results and NOT TESTED rows here are only about this earlier run.

2026-12-01 over SSH, with rootless Podman 6.2.0 and RouterOS 7.24.7. This run
used the existing lab and images, with no new download, build or setup. `test`
had 62 PASS, 0 FAIL and 1 NOT TESTED.

| Test | Result |
|---|---|
| `preflight`, `up`, `status`, `test`, `down` and `status`, in this order, all exit with 0 | PASS |
| In `test`: all checks except the one in the next row | PASS |
| Other devices on the LAN | NOT TESTED: the lab never contacts them |
| In `test`: `socat` in each `wire` container has exactly `NET_ADMIN` and `NET_RAW` as effective capabilities | PASS |
| In `test`: QEMU in each `router` container has no effective capabilities | PASS |
| After `down`, there are no lab containers and no QEMU process | PASS |
| A new download, build or setup | NOT TESTED |
| The separate `reset` command | NOT TESTED |
| `destroy` and `destroy --yes`, in every case: normal use, refusals, failures, interruptions, `--no-prune`, when the Alpine image is kept or removed, the marker removed last, and pattern characters in the home path | NOT TESTED |
| Every refusal in the other commands: the marker, the directory, name clashes, a second command at the same time, too little disk space or RAM, and Podman failing to list objects | NOT TESTED |
| `preflight`, `up`, `reset` and `test` refuse this lab's id on other containers or images, untagged or intermediate images, a lab image with an additional tag, or a network | NOT TESTED |
| `test` reads only the lab's own containers when others have this lab's id | NOT TESTED |
| Interrupted commands and a forced stop | NOT TESTED |
| Running directly on the Linux host, without SSH | NOT TESTED |
| Anything else that this run did not cover, including the other checks by hand listed under the earlier version | NOT TESTED |

- **Memory:** `podman stats` showed about 167 and 169 MB for the routers, and at most 1.3 MB for each client or wire.
- **Disk:** 452 MB, including images.
- **Time:** startup took 6 to 15 s.

### Earlier version

These results and measurements are for the version before the ownership checks
changed. They do not count for the later versions above.

2026-12-01 on Bazzite 45 (x86-64, kernel 7.3.5, SELinux enforcing) with
rootless Podman 6.2.0, QEMU 11.0.5 and RouterOS 7.24.7. The last run of `test`
had 58 PASS, 0 FAIL and 1 NOT TESTED.

| Test | Result |
|---|---|
| In `test`: QEMU reports that KVM is on (`query-kvm`) | PASS |
| In `test`: SSH and HTTPS logins at `192.0.2.1` from each client, with the right name and identity | PASS |
| In `test`: different SSH keys and certificates; a login that expects the other router's SSH key is refused | PASS |
| In `test`: free licence, only SSH and `www-ssl` enabled, no default route | PASS |
| In `test`: with one router off, its client reaches nothing at `192.0.2.1`, while the other client reaches its router | PASS |
| In `test`: no client or router reaches the internet. Controls: the host does, each client reaches its router, each router fetches from its client | PASS |
| In `test`: no client or router reaches a throwaway listener on the host's LAN address. Controls: the host does, before and after | PASS |
| Other devices on the LAN | NOT TESTED: the lab never contacts them |
| In `test`: a change survives a clean stop and start, and `reset` removes it. These run the same functions as `down`, `up` and `reset` | PASS |
| In `test`: no password in process arguments or environments during logins, in container or image metadata, or in container or router logs, each with a control | PASS |
| By hand: no password in process arguments or environments during a whole `up` with setup (451 samples, QEMU seen in 416) | PASS |
| By hand: `SIGKILL` during the setup of lab-a, then `up` again | PASS |
| Interrupting a download, a build, a router start or `destroy` | NOT TESTED |
| By hand: refuses a missing, wrong or symlinked marker, a symlinked directory and, in `destroy`, an unknown file | PASS |
| By hand: refuses a network or container name clash and leaves it alone; refuses `down` while `up` runs | PASS |
| Another user's files in the directory, too little disk space or RAM, and a forced stop | NOT TESTED |
| By hand: `up` and `down` twice in a row | PASS |
| By hand: `destroy --yes` with running routers leaves no container, network, image or directory, and `up` works again | PASS |
| Running directly on the Linux host, without SSH | NOT TESTED |

- **Memory:** about 169 MB per router container and 2 MB for its client and wire, so about 340 MB in total, as reported by `podman stats`.
- **Disk:** 452 MB, of which about 320 MB is in `~/leyline-lab` and 133 MB is images. The two images share their Alpine layer, so this counts it twice.
- **Time:** a router answers SSH and HTTPS 4 to 15 s after it starts. The checks have timeouts of a few seconds, so this is not exact. A first `up` took 81 and 94 s in two runs, with the download and builds.
