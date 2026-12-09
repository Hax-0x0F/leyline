# FreeRDP for the RDP helper

[scripts/build-freerdp.sh](../scripts/build-freerdp.sh) builds the FreeRDP 3 client libraries that
the RDP helper links, and OpenSSL, from the pinned official source tarballs. The result is one
relocatable prefix with no file from Homebrew. Leyline ships this FreeRDP inside the app (decided on
2026-12-08), so users need no Homebrew and the helper's sandbox no longer reads `/opt/homebrew`. The
helper is not in the app yet: see [the release step](#what-the-release-step-needs).

```sh
platform/macos/scripts/build-freerdp.sh   # prints the prefix on its last line
```

It needs Xcode's command line tools (clang, `make`, `perl`, `install_name_tool`, `codesign`), CMake
3.23 or later, Ninja and `curl`. Those are build tools only; any source will do. Downloads and build
trees go to `$LEYLINE_FREERDP_WORK`, by default `$TMPDIR/leyline-macos-freerdp-<digest>`, outside
the checkout. A prefix whose stamp matches the pins and options is reused.

## Pins

| Library | Version | Source | SHA-256 |
|---|---|---|---|
| FreeRDP | 3.34.1 | `https://pub.freerdp.com/releases/freerdp-3.34.1.tar.gz` | `2f20a493…3211c59` |
| OpenSSL | 3.5.10 | GitHub release `openssl-3.5.10`, `openssl-3.5.10.tar.gz` | `809c7302…c456ca03` |

The full hashes are in the script. FreeRDP's hash is the published `.sha256` file; the GitHub
release file of the same tag has the same hash. OpenSSL's hash is the release's `.sha256` file.
OpenSSL 3.5 is the long-term release, supported until 2030-04-08
(<https://openssl-library.org/policies/releasestrat/>). All checked on 2026-12-08. The script stops
before unpacking when a hash differs, deletes the file and builds nothing.

FreeRDP needs nothing else here. zlib, VideoToolbox, CoreMedia, CoreVideo, IOKit and Foundation come
from macOS. Downloads happen only in this script; the libraries never download anything.

## Options

Target: arm64, macOS 26.0, the app's `LSMinimumSystemVersion` in [run.sh](../run.sh). The app is
arm64 only today. A universal build later needs a second build for `darwin64-x86_64-cc` and x86_64,
then `lipo` per library.

OpenSSL, `./Configure darwin64-arm64-cc` with:

| Option | Why |
|---|---|
| `shared` | dylibs that the app signs, one copy for libfreerdp and libwinpr |
| `no-module` | builds the legacy provider into libcrypto instead of `ossl-modules/legacy.dylib`. WinPR loads "legacy" for MD4 and RC4, which NTLM needs ([finding](#ntlm-needs-openssls-legacy-provider)). A module would be found through an absolute path that the sandbox cannot read |
| `no-autoload-config` | OpenSSL never reads an `openssl.cnf` by itself |
| `--prefix` and `--openssldir` `/var/empty/leyline-openssl` | the compiled-in folders point to an empty folder that only root can write; installed with `DESTDIR` |
| `no-apps no-docs no-tests` | only the libraries and headers ship |

FreeRDP, CMake with Ninja, `Release`, install names `@rpath`, rpath `@loader_path`, installed with
`DESTDIR` from the prefix `/var/empty/leyline-freerdp`
([finding](#winpr-compiles-in-its-install-folders)):

| Option | Why |
|---|---|
| `WITH_CLIENT_COMMON=ON`, `WITH_CLIENT=OFF`, `WITH_CLIENT_SDL=OFF`, `WITH_X11=OFF` | `libfreerdp-client3` only: the helper calls `freerdp_client_add_dynamic_channel` and the static add-in table. No SDL, X11 or Mac client |
| `WITH_SERVER=OFF`, `WITH_SAMPLE=OFF`, `WITH_WINPR_TOOLS=OFF` | no server library, sample or `winpr-hash` in the shipped prefix |
| `WITH_CHANNELS=ON` and `CHANNEL_<name>_CLIENT=ON` for cliprdr, rdpdr, drive, drdynvc, rdpgfx, disp, rdpsnd | what [channels.rs](../../../core/crates/leyline-rdp-helper/src/channels.rs) loads. Drive is the device that `add_drive` puts into rdpdr. rdpsnd is loaded with its `fake` backend, which plays nothing, only with the drive: Windows Server 2025 starts drive redirection only for a client that joined rdpsnd ([finding](../../../docs/findings/rdp.md#windows-starts-drive-redirection-only-with-rdpsnd)) |
| `CHANNEL_RAIL` on | not loaded; 3.34.1 does not compile without it ([finding](#freerdp-3341-needs-the-rail-channel-to-compile)) |
| `CHANNEL_<name>=OFF` for the other 23 channels | ainput, audin, echo, encomsp, geometry, gfxredir, location, parallel, printer, rdp2tcp, rdpear, rdpecam, rdpei, rdpemsc, rdpewa, remdesk, serial, smartcard, sshagent, telemetry, tsmf, urbdrc, video: not built at all |
| `WITH_APPLE_VIDEOTOOLBOX=ON` | H.264 (AVC420, AVC444) through `libfreerdp/codec/h264_videotoolbox.m`. `WITH_GFX_H264` follows from it. GFX, progressive and RemoteFX are always built |
| `WITH_FFMPEG=OFF`, `WITH_SWSCALE=OFF`, `WITH_OPENH264=OFF` | no codec needs FFmpeg; the helper draws at the server's size |
| `WITH_CAIRO`, `WITH_JPEG`, `WITH_OPUS`, `WITH_FDK_AAC`, and `WITH_MACAUDIO`, `WITH_ALSA`, `WITH_PULSE`, `WITH_OSS`, `WITH_SNDIO`, `WITH_SDL_AUDIO` off | no scaling library and no audio: rdpsnd gets only its `fake` backend, which FreeRDP always builds (`channels/rdpsnd/client/CMakeLists.txt`, line 70, 3.34.1) |
| `WITH_KRB5`, `WITH_PCSC`, `WITH_SMARTCARD_PCSC`, `WITH_PKCS11`, `WITH_SMARTCARD_EMULATE` off | no Kerberos yet; no smart cards. With `WITH_SMARTCARD_PCSC` on, WinPR loads `PCSC.framework` at run time |
| `WITH_FUSE`, `WITH_CLIPRDR_FILE_APPLE`, `WITH_CUPS` off | the helper's own clipboard passes files as descriptors; no printers |
| `WITH_URIPARSER=OFF`, `WITH_JSON_DISABLED=ON`, `WITH_AAD=OFF` | no Azure AD sign-in, so no JSON or URI library |
| `WITH_ABSOLUTE_PLUGIN_LOAD_PATHS=OFF` | no plugin folder is compiled in; every channel is in the static table |
| `WITH_VERBOSE_WINPR_ASSERT=OFF` | when on, as in Homebrew's build, the library logs a warning at every connection |
| `WITH_MANPAGES`, `WITH_DOCUMENTATION`, `BUILD_TESTING`, `WITH_CCACHE`, `WITH_CLANG_FORMAT` off | build only |

## The prefix

```text
include/      FreeRDP (include/freerdp3), WinPR (include/winpr3), OpenSSL
lib/          libfreerdp-client3, libfreerdp3, libwinpr3 (3.34.1), libssl, libcrypto (3)
lib/pkgconfig freerdp-client3, freerdp3, winpr3, libssl, libcrypto, openssl
licenses/     FreeRDP-LICENSE, OpenSSL-LICENSE.txt
```

Every `.pc` file names its paths relative to itself (`${pcfiledir}`), so the prefix can move. Each
dylib's id is `@rpath/<name>`, and each links only `@rpath/...`, `/usr/lib` and `/System/Library`.
Before it prints the prefix, the script checks with `otool` and `strings` that no library names the
build folder, `/opt/homebrew` or `/usr/local`, and that each has `minos 26.0`.

## Contract for the kit

A consumer gets `FREERDP_PREFIX=<prefix>` and then:

- Finds the libraries with `PKG_CONFIG_LIBDIR="$FREERDP_PREFIX/lib/pkgconfig"`. Use `LIBDIR`, not `PATH`, so Homebrew's `.pc` files stay invisible.
- Adds an rpath, which the `.pc` files do not carry: `-Wl,-rpath,$FREERDP_PREFIX/lib` for a build that runs from the prefix (Rust: `RUSTFLAGS="-C link-arg=-Wl,-rpath,..."`), or `@executable_path/../Frameworks` in the app.
- Gives the helper's Seatbelt profile read access to the real path of `$FREERDP_PREFIX/lib` (`pwd -P`: `$TMPDIR` is a symlink) instead of `/opt/homebrew`.

The kit's synthetic server and `winpr-hash` need `libfreerdp-server3`, which the shipped prefix
leaves out. They keep using Homebrew's FreeRDP with Homebrew's pkg-config search path. The server is
a separate process, so the two builds never meet in one process.

Proof, on 2026-12-08: a copy of `prototypes/06-rdp` outside the repository, with only these three
changes, built the helper against the prefix. `otool -L` showed only `@rpath` FreeRDP libraries and
system ones. The kit's full run gave 63 PASS, 5 INFO and 2 FAIL. R9 fails as in the committed
results. S7 fails the same way with the unchanged kit on Homebrew: the control run without the
sandbox could not look up the pasteboard from this terminal session either. NLA with NTLM (L3 to
L7), clipboard and files (K1 to K11), the switch (R1 to R8), and every codec (G) passed. The H.264
rows logged no decode failures, and the Homebrew rule was gone from the profile.

The same helper, copied into `Probe.app/Contents/MacOS` with the libraries in `Contents/Frameworks`
and the rpath changed to `@executable_path/../Frameworks`, ran with the prefix moved away.
`DYLD_PRINT_LIBRARIES` showed every FreeRDP and OpenSSL library loaded from `Contents/Frameworks`.

## Time and size

A clean build, downloads included, took 54 s on an Apple M2 Pro with 10 cores (2026-12-08). The
tarballs are 65 MB and the work folder 397 MB.

The five shipped libraries take 9,599,344 bytes (9.2 MiB): libcrypto 4,999,824, libfreerdp3 2,113,032,
libwinpr3 1,063,752, libssl 979,456 and libfreerdp-client3 443,280. The headers take 5.1 MB and do not ship.

CI, proposed and not applied: not on every run, because the build takes about a minute but downloads 65
MB, and nothing in `check.sh` needs it while the helper is not in the app. Once the release includes
the helper, build it in the release job and in a weekly or manual job. That job checks the pins, the
`otool` checks and a helper build. Cache the prefix by the script's stamp.

## Licences

| Library | Licence | Notice files the app must carry |
|---|---|---|
| FreeRDP 3.34.1 (with WinPR) | Apache-2.0 | `LICENSE` (no `NOTICE` file in the tarball) |
| OpenSSL 3.5.10 | Apache-2.0 | `LICENSE.txt` (no `NOTICE` file in the tarball) |

Both are compatible with GPL-3.0-or-later ([ADR 0014](../../../docs/adr/0014-licence.md)). The
script copies both files into `licenses/`. Of the 376 FreeRDP sources compiled with these options,
369 carry the Apache-2.0 header and six are FreeRDP's own files without one. The last holds
third-party data: `winpr/libwinpr/timezone/WindowsZones.c`, a table generated from Unicode CLDR's
`windowsZones.xml` ([open question](#open-questions)). Nothing from `third-party/` is compiled. A search of the compiled sources for MIT, BSD, ISC and
public-domain notices found only `winpr/libwinpr/utils/collections/HashTable.c`, which says it is
based on public-domain code and needs no notice.

## What the release step needs

- Run this script, then copy each library into `Leyline.app/Contents/Frameworks` under the name of its id (`libfreerdp3.3.dylib`, `libfreerdp-client3.3.dylib`, `libwinpr3.3.dylib`, `libssl.3.dylib`, `libcrypto.3.dylib`), following the symlinks.
- Give the helper the rpath `@executable_path/../Frameworks`, or the path that matches its place in the bundle.
- Sign each dylib with the app's identity and Hardened Runtime (`codesign --force --options runtime --timestamp`) before the app itself. The build leaves an ad-hoc signature, and Hardened Runtime loads only libraries that the same team signed.
- In the helper's Seatbelt profile, replace the `/opt/homebrew` read rule with one for `Contents/Frameworks`.
- Copy `licenses/` into the app's notices, next to [DEPENDENCIES.md](../DEPENDENCIES.md)'s list.

## Findings

### FreeRDP 3.34.1 needs the rail channel to compile

With `CHANNEL_RAIL=OFF`, `client/common/client.c` fails: it uses `rdpClientContext.railIpc`, which
`include/freerdp/client.h` declares only with `CHANNEL_RAIL_CLIENT`. The script keeps the rail
client in the static table; the helper never loads it. `freerdp_client_common_new` also calls
`rail_ipc_new`, which only allocates a buffer and a lock. The helper creates its context with
`freerdp_new`, so that code does not run; a move to `freerdp_client_context_new` would run it.

- Evidence: the build log of 2026-12-08; `client.c` lines 203 to 227 and `client.h` line 166 at 3.34.1.
- Confidence: confirmed (2026-12-08)

### WinPR compiles in its install folders

`libwinpr3` holds `CMAKE_INSTALL_PREFIX`'s `etc` and `share/WinPR` as strings.
`GetPath_SYSTEM_CONFIG_HOME` in `winpr/libwinpr/path/shell.c` returns the `etc` one, and FreeRDP
looks for a system-wide configuration there. OpenSSL likewise compiles in `OPENSSLDIR`, `ENGINESDIR`
and `MODULESDIR`. Built in a temporary folder, each names that folder. The script installs both from
a fixed prefix under `/var/empty` with `DESTDIR`.

- Evidence: `strings` on the libraries of the first builds; `OpenSSL_version(OPENSSL_DIR)` and `OPENSSL_MODULES_DIR` from a test program print `/var/empty/leyline-openssl`.
- Confidence: confirmed (2026-12-08)

### NTLM needs OpenSSL's legacy provider

`winpr_InitializeSSL` (`winpr/libwinpr/utils/ssl.c`) always loads the "legacy" provider for MD4 and
RC4. With `no-module`, OpenSSL builds it into libcrypto (`providers/build.info`). A test program
fetched MD4 and RC4 from it, and NLA passed in the kit.

- Evidence: `ssl.c` at 3.34.1, `providers/build.info` at 3.5.10; kit tests L3 to L7.
- Confidence: confirmed (2026-12-08)

### H.264 needs no FFmpeg on macOS

FreeRDP 3.34.1 decodes H.264 with VideoToolbox directly (`h264_videotoolbox.m`,
`WITH_APPLE_VIDEOTOOLBOX`, on by default for macOS 10.10 and later). `WITH_GFX_H264` is not an
option: `CMakeLists.txt` turns it on when any H.264 backend is on.

- Evidence: `cmake/ConfigOptionsVideoToolbox.cmake` and `CMakeLists.txt` line 477 at 3.34.1; kit tests G-avc420, G-avc444 and C4 with `WITH_FFMPEG=OFF`.
- Confidence: confirmed (2026-12-08)

### macOS loads its own libcrypto into the helper too

With `DYLD_PRINT_LIBRARIES`, the helper also loaded `/usr/lib/libcrypto.46.dylib` and
`/usr/lib/libssl.48.dylib` through Apple's frameworks. Two-level namespaces keep their symbols apart
from OpenSSL 3.5. Which framework pulls them in was not checked.

- Evidence: `rdp-helper --version` from the bundle layout, 2026-12-08.
- Confidence: observed once (2026-12-08)

## Open questions

- `WindowsZones.c` is generated from Unicode CLDR data. Should the app carry the Unicode License v3 notice for it? Its text is not in the FreeRDP tarball.
- Universal (arm64 and x86_64) libraries, if the app becomes universal.
- Whether the release builds this prefix itself or uses one stored as a release artifact.
