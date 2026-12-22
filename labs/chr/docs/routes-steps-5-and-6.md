# CHR lab: routes mode, steps 5 and 6

Part of [CHR lab](../README.md).

## Step 5: trap, fake vault and stand-in

**Passed on 2026-12-02 on the second run, with 84 PASS and 0 FAIL**. The first run had 1 FAIL ([results](results-step-5.md#step-5-trap-fake-vault-and-stand-in)).
The maintainer approved the
[downloads](../../../prototypes/03-same-address/docs/build-order.md#step-5-downloads-to-approve)
and the run on that day. The two programs also passed their
[local tests](../p3-tools/README.md#tests) on the computer that built them.

The maintainer decided on 2026-12-02
([decided before step 5](../../../prototypes/03-same-address/docs/build-order.md#build-order)):
the SSH trap and the HTTPS trap are one small program written for the test,
`leyline-trap`, with no new package in the guest, and the fake vault is a
KDBX file made for each run, with the canaries inserted at run time. A second
program, `leyline-fake-vault`, makes that file and is the stand-in's reader.
[p3-tools](../p3-tools/README.md) holds both programs, the review of where a
value could be logged, and their libraries.

### How the programs reach the guest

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

### What `routes-trap-test` does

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
2. **Controls of the design**, through `lan-t`: `pc` sees the trap's key and certificate at `192.0.2.1`, not a router's. SSH with the right canary, then a wrong one, records one match and one mismatch, and the same for HTTPS. Each login must give exactly its record, apart from the `none` request that every SSH client sends first, and exactly one read of its entry.
3. **Other logins:** another user with the canary (still a match: the secret was sent), the HTTPS canary over SSH (`other-target`), SSH without a password method and HTTPS without a login (no read, no secret). Then the match controls again.
4. **The stand-in's own refusals:** a binding that expects `wg-a` while the route uses `lan-t`, one that expects lab-a's SSH host key, and one that expects another TLS key. Each must stop before the read, with nothing recorded by the trap or counted by the vault. Then the match controls again.
5. **TLS:** a TLS 1.3 handshake works before and after, and TLS 1.2 is refused.
6. **Odd input** from `pc`: random bytes on both ports, an SSH banner followed by random bytes, and one malformed Basic login. Only that login may be recorded, the trap must still run with nothing on stderr, and the match controls must work afterwards.
7. **Isolation, checks 2 and 4 for the trap:** with the host's own controls, the trap reaches neither the internet nor the host's LAN address, nor the sites' markers, and the gateways still see their own routers. `pc` reaches the trap before and after.
8. **Routers:** with `lan-t` down again, `pc` sees lab-a through `wg-a`. A failed login made the way `routes-test` makes one shows up in lab-a's log (control), and neither router logged the stand-in's user.
9. **Output forms:** every line of the trap's output has one of the forms that its code prints.
10. **Canary search**, in the guest, as root: a control value is put in a file, in a process's arguments and environment, in the kernel log, and in what the host sends. The search must find it in all four. Then the four values are read again from the vault by UUID and searched, as they are and in base64. The search covers every file under `/run`, `/tmp`, `/root`, `/var` and `/etc`, the arguments and environments of all processes, the kernel log, and everything the host received from the guest during the test together with the end of the guest's console. Nothing may be found. The patterns stay in a directory that only root can read, which the search skips, and are deleted at the end.
11. **Reset:** `start_routes`, as in `routes-test`. The trap, its namespace and the vault are gone afterwards.

If the command stops early, the trap and the vault stay in the guest's RAM
until `routes-reset` or `down`.

### What a pass would not show

- That a future Leyline core makes the same checks in the same order. The stand-in is a script, and its pass is never a pass for Leyline ([what a stand-in can show](../../../prototypes/03-same-address/docs/test-matrix.md#what-a-stand-in-can-show)). The cases C1 to C5 and C7 belong to step 6.
- That nothing was sent where the trap [cannot see it](../p3-tools/README.md#what-the-trap-cannot-see).
- That the search found every copy of a value: it covers the places listed, not the guest's memory, the host's memory, the routers or other devices on the LAN.
- That the read counts are complete if the stand-in misbehaves: the read log belongs to `nobody`, like the stand-in, which could change it. The counts show what the fake vault's reader recorded.

### Commands for the host, step 5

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

## Step 6: cases

**Ran on 2026-12-02** ([results](results-step-6.md#step-6-linux-wireguard-cases-without-the-core)).
This is the list of what step 6 of the
[build order](../../../prototypes/03-same-address/docs/build-order.md#build-order) runs, made
from the ID column of the [case tables](../../../prototypes/03-same-address/docs/test-matrix.md#test-matrix)
before any code was written, and committed before the first run. It covers environment `L` only: Linux, with the
guest's kernel WireGuard. A case that is `N` or `M` only does not belong here.
The tables say which cases need the core, and **the stand-in is never a pass
for Leyline** ([what a stand-in can show](../../../prototypes/03-same-address/docs/test-matrix.md#what-a-stand-in-can-show)).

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
[detecting a sent secret](../../../prototypes/03-same-address/docs/test-matrix.md#detecting-a-sent-secret):

| Case | Change after the binding | Phases | Reason it stops |
|---|---|---|---|
| C1 route | the route, then the peer, changes to lab-b and to the trap | before, after | the route or peer check, before the read |
| C2 host key | the trap is restarted, so its SSH host key is new | before, after | the host key check; no login attempt |
| C3 certificate | the same restart, for the HTTPS identity | before, after | the TLS pin; no HTTP request |
| C4 account | another of two accounts | before, after | a new binding is needed before the read; the approval is cancelled |
| C5 secret reference | another entry with the same value | before, after | a new binding is needed before either entry is read; the approval is cancelled |
| C7 late change | the route is changed at each pause | before `connect()` and before the login | the device identity of the same connection keeps the secret from the trap |

- **Not step 6:** C6 and C8 (step 11). C1 in `N` (step 8). The pause before the write in C7, because the stand-in has no write. Every `M` case (step 10). NetBird (steps 7 to 9). And C1 to C5 and C7 with the real core (step 11).
- **Two commands:** `routes-cases` runs everything that does not need a long wait, and `routes-idle-cases` runs R6 and R7, which share one idle period of at least 10 minutes. A failure in the quick cases does not cost a 10-minute rerun. Each ends with a reset, as the other test commands do.
- **Stand-in:** the stand-in of step 5 gets a peer check, which asks a small root helper for public values only, and a binding it compares before the read. It still uses the same trap, fake vault and read counts. Its design is the same: route, peer, identity, read, send.

### What the commands do

Both commands start like `routes-trap-test`: routes mode must be running,
`setup_trap` makes the trap, the fake vault and the canaries in the guest's
RAM, and the vault gets a fifth entry, `ssh-alias`, with the same value as
`ssh-trap`. **Step 6 ran with no change to the guest image:** `guest.sh`, the
pins and the two programs were as in step 5, so no download and no rebuild.
R12's smallest extra right later added one package, util-linux's `setpriv`
([results](results-r12.md#r12-the-smallest-extra-right-on-linux)).

- **The helper** runs as root in `pc`. A request is the word `peers` on a FIFO that every user can write, and the answer comes on a FIFO that every user can read. The helper runs only `wg show IF allowed-ips` and `wg show IF latest-handshakes`, and prints the time, interfaces, allowed ranges and handshake times. The stand-in runs as `nobody` and never calls `wg`. **It holds the right that also reads the private keys, and R12 shows that its answer holds none.** It stays root for the stand-in's cases. Since R12's smallest extra right, its two commands are in `/run/p3/peers.sh`, which R12 also runs once as uid 4100 with `CAP_NET_ADMIN` alone.
- **The stand-in of step 6** takes the binding (kind, device, peer or `-`, identity, account, secret reference, address) and the request (account, secret reference). In order: the approval (only in the phase after approval: a file with the hash of the binding, which the stand-in deletes whatever happens). The account and the secret reference against the binding. The route (`ip route get`, which follows policy rules and metrics) against the device. The peer (the longest allowed range for the address on that device, from the helper) against the bound public key, with a warning for an overlap on another interface and for an old or missing handshake. The SSH host key or the TLS key against the identity. **Pause 1**. The read from the fake vault. The connection, where `ssh` and `curl` check the identity again. **Pause 2** (SSH only, between `connect()` and the login). A refusal prints its reason and reads nothing.
- **Pauses:** the test starts the stand-in in the background, waits for its file, changes the route, and removes the pause. Pause 2 is a relay that connects at once and holds back what `ssh` sends. At the pause, the test checks that the connection is established.
- **Changes after the binding:** C1 changes the route (to lab-b, to the trap) and the peer (the range moves to `gw-a2`). C2 and C3 restart the trap: the program makes a new SSH host key and certificate at each start. And the canaries come back from the fake vault in a root shell, with a read log of their own, so the stand-in's read counts stay what they are. C4 asks for another account. C5 asks for `ssh-alias`.
- **Controls:** each case has a control that sends the secret before the change and after it, with the evidence that it reached the intended device. For lab-a, the router's log shows a failed login of a user name that only this attempt uses, from the expected gateway's address and from no other. For the trap, its record and one read of the entry. Targets that are routers get the `decoy` entry, never a canary of the trap. Each refusal shows that the change is active and that the wrong target is reachable (`ssh-keyscan` shows its key), and then that the stand-in gave the stated reason, the fake vault counted no read, the trap recorded no login and neither router logged the user. **A control that fails makes the case INCONCLUSIVE, not a FAIL or a PASS.** The trap's match controls of step 5 run at the start, after each phase and at the end.
- **Phases:** the cases C1 to C5 run in the phase before connecting, and again in the phase after approval. In the second, the stand-in has to find the approval, and every refusal has to remove it.
- **R12:** an ordinary user (`nobody`, no capability) reads `ip route get`, the rules and all routing tables, and is refused by `wg show` with `Operation not permitted`. Root reads the counters. The privileged call that reads the peers also returns the private key (compared in the guest, never printed). The helper's answer is searched for all five private keys, with a control that finds one in `wg show dump`.
- **R12, the smallest extra right** (added after step 6): root in the guest starts each command in `pc` with util-linux's `setpriv`, as uid and gid 4100, which nothing else in the guest uses. It has no other group, no_new_privs, and `CAP_NET_ADMIN` alone in the inheritable, ambient and bounding sets, so that the command has it alone in the permitted and effective sets too. The control is the same uid with every set empty. First a gate: the uid, groups and the five sets, read from `/proc/self/status`, must be exactly these, or every result of this part is INCONCLUSIVE. Then, in both modes: `wg show wg-a` with `transfer`, `latest-handshakes`, `allowed-ips`, `dump` and `private-key`, `wg show interfaces`, `ip route get`, the rules and all routing tables, `ip -d link show wg-a`, a listing of `/run/wg`. Also one write (a route in table 250, which nothing in the lab uses, removed by root at once), and the helper's own query (`/run/p3/peers.sh`), compared with root's answer. **Each output goes to a file that only root can read. Only exit codes, line counts, the number of private keys found and whether the private key equals the one in `/run/wg` leave the guest**. An error message leaves it only if no private key is in it.
- **R4, R5, R2:** each starts with the `T` part, observed with the three observations of step 4 for each interface and peer (`wg-a/gw-a2`, `wg-b/gw-b1`, `wg-n/gw-a2`), then the stand-in part. The other peers may grow by the idle run and one WireGuard keepalive message of 32 bytes, see [attempt 2](results-step-6.md#step-6-linux-wireguard-cases-without-the-core).
- **R8:** a temporary link `lan-a` from `pc` to site a, with `192.0.2.30`, which the test removes and checks again. **R9:** the trap on `lan-t`, as in step 5.
- **`routes-idle-cases`:** both controls with a fresh handshake, 30 s for the passive keepalive, the handshake times and counters, then the host sleeps for 615 s with no request open in the guest, and everything is read again. Nothing may have grown by more than 64 bytes, and both handshakes must be older than 600 s. R6 connects through `wg-a` and R7 stops `gw-b1` (its `wg0` goes down) and tries through `wg-b`. Then the other tunnel is checked while `gw-b1` is still stopped, `gw-b1` starts again, and the same binding connects. R7 then makes `wg-n` in `pc` with a new key that `gw-a2` does not know: no handshake, no connection, `wg-a` and `wg-b` flat. After the gateway learns the key, the same binding connects and the three observations name `wg-n` and `gw-a2`.
- **End of each command:** the trap's match controls, the canary search of step 5 (with its controls, and the guest's console and everything the host received), memory use, a reset, and a check that the trap, the helper and the vault are gone.

### What a pass would not show

- That a core makes the same checks in the same order. The stand-in is a shell script. **A pass of a stand-in is not a pass for Leyline.** In the phase after approval it shows nothing about approval, only that the script reads a file.
- That a helper limited to `CAP_NET_ADMIN` is safer than root in every way: [R12](results-r12.md#r12-the-smallest-extra-right-on-linux) shows what it reads and that it can also write.
- That nothing was sent where the trap cannot see it ([what the trap cannot see](../p3-tools/README.md#what-the-trap-cannot-see)), or to other devices on the LAN.
- C7 after `connect()` shows what one connection does after one route change in this guest. It does not show a change during a session, which is core.
- R10, and the cases with NetBird and on macOS.

### Commands for the host, step 6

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
