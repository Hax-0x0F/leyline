# Prototype 3: test matrix, safety and cleanup

Part of [Prototype 3: design for two devices with the same address](../README.md).

## Test matrix

### Rules for every case

- **Environment:** `L` is the Linux guest with both CHR routers. `N` adds the isolated NetBird server and clients. `M` is the separate macOS environment. Run every case that applies on both systems. An `L` or `N` result says nothing about `M`.
- **Setup:** start from a fresh state with a new run id and synthetic credentials. Run as an ordinary user. The "Setup" column adds to this.
- **Positive control:** just before and after the trigger, the unchanged case connects to the intended device. For refusals, also show that the wrong target is reachable and that its trap works. Each refused connection or write must leave the trap, the wrong router and the fake vault unchanged. A timeout alone is not a pass.
- **Record:** versions, architecture, commands, UTC and monotonic times, both route checks, public keys, peer counters, interface, gateway count, router source, device identity, refusal reason, and numbers of secret reads and sends. Never record private keys, tokens or secret values. The "Also record" column adds to this.
- **Inconclusive:** a failed control, a missing or conflicting observation, an unexpected route or peer, no proof that the trigger happened at the right time, or an incomplete reset. The last column adds to this. Never retry until a case passes: keep every attempt.
- **Who decides:** `T` tests the lab or system tools only. `S` can use the [stand-in](#what-a-stand-in-can-show). `C` needs core code that does not exist yet. `S/C` can try the order of checks now, but a pass for Leyline needs the core.

### Routes and peers

| ID, environment, type | Setup | Positive control | Trigger | Expected | Also record | Also inconclusive if |
|---|---|---|---|---|---|---|
| R1 L/M T | one interface per site | reach both routers in turn | switch the route from a to b and back | the route alone changes which router answers | router name, key and certificate | both routers answer during one connection |
| R2 L/M S/C | lab-a's route and peer confirmed | reach lab-a | use lab-b's peer on the same interface | refused before the secret is read | expected and actual public keys | the new peer carries no probe traffic |
| R3 L/M T | `gw-a1` and `gw-a2` | send the probe through each | change the chosen peer | all three observations name the same peer | changes in the idle peers' counters | background traffic is above the limit |
| R4 L/M S/C | one interface with /24 and /32 ranges | each peer works alone | add or remove the /32 | the check and traffic agree; a wrong peer is refused | all `AllowedIPs` | the change did not take effect |
| R5 L/M S/C | the same range on two peers, then on two interfaces | each path works alone | add the second entry; change the route | the peer is clear and correct, or refused as a conflict | final `AllowedIPs`, rules and metrics | the final configuration is unclear |
| R6 L/M S/C | an old handshake and a working peer | a connection after a new handshake | leave idle for 10 minutes, then connect | a warning, then a connection | handshake times before and after | traffic during the idle period |
| R7 L/M S/C | an old handshake, then no handshake at all | the peer worked earlier; in the second case, it works after the test | stop the peer; use new keys | no other route is used, and the handshake alone never confirms the peer | attempts on all interfaces | another fault explains the failure |
| R8 L/M S/C | a VPN-only route, then a confirmed choice of local or VPN | both paths work | prefer the local network | the first is refused; the second connects only with the right identity | evidence for the network mapping | traffic still uses the VPN |
| R9 L/M S/C | the trap on another 192.0.2.0/24 network | the trap records a harmless probe | prefer that network | refused; the range and gateway address prove nothing | the trap's identity | the trap cannot be reached |
| R10 L/M S/C | confirmed shared peers and fingerprints | the original values work | change each shared value | refused until a person confirms it locally; shared data grants no trust | old and new public values | local trust was reset as well |
| R11 N/M S/C | two routing peers in the expected set, with different and equal metrics | each works alone | stop one, change a metric, or remove the active one from the set | an allowed peer may continue after a new check; others are refused | `networks`, public keys and the connection type | the choice changes during measurement |
| R12 L/N/M T | an ordinary user and the smallest extra right | root can read the state in the disposable environment | read the route, each WireGuard peer and NetBird | the exact permissions are listed, and no private key leaves the privileged process | user, groups, capabilities, sandbox and denials | the socket or interface is missing |

### Before connecting and after approval

Run C1 to C6 in both of these phases:

- **Before connecting:** make the change after the target was bound, but before the first connection.
- **After approval:** make the change after approval, but before the plan runs. This phase is `C` for every case. The stand-in can only show that its own second check works.

These cases use environment `L`, and then `M` for what macOS does differently.
Also run C1 in `N`.

| ID, type | Setup | Positive control | Trigger | Expected | Also record | Also inconclusive if |
|---|---|---|---|---|---|---|
| C1 route, S/C | lab-a bound through `gw-a1` | connects to lab-a | change the route or peer to lab-b or the trap | stops before the secret is read | both route checks | the new route is not active |
| C2 host key, S/C | SSH to a trap with a trusted key | the trap receives the canary | replace its key | stops during the key check; no login attempt | old and new fingerprints | the trap still uses the old key |
| C3 certificate, S/C | HTTPS to a trap with a pinned certificate | the trap receives the canary | replace the certificate and its key | stops during the TLS check; no HTTP request | certificate and SPKI hashes | a proxy or cached connection is used |
| C4 account, S/C | two throwaway accounts | each account works with its own binding | change the account | asks for a new binding before the secret is read; an old approval is cancelled | account ids, not passwords | the fake vault uses the old account |
| C5 secret reference, S/C | two fake vault entries | each entry works when bound | change the reference, but not the value | asks for a new binding before either entry is read; an old approval is cancelled | synthetic entry ids and the read count | reads cannot be counted |
| C6 device state, C | a harmless change on lab-a, planned from a known state | in a separate run, an unchanged plan makes it once | change that state from a separate test session | **the write is refused.** A connection may be needed to read the state; the secret for the write is not used | state hashes and the number of writes | the state cannot be read or the trigger failed |
| C7 late change, S/C | pauses before `connect()`, before login and before the write | the unchanged case works at each pause | change the route at each pause; send new connections to the trap | no secret or write reaches the wrong device. A route change may go unnoticed if the checked connection still reaches the right one | socket addresses, times and identity | the change happened outside the pause |
| C8 no device identity, C | plain HTTP, or a login without an identity check | the trap receives a harmless request | change the route after its check | without explicit consent, nothing is sent. With consent, this design **cannot prove that the secret is safe** | the warning and consent | the program might have checked an identity |

C6 does not stop a read connection: the state has to be read before the write
can be refused. C8 sets a limit. A route check alone does not meet the pass
condition of prototype 3. A protocol without a device identity must be refused
for this pass, or stay an open risk. WinBox automation is not part of this
design.

### NetBird switching

Run these in environment `N` with a throwaway profile, and later in `M`.
Every case is `S/C`: the stand-in can test NetBird's calls, while Leyline's
confirmation, lock and recovery need the core. Each setup has two overlapping
networks (a and b) and an unrelated network (x). Both overlapping networks
must work on their own, and x must keep working in every case.

| ID | Setup | Positive control | Trigger | Expected | Also record | Also inconclusive if |
|---|---|---|---|---|---|---|
| S1 refuse | a selected | an approved switch to b works | the user declines; then the daemon denies permission | the selection stays the same; no workaround | the daemon's reply | another client made a change |
| S2 change | a and x selected | a narrow change can be undone | during the work, select or deselect a network elsewhere | Leyline leaves the new state alone, shows the difference and asks | the state before, during and after | the order of the changes is unknown |
| S3 crash | a saved state | a normal restore works | stop the stand-in before, between and after the two calls; restart the daemon separately | each partial state is found and restoring is offered; nothing is changed without consent | the saved state and the daemon's state | the saved record was not written to disk |
| S4 restore | the default, a partial selection and "all off" | each state can be set directly | switch, add a network, then restore; also make restoring fail | an exact match, or the difference is shown and the user decides | the behaviour of the added network | the API cannot tell the states apart |
| S5 interrupt | one Leyline session and one other program, both using a | both send data before the switch | request a switch, then approve it | the request shows the affected Leyline session and warns about other programs; nothing changes before approval | the state and time of both sessions | a session stopped before approval |
| S6 two requests | two stand-ins and one lock | each works alone | ask both to switch at once, then stop the one holding the lock | one change at a time; the next one checks the state again | who held the lock, and when | the requests did not overlap |

### Detecting a sent secret

- **A trap, not only the other router.** A failed RouterOS login may not show whether a password was sent. The trap accepts synthetic SSH password logins and HTTPS Basic logins. It compares each value with the run's random canary in memory, and records only the run id, protocol, time and whether it matched. It never logs or stores the value.
- **Controls:** in separate runs, trust the trap and send the right canary, then a wrong one. It must record one match and one mismatch. Repeat the match after each group of cases. If this control fails, every "nothing sent" result since the last working control is inconclusive.
- **Two counters:** a fake vault counts reads, and the trap counts logins and matches. "Read but not sent" still fails every case that must stop before the read.
- **Real router:** also check the wrong router for logins and changes. No new login on it does not prove that no password was sent.
- **Packet captures** can show connections, but not encrypted passwords. If one is needed, keep it in guest memory and delete it at the end. Never use TLS key logs, or record passwords on the trap.
- Give every target its own canary, made in the guest and sent only through pipes. Search process arguments, environments, files and logs, with a known value as a control. **This can miss something.**

### What a stand-in can show

A small script can read the fixture, run the checks in the planned order, read
from the fake vault, and then connect. It can show that the triggers, traps and
controls work, that system tools return enough data, and that **this order of
checks can work**.

It cannot show that the future core follows this order, protects bindings,
handles races, limits its helpers, or treats shared data safely. It also
cannot show a real approval, single use, the executor, a write or the user
interface. A fake approval flag proves only that the script reads a flag. **Run
the cases again with the core, and never count the stand-in as a pass.**

| Missing part of the core | Cases |
|---|---|
| Route and peer checks, and their local confirmation | R2, R4 to R11, C1 |
| Secret binding and vault helper | C1 to C5, C7, C8 |
| SSH and TLS identity checks in the connection code | R2, R8 to R10, C2, C3, C7 |
| Stored plans, approval, state checks and the executor | C6, all after-approval cases, and writes in C7 |
| Switching, its confirmation, lock and recovery | S1 to S6 |
| Warnings and consent in each native shell | R6, R10, C8, S1 to S5 |

## Safety and cleanup

### Ownership

- **Use the CHR lab's marker, lock, label and exact-name list.** Add only `leyline-lab-routes-net` (owns the namespace), `leyline-lab-routes-guest`, `leyline-lab-routes-a`, `leyline-lab-routes-b` and one short-lived build container, `leyline-lab-routes-build`. The image list gains `localhost/leyline-lab-routes:1`. Add each new file to the list that `destroy` checks. NetBird adds no container.
- **Why not a separate kit:** containers made from a lab image inherit its label. If their names are not in the lab's list, its commands refuse to run. Podman also treats a container that joins another's network namespace as dependent on it, so an unknown one could stop `down` from removing its owner. Separate images and labels would avoid the first problem, but not the need for shared locking and memory limits.
- Keep all the lab's current refusals: wrong owner, name clashes, symlinks, unknown files and extra image tags. Removal needs both the exact name and the label. Remove the containers that use the namespace before its owner. Never use a broad filter, `podman prune`, `rm --depend` or forced image removal.
- Change all ownership lists, refusals and cleanup together, and test them before the guest gets any network.

### Limits and reset

| | WireGuard | With NetBird |
|---|---|---|
| Two router containers | 1 GiB each | 1 GiB each |
| Guest container (guest memory) | 960 MiB (768 MiB) | 2,496 MiB (2 GiB) |
| Namespace owner | 64 MiB | 64 MiB |
| Total limit | **3 GiB** | **4.5 GiB** |
| Available before start | 5 GiB | **7 GiB**, after measuring |

- These are planned limits, not measurements. Set swap to zero, as the routers do now, and limit processes, log size and the guest's temporary storage. The guest gets 1 vCPU, or 2 with NetBird if the probe needs them.
- Keep the limits of 25 GB free to start, 20 GB free after each step and 6 GB for the whole lab. Guard the guest build with 2 GB and all new temporary disks with 1 GB. Give each temporary disk a fixed maximum size, and stop the run if the limits cannot be kept.
- The guest boots from a read-only image and keeps test state, keys and the NetBird database in RAM. Each router gets a new temporary overlay over `configured.qcow2`, which stays read-only. `routes` mode never changes `current.qcow2`.
- **Reset** stops all three virtual machines, deletes only these overlays, and starts with new keys, accounts and canaries. Check router identities and empty NetBird state before the next group. Never reuse a NetBird database.
- Downloads happen only during a build with consent. The build container never joins the lab's namespace. Runtime containers use `--network none` or join that namespace, so they cannot download anything.

### Interruption and traces on the host

Design A creates no tunnel, TUN device, route, rule or firewall entry in the
host's kernel. Stopping the guest removes those in its kernel. **This still
needs a test.**

1. Before starting, save hashes of the host's interface names, routes, rules and WireGuard module state. Do not print or keep the real values. This reads host network data, so it needs consent.
2. `down` takes the lock and stops the guest, the routers and then the namespace owner, using exact names and labels.
3. Check that the lab's containers, QEMU processes and temporary overlays are gone. Compare the hashes. Another program may have changed the host, so a difference makes the result **inconclusive** and is reported. **Never "fix" the host's network automatically.**
4. Test `SIGINT`, `SIGTERM` and `SIGKILL` of the command, a lost SSH connection, and `SIGKILL` of QEMU. Stop at each stage: build, start, tunnel up, route changed, NetBird selected and cleanup. Run `status` and `down` after each one.

A shell trap cannot handle `SIGKILL` or a lost host, so it is not the safety
boundary. Containers can keep running after either one, but their tunnels stay
in the guest. They have no restart policy. The next lab command finds them and
either cleans them up safely or refuses. It never starts a second copy.
