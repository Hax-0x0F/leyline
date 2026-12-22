# macOS sandbox for the RDP helper

How a helper inside an unsandboxed app can be confined on macOS. Most
results come from the [sandbox spike](../../prototypes/06-rdp/sandbox/README.md)
on macOS 27.2.1 (26B131) with the macOS 27.2 SDK, on 2026-12-08. Apple pages
were read on the same day from developer.apple.com. The options and the
decision are in [ADR 0026](../adr/0026-rdp-helper-confinement.md). The
Seatbelt findings of the prototype itself are in [rdp.md](rdp.md).

## sandbox_init with a profile string is outside its documented contract

`<sandbox.h>` in the 27.2 SDK says the header "is deprecated and may be
removed", marks `sandbox_init` "No longer supported" from macOS 10.8, and
says that `flags` "Must be SANDBOX_NAMED. All other values are reserved".
The prototype passes 0 with its own profile string, which the header does
not describe at all. `man 3 sandbox_init` on 27.2.1 adds that the named
profiles "must not be used when building against macOS SDK >= 27.0" and that
"Processes opting into them will be killed". It says nothing about profile
strings. A profile string still works on 27.2.1: the spike's option A applies
the prototype's own helper.sb and passes every check.

- Evidence: the SDK's `usr/include/sandbox.h`, `man 3 sandbox_init`, spike run `a-seatbelt`.
- Confidence: confirmed (2026-12-08)

## A second profile cannot narrow a sandbox that is already in place

`sandbox_init` fails with "Operation not permitted" in a process that already
runs under the App Sandbox (options B and C) or under a Seatbelt profile
(option A). In an unconfined process it succeeds, and the profile then denies
what it names. The App Sandbox cannot be narrowed this way.

- Evidence: spike probe `seatbelt-on-top` and `etc-hosts-after` in runs `none`, `a-seatbelt`, `c-sandbox` and `b-xpc`.
- Confidence: confirmed (2026-12-08)

## An executable with its own App Sandbox entitlement is sandboxed at launch

A plain executable signed with `com.apple.security.app-sandbox`, started with
`posix_spawn` by an unsandboxed app, enters the App Sandbox before `main`:
`libsystem_secinit` sets it up while libSystem initialises. It gets a
container named after its bundle id, and `HOME` and the temporary folder
point into it. It needs an Info.plist with `CFBundleIdentifier` embedded in
its signature (`-sectcreate __TEXT __info_plist`). Without one it stops with
SIGTRAP, and the crash report says "Unable to get bundle identifier because
Info.plist from code signature information has no value for
kCFBundleIdentifierKey". The signing identifier alone is not enough.

