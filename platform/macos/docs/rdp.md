# RDP

An RDP session in the macOS app runs in a sandboxed helper that the app
starts, feeds and packages. The RDP tab itself does not exist yet. The
design and its tests come from [prototype 6](../../../prototypes/06-rdp/README.md)
and [ADR 0026](../../../docs/adr/0026-rdp-helper-confinement.md).

## What runs where

```text
Leyline.app (not sandboxed)                leyline-rdp-helper (Seatbelt)
  resolves and connects to the server
  holds the password for the session
  posix_spawn, one helper per session  ->  fd 0  commands, one line each
                                           fd 1  events, one JSON line each
                                           fd 2  FreeRDP's log
                                           fd 3  the password, until EOF
                                           fd 4  the connected TCP socket
                                           fd 5  a UNIX socket for descriptors
                                           fd 6  the shared folder's extension
  registered Mach port              <-     two IOSurfaces, once per size
  shows surface N                   <-     "frame" event naming N
```

- The helper (`core/crates/leyline-rdp-helper`) runs FreeRDP 3 for one
  session. It has no network: the app opens every socket and passes it in.
  The app also opens every clipboard file and passes a descriptor.
- The password reaches the helper only through a pipe, never through
  arguments or the environment. The helper reads it only after the server's
  certificate matched the confirmed identity, and zeroes its copies (best
  effort, see `secret.rs`).
- After a lost link, the helper makes up to five attempts. Each one gets a
  new socket from the app, and the password again only after the identity
  matched again in that attempt. The app drops the password when the
  session ends.
