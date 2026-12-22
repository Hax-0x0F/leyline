# Prototype 3: build order

Part of [Prototype 3: design for two devices with the same address](../README.md).

## Build order

Consent for one step does not cover the next. **Every step that uses the lab's
host needs the consent of the person responsible for it.** No step needs host
root, a change to SELinux, a person's VPN or a physical network device.

| Step | Work | Passes when | Needs |
|---|---|---|---|
| 0 | Decide D1 to D4, the WireGuard limits in D5, and D8 | the decisions are recorded, including any proposal they rely on | review only |
| 1 | Pin and build the guest image, without the routers | hashes, licences and size are recorded. Without a network card, the guest boots and shows WireGuard, TUN, namespaces and nftables. **Passed on 2026-12-02** ([results](../../../labs/chr/docs/results-steps-1-to-4.md#step-1-the-guest-alone)) | **new consent:** Alpine downloads (kernel, WireGuard tools, guest agent, network and test tools), and use of Podman and `/dev/kvm` on the host |
| 2 | Add the ownership rules, limits, `down` and reset; start the guest without links | old and new refusal tests pass; after each forced stop, cleanup works and the host checks match. **Passed on 2026-12-02**, with the gaps listed in the [results](../../../labs/chr/docs/results-steps-1-to-4.md#step-2-routes-mode-without-links) | **new consent:** lab changes, forced stops on the host, and reading its network state for the hashes |
| 3 | Add both router links, without tunnels | both recorded identities match; checks 1 to 4 and 7 pass, and the parts of 5 and 6 that need no tunnel; the default lab's tests still pass. **Passed on 2026-12-02**, except for the trap, which step 5 adds ([results](../../../labs/chr/docs/results-steps-1-to-4.md#step-3-links-to-both-routers)) | **new consent:** router restarts and the internet and LAN-address tests on the host |
| 4 | Add one WireGuard peer per site, then several | all isolation checks pass; R1 and R3 pass, and the method can identify each peer. **Passed on 2026-12-02**, except for the trap, which step 5 adds ([results](../../../labs/chr/docs/results-steps-1-to-4.md#step-4-wireguard-tunnels)) | **new consent:** run on the host. No new download or host right |
| 5 | Add the trap (one program for SSH and HTTPS), fake vault and stand-in | every positive and negative control works, and no canary is found in logs. **Passed on 2026-12-02** on the second run, after one setup check's expectation was corrected ([results](../../../labs/chr/docs/results-step-5.md#step-5-trap-fake-vault-and-stand-in)) | **new consent:** run on the host; any new package is a separate download to approve ([list](#step-5-downloads-to-approve)) |
| 6 | Run the Linux WireGuard cases that need no core | every attempt is recorded, and `T` results are kept apart from stand-in results. **Ran on 2026-12-02** with the guest image of step 5 and no download: the second run of `routes-cases` had 2 FAIL, which a justified fix and a repeat resolved, and `routes-idle-cases` had its 10-minute idle test. 74 `T` PASS, 246 stand-in PASS before connecting and 88 after approval (only the stand-in's own second check), 0 FAIL. NOT TESTED: R10, the smallest right in R12 (it needs one more guest package), the write in C7 ([results](../../../labs/chr/docs/results-step-6.md#step-6-linux-wireguard-cases-without-the-core)). **R12's smallest right ran later on 2026-12-02** with util-linux's `setpriv` added to the guest: R12 passed (`T` 81 PASS, 0 FAIL in `routes-cases`). The regression runs had 1 FAIL in `routes-test` and 2 in the default lab's `test`, from extra interfaces (`gre0`, `gretap0`, `erspan0`) in every new namespace, which appeared on the host between the two runs and which no lab command creates; their cause on the host is unverified ([results](../../../labs/chr/docs/results-r12.md#r12-the-smallest-extra-right-on-linux)) | **new consent:** run on the host, including the long idle tests |
| 7 | Run the NetBird server alone, without a network card | setup and restart work offline; its memory, disk use and outside requests are recorded; the decisions on D5 to D7 can be made | **new consent:** NetBird downloads, licence review, and up to 2.5 GiB on the host with the routers stopped |
| 8 | Add NetBird clients and routing peers | the isolation checks pass, and R11 can tell the peers apart; otherwise use the smaller test | **new consent:** the 4.5 GiB profile and a host with 7 GiB available |
| 9 | Run the NetBird switching cases | S1 to S6 have stand-in results, every state is reset, and x stays connected; otherwise switching stays off | **new consent:** forced stops and changes to the throwaway selection |
| 10 | Test reading routes and peers on macOS | R1 to R12 have a result for each supported client, or a documented refusal; the Mac's own network is unchanged | **new consent:** D9 and D10, a separate Mac or virtual machine, downloads, licence review, administrator rights **inside the test system only**, and possibly a signing identity and entitlements |
| 11 | Repeat every `S/C` and `C` case with the real core and shells | the pass conditions of prototype 3 hold on each platform | **new consent:** a new test plan, after the core exists |

**Decided before step 5 (2026-12-02).** Steps 1 to 4 ran, and steps 5 and 6
were not started. Step 6 needs step 5. The user decided the open choices for
step 5:

- **The SSH trap and the HTTPS trap are one small program written for the test.** It adds no package to the guest. It accepts an SSH password login and an HTTPS Basic login, over TLS with a self-signed certificate made for each run. It compares the value with the run's canary in memory, and never logs or stores the value: it records only whether it matched, and when, as in [detecting a sent secret](test-matrix.md#detecting-a-sent-secret). Its code must stay short enough to review every place where a value could be logged, and that review is part of step 5.
- **The fake vault is a KDBX file,** as in [prototype 5](../../05-kdbx/README.md). It is made for each run, with synthetic entries and the canary inserted at run time, and it is never committed. Under [ADR 0013](../../../docs/adr/0013-repository-boundaries.md), the generator lives with this prototype's code, in the routes mode of `labs/chr` (D2), and the generated file stays outside the repository. The stand-in counts reads by recording the entry id of each read, never the value.

**Step 5 can now be built.** What it still needs is the build itself on the
lab's host, which the consent of 2026-12-02 covers, and the review of the
trap's code.

The stand-in versions of C1 to C5 and C7 belong to step 6 on Linux (ran on
2026-12-02, see the [results](../../../labs/chr/docs/results-step-6.md#step-6-linux-wireguard-cases-without-the-core))
and step 10 on macOS. C6 and C8 wait for step 11. If step 1 shows that the guest cannot
work, return to D1. Design B would then need a separately approved test on the
host, with standard SELinux. **If SELinux blocks it, stop. Do not work around
it.**

### Step 5: downloads to approve

**The maintainer approved these downloads and the run on 2026-12-02**, and
step 5 ran once that day ([results](../../../labs/chr/docs/results-step-5.md#step-5-trap-fake-vault-and-stand-in)).
It follows the decisions
above: the trap is one program for SSH and HTTPS, `leyline-trap`, and a
second program, `leyline-fake-vault`, makes the KDBX file and is the
stand-in's reader. Neither adds a package to the guest. The review of the
trap's code is in [p3-tools](../../../labs/chr/p3-tools/README.md#where-a-value-could-be-logged).
This is everything that step 5 would bring to the lab's host, for a person to
approve before the run, as row 5 of the build order requires. Each item is
listed with what was checked on 2026-12-02. The
[commands](../../../labs/chr/docs/routes-steps-5-and-6.md#commands-for-the-host-step-5) fall under
the consent of 2026-12-02 named above.

**New for the host:** two programs written for the test, which the computer
that runs `lab.sh` builds and sends over the existing SSH connection with
`routes-build`. The host downloads nothing new for them, and gets no new
Alpine package, container image, capability, device or port.

| # | Item | Exact version or digest | Size | Licence | Source |
|---|---|---|---|---|---|
| 1 | `leyline-trap`, static Linux x86-64 binary | SHA-256 `f3461d35ca94ceed61f1a0389a9676298436395dedb5ae3ef72716c4918707c5` | 3,776,328 bytes | Leyline's code, GPL-3.0-or-later, with permissive crates ([list](../../../labs/chr/p3-tools/DEPENDENCIES.txt)), Rust's standard library (MIT OR Apache-2.0), musl (MIT) and LLVM's libunwind (Apache-2.0 WITH LLVM-exception) | [p3-tools](../../../labs/chr/p3-tools/README.md), built by `build.sh`, pinned in `labs/chr/routes.sh` |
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
| 7 | 165 crates | exact versions and checksums in [Cargo.lock](../../../labs/chr/p3-tools/Cargo.lock) | 13,158,893 bytes as `.crate` files | MIT, Apache-2.0, BSD-3-Clause, ISC, Zlib, Unicode-3.0, or choices that include them ([list](../../../labs/chr/p3-tools/DEPENDENCIES.txt)); `cargo-deny` passed, with no RustSec advisory | crates.io |

**Before the run, a person approves:**

1. The two programs, after comparing the SHA-256 that `build.sh` prints with items 1 and 2, and their crates and licences for local use in the lab's guest. Points to review: `ring` has had no release since 2025-03-11, `russh` depends on a release candidate of `ssh-key`, and the [review of where a value could be logged](../../../labs/chr/p3-tools/README.md#where-a-value-could-be-logged).
2. Downloading items 3 and 4 again, in `routes-remove` and `routes-build`.
3. Items 5 to 7, on the computer that builds the programs, if it does not have them yet.
4. That the consent of 2026-12-02 still covers the [commands for the host](../../../labs/chr/docs/routes-steps-5-and-6.md#commands-for-the-host-step-5) of step 5, which include the regression runs of steps 2 to 4 and of the default lab.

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
2026-12-02. That page describes util-linux 2.43 (a development version), and the
guest has 2.42.3, so R12 shows the capability sets that it sets.

| # | Item | Exact version | Size | Licence | Source |
|---|---|---|---|---|---|
| 8 | `setpriv`, the pinned package (origin `util-linux`) | `setpriv=2.42.3-r1`, index checksum `Q15taVikiRviTF4a77QNVTyKkQbPI=` | 15,077 bytes, 34,864 installed | GPL-2.0-or-later | `dl-cdn.alpinelinux.org`, Alpine 3.24 `main`, signatures checked by `apk` |
| 9 | `libcap-ng`, its one new dependency, not pinned | `0.8.5-r2`, index checksum `Q1P2Qf9SCQ39rUJZv0U0SL3EXvlLY=` | 11,389 bytes, 40,160 installed | GPL-2.0-or-later AND LGPL-2.1-or-later | the same |

The build showed that the image already had `libcap-ng`, for QEMU, so the
only new bytes were `setpriv`'s 15,077. What the guest gains is still both
packages.

**Downloaded again by the host, not new:** the guest image is built again, so
`routes-build` downloads items 3 and 4 of step 5 again. If Alpine has removed a
pinned version since then, the build fails and the pins need a new review.
