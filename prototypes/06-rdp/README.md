# Prototype 6 on macOS: an RDP helper over FreeRDP 3

The first macOS slice of [prototype 6](../../docs/prototypes/6-to-11.md#6-rdp-and-helper-isolation):
a Rust helper with Leyline's own binding to FreeRDP 3, a small Swift app
(`RdpProbe`) that shows the helper's picture, and a synthetic RDP server for
the tests. It follows the [decision of 2026-12-02](../../docs/rdp-clients.md#decision-2026-12-02).
It is **a throwaway test kit**: not the macOS shell and not core code.

```sh
./run.sh            # automated tests against a synthetic local server
./run.sh --update   # the same, and replaces results.md
./run.sh build      # builds the server, the helper and the app only
./run.sh live --host <host> --user <user>                        # first use
./run.sh live --host <host> --user <user> --fingerprint <sha256> # one session
```

Needs macOS 26 or later, Xcode's Swift, Rust 1.100, `python3` and FreeRDP
3.34 from Homebrew (`brew install freerdp`; it brings `winpr-hash` and the
server library). The build goes to `$TMPDIR/leyline-p6-build`. The tests
take about a minute and open a few windows. [results.md](results.md) holds
the last run. Facts about FreeRDP on macOS are in
[findings](../../docs/findings/rdp.md).

## How it fits together

```text
RdpProbe (app)                         rdp-helper (Seatbelt)
  resolves and connects to the server
  starts the helper with posix_spawn ->  fd 0  commands (quit, click, text)
                                         fd 1  events, one JSON line each
                                         fd 2  FreeRDP's log
                                         fd 3  the password, until EOF
                                         fd 4  the connected TCP socket
  registered Mach port            <-     two IOSurfaces, once per size
  layer.contents = surface N      <-     "frame" event naming N
```

- The helper has no network. Seatbelt can only name `localhost` or `*` as a remote host, so it cannot limit a process to one server. The app connects instead, and the helper's profile denies all network access. FreeRDP gets the socket through its `TCPConnect` transport callback.
- The helper makes one connection and one login attempt. Its `TCPConnect` hands over the socket once and refuses every later call. `AuthenticateEx` and `RetryDialog` always refuse. Auto-reconnect is off. In test L6, FreeRDP's own `freerdp_connect` asked for a second connection after a transport error, and this refusal stopped it.
- The server's identity: with `ExternalCertificateManagement`, FreeRDP passes every certificate to `VerifyX509Certificate`, also one that a CA would accept. The helper accepts only the expected SHA-256 of the certificate or of its public key (SubjectPublicKeyInfo), for this session. First use prints both and ends.
- The password comes through fd 3 and is read only after the identity matched, so first use and a wrong server never read it. It never goes through arguments or the environment. Zeroing is best effort: see the comment in `helper/src/secret.rs`.
- Only NLA is on. TLS-only and RDP security are off, so there is no fallback in which the password would follow the connection. No virtual channel is loaded: no clipboard, drives, audio or anything else.
- FreeRDP's GDI decodes at 32 bpp into the helper's buffer. The helper copies whole frames into two IOSurfaces in turn, at most 120 a second, and after the server's frame-end marker when the server sends markers.
- The helper applies [helper.sb](helper/helper.sb) to itself with `sandbox_init` before it reads the password or a byte from the server. See [below](#seatbelt).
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

The profile denies everything, then allows reading the system, `/opt/homebrew`
and the metadata of the helper's own folder. It allows writing only in the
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

The server (`server/synth-server.c`) uses `libfreerdp-server3`. It listens
on 127.0.0.1 only, on a port that the system chooses, requires NLA against
the SAM file, and draws a gradient with a grid and a white square in
uncompressed surface bits. It logs each connection and logon as a JSON line,
so the tests count attempts at the server. FreeRDP's shadow server was not
used: on macOS its only subsystem captures the real screen.

Each result means:

- **PASS / FAIL:** the rule held or did not, on macOS 27.2 with FreeRDP 3.34.0.
- **INFO:** a measurement, not a pass.

What the local run cannot show: account lockout, expiry and the other NTLM
errors (FreeRDP's server only refuses), so the mapping to the helper's
outcomes is a unit test. A real Windows server, codecs other than
uncompressed bits, and the network between two machines.

## The live run

Run it **in a normal terminal, not in herdr**, only against a lab server
that you may use. It is the only part that reaches another host.

1. `./run.sh live --host <host> --user <user>` prints the server's
   certificate and public key SHA-256 and ends. No password is asked for.
   Compare one of them with the server itself.
2. `./run.sh live --host <host> --user <user> --fingerprint <sha256>` asks
   for the password without echo (or reads one line from standard input),
   connects, and shows the desktop in a window. `DOMAIN\user` and
   `user@domain` both work; `--port` defaults to 3389.

It prints each step: the sandbox, the certificate and whether it matched,
when the password was read, the picture's size, the time to the first frame,
frames per second every 5 s, and the outcome when the session ends. Count
the logon attempts on the server (Security log events 4624 and 4625): there
must be one. Copy the output into the live run section of
[results.md](results.md).

## Decisions made in this slice

- The app connects and passes the socket; the helper has no network.
- Hand-written `extern "C"` declarations, with offsets read from the headers by `build.rs`, instead of bindgen.
- The Mach send right reaches the helper through the task's registered ports (`mach_ports_register`), not an XPC service. Registered ports are inherited by every child, so the app registers, spawns and unregisters under one lock.
- The identity may be the certificate's or the public key's SHA-256; one value matches either.
- The helper exits with 10 (first use), 11 (identity), 12 (login), 13 (a second connection was refused) or 14 (other).

## Licences

FreeRDP 3.34.0 is Apache-2.0, as is OpenSSL, which it uses. The helper uses
no crates. The app uses only Apple's frameworks.

## What is left

For the rest of prototype 6 on macOS: RD Gateway, the clipboard and files,
GFX with H.264 (VideoToolbox), progressive and RemoteFX, dynamic resolution
and scaling, the link profiles with `netem`, an ARC cookie after an outage,
the redirection switch for requirement 4, Kerberos, and frames read while
the tab is hidden. Also: a live run against Windows, CPU and memory of the
helper, keyboard input with scan codes, and a packaged helper whose sandbox
does not depend on `/opt/homebrew`. Linux shells are a separate slice.

## Files

| File | |
|---|---|
| `run.sh` | builds, makes the synthetic lab, runs the tests and the live run |
| `report.py` | writes results.md; standard library only |
| `server/synth-server.c` | the synthetic NLA server |
| `helper/` | the Rust helper: `ffi.rs` (binding), `session.rs` (FreeRDP), `identity.rs`, `secret.rs`, `surface.rs` (IOSurface and Mach), `sandbox.rs`, `errors.rs`, `helper.sb` |
| `app/` | RdpProbe: `Helper.swift` (spawn, events, surfaces), `SessionWindow.swift`, `Tests.swift`, `Live.swift` |
| `results.md` | the last run, written by `run.sh --update` |
