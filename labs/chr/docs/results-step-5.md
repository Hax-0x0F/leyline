# CHR lab: results of step 5

Part of [CHR lab](../README.md).

## Step 5: trap, fake vault and stand-in

### Second run: PASS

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

### First run: one FAIL

This version adds the trap, the fake
vault and the stand-in. It ran once on 2026-12-02, over SSH, on the same host
and versions as step 2. The lab was stopped at the start. The commands of the
[table](routes-steps-5-and-6.md#commands-for-the-host-step-5) ran in order up to `routes-trap-test`,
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
