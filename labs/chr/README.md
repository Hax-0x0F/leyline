# CHR lab

Two RouterOS CHR virtual machines, `lab-a` and `lab-b`, that both use
`192.0.2.1/24` on two separate isolated networks. QEMU with KVM runs them in
rootless Podman on an x86-64 Linux host. The lab is for tests of identity and
routes. It can also build the Linux guest of
[prototype 3](../../prototypes/03-same-address/README.md) and check it alone
([step 1](docs/guest.md#guest-for-prototype-3-step-1)), and run it with both routers in
[routes mode](docs/routes-mode.md#routes-mode-prototype-3), with WireGuard tunnels between a test
computer and three gateways (steps 2 to 4). These steps were run on
2026-12-02. [Step 5](docs/routes-steps-5-and-6.md#step-5-trap-fake-vault-and-stand-in) adds a trap, a fake
vault and a stand-in. **It passed on 2026-12-02, on its second run** ([results](docs/results-step-5.md#step-5-trap-fake-vault-and-stand-in)).
[Step 6](docs/routes-steps-5-and-6.md#step-6-cases) runs the Linux WireGuard cases that need no core, with
`T` results kept apart from stand-in results. **It ran on 2026-12-02**
([results](docs/results-step-6.md#step-6-linux-wireguard-cases-without-the-core)). NetBird and the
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

- Per router: 1 vCPU, 768 MiB for the guest and 1 GiB for its container. All six containers together can use at most 2.25 GiB (2304 MiB). A build or a setup can use 1 GiB, and runs only when its image or disk is missing, normally before the routers start. The guest has its own [limits](docs/guest.md#limits-of-the-guest), and never runs at the same time as the routers.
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
| `leyline-lab-routes`, only after `routes-build` | Alpine with the [guest](docs/guest.md#guest-for-prototype-3-step-1), QEMU 11.0.5 and socat; from step 5 also the two [guest tools](p3-tools/README.md) | 229 MB, measured on 2026-12-02 before step 5; the tools add 5.4 MB |

- MikroTik publishes a SHA-256 next to the image, at the same address plus `.sha256`. The download matched it. The hash and the image come from the same server over HTTPS, so this does not protect against a compromised MikroTik server. No signature was checked.
- The archive must have the pinned size and hash and hold only `chr-7.24.7.img`, at most 256 MiB. The image stays in `~/leyline-lab` and never becomes part of a container image.
- The package versions named in `host.sh` and `routes.sh` are all pinned exactly. Dependencies are not pinned. Alpine removes old versions, so a later build can fail. Then check and update the pins.
- `up` keeps images that already exist and does not compare them with the pins. For the guest image, see [changing a pin](docs/guest.md#changing-a-pin). After another pin changes, run `destroy --yes` and then `up` to build them again. This also removes the routers' disks, passwords and recorded identities, and `up` makes new ones. Do not change the image tags in `host.sh` while a lab exists: its old images would no longer have an expected name, so `up` and `destroy` would refuse to run.
- The script builds with `podman run` and `podman commit` in a labelled container, because an interrupted `podman build` can leave a container without a label. `destroy` also removes the Alpine image, if the lab pulled it, it has no tag, and no other image or container uses it. If that cannot be checked, the image stays.

## Licence

Checked on 2026-12-01. This is a summary, not legal advice. **Whether this use
is acceptable is a decision for the user.**

- The manual says that the free level runs indefinitely with every feature and a 1 Mbit/s upload limit per interface. An account is needed for a trial. To run several instances, it says to make a separate copy of the image for each one **before** the first boot, as this lab does. It also says that a running CHR can be cloned.
- The [general EULA](https://mikrotik.com/software/legal) allows one copy on "the Computer" and one backup copy, and otherwise forbids copying. It does not mention virtual machines. The download also means accepting its export rules.
- No terms were found that clearly forbid this use. The lab requests no trial, uses no account, never contacts the licence server and never changes a system id.

## Topics

| Page | Covers |
|---|---|
| [Guest for prototype 3](docs/guest.md) | how the Linux guest is built, what its check does, its limits, host commands and changing a pin |
| [Routes mode, steps 2 to 4](docs/routes-mode.md) | guest network, tunnels, the peer that carried the traffic, control channel, host network state, interruption tests |
| [Routes mode, steps 5 and 6](docs/routes-steps-5-and-6.md) | the trap, fake vault and stand-in, and the Linux WireGuard cases |
| [Documentation read](docs/documentation.md) | the vendor pages and versions the lab relies on |

Results, newest first:

- [R12: the smallest extra right on Linux](docs/results-r12.md)
- [Step 6: Linux WireGuard cases without the core](docs/results-step-6.md)
- [Step 5: trap, fake vault and stand-in](docs/results-step-5.md)
- [Steps 1 to 4](docs/results-steps-1-to-4.md)
- [Earlier results](docs/results-earlier.md), from before the guest was added and before the ownership checks changed
