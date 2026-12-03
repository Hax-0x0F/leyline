# CHR lab: documentation read

Part of [CHR lab](../README.md).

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
