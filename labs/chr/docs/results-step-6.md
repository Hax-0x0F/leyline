# CHR lab: results of step 6

Part of [CHR lab](../README.md).

## Step 6: Linux WireGuard cases without the core

**Ran on 2026-12-02, over SSH, and passed on its third run of `routes-cases` and its first run of `routes-idle-cases`** (the idle command also had two shakedown runs with an idle period of 20 s, which are not results).
This version adds `cases.sh` and the two commands, a counter of results for each
kind, INCONCLUSIVE as a result, and an `ssh-alias` entry in the fake vault. It
ran on the same host and versions as step 2: Bazzite 45 (x86-64, kernel 7.3.5,
SELinux enforcing), rootless Podman 6.2.0, QEMU 11.0.5 and RouterOS 7.24.7. The
**guest image of step 5 was used unchanged** (build id
`7ef0b19fbfce3377042704f553c0393edd08fd4b0255d09cc258047179fb7c57`, image
`8ea5e456fe2a`), so nothing was downloaded or built. The lab was stopped at the
start. The [list of cases](routes-steps-5-and-6.md#step-6-cases) was committed before the first run.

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

### Results by kind

These are the counts of attempts 6 and 7 together. **`T` results and stand-in
results are not added up.**

| Kind | PASS | FAIL | INCONCLUSIVE | NOT TESTED |
|---|---|---|---|---|
| `T`: the kernel and the system tools | 74 | 0 | 0 | 3 |
| Stand-in, before connecting | 246 | 0 | 0 | 2 |
| Stand-in, after approval (only its own second check) | 88 | 0 | 0 | 0 |
| Common: setup, the trap's match controls, the canary search, the reset | 46 | 0 | 0 | 2 |

### `T` results: the kernel and the system tools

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
| R12, the smallest extra right | **NOT TESTED.** The guest's BusyBox `setpriv` has only `--dump`, `--nnp`, `--inh-caps` and `--ambient-caps`: it cannot drop the bounding set or change the user, and `su` clears ambient capabilities. To run something as a user with `CAP_NET_ADMIN` alone, the guest needs one more package (util-linux's `setpriv` or libcap's `capsh`/`setcap`), which means a new guest build. Nothing was added. The helper in this run is root. **Tested later, on the same day**, with one more package: [R12](results-r12.md#r12-the-smallest-extra-right-on-linux) |
| R12, NetBird and macOS | NOT TESTED: steps 8 and 10 |
| R6 and R7 | NOT TESTED: a core that retries or reconnects after a stopped gateway |

### Stand-in results: before connecting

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

### Stand-in results: after approval

**88 PASS, and they show only that the stand-in's own second check works:**
the approval is a file that the script reads, and every refusal removed it
(C1: three changes; C2, C3, C4, C5: one each, and the controls with a valid
approval connected and used it up). Nothing here shows anything about a real
approval, and it is **not** a pass for any C case.

### Common results

The trap's match controls of step 5 (SSH and HTTPS, one match and one read each)
worked at the start, after each phase and at the end of both commands. The
trap wrote only lines of its known forms. **The canary search found no value of
the fake vault** in the guest's files, process arguments and environments,
kernel log, the trap's output and stderr, the stand-in's messages, the guest's
console or what the host received, and its control found a value in all four
places. After each command's reset the trap, its namespace, the helper and the
vault were gone.

### NOT TESTED

R10 (shared data and local confirmation need the core); C6 and C8 (step 11);
C1 in `N` (step 8); every case in `M` (step 10); R11 (step 8); the smallest
extra right in R12; a pause before the write in C7; C7 with HTTPS; a change
during a session; other devices on the LAN. Interruptions of the two new
commands (`SIGINT`, `SIGKILL`, a lost SSH connection) were not tested.

### Regression, which the changes to `tests.sh` and `traps.sh` made necessary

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
