# Prototype 3: design for two devices with the same address

A design for [prototype 3](../../docs/prototypes.md). **Only steps 1 to 4 of
the [build order](docs/build-order.md#build-order) have been built and run**, on 2026-12-02
([step 1](../../labs/chr/docs/results-steps-1-to-4.md#step-1-the-guest-alone),
[step 2](../../labs/chr/docs/results-steps-1-to-4.md#step-2-routes-mode-without-links),
[step 3](../../labs/chr/docs/results-steps-1-to-4.md#step-3-links-to-both-routers),
[step 4](../../labs/chr/docs/results-steps-1-to-4.md#step-4-wireguard-tunnels)). **Step 5 passed
on 2026-12-02, on its second run** (84 PASS and 0 FAIL, and the first run had 1 FAIL)
([results](../../labs/chr/docs/results-step-5.md#step-5-trap-fake-vault-and-stand-in),
[downloads](docs/build-order.md#step-5-downloads-to-approve)). **Step 6 ran on 2026-12-02**: every
attempt is recorded and the `T` results are kept apart from the stand-in
results, with R10 NOT TESTED
([results](../../labs/chr/docs/results-step-6.md#step-6-linux-wireguard-cases-without-the-core)).
**The smallest right of R12 was tested later that day**, with one more guest
package ([download](docs/build-order.md#r12-download-to-approve)): `CAP_NET_ADMIN` alone reads
every public value of the peers, and also the interface's private key, and it
can write routes ([results](../../labs/chr/docs/results-r12.md#r12-the-smallest-extra-right-on-linux)).
Nothing else here has been built. "Expected" never means "observed". Facts come from the
[documentation](docs/documentation.md#documentation) read on 2026-12-01. What it did not settle is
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
that it would be blocked ([design B](docs/gateway-designs.md#b-kernel-wireguard-in-containers)).

### Decisions needed

| # | Decision | Recommendation and reason |
|---|---|---|
| D1 | Gateway design | **Guest (A).** It does not depend on what SELinux allows containers to do, and it can also run NetBird |
| D2 | Where the code goes | **A mode of `labs/chr`**, with one lock, marker and cleanup. A separate kit conflicts with the lab's ownership checks ([safety](docs/test-matrix.md#safety-and-cleanup)) |
| D3 | Weaker boundary between the sites in this mode | **Accept, with the new checks.** The default mode keeps its two namespaces |
| D4 | Guest system | **Alpine 3.24 with its packaged kernel, pinned**, if step 1 finds the needed features. The lab already uses Alpine. Step 1 found the long-term kernel 6.18.66 with WireGuard, TUN, namespaces and nftables on 2026-12-02 ([results](../../labs/chr/docs/results-steps-1-to-4.md#step-1-the-guest-alone)) |
| D5 | Memory | **At most 3 GiB for WireGuard.** For NetBird, at most 4.5 GiB and at least 7 GiB available, after measuring |
| D6 | NetBird | **Server probe first, then decide.** Running offline and its memory use are unverified |
| D7 | NetBird version | **Pin 0.84.1 by digest, or a newer release chosen at build time.** No long-term channel was found, and 0.84.1 came out on the day of this check |
| D8 | Stand-in for the core | **A small one, only for the cases that it can answer.** It is never a pass for Leyline itself |
| D9 | macOS | **A separate test Mac or a disposable macOS virtual machine.** Never an everyday account. Check Apple's licence first |
| D10 | Reading WireGuard peers | **Decide after the permission tests.** The Linux call that returns peers also returns the private key |
| D11 | Wording in the ADRs and prototype 3 | Review the [problems found](docs/documentation.md#problems-found-in-other-documents) |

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

## Topics

| Page | Covers |
|---|---|
| [Gateway designs and WireGuard](docs/gateway-designs.md) | designs A, B and C, their comparison, the effect on the lab, and the WireGuard rules |
| [NetBird](docs/netbird.md) | what an isolated test needs, size and licences, several allowed peers, switching |
| [Reading the route and peer](docs/route-and-peer.md) | Linux, macOS, local networks and the time between check and connection |
| [Test matrix, safety and cleanup](docs/test-matrix.md) | the cases, ownership, limits and reset, interruption and traces |
| [Build order](docs/build-order.md) | the steps, and the downloads that need approval |
| [Problems and documentation](docs/documentation.md) | problems found in other documents, and the pages read |
