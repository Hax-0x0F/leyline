# Prototype 6 on macOS: the fourth slice

Part of the kit in [README.md](README.md): RD Gateway over HTTP, WebSocket
and RPC over HTTP. Here "the gateway" is always RD Gateway, never Leyline's
[Gateway](../../docs/glossary/outside-leyline.md#gateway). The lab is in [lab/](lab/README.md). The last automated
run is in [results.md](results.md). File names and line numbers are those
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
  `gateway_identity_mismatch`; first use ends with exit 10 and
  `gateway_first_use`. Neither reads a password.
- The same account (the default): the session's password, on fd 3, is read
  when the gateway's identity matched, and goes into `GatewayPassword`. The
  helper holds it until the server's identity matched, then puts it into
  `Password`. If the server is never reached or does not match, it is
  dropped and zeroed.
- A separate account (`--gateway-user`): the gateway's password comes on fd
  7 and is read when the gateway matched; the session's is read when the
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
reports as `ERRCONNECT_ACCESS_DENIED` (`rdg.c`, line 1555; `rpc_client.c`,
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
certificate. RPC over HTTP has no stub; the lab's Windows gateway covers it.

| Id | Check |
|---|---|
| W1, W2 | first use and a wrong identity of the gateway: no password read, no login at the gateway, the server never reached |
| W3 to W5 | WebSocket and HTTP, with the same and with separate credentials: sockets from the app, logins at the gateway and at the server, the order of identity and password, no password in arguments or the environment |
| W6, W7 | a wrong gateway password (one refusal, no retry, the session's password unread); a server that does not match behind a gateway that does |
| W8, W9 | no fallback from WebSocket to HTTP; a resource refused by the gateway's policy |
| W10 to W12 | reconnection through the gateway; a refused gateway login on reconnection; the gateway's identity changed on reconnection |

## Decisions made in the fourth slice

- RD Gateway uses the helper's `TCPConnect`; the app opens every gateway
  socket, and the transport fixes how many one connection may have.
- The gateway's identity is checked separately from the server's, and
  each password goes only to the side whose identity matched.
- One password for both sides stays in the helper between the two matches,
  not in FreeRDP's gateway copy.
