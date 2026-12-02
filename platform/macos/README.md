# Leyline for macOS

The first slice of Leyline's macOS shell. It opens a workspace folder through
the Rust core and lets you browse it. **It only reads:** it makes no
connections, uses no secrets, does not call Claude and writes nothing.

## Build and run

```sh
platform/macos/run.sh                          # build a release app and open it
platform/macos/run.sh -- -AppleLanguages '(pl)'  # in Polish
platform/macos/run.sh --debug                  # a Debug app that ui.sh can drive
platform/macos/run.sh --build-only             # build only
```

`run.sh` builds the core's adapter (`core/crates/leyline-ffi`) as a static
library, writes its Swift bindings with UniFFI
(`scripts/build-core.sh`), builds the Swift package, wraps it in
`.build/Leyline.app` (or `.build/Leyline Debug.app`) with the bundled example
workspace and an ad hoc signature, and opens it.

It needs:

- macOS 26 or later. Checked on macOS 27.2.1 with Xcode 27.2 (Swift 6.4.2) on
  2026-12-02.
- Xcode or its command line tools, for Swift 6.2 or later.
- Rust 1.100.1: rustup selects it from `core/rust-toolchain.toml`.
- The first build downloads the Rust crates in `core/Cargo.lock`.

The app has an ad hoc signature, so it runs only on the computer that built
it. The bundle ids (`com.example.leyline`, `com.example.leyline.debug`) are
placeholders until there is a signing identity.

## What works

- **File › Open Workspace…** (⌘O) opens a workspace folder, **Open Recent**
  lists recent ones, and **Open Example Workspace** opens the synthetic
  example in [fixtures/example-workspace](fixtures/example-workspace). With no
  workspace open, the window offers both. Open workspaces reopen at the next
  start. **Close Workspace** removes one from the window.
- **Sidebar:** each workspace is a section, with its spaces, locations and
  resources. The filter (⌥⌘F) narrows it by name, address, platform, category
  or id. A symbol with a VoiceOver label shows problems from the check;
  the details say them in words.
- **Overview:** selecting a space shows its name, description, front page
  (`notes/README.md`) as Markdown, notes, procedures, warnings from the check
  and recent events. A location narrows it to that location's resources.
- **Resource details:** kind, address, status, facts and intended state,
  links and parent, evidence, history, the procedures that name it or its
  platform, and every access entry with its host, port, route and login after
  inheritance. Where each value comes from (level, field, file and line) is
  shown on demand: the ⓘ button next to it has a help tag, and a click or the
  keyboard opens it. A value that cannot be known, and a route that does not
  resolve, are shown as warnings in words. Logins show secret references,
  never a secret.
- **Reading tabs:** notes and procedures open in their own tabs, in one
  selectable AppKit text view with a line length of about 70 characters, and
  the procedure's effect, owner and resources. The text is built off the main
  thread. At most 5,000 parts (blocks and list items) are shown, so a note at
  the core's 1 MiB limit opens in about half a second; a longer note says that
  it is cut. The front page in an overview shows its first 80 parts, with
  **Read All**.
- **Links in notes:** only web and mail links are links. A click asks first,
  naming the full destination, and says when a link is not HTTPS. A link whose
  text looks like another address shows its destination after it. Other
  links, such as `file:` or `ssh:`, are plain text. Images and HTML are never
  loaded. Text is made safe after character references are decoded, so
  `&#x202E;` and similar characters cannot reorder or hide text.
- **Open Quickly** (⌘K) searches every open workspace through the core and
  opens a resource, overview, note or procedure. Several words must all match.
- **Check report** (⇧⌘R, or the toolbar button that shows the counts as
  text) lists every problem by file, with its line, field, message and fix.
- A workspace with errors still opens. Files that cannot be read are listed
  with their problems.
- Every string is in English and Polish
  ([Localizable.xcstrings](Sources/Leyline/Resources/Localizable.xcstrings)).
  Problem messages come from the core and stay in English.

Overviews and resources share one tab that follows the sidebar, so the window
shows the tree and one tab by default. Each note or procedure gets its own
tab. Selection is subtle: the selected tab has the button's neutral bezel, the
accent colour marks it only while the window has focus, and the sidebar draws
its selection without the accent fill. Closing the window quits the app. A
workspace without spaces opens with its check report.

