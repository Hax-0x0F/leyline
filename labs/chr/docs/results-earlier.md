# CHR lab: earlier results

Part of [CHR lab](../README.md).

## Before the guest was added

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

## After the ownership checks changed, before the exact socat pin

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

## Earlier version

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
