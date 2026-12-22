# RDP clients: FreeRDP and IronRDP

Which RDP client library will Leyline use? This document compared FreeRDP and
IronRDP against the maintainer's requirements. **The maintainer chose FreeRDP 3
on 2026-12-02** ([decision](#decision-2026-12-02)), recorded in
[ADR 0008](adr/0008-sessions-and-routes.md#sessions), which stays proposed.
IronRDP is not pursued. Its facts stay here as the comparison that led to the
choice. [Prototype 6](prototypes/6-to-11.md#6-rdp-and-helper-isolation) tests FreeRDP.

All facts were checked on **2026-12-02**, from the projects' source at the
named tag or commit, their changelogs, READMEs and release notes, the GitHub
API and the RustSec database. Nothing was built or run, and no host was
contacted except public documentation and source repositories. Facts marked
*not established* still need a source or a test in prototype 6.

## Requirements

Decided by the maintainer on 2026-12-02:

1. **Clipboard:** a working clipboard, including file transfer when needed.
2. **Smooth picture.**
3. **Poor links:** the quality can be lowered to the minimum.
4. **Claude:** Claude can see the RDP tab as an image and control it in an approved plan or delegation, as in [ADR 0012](adr/0012-shared-views.md#using-a-web-panel-or-console) and [ADR 0006](adr/0006-gateway-and-plans.md). The clipboard, drives and all other redirection are off before control starts.

An external program cannot meet requirement 4: Leyline cannot read its frames
reliably, send it input within an approved session, or check that its
redirection is off. **An external program stays only a fallback for a
person**, with no viewing or control by Claude.

## Versions compared

| | FreeRDP | IronRDP |
|---|---|---|
| Release | **3.34.1**, 2026-12-01 (tag `3.34.1`) | crates released together on 2026-10-27/28 (commit `b13befa`): `ironrdp-session` 0.13.0, `ironrdp-connector` 0.12.0, `ironrdp-egfx` 0.5.0, `ironrdp-cliprdr` 0.9.0, `ironrdp-rdpdr` 0.9.0; the umbrella crate `ironrdp` is older, 0.17.0 of 2026-07-10 |
| Also read | | `main` at `90d0783` (2026-12-01), for unreleased work |
| Language | C | Rust |
| Licence | Apache-2.0 | MIT OR Apache-2.0 |
| API stability | SONAME follows the major version; CI checks the ABI with libabigail against 3.6.0 on every change. No written ABI promise was found. Experimental codecs are marked "unstable ABI/API" | every crate is before 1.0, with frequent breaking releases (for example `ironrdp-cliprdr` 0.9.0 came 4 days after 0.8.0, with a breaking dependency change) |

Sources: FreeRDP `ChangeLog`, `LICENSE`, `.github/workflows/abi-checker.yml`
at tag `3.34.1`. IronRDP `Cargo.toml` and `crates/*/CHANGELOG.md` at
`b13befa`, and the crates.io API.

## 1. Clipboard

| | FreeRDP 3.34.1 | IronRDP (released crates) |
|---|---|---|
| Text, Unicode | yes | yes (`CF_UNICODETEXT`) |
| HTML | yes ("HTML Format" ↔ `text/html`, `winpr/libwinpr/clipboard/synthetic.c`) | no native backend handles it (`ironrdp-cliprdr-native` README) |
| Images | yes (DIB/DIBV5 ↔ BMP, PNG, JPEG, WebP, TIFF) | yes (DIB/DIBV5 ↔ PNG, through `ironrdp-cliprdr-format`) |
| File transfer in the protocol layer | yes: `CliprdrFileContext` in the client library (`include/freerdp/client/client_cliprdr_file.h`), with directories and files over 4 GB (`CB_HUGE_FILE_SUPPORT_ENABLED`) | yes: `FileContents`, lock and unlock, and a whole-file fetcher in `ironrdp-cliprdr` 0.9.0 |
| Files, local to remote | every platform, no extra dependency | Windows backend only, when `with_file_transfer` is set |
| Files, remote to local, Linux | yes, through FUSE (`WITH_FUSE`, on by default, needs fuse3) | **no**: "File clipboard transfer and HTML are not supported" in the Linux backend (README) |
| Files, remote to local, macOS | yes, through `NSPasteboard` without FUSE (`client_cliprdr_file_apple.m`, since 3.33.0), in the SDL3 client | **not released**: the 0.9.0 crate has only a stub on macOS. An `NSPasteboard` backend with text, images and Finder files was merged on `main` on 2026-11-15 (PR #2408) and waits for a release |
| Known limits | FUSE refuses files over `INT64_MAX` (advisory GHSA-9c9j-2r7q-5gx2); TODOs about lock time-outs and running out of file descriptors in `client_cliprdr_file.c`; clipboard locking is not advertised | the Linux backend has no files or HTML; macOS waits for a release |

Embedders show that file transfer works in practice with FreeRDP: Remmina
1.4.44 (2026-11-12) added it on FreeRDP's file context with FUSE, gtk-frdp
(used by GNOME Connections) has its own FUSE implementation, and KRDC adds it
in 26.11.90 (beta of 2026-11-27). See [embedding](#embedding).

**In Leyline's shells, the file side is Leyline's own code in both cases.**
The library moves the bytes. Putting files on the local clipboard and reading
local files for the server is platform work: `NSPasteboard` on macOS,
the GTK and Qt clipboards with `text/uri-list` on Linux. FreeRDP's Apple
helper and FUSE backend can be reused from the helper process. With IronRDP,
Linux file transfer would have to be written.

## 2. Smooth picture

| | FreeRDP 3.34.1 | IronRDP (released crates) |
|---|---|---|
| GFX pipeline (MS-RDPEGFX) | yes, capability versions 8.0 to 10.7 (`channels/rdpgfx/client/rdpgfx_main.c`) | yes, `ironrdp-egfx` 0.5.0 |
| Codecs | RemoteFX, progressive, planar, ClearCodec, interleaved, NSCodec, AVC420, AVC444 (v1 and v2 named in advisory GHSA-f4pf-pgp4-f2r3); AV1, AV2 and HEVC are experimental and off | AVC420, AVC444 and AVC444v2, ClearCodec, planar, RemoteFX, progressive, alpha, uncompressed (`crates/ironrdp-egfx/src/client.rs`); the README still lists some of these as "codec primitives", so the wiring must be checked per version |
| H.264 on macOS | **VideoToolbox, on by default** (`WITH_APPLE_VIDEOTOOLBOX`, decoder since 3.33.x), so the operating system decodes it | only through the `openh264` crate, in software; "Other platforms currently have no native decoder" (`ironrdp-egfx-native` README; only Media Foundation on Windows) |
| H.264 on Linux | FFmpeg (`WITH_FFMPEG`, on) or OpenH264 (`WITH_OPENH264`, optionally loaded at runtime). Hardware decode through FFmpeg with VA-API by default is **experimental and off** (`WITH_FFMPEG_HWACCEL`) | OpenH264 only, in software: `openh264-bundled` compiles it, `openh264-libloading` loads Cisco's binary at runtime |
| Without H.264 | GFX with progressive or RemoteFX still works; the AVC options disappear | the same |

**H.264 licensing (not legal advice).** FreeRDP and IronRDP are compatible with
GPL-3.0-or-later. The question is the H.264 decoder. On macOS, VideoToolbox is
part of the system, so Leyline ships no decoder. On Linux, the choices are
FFmpeg from the distribution or Flatpak runtime, or Cisco's OpenH264 binary
loaded at runtime. Cisco's patent licence covers only its own binary, and a build
from source does not get it (IronRDP's `ironrdp-egfx` README and
`THIRD_PARTY_NOTICES`). **Decided on 2026-12-02:** H.264 comes from the same
place as the package: the Flatpak runtime's codec extensions in a Flatpak, and
the system FFmpeg in an RPM ([ADR 0007](adr/0007-platforms-and-packaging.md)).
Prototypes 6 and 7 check that it is available and what its licence allows.

## 3. Poor links

| Setting | FreeRDP 3.34.1 | IronRDP (`ironrdp-connector` 0.12.0 `Config`) |
|---|---|---|
| Colour depth | `/bpp` (default 32) | `BitmapConfig.color_depth` |
| Performance flags (wallpaper, themes, font smoothing, composition, animations, window drag) | yes, each one (`/wallpaper`, `/themes`, `/fonts`, `/aero`, `/menu-anims`, `/window-drag`) | `performance_flags` |
| Connection type | `/network:modem…lan` or `auto` | `connection_type` |
| Network auto-detect | on by default; connect-time and continuous RTT and bandwidth, heartbeat (`libfreerdp/core/autodetect.c`) | connect-time, and continuous RTT and reliable bandwidth (`ironrdp-session/src/autodetect.rs`); lossy-transport measurements are not answered |
| Codec choice | `/gfx` with `progressive`, `RFX`, `AVC420`, `AVC444` or `AVC-mixed`, `mask` to filter capability versions, `small-cache`, `thin-client` | `BitmapConfig.codecs` (`remotefx`, `qoi`, `qoiz`), and the GFX capabilities |
| Frame rate | frame acknowledgement (`/frame-ack`, default 2 frames in flight); the client can suspend acknowledgements; output can be paused with Suppress Output | `FrameAcknowledge` after each frame; no frame-rate cap found |
| Bulk compression | `/compression` | `compression_type` |
| UDP transport | not checked in this document | reliable RDP-UDP2 behind the `udp` feature; lossy UDP is not supported |
| Change during a session | resolution and monitor layout (display control); pausing output. Colour depth, performance flags, connection type and GFX codecs are fixed at connect. "Gfx runtime scale" (3.34.0, #14016) is *not established* | resolution through display control; the rest is fixed at connect |

**Lowering quality to the minimum therefore means a new connection** in both
libraries: Leyline offers a "minimum" profile (for example AVC420 or
progressive, every performance flag off, `modem`, small cache) when the user
connects or reconnects. Measured numbers for poor links do not exist for
either library and come from prototype 6.

## 4. Claude's viewing and control

| Need | FreeRDP 3.34.1 | IronRDP (released crates) |
|---|---|---|
| See the tab as an image, also in the background | frames are decoded into a buffer that the caller owns (`gdi_init_ex`), with invalid regions after `EndPaint`; the helper can copy any frame, visible or not | frames are decoded into `DecodedImage` (RGBA) with damage regions; the same |
| Send clicks and keys | `freerdp_input_send_{keyboard,unicode_keyboard,mouse,extended_mouse,…}_event`; no lock was found inside `input.c`, so the helper serialises input | `ironrdp-input` and `ActiveStage::process_fastpath_input` |
| Clipboard off without reconnecting | **yes, by reading the code:** the channel checks `FreeRDP_ClipboardFeatureMask` on every message (`channels/cliprdr/client/cliprdr_main.c`, `cliprdr_format.c`); with its bits cleared, outgoing format lists are filtered, requests from the server get `CB_RESPONSE_FAIL` and file contents get errors. 3.33.1 added sending an empty format list (#13987). Changing the mask at runtime is not documented, and no lock guards it | **yes, through Leyline's own code:** `Cliprdr::initiate_copy(&[])` sends an empty format list, and the embedder's `CliprdrBackend` answers requests with `FormatDataResponse::new_error()` and `FileContentsResponse::new_error()` |
| Drives off without reconnecting | **yes:** `RdpdrUnregisterDevice` sends `DEVICELIST_REMOVE`, and `RdpdrRegisterDevice` and `RdpdrHotplugDevice` add them (`include/freerdp/client/rdpdr.h`, since 3.16.0). A request for the removed device ends the whole session: `rdpdr_process_irp` fails with error 55 and the channel error stops the connection (3.34.0 on macOS, [prototype 6](../prototypes/06-rdp/second-slice.md#the-redirection-switch), test R9, 2026-12-04) | **yes:** `Rdpdr::remove_drive` cancels pending requests and sends `ClientDeviceListRemove`; `add_dynamic_drive` adds one (`crates/ironrdp-rdpdr/src/lib.rs`) |
| Closing a channel | static channels are joined during the connection sequence (MS-RDPBCGR, page updated 2026-11-24). Neither library closes one during a session, and no mechanism for it was found | the same |

**What this means for ADR 0012.** In both libraries the clipboard and drive
channels stay open, and "off" means that the helper stops offering data,
refuses every request and removes the devices. That is enough only if the
helper enforces it in its own code, not just through a library setting.
Channels that Leyline does not need for a session that Claude may control,
such as printers, smart cards, serial ports, USB and audio input, are simplest
never to open. Prototype 6 tests the switch on a live session. If it fails,
ADR 0012's rule applies: the user opens a new connection without redirection.

## Login, gateway, reconnection and display

| | FreeRDP 3.34.1 | IronRDP (released crates) |
|---|---|---|
| NLA/CredSSP | yes, WinPR SSPI (NTLM, Kerberos, user-to-user); `/auth-pkg-list` chooses packages | yes, through `sspi` 0.23 (NTLM, Kerberos, smart card) |
| Kerberos | MIT krb5 (Heimdal experimental); `WITH_KRB5` is **off by default on macOS**; NTLM fallback can be turned off | through `sspi`, which has its own Kerberos client and supports a KDC proxy |
| RD Gateway | RPC over HTTP, HTTP, WebSocket, and Azure Resource Manager (`libfreerdp/core/gateway/`) | `ironrdp-mstsgu` 0.1.0, an "MVP": WebSocket with legacy HTTP fallback, optional RPC over HTTP; **no gateway reconnection**, no UDP side channel |
| Entra ID (AAD) | yes, with helper programs for the web sign-in | experimental (`entra-auth` feature) |
| RDSTLS | yes (`libfreerdp/core/rdstls.c`) | not found in the connector; redirection with an RDSTLS password is rejected |
| Auto-reconnect | `/auto-reconnect` (off by default), with an ARC cookie and a limit on retries; it stops when credentials are rejected (`client/common/client.c`) | the ARC cookie is returned to the embedder, who reconnects with it (`ClientConnector::with_auto_reconnect_cookie`) |
| Server redirection | yes | yes, the embedder reconnects |
| Dynamic resolution | display control channel, on by default | `ironrdp-displaycontrol` 0.10.0 |
| Scaling | `/scale`, `/scale-desktop`, `/scale-device`, client-side `/smart-sizing` | `desktop_scale_factor`, `device_scale_factor` |
| Several monitors | yes | the layout exists; end-to-end use is *not established* |

ADR 0004 allows one login attempt. **Leyline's helper must therefore control
reconnection itself**: an ARC cookie is not a password, but a library loop
that retries with the password must be off. Prototype 6 counts the attempts on
the server.

## Embedding

Both are used **as libraries inside a helper process** ([ADR 0001](adr/0001-rust-core-native-ui.md)).
The helper connects, decodes into its own buffer and receives input, and the shell
draws the buffer and sends input. Neither project offers a native widget for
AppKit, GTK 4 or Qt 6 that Leyline could use in another process.

| Project | Version | Library | How it embeds |
|---|---|---|---|
| Remmina | 1.4.44, 2026-11-12 | FreeRDP 2 by default; FreeRDP 3 (3.31.1) in its Flatpak and Snap | GTK 3, in-process plugin on its own thread; FreeRDP's GDI buffer wrapped as a cairo surface in a `GtkDrawingArea` |
| GNOME Connections with gtk-frdp | 51.0, 2026-09-14; gtk-frdp `main` 2026-11-05 | FreeRDP 3, falls back to 2 | GTK 3 (a GTK 4 branch is stale since 2024-01-12), in-process; cairo surface in a `GtkDrawingArea`; the clipboard cannot be turned off |
| KRDC | 26.08.3, 2026-11-02; beta 26.11.90 | FreeRDP 3 only | Qt 6, in-process thread; FreeRDP decodes straight into a `QImage` drawn with `QPainter` |
| Devolutions Gateway web client | 2026.3.3, 2026-10-15 | IronRDP compiled to WASM | a web component |
| Remote Desktop Manager (macOS, Linux) | | *not established* from official documentation | |

IronRDP's README names Devolutions Gateway, Cloudflare Access and Teleport as
users, all through the web. FreeRDP's own macOS client (`client/Mac`) is off
by default in 3.34.1 and has a text-only clipboard. Its SDL3 client is the
main one and carries the macOS file clipboard and VideoToolbox work.
IronRDP's own viewer draws in software (winit and softbuffer). Its FFI
officially targets only .NET.

**Handing frames to the shell.** None of these projects use a separate process,
so this is Leyline's own design, the same for both libraries:

- **macOS:** the helper writes into an `IOSurface` and passes it with `IOSurfaceCreateXPCObject` or a Mach port, and the shell wraps it as an `MTLTexture` (`makeTexture(descriptor:iosurface:plane:)`) or a layer's contents. Apple documents each call, but the combination is to be shown by prototype 6.
- **GNOME:** a shared memory buffer (for example memfd) mapped in the shell and given to `GdkMemoryTextureBuilder`, which accepts an update region (GTK 4.16). `GdkDmabufTextureBuilder` (4.14) can follow if a decoder produces DMA buffers.
- **KDE:** a `QImage` built over the mapped buffer, as KRDC does over its own buffer. `QRhi` has no compatibility guarantee.

**Language.** A FreeRDP helper is C, or Rust over a C binding. IronRDP would
have fitted a Rust helper directly. **Decided on 2026-12-02:** the helper is
written in Rust, with Leyline's own binding to the part of FreeRDP's C API
that it uses. The helper talks to the core over IPC, so the core's API does
not depend on FreeRDP.

## Licences, maintenance and security

| | FreeRDP 3.34.1 | IronRDP |
|---|---|---|
| Licence | Apache-2.0; WinPR is in the tree | MIT OR Apache-2.0 for every crate |
| Required dependencies | OpenSSL (Apache-2.0 from 3.0) | `sspi` and `picky` (MIT OR Apache-2.0; `picky` is pinned to a release candidate), rustls with aws-lc-rs or ring, or native-tls |
| Optional dependencies | FFmpeg (LGPL-2.1+, or GPL with GPL parts), OpenH264, fuse3 (libfuse is LGPL-2.1), krb5, SDL3, libusb, a JSON library, audio codecs, and others | `openh264` crate (BSD-2-Clause, plus Cisco's binary terms), tokio |
| GPL-3.0-or-later | compatible ([ADR 0014](adr/0014-licence.md)); FFmpeg must not be a build with non-free parts | compatible; no full `cargo-deny` run was made |
| Releases in the last year | 27 releases of 3.x (3.19.0 on 2025-12-05 to 3.34.1), about one minor version every 3 to 4 weeks | session crate: 6 minor releases from 2025-12-18 to 2026-10-27; about 1,040 commits in 12 months |
| Maintainers | one maintainer published every release since at least 3.17.2; a few long-time contributors | Devolutions staff, with outside contributors; Teleport is a named author |
| Advisories | **286 GitHub advisories published since 2023-12-01**: 2 critical, 64 high, 186 medium, 34 low; only 95 have a CVE id. Most are from 2026 (64 in September, 63 in October), and the 3.34.0 notes say many AI-generated reports are still being sorted. Client-side codec, GFX, clipboard and gateway bugs are common. Both critical ones: a clipboard heap overflow in the Windows client (GHSA-cj9v-h4hq-29jr) and RDSTLS in the server (GHSA-x7v6-xfx3-52j6) | **none** for `ironrdp*`, `sspi` or `picky` in GitHub advisories or RustSec. A related one: RUSTSEC-2025-0008 (CVE-2025-27091) in OpenH264, fixed in the versions IronRDP now uses |
| Fuzzing | OSS-Fuzz project `freerdp` (4 builds a day, several engines, ASan and UBSan), about 25 in-tree harnesses, CodeQL and Coverity | 32 cargo-fuzz targets (including AVC420 and AVC444 decoding), run weekly in CI; no OSS-Fuzz project |
| Memory safety | C | Rust; `unsafe` is allowed but must be documented, and the native platform crates need it |

Advisory counts come from the GitHub advisories API for each repository. A
low count is not proof of fewer bugs: FreeRDP is older, more widely used and
more fuzzed. **The parser runs in an isolated helper in either case** ([threat model](threat-model.md)),
and FreeRDP's pace means Leyline must update it quickly.

## Other libraries

- **rdesktop:** its README says it "is no longer maintained", last release 1.9.0 of 2019-10-11. Not a candidate.
- **gtk-frdp:** a GTK 3 widget over FreeRDP, without releases (its `meson.build` says 0.2.0). Not a separate stack, and in-process.
- **Microsoft's Windows App:** not checked. Not an open library.
- **Servers for the lab:** gnome-remote-desktop 51.1 (FreeRDP-based, AVC444 and clipboard files over FUSE) and FreeRDP's shadow server can serve Linux tests next to Windows on KVM ([testing](testing.md)).

Nothing else seemed worth adding to prototype 6.

## Not established

- How FreeRDP behaves on a poor link: no published measurements.
- Whether changing FreeRDP's clipboard mask during a session is safe across threads, and what happens to drive requests in flight after removal.
- Whether FreeRDP's "Gfx runtime scale" (3.34.0) changes anything else at runtime.
- Which RDP stack Remote Desktop Manager uses on macOS and Linux. A forum post by a Devolutions developer, not official documentation, calls FreeRDP the most complete stack and IronRDP a long-term goal on all platforms.
- Whether the Flatpak runtime's codec extensions and the system FFmpeg on Fedora provide H.264 decoding, and under which licence (prototypes 6 and 7).
- NVD severities for FreeRDP's CVEs. The counts above are from GitHub's own ratings.
- A written ABI policy for FreeRDP 3.x.

## Decision (2026-12-02)

The maintainer decided, on the facts above. ADR 0008 records it and stays
proposed, and prototype 6 still has to pass.

1. **FreeRDP 3 only**, in a helper process for all three shells. It meets requirements 1 to 3 today: file transfer both ways on macOS and Linux, VideoToolbox on macOS, every GFX codec, a full set of quality options, a complete RD Gateway and auto-reconnect. **An external program is the fallback, for a person only**: Claude neither sees nor controls it.
2. **IronRDP is not pursued.** Its safety record and Rust core fit Leyline, but at the time of the comparison it had no Linux clipboard files, an unreleased macOS clipboard, software-only H.264 on macOS and Linux, a gateway without reconnection, and APIs that break often.
3. **The helper is written in Rust**, with Leyline's own binding to the part of FreeRDP's C API that it uses.
4. **H.264 comes from the same place as the package:** the Flatpak runtime's codec extensions in a Flatpak, the system FFmpeg in an RPM, and VideoToolbox on macOS. Prototypes 6 and 7 check availability and licences.
5. **Requirement 4 depends on prototype 6:** the helper stops the clipboard and removes drives in its own code, without reconnecting, before Claude's control starts.

What follows from the facts, not decided separately: Leyline follows FreeRDP's
releases closely, keeps the helper isolated, and turns off the channels and
codecs that it does not use.
