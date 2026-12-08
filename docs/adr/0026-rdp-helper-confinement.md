# 0026: How the packaged macOS app confines the RDP helper

- Status: proposed
- Date: 2026-12-08

## Context

The RDP helper runs FreeRDP on data from a server that Leyline does not
trust. Prototype 6 confines it with its own Seatbelt profile,
[helper.sb](../../prototypes/06-rdp/helper/helper.sb), which the helper
applies to itself with `sandbox_init` before it reads the password or a byte
from the server ([prototype README](../../prototypes/06-rdp/README.md#seatbelt)).
Apple marks that call "No longer supported". The app itself has no App
Sandbox and keeps it that way ([ADR 0007](0007-platforms-and-packaging.md)).
The helper moves into the app bundle next, with the FreeRDP that
[platform/macos/freerdp](../../platform/macos/freerdp/README.md) builds, so
the way it is confined has to be chosen first (issue #9).

Whatever the mechanism, the helper needs no network (the app passes every
socket in), read access to the system and its bundled libraries, write
access to its own temporary folder, IOSurfaces, a Mach send right from the
app, descriptors over a Unix socket, `sysctl-read` and the H.264 decoder. It
must reach no pasteboard, no Keychain and no home folder. Each RDP session
has its own helper process ([ADR 0008](0008-sessions-and-routes.md)).

The facts below come from the [sandbox spike](../../prototypes/06-rdp/sandbox/README.md)
and the [findings](../findings/macos-sandbox.md), on macOS 27.2.1 (26B131)
with the 27.2 SDK, on 2026-12-08.

## Options

### A. sandbox_init with Leyline's own profile (today)

The helper keeps helper.sb and applies it itself. In the bundle, the
`/opt/homebrew` rule becomes one for `Contents/Frameworks`.

- Confirmed by a test: the prototype's full kit and the spike pass every
  check on 27.2.1, with the profile denying the pasteboard, the window
  server, other programs and all network access. The shared folder uses a
  private extension API (`sandbox_extension_issue_file` and `_consume`).
- From documentation only: the header may be removed, and `flags` other
  than `SANDBOX_NAMED` are "reserved", so the profile string that Leyline
  passes is outside the documented contract. Named profiles are killed when
  built against SDK 27. Apple's notarization requirements name no check of
  APIs; nothing was notarized.
- Work to move it: small. Change one rule, put the profile in the bundle and
  sign the helper and its libraries with the app's identity.
- Risk from a future macOS: the highest of the three. Apple can remove the
  call or refuse profile strings, as it did for named profiles in SDK 27, and
  the helper would then fail to start. It would not run unconfined: it stops
  when `sandbox_init` fails.

### B. An XPC service in the bundle with its own App Sandbox

The helper becomes an XPC service with `com.apple.security.app-sandbox` and
no network entitlement. Sockets pass with `xpc_dictionary_set_fd`, surfaces
with `IOSurfaceCreateXPCObject`, the app's port with
`xpc_dictionary_set_mach_send`.

- Confirmed by a test: every need passes, and a new connection, the home
  folder and an unshared folder are denied. A crash reaches the app as
  `XPC_ERROR_CONNECTION_INTERRUPTED`, and the next message starts a new
  process. A URL bookmark from the app opens one shared folder, without a
  private API. A second connection from the app reaches the same process.
- From documentation only: one instance per app is the only service type
  for an app's own services, and the system can end an idle service. The
  App Sandbox profile allows 170 Mach services, the pasteboard among them;
  the pasteboard could not be tested in the spike's session.
- Work to move it: large. Spawning and the stdin and stdout protocol become
  XPC messages, and every session shares one process unless the service
  starts a child per session, which is option C with one more process.
- Risk from a future macOS: low for the mechanism. Isolation between
  sessions is lost, which [ADR 0008](0008-sessions-and-routes.md) relies on.

### C. A plain executable with its own App Sandbox, started as today

The helper stays a separate executable that the app starts with
`posix_spawn` for each session. It is signed with
`com.apple.security.app-sandbox`, Hardened Runtime and an embedded Info.plist
whose bundle id derives from the app's (`LEYLINE_BUNDLE_ID`, never hard-coded).

- Confirmed by a test: macOS sandboxes it at launch, without an Info.plist it
  does not start, and with `com.apple.security.inherit` it does not start
  either, because the app is not sandboxed. Inherited descriptors, the Unix
  socket, registered Mach ports, IOSurfaces, the linked library and H.264
  all work, and the denials match B. The shared folder works through a URL
  bookmark. `sandbox_init` cannot add helper.sb on top.
- From documentation only: Apple describes tools inside sandboxed apps and
  helper tools with their own containers, and does not describe this exact
  case. As in B, the default profile allows the pasteboard, the window
  server, securityd and running programs from `/System` and the bundle,
  and no entitlement removes them.
- Work to move it: medium. Remove `sandbox.rs` and helper.sb, switch the
  shared folder to a bookmark, move FreeRDP's folder into the container's
  temporary folder and clean it, and add the Info.plist and entitlements to
  the build.
- Risk from a future macOS: low. The entitlement and bookmarks are the
  supported mechanism. Apple could still change how a sandboxed tool behaves
  under an unsandboxed parent.

### Considered and not pursued

- `com.apple.security.inherit` needs a sandboxed parent; the app has none.
- `sandbox-exec` wraps the same deprecated call.
- Sandboxing the whole app contradicts [ADR 0007](0007-platforms-and-packaging.md).

## Comparison

| | A. sandbox_init | B. XPC service | C. sandboxed executable |
|---|---|---|---|
| Needs of the helper (spike) | pass | pass | pass |
| No network, home folder, unshared folder (spike) | denied | denied | denied |
| Pasteboard, window server, running programs | denied (spike) | allowed by the system profile | allowed by the system profile |
| One process per session | yes | no (one per app) | yes |
| Shared folder | private extension API | URL bookmark | URL bookmark |
| Supported by Apple | no ("No longer supported") | yes | yes, case not described |
| Work to move the prototype | small | large | medium |
| Risk from a future macOS | high | low | low |

Notarization: Apple's requirements check signatures, Hardened Runtime and
entitlements, not API use, so none of the three is expected to block it. It
was not tested. Linux: the GNOME and KDE shells confine the helper with their
own tools, and this ADR does not change them.

## Decision

Proposed: **A for the packaged helper now, with C as the tested fallback.**

A is the only option that keeps the pasteboard and the window server away
from the helper. That matters for [promise 2](../../AGENTS.md#two-promises):
a person may have a password on the pasteboard, and a helper taken over by
a malicious server could read it and send it back over the one connection it
has. The App Sandbox has no entitlement that removes these services, and
Seatbelt cannot narrow it. A also keeps one process per session with the
least work.

C is the fallback because it passes the same checks with a supported
mechanism. Leyline switches to C when any of these happens:

- the spike's `a-seatbelt` run fails, or `sandbox_init` warns or is
  refused, on a new macOS major release or beta;
- Apple's notary service rejects the helper for the call;
- the user prefers a supported mechanism over the narrower profile.

B is not proposed: it puts every session into one process.

## Consequences

- The helper keeps two undocumented calls (`sandbox_init` with a profile
  string and the extension API) and the code that guards them. Each new
  macOS major release runs `prototypes/06-rdp/sandbox/run.sh` before Leyline
  claims support for it.
- The packaged build signs the helper and FreeRDP's libraries with the app's
  identity. The spike shows that an ad hoc signature fails library
  validation; whether the self-signed release identity passes is open.
- Moving to C later means bookmarks for the shared folder, a container per
  helper bundle id, and accepting the wider default profile. The spike is
  the starting point.

## What the user decides

1. A now with C as the fallback (proposed), C now, or B.
2. Whether the wider App Sandbox profile (pasteboard, window server) is
   acceptable for the helper, which decides between A and C.
3. Whether to run the spike's pasteboard probes in a GUI login to confirm
   the profile text before deciding.
