# CHR lab: routes mode, steps 2 to 4

Part of [CHR lab](../README.md).

## Routes mode (prototype 3)

Steps 2 to 4 of the
[build order](../../../prototypes/03-same-address/docs/build-order.md#build-order): the
guest and both routers run in one Podman namespace that has only loopback,
with a point-to-point link from each router to the guest, and
[WireGuard tunnels](#tunnels) inside the guest. Step 2 ran without links or
routers, step 3 added them, and step 4 the tunnels, all on 2026-12-02
([step 2](results-steps-1-to-4.md#step-2-routes-mode-without-links),
[step 3](results-steps-1-to-4.md#step-3-links-to-both-routers),
[step 4](results-steps-1-to-4.md#step-4-wireguard-tunnels)).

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
- After each fault, it prints `status`, retries `down` for up to 2 minutes while the interrupted command still holds the lock. It then checks that no container is left, that the lab's images are as expected with no untagged image, and that the host's network hashes match the ones from its start.
- Bash runs its signal handler only after the current program ends. A `SIGINT` or `SIGTERM` during the build therefore takes effect when the build container ends, and before the commit. After a lost SSH connection, the command can finish on the host, so that case also accepts a finished guest image.