## What does not work yet

Connections and sessions, editing, secrets and vaults, Claude, git and
`.leyline` workspaces, the right panel, favourites, several tab groups and
dragging tabs, the reading layout, and settings. Their menu items are not
shown. A workspace is read once when it opens; reopen it to see changes on
disk.

## Layout

```text
Package.swift          the Swift package
run.sh                 build and open
Sources/LeylineFFIC/   module map for the C header that UniFFI writes
Sources/LeylineFFI/    the Swift bindings that UniFFI writes (Git ignores them)
Sources/LeylineKit/    logic without AppKit: Markdown blocks, safe text, the
                       sidebar filter, the order of Open Quickly
Sources/Leyline/       the app: AppKit window, sidebar, tabs and menus;
                       SwiftUI for the detail views
Tests/LeylineKitTests/ Swift tests, also through the core on the example
Tests/LeylineTests/    tests of the app's own logic: reading text, values
fixtures/              the synthetic example workspace
scripts/               build-core.sh, ui.sh and uitool.swift
```

`scripts/check.sh` builds and tests the package on macOS when Swift is
available, and checks that a release build does not contain the Debug
automation below. On Linux it skips this step.

## Driving the Debug app (Debug builds only)

The Debug app can be looked at and driven without a person, for development.
**Release builds contain none of this:** it is compiled only with `DEBUG`.

First check the session: `scripts/check-ui-env.sh` (in the repo root) reports
whether the console session is yours, the screen is unlocked, sleep is
prevented, and the process chain has Accessibility and Screen Recording. Its
exit status is the number of required checks that failed.

```sh
platform/macos/run.sh --debug --build-only
S=platform/macos/scripts/ui.sh
$S launch --open-example --select <space id>   # or --open <folder>, --document <path>,
                                               # --appearance dark, --palette <query>
$S select <object id>          # select a sidebar item and open it
$S open document spaces/lab/notes/backups.md
$S open overview lab           # or: resource <file>, report
$S palette router              # Open Quickly with a query; palette-open opens the first
$S filter rack
$S appearance dark             # light, dark or system
$S snapshot overview           # the app renders its own windows to PNG
$S snapshot overview --window  # real captures of this app's windows
$S state                       # or: reading (whether a reading tab has loaded)
$S ax tree 8                   # the app's accessibility tree
$S ax press toolbar.check      # AXPress by identifier
$S quit
```

- **Requests** are distributed notifications whose name carries a channel
  made from this checkout's path. `run.sh --debug` writes the channel into the
  Debug bundle's `Info.plist`, so two checkouts never drive each other's app.
  **The channel only keeps checkouts apart; it is not access control:** any
  process of this user can post to it. The app answers in
  `.build/ui/bridge.log`, and `ui.sh` prints the lines.
- **The log holds names from the open workspace,** such as tab titles and
  Open Quickly queries. Git ignores it, and the app empties it each time it
  starts. Do not open a real workspace in the Debug app if that matters.
- **Snapshot names** are plain file names (letters, digits, `.`, `_`, `-`);
  the app and `ui.sh` refuse anything else.
- **Snapshots** are written to `.build/ui/snapshots/`. Without `--window`,
  the app renders its views itself: this needs no permission, but misses
  Liquid Glass and the sidebar selection, which the window server draws. With
  `--window` and Screen Recording granted, `screencapture -x -o -l` captures
  only this app's windows, found by its PID and their window ids. It never
  captures the whole screen or another app. Without the permission it falls
  back to rendering, and says so.
- **Accessibility:** `ax` reads and presses elements of this app only, by its
  PID, found by the exact bundle path. It never posts keyboard or mouse
  events. Important controls have stable identifiers: `sidebar.tree`,
  `sidebar.filter`, `tabs.bar`, `tab.<n>`, `toolbar.check`, `palette.field`,
  `palette.results`, `report.list`, `overview`, `resource.details`,
  `resource.access.<id>`, `reading.document`, `welcome.open` and
  `welcome.example`.
