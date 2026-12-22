# RDP

An RDP session in the macOS app runs in a sandboxed helper that the app
starts, feeds and packages, and is shown in [an RDP tab](#the-rdp-tab). The
design and its tests come from [prototype 6](../../../prototypes/06-rdp/README.md)
and [ADR 0026](../../../docs/adr/0026-rdp-helper-confinement.md).

## What runs where

```text
Leyline.app (not sandboxed)                leyline-rdp-helper (Seatbelt)
  resolves and connects to the server
  the core writes the password into fd 3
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
  The app also opens every clipboard file and passes a descriptor. Inside
  a copied folder it follows no link, so the server gets only what the
  folder holds.
- The password reaches the helper only through a pipe, never through
  arguments or the environment. The helper reads it only after the server's
  certificate matched the confirmed identity, and zeroes its copies (best
  effort, see `secret.rs`).
- After a lost link, the helper makes up to five attempts. Each one gets a
  new socket from the app, and the password again, in a new pipe that the
  core fills, only after the identity matched again in that attempt. The
  app holds no password.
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
keychain and the window server are denied, and its own folder and an IOSurface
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

- copies the helper to `Contents/Helpers/leyline-rdp-helper`,
- copies `libfreerdp3.3`, `libfreerdp-client3.3`, `libwinpr3.3`, `libssl.3`
  and `libcrypto.3` to `Contents/Frameworks`, under the names of their
  install ids (`@rpath/<name>`),
- replaces the helper's build rpath with `@executable_path/../Frameworks`,
  and stops if the helper or a library links anything outside `@rpath`,
  `/usr/lib` and `/System/Library`,
- copies FreeRDP's and OpenSSL's licences and the Unicode CLDR notice to
  `Contents/Resources/Licenses` ([DEPENDENCIES.md](../DEPENDENCIES.md)),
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
`com.apple.security.cs.disable-library-validation`, and the app and the other
helpers get nothing. A comment in `run.sh` gives the reason. The helper
still cannot load much else: Hardened Runtime still
ignores `DYLD_*` variables, the app starts it with its own small
environment, its only rpath is `Contents/Frameworks`, and its sandbox reads
no other folder of libraries. A Developer ID identity has a Team ID and
needs no exception.

## The Swift client

`Sources/LeylineRDP` is the app's side of one session, without a view. A tab
creates an `RDPSession` with:

- the helper's path, `Contents/Helpers/leyline-rdp-helper`,
- an `RDPTarget` from the resource's address: host, port, user and domain,
- an `RDPIdentity`: `.firstUse`, or `.confirmed` with the SHA-256 of the
  certificate or of its public key that the person confirmed,
- an `RDPPasswordWriter`, called only for a confirmed identity, once for
  each attempt in which the helper reported that the server's certificate
  matched it, with the write end of the pipe that the helper reads and the
  fingerprints that the helper reported with that match. The
  helper waits for the password on its pipe, which starts empty, so a wrong
  identity never calls the writer and no vault is read for it. The writer
  runs on a queue of its own, never on the helper's event thread, and must
  not wait for a person,
- `RDPOptions` (size, scale, graphics, display control, clipboard, a shared
  folder, keyboard layout, reconnection), a local clipboard
  (`RDPPasteboard` is the Mac's) and a folder for files from the server.
  The session reads the local clipboard only on the main thread, whoever
  asks: AppKit's pasteboard belongs to it, and a read on the helper's event
  thread crashed the app (`EXC_BAD_ACCESS` in `NSPasteboard stringForType:`,
  a `ui-rdp.sh` run on 2026-12-09). The requirements of `RDPLocalClipboard`
  are `@MainActor`, and `ClipboardBridge` hops with `DispatchQueue.main.async`
  (never `sync`), reads there, and a serial queue of the bridge builds and
  sends the answers in the order asked.
  The app does not ignore SIGPIPE, so a write to a closed pipe would end
  it with signal 13. Each pipe that the RDP code writes to sets
  `F_SETNOSIGPIPE`, and each socket sets `SO_NOSIGPIPE`. A command sent
  after the helper's end closed fails with `EPIPE`, and `HelperProcess.send`
  takes that as the end of the input.
  A line from the helper is at most 64 MiB. Past that the app kills the
  helper. A picture from the server goes to ImageIO only after
  `RDPFormats.dibPixelOffset` checked its header: uncompressed, at most
  16384 pixels a side, 2^26 pixels and 48 MiB, with every row present.

`start()` connects off the caller's thread and starts the helper. Events
come on the queue the tab gives, in order: `firstUse` and
`identityMismatch` with both fingerprints, `connected`, `surfaces` and
`frame`, `loginRefused`, `connectionLost`, `reconnecting`,
`reconnectQuestion` and `reconnected`, the clipboard's events, `redirectionOff`,
`elsewhereRefused` (below), and always
`ended` last, with the outcome, whether the person must decide, whether the
app ended it and how the process ended.

The surfaces come over the Mach port and the events over the pipe, in no
certain order. The helper writes `surfaces` with a generation before the first
frame on them, and the session reports that generation's surfaces before its
frames (`SurfaceOrder`): it keeps surfaces that came early until their event,
and the latest frame until the surfaces came. Nothing waits on a thread. A
generation that never arrives (not sent, refused or lost) shows none of its
frames, and the picture stays until the next size.

With `RDPOptions.askBeforeReconnecting`, the helper runs with
`--ask-reconnect`: after each lost link it reports `reconnect_question`
and waits, with no deadline, before its first attempt, so no socket is
asked for while a person decides. The session reports `reconnectQuestion`.
`answerReconnect(true)` sends `reconnect go`, and `answerReconnect(false)`
ends the session as `end` does. Only the first answer to an open question
counts. A refused socket during the attempts is one failed attempt, as
FreeRDP counts it, and no attempt asks again.

The app gives a new socket only for the session's own host and port
(`Reconnection`). A request for another one, such as a server that sends
the session on to another server, gets no socket and no password. The
session reports `elsewhereRefused` with that host and port and ends. The
real helper already refuses a second socket within one attempt when there
is no RD Gateway, so this is the second check (`Reconnection.swift`).
The app numbers the session attempts that the writer gets: 0 for the
first connection, then one more for each socket given, so a redirection
to the same server, or a second lost link, is a new attempt. The helper's
own count starts at 1 again after each lost link, and the core gives the
password only to a higher attempt than the last.

The tab calls `resize`, `send` for input, `clipboardChanged`, `paste`,
`cancelFileCopy`, `turnRedirectionOff`, `answerReconnect` and `end`. `end` asks the helper to
quit and kills it after a timeout. When the session ends in any way, it
removes unfinished downloads and deletes its folder, which held the
helper's HOME and FreeRDP's files.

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

## The RDP tab

An `rdp` access entry opens in a tab (`RDPTab.swift`, its logic in
`RDPConnection.swift`), like an SSH entry: double-click or Return, the
context menu, Connect in the resource's details, Session › Open Access, Open
in New Tab and Log In As….

- **The address:** the core's `rdp_target` applies the SSH entries' rules:
  an entry with a route other than `direct`, or one that cannot be known,
  is refused. The host
  must be a plain name or address. The port is 3389 when none is set, and
  0 is refused. It also gives the workspace's expected keys (`tls_spki`).
- **The server's identity first** (**provisional** until ADR 0008 is
  accepted, as the SSH tab's host keys). Without a confirmed key, a session
  with `.firstUse` and no password reads the certificate and ends. The
  question shows the key's fingerprint (`sha256/` and base64, the SPKI hash
  that a workspace's `tls_spki` and the web tab use) and the certificate's
  SHA-256 as a certificate viewer shows it (16 bytes to a line, so a
  line never splits a byte, and the text is selectable), with Cancel as the
  default.
  **The confirmed key** is kept in
  `~/Library/Application Support/<bundle id>/rdp/certificates`, next to the
  SSH tab's `ssh/known_hosts` and the web tab's `web/certificates`, with
  the web tab's store and rules (`CertificateKeyStore`): one `alias
  sha256/…` line each, mode 0600 in a 0700 folder, public values only, and
  a key once kept is never replaced. The alias is a digest of the
  workspace, resource, access entry, host and port (`RDPIdentityAlias`),
  so the file holds no names or addresses. Shared data holds nothing new.
  The key, not the certificate, is pinned, so a renewal with the same key
  needs nothing.
- **A changed key** is a hard stop with only OK: the confirmed key, the
  presented key and the presented certificate, and nothing was sent. The
  workspace's expected keys are compared on every connection. One that is
  not expected stops before any connection.
- **The login** follows the core's `Logins` with the SSH tab's screens
  (`SSHLoginFlow` with `rdp: true`): binding, emergency screen, unlock,
  quick unlock, the picker (without the terminal's choice) and a password
  typed in Leyline. A key cannot log in to RDP and is refused. One attempt.
- **The password's path:** before the login is chosen, the tab reports the
  confirmed key for the connection (`tlsIdentityConfirmed`), so the core's
  rule for RDP passwords allows one and the binding names the key. The
  session's `RDPPasswordWriter` calls the core's `handRdpPassword` with the
  write end of the helper's pipe, the key that the helper reported with
  `certificate matched` (not the confirmed key, so the core's check can
  fail) and the session attempt (0, then one more for each new socket),
  only after the helper reported that the certificate matched. The core
  checks that the key is the one the attempt was chosen for and that this
  attempt had no password yet, then reads the vault (or takes the typed
  password) and writes it into the pipe. The
  app never holds the bytes. So no vault is read before the identity
  matched, and a mismatch reads none. A reconnection reads the vault again
  under a new permit. A password typed in Leyline is kept, sealed in the
  core, for the session's reconnections, as the Windows client does: the
  person types it once (decided on 2026-12-09). Disconnect, locking, the
  idle time, another key and the end of the session clear it. The core
  records the result when the session ends, because each reconnection
  needs the attempt until then: rejected for a refused login, also one
  after a reconnection, accepted if it connected, unknown for another end
  after the password went, and nothing when it never went. The reminder after emergency access comes
  then too.
- **The view** shows the helper's surfaces as a layer's contents, sends
  mouse moves and left clicks, typed characters as Unicode text, and keys
  that type none (and Control combinations) as scan codes. Command stays
  with the Mac's menus. The desktop follows the tab's size in pixels, with
  the display's scale, 0.4 s after the window stops changing (`resize`).
- **The session status line** says each state in words with a symbol, then
  the time connected, the address, "Direct" and "Encrypted (TLS)". While the
  overlay covers a tab that is not connected it says the state only. The
  states: checking the
  server's identity, choosing the login, connecting, connected, the
  connection was lost, reconnecting (attempt n of m), and how it ended
  (disconnected, the server ended it, the login or the account refused,
  not reachable, lost, the helper stopped, the server tried to move the
  session to another server). A stop for the server's
  identity says it in one short line ("Stopped: the server's identity
  changed"), and the fingerprints are only in the sheet. A redirection to
  another server is the same: one line ("Stopped: the server tried to
  move the session to rdp2.example.com") and a stop sheet with the full
  reason (HIG, Alerts: short title, the explanation in the body). Its second line is
  the target (`user@host:port` in monospace, never broken) and the access
  entry. What is shared is a line of its own under the bar, in the system
  font ("Sharing with the server: …", the same words before and during a
  session).
- **Switches:** Share clipboard and Share a folder… (an open panel), off by
  default and for the next connection only. While a session runs they are
  hidden, since they would do nothing. **Stop Sharing** appears when
  something is shared, and calls `turnRedirectionOff`, which
  ends both for the rest of the session. The app stops the clipboard at
  once, itself: from then on it answers every clipboard or file request of
  the helper with nothing. With the clipboard shared, a
  change on the Mac's clipboard is offered to the server, and text, HTML
  or a picture from the server is put on the Mac's. Files are not taken.
  Files on the Mac's clipboard are not offered, and neither is an item
  marked `org.nspasteboard.ConcealedType` or `TransientType`, as password
  managers mark a copied password ([nspasteboard.org](http://nspasteboard.org)).
- **Reconnecting** (the [reconnect prompt](../../../docs/glossary/working-on-connections.md#reconnect-prompt)):
  the session runs with `askBeforeReconnecting`. A link lost in the first
  10 s of a connection that a person started comes back without a question
  (`RDPReconnectRule`). Later, or after a reconnection, the tab asks first.
  The prompt is one at a time, and Disconnect on it ends the session (the
  bar says the connection was lost). Ending the session in another way
  closes an open prompt. The helper checks the identity again before the
  core writes the password into a new pipe.
- **Ending:** Disconnect (⇧⌘D), closing the tab, the workspace or the app
  ask first while a session runs, as for SSH, and end the helper. A tab
  closed while the identity is read or the login is chosen ends the
  first-use session, and after each wait the connection checks that its
  tab is still open: a later answer to the trust question keeps no key, and
  a login chosen later starts no session and is dropped. When the app
  quits, `RDPSession.endNow` sends `quit`, waits 1 s for the helper, kills
  it if it is still running and removes the session's folder before it
  returns. Closing the tab and quitting also end the login attempt then,
  with what is known at that moment, since the tab lets go of its
  connection and the session's end reaches nobody: the core records the
  result and drops a typed password, at once when the app quits. A changed key ends the session at once, and the app does not wait
  for the helper to end by itself.
- **Strings** are in `RDP.xcstrings` (EN and PL), and shared words come from
  the SSH and logins catalogues.

`swift test` checks the tab's logic against the stand-in helper
(`RDPTabTests`): first use before any login, the password read once and
only after the identity matched, none for a mismatch, nothing from the
core for a match reported with another key, the reconnect prompt
and the grace, no prompt for a server redirection before the first
`connected`, a redirection to another server that ends with its reason
and no password, one to the same server that gets the password once, the switches off by default and again after each session, a
tab closed at each step connecting nothing, quitting that leaves no helper
or folder behind, and `ended` always last.
`scripts/ui-rdp.sh` drives the app with the stand-in helper
([Debug driving](debug-driving.md)).

Not in the tab yet: RD Gateway, Kerberos, smart cards, audio, several
monitors, a right click, dragging and the scroll wheel (the helper's input
takes moves and left clicks only), dead keys and input methods, and files
on the clipboard.

## Limits

- `sandbox_init` with a profile string is deprecated. ADR 0026 lists when
  Leyline switches to an App Sandbox executable, and each new macOS major
  release runs [the sandbox spike](../../../prototypes/06-rdp/sandbox/README.md) first.
- The shared folder uses a private Seatbelt extension API. Only the
  helper can release the extension it consumed, so Stop Sharing ends the
  folder only when the helper obeys `redirect off`. Releasing the handle
  does not revoke the token, which could be consumed again, so the helper
  wipes the token as soon as it consumed it and keeps only the handle.
- arm64 only, like the app. No Kerberos, smart cards or audio.
- The session does not offer RD Gateway yet, though the helper supports it
  (prototype 6, fourth slice).
- The Linux shells will confine the helper with their own tools.
