# RDP

What FreeRDP 3 does on macOS, found while building
[prototype 6](../prototypes/6-to-11.md#6-rdp-and-helper-isolation).
[RDP clients](../rdp-clients.md) holds the comparison and the decision. The
kit and its last run are in [prototypes/06-rdp](../../prototypes/06-rdp/README.md).

## Homebrew build

Homebrew's FreeRDP is **3.34.0** (bottle for macOS 27, arm64). Its build has
`WITH_APPLE_VIDEOTOOLBOX=ON`, `WITH_FFMPEG=ON`, `WITH_FFMPEG_HWACCEL=OFF`,
`WITH_GFX_H264=ON`, `WITH_OPENH264=OFF`, `WITH_KRB5=OFF`, `WITH_FUSE=OFF`,
`WITH_CLIPRDR_FILE_APPLE=ON`, `WITH_CLIENT_SDL3=ON`, `WITH_CLIENT_MAC=OFF`,
`WITH_SERVER=ON` and `WITH_VERBOSE_WINPR_ASSERT=ON`. It links OpenSSL 4.1.
The library warns at every connection that the assertion option is a
runtime check.

- Evidence: `freerdp-shadow-cli /buildconfig` and `freerdp_get_build_config()` from the helper (`rdp-helper --version`); Homebrew's `INSTALL_RECEIPT.json`. Checked on 2026-12-04.
- Confidence: confirmed (2026-12-04)

## Authentication only reports its result inverted

`xfreerdp /auth-only` prints "Authentication only, exit status 1" when the
login succeeds and "exit status 0" when it fails. `sfreerdp /auth-only` does
the same, and its own final line then says `0x00000000` for success and
`0x00020014` (`ERRCONNECT_LOGON_FAILURE`) for a wrong password.

- Evidence: `xfreerdp` against a Windows 11 IoT LTSC 24H2 server with NLA, seen by the maintainer on 2026-12-04. `sfreerdp` 3.34.0 against the kit's synthetic server on 2026-12-04.
- Confidence: confirmed (2026-12-04)

## freerdp_connect reconnects by itself

`freerdp_connect` calls `freerdp_reconnect` when the connection fails with
`FREERDP_ERROR_CONNECT_TRANSPORT_FAILED`. This does not depend on
`AutoReconnectionEnabled`, which was off. When a server accepted NLA and
then closed the connection, FreeRDP asked the transport for a second TCP
connection, which would carry the password again. Leyline's helper refuses
every connection after the first in its `TCPConnect` callback.

- Evidence: `libfreerdp/core/freerdp.c` at tag `3.34.0`, `freerdp_connect`; test L6 of the [kit's results](../../prototypes/06-rdp/results.md).
- Confidence: confirmed (2026-12-04)

## Every certificate reaches the callback

With `ExternalCertificateManagement` set, `tls_verify_certificate` passes
every server certificate to `VerifyX509Certificate`, before any CA or host
name check and without the known hosts file. A callback result of 2 accepts
it for this session only. FreeRDP then wrote nothing into its configuration
folder. Without this setting, a certificate that a CA accepts never reaches
`VerifyCertificateEx`, so a pinned fingerprint could not be enforced there.

- Evidence: `libfreerdp/crypto/tls.c` at tag `3.34.0`; tests L1 to L4 and S0. Only self-signed certificates were tested.
- Confidence: confirmed (2026-12-04)

## The password setting is freed with zeroing

Replacing `FreeRDP_Password` frees the old value with `winpr_zfree`. Setting
it to null right after `freerdp_connect` therefore clears FreeRDP's copy in
its settings. NTLM's UTF-16 copy and the hash derived from it are separate,
and the helper cannot reach them.

- Evidence: `libfreerdp/common/settings_getters.c` at tag `3.34.0`, `free_string` and `update_string_`.
- Confidence: confirmed (2026-12-04)

## The transport can use a socket from outside

`freerdp_set_io_callbacks` replaces `TCPConnect`, which returns the socket
that FreeRDP then uses for TLS and NLA. A connected socket inherited from
the app works, also when the helper's Seatbelt profile denies all network
access.

- Evidence: `include/freerdp/transport_io.h` of 3.34.0; tests L3, S1 and S15.
- Confidence: confirmed (2026-12-04)

## Seatbelt cannot name one remote host

A Seatbelt rule for outgoing network traffic accepts only `localhost` or `*`
as the host: `(remote ip "192.0.2.1:3389")` is refused with "host must be *
or localhost in network address". Seatbelt cannot limit a helper to one
server.

- Evidence: `sandbox-exec -p` with such a rule on macOS 27.2.1 (26B131).
- Confidence: confirmed (2026-12-04)

## Seatbelt still works, but is deprecated

The `sandbox-exec` man page calls it DEPRECATED and points to the App
Sandbox. `<sandbox.h>` marks `sandbox_init` "No longer supported" from macOS
10.8 and says the header may be removed. Both still apply a custom profile
string on macOS 27.2.1.

- Evidence: `man sandbox-exec`; the macOS 27.2 SDK's `usr/include/sandbox.h`; the kit's sandbox tests S1 to S17.
- Confidence: confirmed (2026-12-04)

## What FreeRDP needs inside Seatbelt

A full NLA session with GDI and IOSurface needed, besides reading the system
and `/opt/homebrew`: `sysctl-read`, opening `IOSurfaceRootUserClient`, and
the metadata of the folder of the helper's executable. Without `sysctl-read`
FreeRDP fails before it connects. Without the folder's metadata, the first
IOSurface call crashes the process with SIGSEGV in `CFBundleCopyBundleURL`.
No Mach service lookup was needed.

- Evidence: [helper.sb](../../prototypes/06-rdp/helper/helper.sb), each rule removed in turn against the synthetic server; a backtrace of the crash. Against a real server more may be needed.
- Confidence: confirmed (2026-12-04)

## IOSurfaces cross processes through registered Mach ports

A port registered with `mach_ports_register` before `posix_spawn` is
inherited by the child, which finds it with `mach_ports_lookup`, also inside
Seatbelt. The child sends `IOSurfaceCreateMachPort` rights in one message,
and the parent's `IOSurfaceLookupFromMachPort` gives surfaces that a layer
shows as its contents. Without registration, a process can still inherit
other registered ports, so the helper uses them only when told to.

- Evidence: tests P1 and P2; a minimal C program on macOS 27.2.1.
- Confidence: confirmed (2026-12-04)

## No local NLA server ships for macOS

`freerdp-shadow-cli` has only the `Mac` subsystem, which captures the real
screen. `sfreerdp-server` turns NLA off in its code. A small server on
`libfreerdp-server3` with `FreeRDP_NtlmSamFile` and a SAM file from
`winpr-hash` does NLA with NTLM on 127.0.0.1. Lockout, expiry and similar
errors cannot be produced with it: it only accepts or refuses.

- Evidence: `freerdp-shadow-cli /subsystem`; `server/Sample/sfreerdp.c` at tag `3.34.0`; the kit's `server/synth-server.c`.
- Confidence: confirmed (2026-12-04)

## A removed drive can be answered through rdpdr's device manager

After `RdpdrUnregisterDevice`, a server request for the removed id ends the
session in FreeRDP 3.34.0 (`irp_new` fails with 55, `ERROR_DEV_NOT_EXIST`).
`DEVMAN`, `DEVICE`, `IRP` and `DEVICE_SERVICE_ENTRY_POINTS` are public in
`<freerdp/channels/rdpdr.h>`. A client's own add-in provider can wrap the
drive's `DeviceServiceEntry` and keep `devman`. A `DEVICE` added afterwards
under the removed id (`ListDictionary_Add` on `devman->devices`, key = the
id) receives those requests. One that completes each with
`STATUS_ACCESS_DENIED` keeps the session running: a copy that was running
fails, and an open file's next read fails. The key layout of
`devman->devices` is FreeRDP's own and not documented.

- Evidence: `<freerdp/channels/rdpdr.h>` and `<freerdp/client/rdpdr.h>` of
  3.34.0 (Homebrew), read on 2026-12-08; tests R9 and R10 of the
  [kit's results](../../prototypes/06-rdp/results.md); `helper/src/channels.rs`.
- Confidence: confirmed (2026-12-08), against the synthetic server only.

## Reconnection runs the whole connection sequence each time

`freerdp_reconnect` can be called again after it failed, on the same
instance. Each call asks the transport for a new socket, runs TLS (with
`VerifyX509Certificate`) and then CredSSP, which asks `AuthenticateEx` for
the password when the settings hold none. A server that closes the socket
before TLS gives `ERRCONNECT_CONNECT_TRANSPORT_FAILED`, and an NTLM refusal
gives `ERRCONNECT_LOGON_FAILURE`, as on a first connection. A refusal in
`AuthenticateEx` gives `ERRCONNECT_CONNECT_CANCELLED`. FreeRDP keeps the
server's ARC cookie across attempts and sends it after a success.

- Evidence: tests A1 to A6 on 2026-12-08, FreeRDP 3.34.0;
  `helper/src/session.rs`, `reconnect`.
- Confidence: confirmed (2026-12-08), against the synthetic server only.

## FreeRDP's keepalive defaults

`freerdp_settings_new` in 3.34.0 sets `TcpKeepAlive` on, with a delay of
5 s, an interval of 2 s and 3 retries. A socket that a `TCPConnect`
callback returns comes from outside FreeRDP, so its owner sets these
options. The kit's app sets the same values on its sockets.

- Evidence: a C program printing these settings from `freerdp_settings_new`,
  FreeRDP 3.34.0 (Homebrew), on 2026-12-08; `app/Net.swift`, `keepAlive`.
- Confidence: confirmed for the values (2026-12-08). That FreeRDP leaves
  an outside socket's options alone is not read in the source.

## RdpProbe runs without a GUI login, the pasteboard does not

On macOS 27.2.1, from an account logged in over SSH only, on a Mac with no
display attached (`launchctl managername` prints `Background`), RdpProbe
creates its windows, receives the helper's IOSurfaces through registered
Mach ports and shows frames in its layers; VideoToolbox decodes H.264 there
too (G-avc420, G-avc444). The Mac's pasteboard is not
reachable there: `pbcopy` exits with 1, and `NSPasteboard.setString`
returns false. A check of the Mac's pasteboard needs a GUI login of that
account.

- Evidence: `./run.sh` and a small `NSPasteboard` program on 2026-12-08,
  macOS 27.2.1 (26B131); `system_profiler SPDisplaysDataType` lists no
  display.
- Confidence: confirmed (2026-12-08).

## RD Gateway's connections use the TCPConnect callback

FreeRDP 3.34.1 opens every RD Gateway connection (HTTP, WebSocket and RPC
over HTTP) through `utils_tls_connect` with a transport layer, which ends in
`freerdp_tcp_connect` and so in `transport->io.TCPConnect`. A helper
without network can therefore get the gateway's sockets from its parent,
as it gets the server's. A WebSocket connection takes one socket, the
HTTP transport two, RPC over HTTP two, and RPC's OUT channel recycling a
third during the session. The gateway's certificate reaches
`VerifyX509Certificate` with `VERIFY_CERT_FLAG_GATEWAY`.

- Evidence: `libfreerdp/core/utils.c` line 760, `tcp.c` lines 1113 and
  1568, `gateway/rdg.c` line 1392, `gateway/rpc.c` lines 714 and 812,
  `crypto/tls.c` lines 1852 to 1869, FreeRDP 3.34.1, read on 2026-12-08;
  tests W3 to W5 against a synthetic gateway with Homebrew's 3.34.0
  ([fourth-slice.md](../../prototypes/06-rdp/fourth-slice.md#rd-gateway)).
- Confidence: confirmed for WebSocket and HTTP (2026-12-08); RPC from the
  source only, until the lab's gateway is used.

## FreeRDP changes RD Gateway's transport by itself

With `GatewayHttpUseWebsockets`, a gateway that answers 200 instead of 101
makes FreeRDP continue with the older HTTP transport and open a second
connection with the password. A 101 without a valid `Sec-WebSocket-Accept`
makes it close the socket and repeat the whole exchange on a new one. An
HTTP transport that the gateway refuses (404, 403, 410, or no answer) falls
back to RPC over HTTP when `GatewayRpcTransport` is on. Each is a new login
at the gateway. A limit on sockets per attempt, in the helper's
`TCPConnect`, stops the first two; leaving RPC off stops the third.

- Evidence: `gateway/rdg.c` lines 1439 to 1454 and 1548 to 1574,
  `transport.c` lines 576 to 625, FreeRDP 3.34.1, read on 2026-12-08; test
  W8 with the synthetic gateway answering 200.
- Confidence: confirmed (2026-12-08).

## WinPR's Negotiate sends bare NTLM without Kerberos

Built without Kerberos, as both Homebrew's FreeRDP and the app's are,
WinPR's Negotiate package sends a bare NTLM message under the HTTP
`Negotiate` scheme, not SPNEGO, and expects bare NTLM back. A gateway that
answered with SPNEGO made the client fail with "NTLM_MESSAGE_HEADER Invalid
signature". Windows' answer to it was not seen yet.

- Evidence: FreeRDP's log with the synthetic gateway, 2026-12-08,
  FreeRDP 3.34.0 (Homebrew); `winpr/libwinpr/sspi/Negotiate/negotiate.c`
  lines 876 to 881 in 3.34.1.
- Confidence: confirmed against the synthetic gateway (2026-12-08).

## The cursor's performance flags never reach the server

`PERF_DISABLE_CURSOR_SHADOW` and `PERF_DISABLE_CURSORSETTINGS` cannot be
sent by FreeRDP 3.34: when it writes the Client Info PDU, it rebuilds
`PerformanceFlags` from six settings, and `DisableCursorShadow` and
`DisableCursorBlinking` are not among them. "Every performance flag off" is
therefore four flags off and font smoothing and desktop composition not
enabled.

- Evidence: `libfreerdp/core/info.c` lines 616 and 617,
  `libfreerdp/common/settings.c` lines 1094 to 1120, FreeRDP 3.34.1, read
  on 2026-12-08; test P5 (flags 0x0f with both settings on).
- Confidence: confirmed (2026-12-08).

## A clipboard offer before Monitor Ready is lost

The client's first Format List follows the server's Monitor Ready
([MS-RDPECLIP] 1.3.2, the initialisation sequence). Windows sends Monitor
Ready from rdpclip, which starts with the user's shell, seconds after
FreeRDP reports the session connected. FreeRDP's `ClientFormatList`
sends at any time: it checks no channel state. The helper used to send an
empty Format List on Monitor Ready, so an offer that the app made right after connecting was replaced
by an empty clipboard. In the live run of 2026-12-08, V3 to V5 offered
right after `connected` and the server's clipboard then held only
`Terminal Services Private Data`. The helper now keeps the last offer and
sends it on Monitor Ready, also after a reconnection.

- Evidence: `channels/cliprdr/client/cliprdr_main.c` lines 716 to 760
  (`cliprdr_client_format_list`), FreeRDP 3.34.1, read on 2026-12-08;
  `live_all.py` before this fix (the clipboard step did not wait for
  `clip_ready`, the switch and crash steps did); the second live run
  against Windows Server 2025 on 2026-12-08; helper test
  `an_offer_before_monitor_ready_is_announced_by_it`.
- Confidence: likely. The run kept no event lines, so the order of the
  offer and Monitor Ready was not seen; the next run records them.

## Windows PowerShell 5.1 writes HTML to the clipboard in ANSI

On the lab's Windows Server 2025, `Set-Clipboard -AsHtml` in Windows
PowerShell 5.1 put the Polish test fragment on the clipboard as ANSI
bytes: letters without a Windows-1252 form became their closest Latin
ones, and the one that has a form (o with acute) stayed a single byte,
which is not UTF-8. CF_HTML must be UTF-8, so the helper's correct
decoding showed `Zaz?lc` with U+FFFD. The cause is most likely the .NET
Framework 4.0 compatibility mode in which `powershell.exe` runs WinForms:
its data object reads and writes "HTML Format" in the ANSI code page. The
unattended run now builds CF_HTML in UTF-8 itself and passes it as a
`MemoryStream`, which WinForms copies byte for byte, and reads the format's
bytes through user32.

- Evidence: V7 of the second live run on 2026-12-08 (`<b>Zaz?lc</b>
  <i>gesla</i> jazn` at the Mac); the helper passes the server's bytes
  unchanged (`clip.rs`, `server_format_data_response`) and the app decodes
  UTF-8 (`Clipboard.swift`, `RdpFormats.fragment`).
- Confidence: likely. The bytes on the server were not kept; the next run
  records them (V7's detail, "the server's clipboard held UTF-8").
