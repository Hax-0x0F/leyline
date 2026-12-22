# Leyline for macOS

The first slices of Leyline's macOS shell. It opens a workspace folder through
the Rust core, lets you browse it, edit its notes, and open a resource's SSH
access entry in a terminal tab and its web access entry in a web tab. **The
only thing it writes in a workspace is a note,** through the core, and it
moves notes to the Trash. Outside the workspace it keeps drafts of notes, its
own SSH known_hosts, the certificate keys that a person confirmed, each
resource's website data and, in the Keychain, each person's local state for
logins (no secret values). SSH and SFTP log in with a login from a vault
through the core ([Logins](docs/ssh-tab.md#logins-from-vaults)). It does not call Claude.

## Build and run

```sh
platform/macos/run.sh                          # build a release app and open it
platform/macos/run.sh -- -AppleLanguages '(pl)'  # in Polish
platform/macos/run.sh --debug                  # a Debug app that ui.sh can drive
platform/macos/run.sh --build-only             # build only
```

`run.sh` builds the core's adapter (`core/crates/leyline-ffi`) as a static
library, writes its Swift bindings with UniFFI (`scripts/build-core.sh`),
builds the terminal library libghostty-vt (`scripts/build-vt.sh`, see [SSH tab](docs/ssh-tab.md#ssh-tab)),
FreeRDP and the RDP helper ([RDP](docs/rdp.md#packaging)), builds the Swift package, wraps it in
`.build/Leyline.app` (or `.build/Leyline Debug.app`) with the bundled example
workspace, the vault, askpass and RDP helpers in `Contents/Helpers`, FreeRDP's libraries,
the app icon ([Icon/README.md](Icon/README.md): `Icon/Leyline.icon` compiled by `actool`),
and a signature ([Signing](#signing)), and opens it.

It needs:

- macOS 26 or later. Checked on macOS 27.2.1 with Xcode 27.2 (Swift 6.4.2) on
  2026-12-02.
- Xcode or its command line tools, for Swift 6.2 or later.
- Rust 1.100.1: rustup selects it from `core/rust-toolchain.toml`.
- The first build downloads the Rust crates in `core/Cargo.lock`, the
  pinned Zig toolchain and libghostty-vt sources, and FreeRDP's and OpenSSL's
  ([DEPENDENCIES.md](DEPENDENCIES.md)), which takes a few minutes. CMake and Ninja
  build FreeRDP. Apple silicon only for now.
- `uv`, which runs the script that checks the downloads' minisign signatures.

With no local settings the app has an ad hoc signature, so it runs only on
the computer that built it, as `com.example.leyline` (Debug:
`com.example.leyline.debug`). That is what CI and a first build do.

## Signing

Five values, each named in one place:

| Value | Where |
|---|---|
| Application ID | `LEYLINE_BUNDLE_ID`, read by [scripts/signing.sh](scripts/signing.sh); default `com.example.leyline`; Debug adds `.debug` |
| Signing identity | `LEYLINE_SIGN_IDENTITY`, read by the same script; default ad hoc |
| Release identity | `LEYLINE_RELEASE_SIGN_IDENTITY`, read by the same script and used only by `scripts/release.sh package --unnotarized` ([Builds for other people](docs/signing.md#builds-for-other-people)) |
| Provisioning profile | `LEYLINE_PROVISIONING_PROFILE`, read by the same script; optional, for quick unlock ([Signing](docs/signing.md#quick-unlock-and-the-provisioning-profile)) |
| Version | `VERSION`, `core/Cargo.toml` and `run.sh` (`Info.plist`); `scripts/release.sh` writes them |

Your own identity and bundle id never go into the repository: they come from
`platform/macos/local.env`, which Git ignores, or from the environment.
[Signing](docs/signing.md) says how to set them up and what changes for the
Keychain and Local Network. CI keeps the ad hoc signature.

## What works

- **File › New Workspace…**, **Open Workspace…** (⌘O), **Open Recent**,
  **Open Example Workspace** (a copy in Documents) and the workspace's
  commands ([making workspaces](docs/making-workspaces.md)).
  With no workspace open, the window offers them. Open workspaces reopen at the
  next start. **Close Workspace** (File menu or the row's menu) removes one.
- **Sidebar:** each workspace is a section, with its spaces, locations and
  resources, each under its [parent](docs/editing-objects.md#parents-and-links).
  The filter (⌥⌘F) narrows it by name, address, platform, category or id. A
  symbol with a VoiceOver label shows problems, and the details say them in words.
- **Overview:** selecting a space shows its name, description, front page
  (`notes/README.md`) as Markdown, notes, procedures, warnings from the check
  and recent events. A location narrows it to that location's resources.
- **Resource details:** kind, address, status, facts and intended state,
  links and parent, child resources, evidence, history, the procedures that name it or its
  platform, and every access entry with its host, port, route and login after
  inheritance, and **Connect** where it opens. Where each value comes from
  (level, field, file and line) is shown on demand: the ⓘ button next to it
  has a help tag, and a click or the keyboard opens it. A value that cannot be
  known, and a route that does not resolve, are shown as warnings in words.
  Logins show secret references, never a secret.
- **Reading tabs:** notes and procedures open in their own tabs, in one
  selectable AppKit text view with a line length of about 70 characters, and
  the procedure's effect, owner and resources. The text is built off the main
  thread. At most 5,000 parts (blocks and list items) are shown, so a note at
  the core's 1 MiB limit opens in about half a second, and a longer note says that
  it is cut. The front page in an overview shows its first 80 parts, with
  **Read All**.
- **Links in notes** ([editing notes](docs/editing-notes.md#links-in-notes)):
  a link to an object or a note opens a tab on a click, and never connects.
  Out-of-date paths and broken links are marked in words and fixed after a
  confirmation. **Insert Link…**, **Rename or Move…** and **Show Links to
  Fix** are in the menus. A click on a web or mail link asks first, naming the
  full destination. Other links, such as `file:` or `ssh:`, are plain text,
  and images and HTML are never loaded. Text is made safe after character
  references are decoded.
- **Open Quickly** (⌘K) searches every open workspace through the core and
  opens a resource, overview, note or procedure. Several words must all match.
  Each resource found is followed by its access entries, and an entry named in
  the query, by its id, label or protocol, comes first: "pve ssh" opens the
  SSH entry of `pve` ([ADR 0020](../../docs/adr/0020-main-window.md#opening-a-resource)).
- **Check report** (⇧⌘R, or the toolbar button that shows the counts as
  text) lists every problem by file, with its line, field, message and fix. A
  workspace with errors still opens, with unreadable files listed.
- **Settings** (⌘,) sets up the open workspace's vaults on this computer,
  the `bw` program and the automatic lock time ([Settings](docs/ssh-tab.md#settings)).
- **Reasons:** no access entry and "Not checked" say why, also in the overview
  table (with **Add**). A tab that is down has a mark and a dashed colour bar.
- Every string is in English and Polish
  ([Localizable.xcstrings](Sources/Leyline/Resources/Localizable.xcstrings)).
  Check problems: [Problems.xcstrings](Sources/Leyline/Resources/Problems.xcstrings), keyed by the core's text ids.

A resource's details, an overview and a document that a click opens share
one **preview tab** (title in italics), which the next one replaces. Typing or
a double click keeps a document ([ADR 0033](../../docs/adr/0033-main-window-layout-and-look.md#2-tabs-one-preview-tab-and-tabs-that-stay-for-sessions-and-documents)).
Sessions have tabs of their own, restored at launch without connecting. Only
the focused window's selected tab has the accent colour.

The session area holds one or more tab groups side by side (ADR 0020, Layout),
each with its own tab bar, in a split view with thin draggable dividers (HIG,
*Split views*). Dragging a tab about three points starts a drag (HIG, *Drag and
drop*): onto another group's tab bar or the middle of its content moves it
there, onto the leading or trailing quarter of a group makes a new group on that
side, and the group shows where it would go. The Window menu has the same as
commands: **Move Tab to New Group** (⌃⌘T, as Xcode's New Editor), **Move Tab to
Previous Group** and **Next Group** (⌃⌥⌘[ and ⌃⌥⌘], which make a new group at
the end when there is none) and **Move Focus to Previous Tab Group** and **Next
Tab Group** (⌥⌘[ and ⌥⌘]). Xcode's focus key, ⌥⌘`, is the system's Focus window
drawer (HIG, *Keyboards*), so it is not used. A tab's context menu has the move
commands too. A group that loses its last tab closes. Only the group with focus
shows the accent colour. A click in a group, or the keyboard moving into it,
gives it focus, and the tree follows its selected tab. Show Next and Previous
Tab move within the focused group. Opening something that already has a tab goes
to that tab in whichever group it is. VoiceOver reads each group as "Tab Group 2
of 3" and its bar as "Tabs in Tab Group 2". Closing the window quits the app.
See also [a workspace without
spaces](docs/editing-objects.md#a-workspace-without-spaces).

## What does not work yet

RDP sessions in a tab (the helper and its Swift client exist, [RDP](docs/rdp.md)), WinBox and
connector sessions, routes, editing other objects, filling web logins over plain
HTTP, Claude, git operations and `.leyline` workspaces, the right panel, favourites, tab groups
above and below each other, and the reading layout. Their menu items are not shown.
Reference-style links and links in procedures are not clickable, and Insert Link has no shortcut
(⌘K is Open Quickly). A workspace is read once when it opens, and again after a save. Reopen it
to see other changes on disk.

## Layout

```text
Package.swift          the Swift package
run.sh                 build and open
Icon/                  the app icon: SVG layers, the Icon Composer document, build and render scripts
local.env.example      the template for local.env (signing identity, bundle id)
Sources/LeylineFFIC/   module map for the C header that UniFFI writes
Sources/LeylineFFI/    the Swift bindings that UniFFI writes (Git ignores them)
Sources/LeylineKit/    logic without AppKit: Markdown blocks, safe text, the sidebar filter, the order
                       of Open Quickly, OpenSSH's and sftp's arguments, host keys, session outcomes,
                       the Telnet connection, the VNC link and the rules of the Settings window
Sources/LeylineTerminal/ the terminal: libghostty-vt, its AppKit view and the PTY
Sources/LeylineRDP/    an RDP session's app side: the helper, surfaces, reconnection, clipboard
Sources/CGhosttyVT/    module map for libghostty-vt's C headers
Sources/LeylineKit/WebTrust.swift  the web tab's rules: certificate keys,
                       trust decisions, origins, the loopback rule, stores
Sources/Leyline/       the app: AppKit window, sidebar, tabs and menus;
                       SwiftUI for the detail views; LoginsHub and
                       SSHLoginFlow for logins from vaults; Settings
Tests/LeylineKitTests/ Swift tests, also through the core on the example
Tests/LeylineRDPTests/ the RDP session against a stand-in helper (Tests/LeylineRDPTestHelper)
Tests/LeylineTests/    tests of the app's own logic: reading text, values
fixtures/              the synthetic example workspace
scripts/               signing.sh (signing settings), check-macos.sh, build-core.sh, build-vt.sh (with minisign_verify.py),
                       build-freerdp.sh, ui.sh, uitool.swift, ui-notes.sh, ui-procedures.sh, ui-ssh.sh, ui-web.sh,
                       web_lab.py, ui-terminal.sh, telnet_lab.py and logins-e2e.sh
DEPENDENCIES.md        versions and licences of the terminal library, FreeRDP and OpenSSL
```

`scripts/check.sh` builds and tests the package on macOS when Swift is
available, and checks that a release build does not contain the Debug
automation below. On Linux it skips this step.

## Topics

| Page | Covers |
|---|---|
| [Editing notes](docs/editing-notes.md) | the note editor, saving, drafts, the Trash and conflicts; [procedures](docs/editing-procedures.md) |
| [Editing spaces, locations and resources](docs/editing-objects.md) | the forms for spaces, locations, resources and access entries, deleting them with Undo, refusals, secrets and conflicts; the example's copy. [Making workspaces](docs/making-workspaces.md): New Workspace, a clone, Rename and Remove |
| [Editing `.leyline` files](docs/editing-leyline-files.md) | opening a `.leyline` file, saving in it, Save a Copy, conflicts and deleting notes |
| [Git workspaces](docs/git-workspaces.md) | choosing git, the status line, commits and fetch by themselves, the git window, push, pull, merge conflicts and the rename git recorded |
| [SSH tab](docs/ssh-tab.md) | the terminal tab, logins from vaults, settings, SFTP, Telnet and VNC |
| [Web tab](docs/web-tab.md) | web panels in a space's own web store |
| [RDP](docs/rdp.md) | the RDP helper, its sandbox, packaging, signing and the Swift client |
| [Quick unlock](docs/quick-unlock.md) | unlocking a vault with Touch ID: its rules, screens and checks by hand |
| [Signing](docs/signing.md) | `local.env`, the identity, bundle id and provisioning profile, and what the person sees when they change |
| [Driving the Debug app](docs/debug-driving.md) | the Debug-only control channel used by tests, with the [session loop tests](docs/session-loops.md) |