Apple's pages describe only the other case, a tool inside a sandboxed app,
which inherits the app's sandbox. They neither describe nor forbid a tool
with its own sandbox under an unsandboxed app. The page on
[accessing files](https://developer.apple.com/documentation/security/accessing-files-from-the-macos-app-sandbox)
mentions sandbox containers "for helper tools, including launch agents".

- Evidence: spike runs `c-sandbox` and `c-noplist`, the crash reports in `/Library/Logs/DiagnosticReports`, [Embedding a command-line tool in a sandboxed app](https://developer.apple.com/documentation/xcode/embedding-a-helper-tool-in-a-sandboxed-app).
- Confidence: confirmed (2026-12-08)

## com.apple.security.inherit needs a sandboxed parent

A tool signed with `app-sandbox` and `inherit`, started by an unsandboxed
app, stops with SIGTRAP before `main`. The crash reason is "Process is not in
an inherited sandbox." Apple's page on embedding a tool asks for exactly these
two entitlements, for a tool inside a sandboxed app.

- Evidence: spike run `c-inherit`, [Embedding a command-line tool in a sandboxed app](https://developer.apple.com/documentation/xcode/embedding-a-helper-tool-in-a-sandboxed-app). The entitlement's own page returned 404 on 2026-12-08.
- Confidence: confirmed (2026-12-08)

## What the helper needs works under the App Sandbox without entitlements

With only `com.apple.security.app-sandbox`, as a plain executable or as an
XPC service, the helper can:

- use a connected TCP socket from the app, while its own connection to
  127.0.0.1 fails with EPERM,
- receive a descriptor over a Unix socket (`SCM_RIGHTS`) and read a file in
  the home folder through it, while opening that file by its path fails,
- write into the app's IOSurface, create its own, and send a Mach message to
  a port of the app,
- read `sysctl` values, write in its container's temporary folder, and use a
  library linked from the app's `Contents/Frameworks`,
- decode an H.264 key frame with VideoToolbox, on the hardware decoder.

Apple's page on `com.apple.security.network.client` says that for TCP the
network entitlements "restrict only the initiation of a network connection,
not the flow of data". A UDP socket can be created, but sending was not tried.

- Evidence: spike runs `c-sandbox` and `b-xpc`, every need probe PASS, [com.apple.security.network.client](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.network.client).
- Confidence: confirmed (2026-12-08)

## The App Sandbox allows more than helper.sb

The App Sandbox profile, `/System/Library/Sandbox/Profiles/application.sb`
on 27.2.1, allows Mach lookups of 170 global names for every sandboxed app.
They include `com.apple.pasteboard.1`, `com.apple.windowserver.active` and
`com.apple.securityd.xpc`. It also allows `process-exec` under `/System` and
in the app's bundle, and reading much of the system. The file calls its rules
"Apple System Private Interface", subject to change without notice. In the
spike, the App Sandbox let the helper run `/usr/bin/true`, read `/etc/hosts`
and look up the window server and securityd. helper.sb denies all of these.

Whether a sandboxed helper can read the pasteboard was not tested: in the
session the spike ran in, no process reached a pasteboard, sandboxed or not.
The profile allows the lookup, and the App Sandbox has no entitlement that
takes it away.

- Evidence: `grep -c '(global-name "' application.sb` gives 170. Its lines 664, 718 and 377. Spike probes `exec-true`, `read-etc-hosts`, `mach-*` in runs `a-seatbelt` and `c-sandbox`. The app's own check `INFO app pasteboard`.
- Confidence: confirmed (2026-12-09): in a GUI login, the App Sandbox helpers of options B and C wrote to and read the pasteboard (the spike run after the move to core)

## An XPC service runs one process for all of the app's connections

An XPC service in the app bundle is of type Application, the only value that
Apple's page lists for `ServiceType`. `man xpcservice.plist` says each app
has one instance, and that a later connection from the app "will result in a
new connection to an existing service". In the spike, a second connection
reached the same process. All RDP sessions would then share one helper. The
man page also says that the system can end an idle service, and that it
starts again on the next message.

- Evidence: `man 5 xpcservice.plist`, [ServiceType](https://developer.apple.com/documentation/bundleresources/information-property-list/xpcservice/servicetype), spike probe `second-connection`.
- Confidence: confirmed (2026-12-08)

## XPC carries descriptors, IOSurfaces and Mach rights

`xpc_dictionary_set_fd`, `IOSurfaceCreateXPCObject` and
`xpc_dictionary_set_mach_send` are public in the 27.2 SDK, all available from
macOS 10.7. The spike sends both sockets, the surface and a send right in one
message, and the sandboxed service uses each. When the service calls
`abort()`, the pending reply is `XPC_ERROR_CONNECTION_INTERRUPTED`, the
connection's event handler sees one interruption, and the next message on
the same connection starts a new process.

- Evidence: the SDK's `xpc/xpc.h` and `IOSurface/IOSurfaceAPI.h`, spike run `b-xpc`, probes `crash-seen` and `after-crash`.
- Confidence: confirmed (2026-12-08)

## A URL bookmark from the app opens one folder to a sandboxed helper

A bookmark without security scope, made by the unsandboxed app and resolved
by the sandboxed helper, gives the helper that one folder. Before that, the
folder is denied. This is the documented way to share file access between
processes, named for "a launch agent or an XPC service". The private
`sandbox_extension_issue_file` works too, with the class
`com.apple.app-sandbox.read-write`. Under helper.sb a bookmark does not
resolve, and helper.sb allows only its own extension class. Ending the access
was not tested with a bookmark.

- Evidence: spike probes `share-before`, `bookmark-resolve`, `share-bookmark` and `share-extension`. [Share file access between processes with URL bookmarks](https://developer.apple.com/documentation/security/accessing-files-from-the-macos-app-sandbox).
- Confidence: confirmed (2026-12-08)

## The container belongs to the helper's code signature

Each sandboxed helper keeps a container in `~/Library/Containers/<bundle id>`
after it ends. Apple's page says that from macOS 14 the system ties a
container to the code signature, and asks the person before another identity
enters it. Five ad hoc rebuilds of the spike, each a new signature, all
started their helpers. Whether macOS showed a prompt was not watched.

- Evidence: [Accessing files from the macOS App Sandbox](https://developer.apple.com/documentation/security/accessing-files-from-the-macos-app-sandbox), section "Use files in your app's container". The spike's runs on 2026-12-08.
- Confidence: unknown (2026-12-08), for prompts after a new signature

## Hardened Runtime refuses the bundle's own library under an ad hoc signature

A helper with Hardened Runtime and an ad hoc signature does not start when it
links a library from `Contents/Frameworks` that is signed ad hoc too. dyld
says "mapping process and mapped file (non-platform) have different Team
IDs". This holds with and without a sandbox. The spike adds
`com.apple.security.cs.disable-library-validation` to get past it. Whether a
self-signed identity without a Team ID passes was not tested.

- Evidence: spike build without the key, every helper ended with SIGABRT. The dyld message from `tool-a`.
- Confidence: confirmed (2026-12-08)

## Notarization does not list the sandbox among its checks

Apple's notarization page asks for signed executables, Hardened Runtime, a
secure timestamp, no `get-task-allow`, and well-formed entitlements. It names
no check of the APIs that a program calls. Neither option was notarized here:
there is no Developer ID.

- Evidence: [Notarizing macOS software before distribution](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution).
- Confidence: unknown (2026-12-08)
