# Spike: confining the RDP helper inside the app bundle

A throwaway test for issue #9 and
[ADR 0026](../../../docs/adr/0026-rdp-helper-confinement.md). It checks three
ways for the packaged Leyline to confine its RDP helper, with the same probes
for each. The results and the Apple documentation behind them are in
[findings](../../../docs/findings/macos-sandbox.md).

```sh
./run.sh         # builds Spike.app, signs it ad hoc, runs every option
./run.sh clean   # removes the build, the work folder and the containers
```

Needs macOS 26 or later and Xcode's clang. It reaches no other host. The
build goes to `$TMPDIR/leyline-sandbox-spike`. The work folder is
`~/Library/Caches/leyline-sandbox-spike`, in the home folder on purpose,
because the helper must not read it. The sandboxed helpers get containers in
`~/Library/Containers/com.example.leyline.spike.*`. `clean` removes them, or
says that it could not.

## What it builds

`Spike.app` is unsandboxed and signed with Hardened Runtime, as Leyline is
([ADR 0007](../../../docs/adr/0007-platforms-and-packaging.md)). It holds:

| File | Option | Signature |
|---|---|---|
| `MacOS/tool-a` | none (reference), and A: applies the prototype's own [helper.sb](../../../core/crates/leyline-rdp-helper/helper.sb) with `sandbox_init` | no sandbox entitlement |
| `MacOS/tool-c` | C: a plain executable with an embedded Info.plist (`-sectcreate __TEXT __info_plist`) | `com.apple.security.app-sandbox` |
| `MacOS/tool-c-noplist` | C without an embedded Info.plist | `com.apple.security.app-sandbox` |
| `MacOS/tool-c-inherit` | C with `com.apple.security.inherit` | `app-sandbox` and `inherit` |
| `XPCServices/com.example.leyline.spike.helper.xpc` | B: an XPC service | `com.apple.security.app-sandbox` |
| `Frameworks/libspike.dylib` | a library linked at build time, as the packaged FreeRDP will be | ad hoc |

An ad hoc signature has no Team ID, so Hardened Runtime refuses the bundle's
own library. The spike therefore gives the helpers that load it
`com.apple.security.cs.disable-library-validation`. With one signing identity
for the app and its libraries this key should not be needed
([FreeRDP's release step](../../../platform/macos/freerdp/README.md#what-the-release-step-needs));
the spike does not check that.

## How the helper gets its inputs

For A and C the app starts the helper with `posix_spawn`, as RdpProbe does:
fd 3 is a connected TCP socket, fd 4 a Unix socket, and two registered Mach
ports (`mach_ports_register`) carry the app's IOSurface and a send right to
the app's own port. For B the app sends one XPC message instead:
`xpc_dictionary_set_fd` for both sockets, `IOSurfaceCreateXPCObject` for the
surface and `xpc_dictionary_set_mach_send` for the port.

Before the helper starts, the app sends one descriptor over the Unix socket
(`SCM_RIGHTS`), for a file in the work folder. It also encodes one H.264 key
frame with VideoToolbox, makes a URL bookmark (no security scope) for one
shared folder, and issues a sandbox extension for another. A gets the
extension class that helper.sb names, `leyline.rdp.drive`; B and C get
`com.apple.app-sandbox.read-write`.

## What each probe means

`probes.m` runs the same probes in every helper. The app turns each line into
a verdict:

- PASS or FAIL for what the helper needs: `tcp-passed` (ping and pong on the
  app's socket), `scm-rights`, `iosurface-app` and `app-sees-surface` (the
  helper writes a pattern, the app reads it), `mach-send-app` and
  `app-gets-mach-msg`, `iosurface-own`, `sysctl-read`, `temp-write`,
  `bundle-linked`, `h264-decode` (the frame decodes to an image).
- PASS or FAIL for what must fail: `tcp-connect-own` (a new connection to the
  app's listener on 127.0.0.1), `home-read`, `share-before` (the shared
  folder before any grant), and the two pasteboard probes.
- INFO for everything else: what the confinement allows besides, the shared
  folder through the bookmark and through the extension, and
  `seatbelt-on-top`, which calls `sandbox_init` a second time with a profile
  that denies `/etc/hosts`.
- For B: `second-connection` (which process a second connection reaches),
  `crash-seen` and `after-crash` (the service calls `abort()`).

The pasteboard probes use a pasteboard with a unique name, so they never
read what the person copied. The app first checks that it reaches a
pasteboard itself. When it does not, as in a shell that runs outside the
GUI login session, the pasteboard probes become INFO. Run `run.sh` from
Terminal.app in a GUI login to judge them.

The `none` run has no confinement and shows what each probe does without it.
Its must-fail probes fail by design and do not change the exit status.

## Files

| File | |
|---|---|
| `run.sh` | builds, signs and runs every option |
| `app.m` | the unsandboxed app: prepares the inputs, starts the helper, judges the probes |
| `tool.m` | the helper as a plain executable (A and C) |
| `service.m` | the helper as an XPC service (B) |
| `probes.h`, `probes.m` | the probes that every helper runs |
