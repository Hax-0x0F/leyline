# Prototype 6 on macOS: the fourth slice

Part of the kit in [README.md](README.md): RD Gateway over HTTP, WebSocket
and RPC over HTTP. Here "the gateway" is always RD Gateway, never Leyline's
[Gateway](../../docs/glossary/outside-leyline.md#gateway). The lab is in
[lab/](lab/README.md), the last automated run in [results.md](results.md). File names and line numbers are those
of the FreeRDP 3.34.1 source that `platform/macos/freerdp` builds, read on
2026-12-08. The automated tests ran against Homebrew's 3.34.0 and against
that 3.34.1 build.

## RD Gateway

```sh
./run.sh live --host <server> --user <user> --fingerprint <sha256> \
  --gateway <gateway> --gateway-transport http|websocket|rpc \
  --gateway-fingerprint <sha256> [--gateway-port 443] [--gateway-user <user>]
```

Without `--gateway-fingerprint`, first use: the helper prints the gateway's
certificate and public key SHA-256 and ends before any login. With
`--gateway-user`, the app asks for a second password, the gateway's.

### How FreeRDP opens the gateway's connections

The helper has no network, so the app opens every socket, the gateway's
too. FreeRDP 3.34.1 needs nothing new for that:

- `transport_connect` (`libfreerdp/core/transport.c`, lines 535 to 629)
  tries, in order, the Azure gateway (`wst`, only with `GatewayUrl`), the
  HTTP transport (`rdg_connect`, with `GatewayHttpTransport`) and RPC over
  HTTP (`tsg_connect`, with `GatewayRpcTransport`, and only when the HTTP
  transport asked for the fallback).
- Each gateway connection goes through `utils_tls_connect`
  (`libfreerdp/core/utils.c`, line 760). `rdg_tls_connect` (`rdg.c`, line
  1392) and `rpc_channel_tls_connect` (`rpc.c`, line 714) call it with
  `layerConnect` set, so it calls `transport_connect_layer`, then the
  default `ConnectLayer`, `freerdp_tcp_connect_layer` (`tcp.c`, line 1568)
  and `freerdp_tcp_connect` (`tcp.c`, line 1113). That calls
  `transport->io.TCPConnect`, which the helper replaced with
  `freerdp_set_io_callbacks`. A socket from the app works for every
  transport.
- TLS for the gateway is `freerdp_tls_connect` on a buffered BIO over that
  socket. `tls->isGatewayTransport` is set, and `tls_verify_certificate`
  (`libfreerdp/crypto/tls.c`, lines 1852 to 1869) passes
  `VERIFY_CERT_FLAG_GATEWAY` to `VerifyX509Certificate`. The helper tells
  the gateway's certificate from the server's by that flag.
- The server's TLS and NLA then run inside the tunnel, on the same
  callbacks as without a gateway.

How many sockets one connection takes, by transport:

| Transport | Sockets | Logins at the gateway | Where |
|---|---|---|---|
| WebSocket | 1 | 1 | `rdg_connect`: an `RDG_OUT_DATA` request with `Upgrade: websocket`; on 101, `RDG_IN_DATA` is not needed |
| HTTP | 2 | 2, one per connection | `RDG_OUT_DATA`, then `RDG_IN_DATA` to the same address |
| RPC over HTTP | 2 | 2 on HTTP, then one more inside RPC (the bind) | `rpc_in_channel_connect`, `rpc_out_channel_connect` (`rpc.c`, lines 746 and 780); the bind asks for `GW_AUTH_RPC` (`rpc_bind.c`, line 132) |

The helper gets the first socket on fd 4 and asks the app for each further
one (`socket_needed`, with `"peer": "gateway"`). It refuses one more than
the table allows. That stops three things that FreeRDP would otherwise do
with the password on a new connection:

- A gateway that answers the WebSocket request with 200 makes FreeRDP go
  on with `RDG_IN_DATA`, the older transport (`rdg.c`, lines 1548 to 1552).
- A 101 without a valid `Sec-WebSocket-Accept` makes it close the socket and
  send the whole exchange again on a new one (`rdg.c`, lines 1559 to 1574).
- RPC's OUT channel recycling opens a new connection during the session
  (`rts.c`, line 2362, `rpc_out_channel_replacement_connect`). The helper
  refuses it, so an RPC session that reaches the recycling point is lost
  and the reconnection rule applies. When Windows asks for recycling was
  not measured.

`GatewayHttpUseWebsockets`, `GatewayHttpTransport` and
`GatewayRpcTransport` are set so that only the chosen transport is tried.
The UDP transport (port 3391) is off: it would need a socket that the
helper cannot open, and 3.34.1 only logs the UDP port it is offered
(`rdg.c`, line 1142, "TODO"). `GatewayBypassLocal` is off, so no server is
reached without the gateway (`nego.c`, line 424).

### Identity and passwords

- The gateway's certificate is checked against its own confirmed identity,
  the certificate's or the public key's SHA-256, in every connection.
  A mismatch ends the session with exit 11 and outcome
  `gateway_identity_mismatch`. First use ends with exit 10 and
  `gateway_first_use`. Neither reads a password.
- The same account (the default): the session's password, on fd 3, is read
  when the gateway's identity matched, and goes into `GatewayPassword`. The
  helper holds it until the server's identity matched, then puts it into
  `Password`. If the server is never reached or does not match, it is
  dropped and zeroed.
- A separate account (`--gateway-user`): the gateway's password comes on fd
  7 and is read when the gateway matched, and the session's is read when the
  server matched.
- `GatewayUseSameCredentials` stays off, so FreeRDP never copies one into
  the other (`utils_sync_credentials`, `utils.c`, line 303). Both settings
  are cleared after the connection and after each reconnection attempt.
- RD Gateway can send a consent message that the person must accept.
  The helper passes it to the app (`gateway_message`) and refuses it, because
  this slice has no dialog. A message only to show is accepted.

### Attempts

FreeRDP authenticates each HTTP connection with Negotiate. Built without
Kerberos, WinPR sends bare NTLM under that scheme, not SPNEGO (observed
with the stub). A refusal is HTTP 401 after the exchange, which FreeRDP
reports as `ERRCONNECT_ACCESS_DENIED` (`rdg.c`, line 1555, and `rpc_client.c`,
line 681). The helper maps it to `gateway_logon_failed` (exit 12) and stops
reconnecting at once, as for a refused login at the server. A policy
refusal (`E_PROXY_RAP_ACCESSDENIED` and the other policy codes of
`gateway/tsg.h`, lines 78 to 98) is `gateway_denied` (exit 16), and also
stops the attempts. `E_PROXY_TS_CONNECTFAILED` (the gateway cannot reach
the server) counts as a network failure, which a later attempt may get
past.

Reconnection follows the rule of 2026-12-08 through the gateway too. Each
attempt gets its sockets from the app, checks both identities again and
asks the app for each password (`password_needed` with `"peer"`). The app
gives each only after that side matched in this attempt.

### The synthetic gateway

`server/stub-gateway.py` (standard library only) serves the HTTP transport
of MS-TSGU over WebSocket and over two HTTP connections, on 127.0.0.1 with
its own certificate. It checks each NTLMv2 response against a SAM file from
`winpr-hash` and forwards the tunnel to the synthetic server. It logs each
connection, login and channel, so the tests count attempts at the
gateway. It has modes for a refused login, a refused resource and a gateway
without WebSocket, and commands to drop every connection and change its
certificate. RPC over HTTP has no stub, and the lab's Windows gateway covers it.

| Id | Check |
|---|---|
| W1, W2 | first use and a wrong identity of the gateway: no password read, no login at the gateway, the server never reached |
| W3 to W5 | WebSocket and HTTP, with the same and with separate credentials: sockets from the app, logins at the gateway and at the server, the order of identity and password, no password in arguments or the environment |
| W6, W7 | a wrong gateway password (one refusal, no retry, the session's password unread); a server that does not match behind a gateway that does |
| W8, W9 | no fallback from WebSocket to HTTP; a resource refused by the gateway's policy |
| W10 to W12 | reconnection through the gateway; a refused gateway login on reconnection; the gateway's identity changed on reconnection |

## Link profiles

The profiles and the pass criteria are in
[prototype 6](../../docs/prototypes/6-to-11.md#6-rdp-and-helper-isolation),
"Bad links". They shape the link between the Mac and RD Gateway, so they
need `--gateway`. The gateway's link to the server stays the lab's.

### Shaping on the KVM host

[lab/netem.sh](lab/netem.sh) runs on the KVM host, as root. It shapes
only TCP between the Mac's address and the VM's address and port 443, in
both directions, on the lower device of the VM's macvtap (the host's
NIC): it reads that device from the macvtap's link (`macvtap3@enp8s0`),
which it finds through libvirt, or takes `--dev`. From the VM, netem on
the lower device's egress. Towards the VM, its ingress redirected to an
`ifb` device with its own netem. SSH to the VM, which the run uses to read
the gateway's logs, and every other packet of the host pass unchanged.

The first version shaped the macvtap device itself, and on 2026-12-09 it
shaped nothing: with Bad applied, TCP connects took 10 ms, the egress
netem had seen 0 of 559 packets and the ingress one 6 of 1380. Frames from
the NIC reach the guest through macvtap's rx handler and the tap queue,
and the guest's frames leave through the lower device, so neither passes
the macvtap's own qdiscs. tc ingress on the lower device runs before that
rx handler. On the lower device `apply` replaces the root qdisc with a
prio whose other band passes everything, `clear` removes only what the
script added (the device gets its default qdisc back), and `apply` refuses
to run when the device has an ingress qdisc of its own.

| Profile | Each direction |
|---|---|
| Poor | 1 Mbit/s, 75 ms ± 10 ms, 1% loss, a queue of 60 packets |
| Bad | 256 kbit/s, 200 ms ± 25 ms, 3% loss, 30 packets |
| Minimum | 64 kbit/s, 400 ms ± 50 ms, 5% loss, 20 packets |
| Outage | everything dropped for 30 s, then Bad |

The round trip and jitter of the profile table are split between the two
directions. The loss applies in each direction, so a round trip loses
about twice the table's share. The queue holds about half a second at the
profile's rate, so a burst ends in loss, not in minutes of delay. The
version on the lower device has passed only `shellcheck`. Its first use
is `sudo ./netem.sh status`, then `apply bad` with both addresses, a TCP
connect from the Mac to the VM's 443 (about 400 ms more), and `status`
again: the netem qdiscs' packet counts must grow.

```sh
sudo ./netem.sh apply none|poor|bad|minimum --client <Mac> --vm <VM> [--dev <NIC>]
sudo ./netem.sh outage --client <Mac> --vm <VM> [--dev <NIC>]    # 30 s, then Bad
sudo ./netem.sh schedule --client <Mac> --vm <VM> [--dev <NIC>]  # every profile in turn
sudo ./netem.sh clear [--dev <NIC>]
sudo ./netem.sh status [--dev <NIC>]
```

`schedule` applies none (10 minutes), Poor (20), Bad (25), Minimum (45),
none (2), then the outage and Bad (5), and clears. `STEP_NONE`,
`STEP_POOR`, `STEP_BAD`, `STEP_MINIMUM`, `STEP_GAP` and
`STEP_AFTER_OUTAGE` change the times in seconds.

### Running it unattended

Root never runs in herdr, so the person starts the script. Two ways:

- `--profiles wait` (the default): `live_all.py` prints the command for
  each step and waits for Enter on the terminal.
- `--profiles schedule`: the person starts `sudo ./netem.sh schedule
  --client <Mac> --vm <VM>` on the KVM host and `live_all.py` on the Mac at
  about the same time.
  `live_all.py` measures the TCP round trip to the gateway's port every
  few seconds and starts each profile's sessions when the round trip falls
  in that profile's band. No clock is shared and no sudo is needed after
  the start. Once a later profile's band shows, an earlier one's window
  has passed, and the run moves on instead of waiting.

`--profiles-only bad,minimum` (any of none, poor, bad, minimum, outage)
runs only those, for a rerun. Between sessions the run signs the test user
out and waits until `quser` lists no session of it. A session that the
server ends at the start is measured once more: in the profile run of
2026-12-09 Windows ended a fresh logon with the default settings after 5 s
([finding](../../docs/findings/rdp.md#windows-ended-a-fresh-session-with-a-display-stack-failure)).

A sudoers rule would let `live_all.py` change the profile itself, over SSH
to the KVM host:
`<user> ALL=(root) NOPASSWD: /usr/local/sbin/leyline-netem.sh`.
It works only if that copy belongs to root and no other account can write
it or its folder. On an atomic Fedora host, `/usr/local` is writable
`/var/usrlocal`. The cost: any process of that account, a herdr pane or a
Claude Code session included, could then shape or cut the VM's link at any
time without a password. The script accepts only the fixed profiles and an
IPv4 address, and finds the device itself, so it cannot reach other
interfaces. `schedule` needs no such rule, so none was added.

### The minimum settings

`--link minimum` sets `ConnectionType` to modem with
`freerdp_set_connection_type` (`client/common/cmdline.c`, line 1571),
turns off the wallpaper, full-window drag, menu animations, themes, font
smoothing and desktop composition, and selects the small GFX cache.
`live_all.py` adds 16 bits per pixel (`--color-depth 16`) and no GFX
(`--gfx none`, bitmap updates, and `--minimum-gfx` picks another codec).
FreeRDP 3.34.1 cannot turn off the cursor's shadow and blinking: `info.c`
(line 616) rebuilds `PerformanceFlags` with `freerdp_performance_flags_make`
(`common/settings.c`, lines 1094 to 1120), which ignores both settings.
Test P5 checks what reaches FreeRDP: flags 0x0f, connection type 1, 16
bits per pixel.

Settings that change only with a new connection: the colour depth and the
connection type (client core data, `gcc.c`, line 1481), the performance
flags (Client Info, `info.c`, line 617), the GFX codecs (the capabilities
advertised when the channel opens, `rdpgfx_main.c`, line 421), redirection
and the keyboard layout. The desktop's size and scale follow without a new
connection, through the display control channel (tests D).

### What the run measures

`./run.sh live-all ... --gateway <gateway> --gateway-fingerprint <sha256>
--only gateway,profiles` runs, for each profile, one session with the
minimum settings and one with the default ones, at 1280 x 720, through the
first transport of `--transports`. On the server, a scheduled task opens
a measuring window (`SESSION_MEASURE`). On the Mac:

| Measure | How |
|---|---|
| Time to a usable desktop | from starting RdpProbe to the last frame before 2 s without one |
| Bytes per minute, idle and while scrolling | the kernel's TCP counters of the app's copies of the session's sockets (`TCP_CONNECTION_INFO`, the `bytes` command) over 60 s |
| Click delay | from sending a click on the window's target, which changes colour, to the next frame; five clicks |
| Key to echo | from a key's scan codes to the next frame, which shows the echoed letter; 20 keys, 10 on Bad and Minimum; median and 95th percentile |
| Changed text readable | the server changes a line when a marker appears and notes its own time; the run converts it with the clock offset that it measures over SSH, and takes the last frame of the change |
| Frames per second while scrolling | the app's count of frames shown, every 5 s, while the page scrolls for 60 s; the median |
| Input lost | the window records each click's position and each typed letter; the run compares them with what it sent |

PASS or FAIL follows the criteria of 2026-12-08 for the rows they name:
None and Poor with the default settings, Bad and Minimum with the minimum
settings. The other rows are INFO. On Minimum, the session with the minimum
settings also stays for 15 minutes with a key and a click each minute.
For the outage, a session with the minimum settings waits through it. The
row records how long after the link returned the session came back,
whether the Windows session id stayed the same (`quser`), and the logons
at the server and at the gateway.

### Counting at the gateway

With `--gateway-ssh <target>`, the run reads the gateway's logs over
PowerShell after each check: the gateway account's events 4624 and 4625 in
the Security log, and the ids of RD Gateway's own events in
`Microsoft-Windows-TerminalServices-Gateway/Operational`, by count.
Messages are not copied, because they name the client's address. The
lab's VM has OpenSSH with the lab key for Administrator
([lab/README.md](lab/README.md)), which may read both logs, and the Mac needs
a `Host` entry with that key. FreeRDP's source suggests one NTLM logon per
connection: 1 for WebSocket, 2 for HTTP, 3 for RPC over HTTP (two
channels and the bind). The first run shows what Windows logs.

The lab's VM is both the gateway and the RDP server, so both read one
Security log. In the first run on 2026-12-08, G3 counted the gateway's
single 4625 at the server as well. The run now treats the log as shared
when `--gateway` and `--host` name the same host or address, or when the
two SSH targets report the same computer name. It then reads the log
once, for the session's and the gateway's accounts, and counts each event
once, as it counts the server's logons, so its own SSH logons stay out.
The result's detail says that the log is shared. G1 and G4 check that
single count and add nothing. G3 passes on one 4625 and no 4624 since the
check began. With a separate gateway the checks are unchanged.

| Id | Check |
|---|---|
| G1 | a session through the gateway, per transport |
| G2 | a gateway that does not match: no logon at the gateway or the server |
| G3 | a wrong gateway password: one 4625 at the gateway, none at the server; on a shared log, one 4625 and no 4624 |
| G4, G5 | reconnection through the gateway; a refused gateway login on reconnection |
| L | each profile with the minimum and the default settings, and the outage |

## FREERDP_PREFIX with the app's FreeRDP

`platform/macos/scripts/build-freerdp.sh` printed its prefix on 2026-12-08:
FreeRDP 3.34.1 with OpenSSL 3.5.10. Its stamp matched the script's pins, so
it reused the existing build and downloaded nothing. Then:

```sh
FREERDP_PREFIX=<prefix> ./run.sh
```

The helper linked only the prefix's libraries, and its sandbox read the
prefix instead of `/opt/homebrew`. The synthetic server kept Homebrew's
3.34.0. The first full run gave 82 PASS, 5 INFO and 2 FAIL. The two
failures, W11 and W12, came from the test app, and Homebrew's build showed
them too. The app moved each descriptor for the helper through the fixed
numbers 200 and up. After about 85 tests the app itself held descriptors
there, so the child lost one before it was moved, and the reconnection's
TLS ended at the synthetic gateway with an unexpected EOF. `Helper.swift`
now starts those numbers above every source. After that fix, the full run
gave 84 PASS and 5 INFO with the prefix and with Homebrew's build.

What differs from Homebrew's build:

- The build options: no FFmpeg, no PC/SC, no server library, no Apple
  clipboard file backend, and `WITH_VERBOSE_WINPR_ASSERT` off, so FreeRDP no
  longer logs its runtime-check warning at each connection. H.264 still
  decodes through VideoToolbox (G-avc420, G-avc444, C4 passed).
- OpenSSL 3.5.10 instead of Homebrew's 4.1. NTLM, which needs the legacy
  provider for MD4 and RC4, passed (L3 to L7, W3 to W12).
- R9 passed with both builds. The earlier failure that
  [platform/macos/freerdp](../../platform/macos/freerdp/README.md) records
  came from the kit before the third slice's stand-in. S7 is INFO with both,
  because this account has no GUI login.
- Frames per second differed between single runs: AVC444 gave 53 and 50
  with the prefix, 46 (the third slice) and 57 with Homebrew's build. Two runs per build are
  too few to say whether either is faster.

## Decisions made in the fourth slice

- RD Gateway uses the helper's `TCPConnect`. The app opens every gateway
  socket, and the transport fixes how many one connection may have.
- The gateway's identity is checked separately from the server's, and
  each password goes only to the side whose identity matched.
- One password for both sides stays in the helper between the two matches,
  not in FreeRDP's gateway copy.
- The link profiles shape only TCP 443 between the Mac and the gateway VM,
  on the KVM host, and the run follows the script's schedule by the round trip
  instead of a sudoers rule.
- The minimum settings use no GFX and 16 bits per pixel, and another codec is
  one option away.
- With `FREERDP_PREFIX`, only the helper uses the prefix, through
  `PKG_CONFIG_LIBDIR`, and the synthetic server keeps Homebrew's FreeRDP.
