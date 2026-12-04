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
