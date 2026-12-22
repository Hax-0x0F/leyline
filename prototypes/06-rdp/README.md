# Prototype 6 on macOS: an RDP helper over FreeRDP 3

The first three macOS slices of [prototype 6](../../docs/prototypes/6-to-11.md#6-rdp-and-helper-isolation):
a Rust helper with Leyline's own binding to FreeRDP 3, a small Swift app
(`RdpProbe`) that shows the helper's picture, and a synthetic RDP server for
the tests. It follows the [decision of 2026-12-02](../../docs/rdp-clients.md#decision-2026-12-02).
It is **a throwaway test kit**: not the macOS shell and not core code. The helper moved to [core/crates/leyline-rdp-helper](../../core/crates/leyline-rdp-helper/Cargo.toml) and the app's session code to [LeylineRDP](../../platform/macos/docs/rdp.md#the-swift-client) (issue #9), so this kit is a record of commit `f133d2f`, where `run.sh` last built it.

```sh
./run.sh            # automated tests against a synthetic local server
./run.sh --update   # the same, and replaces results.md
./run.sh build      # builds the server, the helper and the app only
./run.sh live --host <host> --user <user>                        # first use
./run.sh live --host <host> --user <user> --fingerprint <sha256> # one session
./run.sh live ... --fingerprint <sha256> --check clipboard # second-slice.md
./run.sh live-all ... --fingerprint <sha256> --ssh <target> # every live check
```

Needs macOS 26 or later, Xcode's Swift, Rust 1.100, `python3` and FreeRDP
3.34 from Homebrew (`brew install freerdp`, it brings `winpr-hash` and the
server library). With `FREERDP_PREFIX=<folder>`, the helper uses a FreeRDP
built into that folder (`include`, `lib`, `lib/pkgconfig`), such as
`platform/macos/freerdp`'s, and its sandbox reads that folder instead of
`/opt/homebrew`. The synthetic server keeps Homebrew's
([third-slice.md](third-slice.md#freerdp_prefix)). The build goes to `$TMPDIR/leyline-p6-build`. The tests
take about five minutes, open a few windows and write about 10 MB of
synthetic files into the run's temporary folder. `P6_ONLY=clipboard,ARC`
runs only the steps whose names start with those words. [results.md](results.md) holds
the last run. Facts about FreeRDP on macOS are in
[findings](../../docs/findings/rdp.md).

## How it fits together

```text
RdpProbe (app)                         rdp-helper (Seatbelt)
  resolves and connects to the server
  starts the helper with posix_spawn ->  fd 0  commands (quit, click, text)
                                         fd 1  events, one JSON line each
                                         fd 2  FreeRDP's log (all of it)
                                         fd 3  the password, until EOF
                                         fd 4  the connected TCP socket
                                         fd 5  a UNIX socket for descriptors
                                         fd 6  the shared folder's extension
                                         fd 7  RD Gateway's own password
  registered Mach port            <-     two IOSurfaces, once per size
  layer.contents = surface N      <-     "frame" event naming N
```

- The helper has no network. Seatbelt can only name `localhost` or `*` as a remote host, so it cannot limit a process to one server. The app connects instead, and the helper's profile denies all network access. FreeRDP gets the socket through its `TCPConnect` transport callback. With RD Gateway, every socket goes to the gateway, and the app opens each one ([fourth-slice.md](fourth-slice.md#rd-gateway)).
- The helper makes one connection and one login attempt. Its `TCPConnect` hands over the socket once and refuses every later call. `AuthenticateEx` and `RetryDialog` always refuse. FreeRDP's auto-reconnect is off. In test L6, FreeRDP's own `freerdp_connect` asked for a second connection after a transport error, and this refusal stopped it.
- Reconnection (`--reconnect`) follows the rule of 2026-12-08: up to 5 attempts, each with a new socket from the app, and the password that the app holds only after the identity matched again. See [third-slice.md](third-slice.md#reconnection).
- The server's identity: with `ExternalCertificateManagement`, FreeRDP passes every certificate to `VerifyX509Certificate`, also one that a CA would accept. The helper accepts only the expected SHA-256 of the certificate or of its public key (SubjectPublicKeyInfo), for this session. First use prints both and ends.
- The password comes through fd 3 and is read only after the identity matched, so first use and a wrong server never read it. It never goes through arguments or the environment. Zeroing is best effort: see the comment in `helper/src/secret.rs`.
- Only NLA is on. TLS-only and RDP security are off, so there is no fallback in which the password would follow the connection.
- Channels: the helper's own `LoadChannels` loads only what the session names: `cliprdr`, `rdpdr` with one shared folder, and `drdynvc` with `rdpgfx` and `disp`. FreeRDP's `freerdp_client_load_addins` is not used: it always adds `ainput` and, with `rdpdr`, `rdpsnd`. The helper adds `rdpsnd` with its `fake` backend, which plays nothing, only with the drive: Windows starts drive redirection only then ([third-slice.md](third-slice.md#the-drive-needs-rdpsnd-decision-of-2026-12-09)). Channel callbacks run in the helper's loop (`SynchronousStaticChannels`, `SynchronousDynamicChannels`), so no channel thread writes the picture while the helper copies it.
- Clipboard: the app owns the Mac's pasteboard (the sandbox denies it to the helper) and exchanges each format in its RDP form, in Base64 on the command and event lines. Files never pass as paths: for each file the helper asks the app, which opens it and sends the descriptor over fd 5 (`SCM_RIGHTS`), read-only to upload and write-only to a `.part` file to download. The app renames a finished file and removes `.part` files when a copy ends in any other way. An offer that comes before the server's Monitor Ready waits for it: the helper announces the last offer on Monitor Ready, also after a reconnection.
- FreeRDP's GDI decodes at 32 bpp into the helper's buffer. The helper copies whole frames into two IOSurfaces in turn, at most 120 a second, and after the server's frame-end marker when the server sends markers.
- The helper applies [helper.sb](../../core/crates/leyline-rdp-helper/helper.sb) to itself with `sandbox_init` before it reads the password or a byte from the server. See [below](#seatbelt).
- The binding: `helper/src/ffi.rs` declares, by hand, only the functions that the helper calls. `build.rs` compiles a small C program against the installed headers that prints the struct offsets and constants it needs. It needs no bindgen, libclang or crates.

### Seatbelt

`sandbox-exec` and `sandbox_init` are both marked deprecated. The man page
says that `sandbox-exec` is DEPRECATED, and `<sandbox.h>` marks
`sandbox_init` "No longer supported" since macOS 10.8. Both still work on
macOS 27.2. The helper calls `sandbox_init` itself. That is the better path
here, because the profile can name the helper's own folder, and no other program
chooses it. The App Sandbox, the supported mechanism, is per bundle and has
no rule for one host. A packaged Leyline needs a decision on this, see
[what is left](#what-is-left).

The profile denies everything, then allows reading the system, FreeRDP's
folder (`/opt/homebrew`, or `FREERDP_PREFIX`) and the metadata of the
helper's own folder. It allows writing only in the
helper's temporary folder, opening `IOSurfaceRootUserClient`, `sysctl-read`
and signals to itself. Each other rule of the first draft was removed after
a full session worked without it. Without `sysctl-read`, FreeRDP fails before
it connects. Without the metadata of its own folder, IOSurface crashes the
helper (SIGSEGV in `CFBundleCopyBundleURL`).

## What runs

`run.sh` builds everything, runs the helper's unit tests, and makes a
temporary folder with a self-signed certificate for `rdp.example.com`, a SAM
file for the user `alice` and a random synthetic password with Polish
letters. Then `RdpProbe --test` runs each test with its own server:

| Group | What is checked |
|---|---|
| Identity (L1, L2) | first use, a wrong fingerprint; whether the password was read |
| Login (L3 to L8) | NLA with a pinned certificate and a pinned key; a wrong password; a server that closes after NLA or during a session; the helper's arguments and environment |
| Picture (P1 to P4) | the surfaces and their pixels, time to the first frame, frames per second when idle and moving |
| Input (I1) | a click and Unicode text from the app reach the server |
| Crash (C1, C2) | SIGABRT and SIGKILL of the helper during a session |
| Sandbox (S0 to S17) | each probe runs once in the sandbox and once without it, as a control |
| Clipboard and files (K1 to K11) | text with Polish, Greek, Japanese and an emoji, HTML and a DIB image, both ways, byte for byte; one file, folders three deep, 1,000 small files and non-ASCII names, both ways; a cancel on each side; a dropped connection during a copy |
| Redirection switch (R1 to R14) | see [second-slice.md](second-slice.md#the-redirection-switch) |
| Picture (G, D) | no GFX, AVC420, AVC444, progressive and RemoteFX: frames per second, input to picture, the helper's CPU and memory, a pixel; FreeRDP's hardware option off; a window resize with AVC420 and progressive |
| Input (I2, I3) | scan codes with Shift, AltGr and Ctrl and the Polish layout; the person's input against an agent's |
| Frames (F1) | frames read while the window is visible, covered, hidden and minimised |
| Reconnect (A1 to A6) | a dropped link twice, the server unreachable for three attempts, five failures, a refused login, a changed identity and an app without the password; logins counted at the server |
| End (E1) | the app ends the session: the helper exits, nothing is left in its folder, the password is dropped |
| Gateway (W1 to W12) | RD Gateway through a synthetic gateway: see [fourth-slice.md](fourth-slice.md#the-synthetic-gateway) |
| Crash (C3, C4) | abort during a file copy and during H.264 decoding |

The server (`server/synth-server.c`) uses `libfreerdp-server3`. It listens
on 127.0.0.1 only, on a port that the system chooses, requires NLA against
the SAM file, and draws a gradient with a grid and a white square in
uncompressed surface bits. It logs each connection and logon as a JSON line,
so the tests count attempts at the server. FreeRDP's shadow server was not
used: on macOS its only subsystem captures the real screen.

Each result means:

- **PASS / FAIL:** the rule held or did not, on macOS 27.2 with FreeRDP 3.34.0.
- **INFO:** a measurement, not a pass.

For the second slice the server also serves `cliprdr`, `rdpdr` (as the
side that reads the shared folder), `disp` and `rdpgfx` from
`libfreerdp-server3`, encodes with FreeRDP's own encoders (VideoToolbox
for H.264), sends an ARC cookie, flips a marker in the bottom-right
corner on each key press, and takes commands on its standard input
(`server/channels.c`).

What the local run cannot show: account lockout, expiry and the other NTLM
errors (FreeRDP's server only refuses), so the mapping to the helper's
outcomes is a unit test. A real Windows server, codecs other than
uncompressed bits, and the network between two machines.

## The later slices

The redirection switch and its live checks: [second-slice.md](second-slice.md).
Reconnection, ending a session, the removed drive, `FREERDP_PREFIX` and the
unattended live run: [third-slice.md](third-slice.md). RD Gateway (W) and
its lab ([lab/](lab/README.md)): [fourth-slice.md](fourth-slice.md).

## The live run

Run it **in a normal terminal, not in herdr**, only against a lab server
that you may use. It is the only part that reaches another host.

1. `./run.sh live --host <host> --user <user>` prints the server's
   certificate and public key SHA-256 and ends. No password is asked for.
   Compare one of them with the server itself.
2. `./run.sh live --host <host> --user <user> --fingerprint <sha256>` asks
   for the password without echo (or reads one line from standard input),
   connects, and shows the desktop in a window. `DOMAIN\user` and
   `user@domain` both work, and `--port` defaults to 3389.

It prints each step: the sandbox, the certificate and whether it matched,
when the password was read, the picture's size, the time to the first frame,
frames per second every 5 s, and the outcome when the session ends. Count
the logon attempts on the server (Security log events 4624 and 4625): there
must be one. Copy the output into the live run section of
[results.md](results.md).

## Decisions made in the first slice

- The app connects and passes the socket, and the helper has no network.
- Hand-written `extern "C"` declarations, with offsets read from the headers by `build.rs`, instead of bindgen.
- The Mach send right reaches the helper through the task's registered ports (`mach_ports_register`), not an XPC service. Registered ports are inherited by every child, so the app registers, spawns and unregisters under one lock.
- The identity may be the certificate's or the public key's SHA-256. One value matches either.
- The helper exits with 10 (first use), 11 (identity), 12 (login), 13 (a second connection was refused) or 14 (other).

## Decisions made in the second slice

- The helper loads its channels itself, by name, and nothing else is loaded.
- The app opens every clipboard file and passes descriptors, and the helper's sandbox has no rule for clipboard files.
- The shared folder is reachable only through a Seatbelt extension that the switch releases.
- The redirection switch is one way and lives in the helper's code, and FreeRDP's channels stay open.
- A reconnection gets its socket from the app, and the password is passed again only if the app allows it. The third slice replaced this with the rule of 2026-12-08.
- Input that the app marks as an agent's is queued at 15 ms per key and dropped at the person's first input, and `agent resume` follows only after the person hands control back.

## Licences

FreeRDP 3.34.0 is Apache-2.0, as is OpenSSL, which it uses. The helper uses
no crates. The app uses only Apple's frameworks (CryptoKit for the test
hashes). VideoToolbox is part of macOS. The second slice added nothing
else.

## What is left

The live checks above, against Windows. In code: Kerberos, the Linux shells, a packaged helper whose
sandbox does not depend on `/opt/homebrew`, and a decision on the
deprecated `sandbox_init` and the undocumented extension API. Which H.264 decoder VideoToolbox picks, and
why it needs trustd, are open.

## Files

| File | |
|---|---|
| `run.sh` | builds, makes the synthetic lab, runs the tests and the live run |
| `server/channels.c` | the server's channels and encoders |
| `report.py` | writes results.md; standard library only |
| `server/synth-server.c` | the synthetic NLA server |
| `server/stub-gateway.py` | a synthetic RD Gateway (HTTP transport); standard library only |
| `helper/` | the Rust helper: `ffi.rs` (binding), `session.rs` (FreeRDP, input, ARC), `channels.rs` (channels, drive, switch), `clip.rs`, `fdpass.rs`, `b64.rs`, `identity.rs`, `secret.rs`, `surface.rs` (IOSurface and Mach), `sandbox.rs`, `errors.rs`, `helper.sb` |
| `app/` | RdpProbe: `Helper.swift` (spawn, events, surfaces, descriptors), `Reconnect.swift` (sockets and the password for reconnection), `Clipboard.swift`, `SessionWindow.swift`, `Tests.swift` to `Tests4.swift`, `Live.swift` |
| `live_all.py` | the unattended live run; standard library only; `test_live_all.py` tests it offline |
| `results.md` | the last run, written by `run.sh --update` |