- The Swift side is the `LeylineRDP` module: [The Swift client](#the-swift-client).

## The sandbox

The helper applies its Seatbelt profile to itself with `sandbox_init` before
it reads the password or a byte from the server
([ADR 0026](../../../docs/adr/0026-rdp-helper-confinement.md), option A). The profile,
[helper.sb](../../../core/crates/leyline-rdp-helper/helper.sb), is compiled into the
helper, and no argument turns it off. It denies everything, then allows
reading the system and the folder of FreeRDP's libraries, writing in the
helper's own temporary folder, IOSurfaces, `sysctl-read`, the H.264
decoder and signals to itself. Network access is denied.

The library folder is `Contents/Frameworks` when the helper runs from
`Contents/Helpers` of an app bundle. Anywhere else, in tests and during
development, it is the `lib` folder of the FreeRDP prefix that the helper
was built against. The profile never names Homebrew's folder.

`leyline-rdp-helper --sandbox-selftest` runs probes inside the sandbox: the
home folder, another folder, `/etc`, a connection, the pasteboard, the
keychain and the window server are denied; its own folder and an IOSurface
are allowed. With `--control` the same probes run without the sandbox.

## Building

The helper builds only on macOS and only against the prefix that
[scripts/build-freerdp.sh](../scripts/build-freerdp.sh) makes, given in
`FREERDP_PREFIX`. Without it, as on Linux or in CI's ordinary runs, the
crate builds a stub that exits with a message, so `cargo test --workspace`
and clippy still run. To test the real helper:

```sh
FREERDP_PREFIX="$(platform/macos/scripts/build-freerdp.sh | tail -n 1)"
(cd core && FREERDP_PREFIX="$FREERDP_PREFIX" cargo test -p leyline-rdp-helper)
```

## Packaging

`run.sh` builds the prefix when it is missing (about a minute and 65 MB of
downloads the first time), builds the helper against it and then:

- copies the helper to `Contents/Helpers/leyline-rdp-helper`;
- copies `libfreerdp3.3`, `libfreerdp-client3.3`, `libwinpr3.3`, `libssl.3`
  and `libcrypto.3` to `Contents/Frameworks`, under the names of their
  install ids (`@rpath/<name>`);
- replaces the helper's build rpath with `@executable_path/../Frameworks`,
  and stops if the helper or a library links anything outside `@rpath`,
  `/usr/lib` and `/System/Library`;
- copies FreeRDP's and OpenSSL's licences and the Unicode CLDR notice to
  `Contents/Resources/Licenses` ([DEPENDENCIES.md](../DEPENDENCIES.md));
- signs the libraries, then the helpers, then the app, and finally starts
  the signed helper with `--version`, which fails if it cannot load the
  bundle's libraries.

## Signing

The libraries and the helper are signed with the app's identity from
[scripts/signing.sh](../scripts/signing.sh), with Hardened Runtime when an
identity is set. Library validation was tested with each kind on macOS
27.2.1 on 2026-12-09:

| Identity | Library validation | The helper gets |
|---|---|---|
| Ad hoc (no Hardened Runtime) | not enforced | no entitlement |
| Apple Development (Team ID) | passes | no entitlement |
| Self-signed release identity (no Team ID) | fails: "mapping process and mapped file (non-platform) have different Team IDs" | `com.apple.security.cs.disable-library-validation` |

With the self-signed release identity, and only then, the helper gets
`com.apple.security.cs.disable-library-validation`; the app and the other
helpers get nothing. A comment in `run.sh` gives the reason. The helper
still cannot load much else: Hardened Runtime still
ignores `DYLD_*` variables, the app starts it with its own small
environment, its only rpath is `Contents/Frameworks`, and its sandbox reads
no other folder of libraries. A Developer ID identity has a Team ID and
needs no exception.

## The Swift client

`Sources/LeylineRDP` is the app's side of one session, without a view. A tab
creates an `RDPSession` with:

- the helper's path, `Contents/Helpers/leyline-rdp-helper`;
- an `RDPTarget` from the resource's address: host, port, user and domain;
- an `RDPIdentity`: `.firstUse`, or `.confirmed` with the SHA-256 of the
  certificate or of its public key that the person confirmed;
- an `RDPPasswordSource`, called once and only for a confirmed identity,
  when the helper reports that the server's certificate matched it. The
  helper waits for the password on its pipe, which starts empty, so a wrong
  identity never calls the source and no vault is read for it. The source
  runs on the session's event thread and must not wait for a person;
- `RDPOptions` (size, scale, graphics, display control, clipboard, a shared
  folder, keyboard layout, reconnection), a local clipboard
  (`RDPPasteboard` is the Mac's) and a folder for files from the server.

`start()` connects off the caller's thread and starts the helper. Events
come on the queue the tab gives, in order: `firstUse` and
`identityMismatch` with both fingerprints, `connected`, `surfaces` and
`frame`, `loginRefused`, `connectionLost`, `reconnecting`,
`reconnectQuestion` and `reconnected`, the clipboard's events, `redirectionOff`, and always
`ended` last, with the outcome, whether the person must decide, whether the
app ended it and how the process ended. A frame can name a surface just
before the surfaces arrive; the tab shows it with the next frame.

With `RDPOptions.askBeforeReconnecting`, the first new connection after a
lost link waits: the session reports `reconnectQuestion` once for each lost
link, opens no socket, and `answerReconnect(true)` makes the attempts, while
`answerReconnect(false)` or `end` refuses the socket and the session ends
with `reconnect_failed`.

The tab calls `resize`, `send` for input, `clipboardChanged`, `paste`,
`cancelFileCopy`, `turnRedirectionOff`, `answerReconnect` and `end`. `end` asks the helper to
quit and kills it after a timeout. When the session ends in any way, it
zeroes the held password, removes unfinished downloads and deletes its
folder, which held the helper's HOME and FreeRDP's files.

Nothing secret goes into arguments or the environment: the helper's
environment is `HOME`, `TMPDIR` and `WLOG_LEVEL`, and it inherits only the
descriptors in the picture above.

### Tests

`swift test` runs `LeylineRDPTests` against a stand-in helper,
`Tests/LeylineRDPTestHelper`, which speaks the helper's protocol without
FreeRDP: descriptors, IOSurfaces through the registered Mach port,
descriptors over `SCM_RIGHTS`, reconnection, the clipboard in both
directions, file copies, the switch, a crash, a kill after the end's
timeout and an unreachable server. They need no display, no server and no
FreeRDP, so CI runs them.

[scripts/rdp-lab.sh](../scripts/rdp-lab.sh) adds the real helper against
prototype 6's synthetic RDP server on 127.0.0.1: first use, a wrong
identity, sessions pinned by certificate and by key, a pixel of the
picture, a refused password, a dropped link and reconnection, text and
files in both directions, the shared folder with rdpsnd before the switch
and refused after it, H.264 inside the sandbox, the sandbox's self-test,
and `RDPPasteboard` on a named pasteboard. With
`--bundle` it uses the helper that `run.sh` packaged and signed. It needs a
GUI login for the pasteboard, and Homebrew's FreeRDP for the server and
`winpr-hash` only. On 2026-12-09 all 39 tests passed with both helpers, the
bundled one signed with the self-signed release identity.

`scripts/check-macos.sh` lints and unit-tests the real helper when
`FREERDP_PREFIX` is set.

## Limits

- `sandbox_init` with a profile string is deprecated. ADR 0026 lists when
  Leyline switches to an App Sandbox executable, and each new macOS major
  release runs [the sandbox spike](../../../prototypes/06-rdp/sandbox/README.md) first.
- The shared folder uses a private Seatbelt extension API.
- arm64 only, like the app. No Kerberos, smart cards or audio.
- The session does not offer RD Gateway yet, though the helper supports it
  (prototype 6, fourth slice).
- The Linux shells will confine the helper with their own tools.
