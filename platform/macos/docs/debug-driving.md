# macOS: driving the Debug app

Part of [Leyline for macOS](../README.md).

## Driving the Debug app (Debug builds only)

The Debug app can be looked at and driven without a person, for development.
**Release builds contain none of this:** it is compiled only with `DEBUG`.

First check the session: `scripts/check-ui-env.sh` (in the repo root) reports
whether the console session is yours, the screen is unlocked, sleep is
prevented, and the process chain has Accessibility and Screen Recording. Its
exit status is the number of required checks that failed.

`ui.sh launch` runs [`launch-guard.sh`](../scripts/launch-guard.sh) first
([ADR 0027](../../../docs/adr/0027-approvals-in-herdr-gui-loops.md)). It needs
`--logins-state` and `--open` or `--open-example`, and absolute paths under
`.build/ui` or `$TMPDIR/leyline-ui-*`.

The app stays behind the person's work. `open -g` is not enough: with
`--ui-test` the app does not activate itself at launch, does not select
items in the Finder, and puts every window at level -1, under the ordinary
windows of all other apps (`AppActivation` in `SSHLocal.swift`). The AX tree,
the debug channel and `snapshot --window` (by window id) still reach them. The
exceptions are `web-paste` and `web-focus`, which activate the app (a page
takes focus only in the key window), so a loop that uses them takes the
keyboard from the person.

```sh
platform/macos/run.sh --debug --build-only
S=platform/macos/scripts/ui.sh
$S launch --open-example --logins-state "$PWD/platform/macos/.build/ui/logins.json" \
  --select <space id>          # or --open <folder>, --document <path>,
                               # --appearance dark, --palette <query>
$S select <object id>          # select a sidebar item and open it
$S open document spaces/lab/notes/backups.md
$S open overview lab           # or: resource <file>, report
$S palette router              # Open Quickly with a query; palette-open opens the first
$S filter rack
$S appearance dark             # light, dark, light-contrast, dark-contrast or system
$S snapshot overview           # the app renders its own windows to PNG
$S snapshot overview --window  # real captures of this app's windows
$S state                       # or: reading (whether a reading tab has loaded)
$S ax tree 8                   # the app's accessibility tree
$S ax press toolbar.check      # AXPress by identifier (see below for -25205)
$S quit
```

- **Requests** are distributed notifications named after the Debug app's
  bundle id and a channel made from this checkout's path
  (`<bundle id>.<channel>.request`). `run.sh --debug` writes the channel into
  the Debug bundle's `Info.plist`, so two checkouts never drive each other's
  app, and `uitool post` reads the bundle id from that app, so it is defined
  only in [scripts/signing.sh](../scripts/signing.sh).
  **The channel only keeps checkouts apart; it is not access control:** any
  process of this user can post to it. The app answers in
  `.build/ui/bridge.log`, and `ui.sh` prints the lines. An answer that
  starts with `error` ends a command that waits for a line of its own, such
  as `web-focus`, at once: `ui.sh` prints it and exits with status 1.
- **The bridge answers Leyline's own questions as a person would.**
  `alert-press`, `alert-field`, `logins-picker`, `ssh-login` and `web-login`
  confirm bindings and emergency access, type into a vault's unlock field,
  choose logins and approve login windows, also one that Leyline filled from
  a vault. Since any process of this user can post to the channel, any such
  process can approve a login in a Debug build. Never unlock a real vault or
  open a real workspace in the Debug app. A release build has none of this.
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
  PID, found by the exact bundle path. `ax tree` prints a value shorter than
  600 characters (a wrapped state, a warning); a text area's, shorter than 80. It never posts keyboard or mouse
  events. Important controls have stable identifiers: `sidebar.tree`,
  `sidebar.filter`, `tabs.bar`, `tab.<n>` (the first tab group's; a later
  group `g`, from 0, has `tabgroup.<g>`, `tabs.bar.<g>` and `tab.<g>.<n>`),
  `sessions.area`, `toolbar.check`, `palette.field`,
  `palette.results`, `report.list`, `overview`, `resource.details`,
  `resource.access.<id>`, `reading.document`, `note.place`, `note.edit`,
  `note.save`, `note.cancel`, `note.editor`, `note.trash`, `note.warning`, `newNote.space`, `newNote.title`,
  `welcome.open` and `welcome.example`. Pages: `overview.newNote`, `overview.newResource`,
  `overview.defaults`, `overview.events` (only while there are events), `resource.newNote`,
  `resource.note.<path>`, `resource.addAccess`, `object.copyIdentifier`, `note.hint` and
  `sidebar.newNote`.
- **`ax press` and -25205:** AXPress on the Settings bw folder confirmation
  (`settings.bw.folders.confirm`) answered -25205
  (`kAXErrorCannotComplete`), yet the removal ran (`settings bw folders
  removed=1 failed=0`; GUI round 5b, O2). Likely, not proven: the press
  closes the confirmation, and the element that took the call is gone
  before the app replies. On -25205 `ax press` looks for the element again
  for up to 2 s: when it is gone, it prints `pressed <id> (it closed; …)` and
  exits 0; when it is still there, it fails as before. Check the app's own
  log line for what the press did.
- **Tab groups:** `ui.sh groups` lists the groups, left to right, with
  each group's tabs and a `*` on its selected tab, and which group has focus.
  `group-move new|next|previous` runs Move Tab to New, Next or Previous
  Group, `group-focus next|previous` moves the focus, `group-select <group>
  <tab>` selects a tab by its place (both from 1), and `group-drop <group>
  leading|trailing|center|bar:<n>` drops the active tab there as a drag that
  ends there would. The drag itself (the mouse and the drop highlight) is not
  driven. `ui-web.sh` step 6 uses them.
- **Editing notes:** `ui.sh new-note`, `edit`, `editor` (its state),
  `editor-set <text>`, `editor-append <text>`, `save`, `cancel-edit`,
  `trash`, `drafts` and `window-close` drive the editor.
  The clicks, the links and the notes loop test (`scripts/ui-notes.sh`) are in
  [editing notes](editing-notes.md#driving-the-editor-in-the-debug-app).
- **Alerts and sheets:** `ui.sh alert` prints one line for every open
  alert and sheet of every window, then `alert done count=<n>`, or `alert
  none`. A line gives the title, `text=` (the informative text) and
  `facts=[…]`, the labels of the accessory view in the order shown (host key
  and binding facts, fingerprints; typed fields are left out), the buttons,
  then `sheet=<number> window=<identifier>`, `tab=` when the flow that asked
  named its tab (SSH and web connections), and `state=`: `shown` (it can be
  answered), `covered` (a sheet of its own is on top) or `waiting` (its
  window shows another sheet first: a window shows one sheet at a time, so
  each tab's question waits its turn). Settings' SwiftUI confirmations and
  sheets shown without `Alerts.run` are read from their views: title and
  labels, no informative text. Loops that look for a fact grep the whole
  output. `alert-press <n> [sheet]` presses button `n` (from 0) and
  `alert-field <text> [sheet]` fills the text field, of the one shown sheet
  or of the sheet named; with several shown, or none, they answer `error`
  with the list.
- **Quit and Close:** `ui.sh quit` and `window-close` first check for open
  sheets (every window for `quit`, the main window and app-modal alerts for
  `window-close`). A window with a sheet ignores Close without a word, so
  they answer `error … blocked by: <list>` and exit 1 instead. Otherwise they
  wait until the app ends, or until it asks (`quit asked: <list>`), and fail
  after 10 s with a message if neither happens.
- **Editing spaces and resources:** `ui.sh object-edit`, `object-state`
  (the form's path, whether it is editing, has changes or is saving, the
  pointers of changed fields, problems and suspected secrets, the access
  entries' ids, and the tab's title and edited mark), `object-set <pointer>
  <value>` (a login is `none`, `personal:<slot>` or `shared:<user>`),
  `object-command-i` (File › Edit… by
  Command-I), `note-info` (More › Info of the selected note), `object-add-access <protocol>`, `object-remove-access <n>`,
  `object-add-defaults <protocol>`, `object-save`, `object-cancel`,
  `object-new-space`, `object-new-resource` (each opens the form at once;
  `object-set /name <text>` and, for a resource, `/space <folder>` fill it),
  `object-menu <object id>` and
  `object-menu-run <object id> <n>` (a sidebar row's New and Edit items), and
  `object-validate <command>` (whether File › New Space…, New Resource…,
  Edit… is enabled, and its tooltip); [parents and
  links](editing-objects.md#driving-parents-and-links) and [locations and deletion](editing-objects.md#driving-locations-and-deletion). The log names pointers, never field values. Identifiers: `object.place`, `object.edit`, `object.save`, `object.cancel`, `object.form`, `object.notice`,
  `object.problems`, `object.field.<pointer>`, `object.problem.<pointer>`,
  `object.secret.<pointer>`, `object.access.<n>`, `object.access.<n>.remove`,
  `object.access.add`, `object.defaults.add`, `object.login.<pointer>.*`,
  `object.workspace`, `object.field.space`, `object.sheet`, `object.info`,
  `session.overlay`, `session.connect`, `session.close`, `session.cancel` and `sidebar.newSpace`,
  `sidebar.newResource`, `sidebar.editSpace`, `sidebar.editResource`.
- **Procedures** are driven with the `procedure-*` commands, and
  `scripts/ui-procedures.sh [en|pl]` is their loop test
  ([editing procedures](editing-procedures.md#driving-procedures-debug-builds-only)).
- **The spaces and resources loop test,** `scripts/ui-objects.sh [en|pl]`,
  copies the example workspace to `.build/ui/objects-test-<language>`, adds a
  synthetic generated resource and one that does not pass its checks,
  launches the app (in English by default), and checks the files on disk while it changes a resource (one
  changed line), adds an access entry, creates a resource from the sidebar's
  context menu and a space from the File menu (each written only at its
  first Save), cancels a new resource and checks that it left no file, is
  refused a form for the
  generated and the unchecked file, places invalid values at their field,
  asks about a suspected secret at each save without saving it, reloads and
  reapplies after a change on disk, keeps a form's tab when the sidebar
  selects another row, asks when a tab with changes closes, and, after a
  relaunch with a file that schema v0 does not know, dims the commands with
  the reason. It prints `PASS: editing spaces and resources`.
- **Making workspaces:** `ui.sh new-workspace` opens File › New Workspace…'s
  panel, and `new-workspace-choose <folder> <name>` answers it with the
  panel's own check for a taken name, then ends the sheet, because AppKit
  refuses the panel's `ok(_:)` from code. `new-workspace-cancel` closes it.
  `open-folder <folder>` opens a folder as Open Workspace… does, and
  `open-example` runs Open Example Workspace. Folders must be under
  `.build/ui` or `$TMPDIR/leyline-ui-*`. With `--ui-test` the example's copy
  goes to `.build/ui/documents`, or to the folder that `--example-folder`
  names. Identifiers: `welcome.new`, `welcome.open`, `welcome.example`,
  `workspace.newSpace` and `newWorkspace.name`; the kind sheet's
  `newWorkspace.kind.repository`, `.clone`, `.file`, `newWorkspace.continue`
  and `newWorkspace.cancel`; `remote.url`, `remote.host`, `clone.cancel`,
  `renameWorkspace.name`, and the workspace row's `sidebar.renameWorkspace` and
  `sidebar.removeWorkspace` (`ui.sh object-menu-run <workspace id> <title>`). The action `workspace-command` with `value=rename`,
  `remove`, `make-git` or `add-remote` runs that File command for the
  workspace in front, if it is enabled. `git-key-next` stands in for the key
  panel of a clone too. [Next step loop](editing-objects.md#a-workspace-without-spaces),
  [making workspaces](making-workspaces.md).
- **The workspace loop test,** `scripts/ui-workspace.sh [en|pl]`, works in
  `$TMPDIR/leyline-ui-workspace-<language>`, outside the repository (a folder inside one is not offered Make It a Git Repository). It opens the example twice and checks that the
  second open finds the same copy, that a folder of the copy's name that is
  not the copy is left alone, and that the example in the app bundle is
  unchanged. It makes a workspace with New Workspace… and adds a space and a
  resource, is refused a taken name, and makes workspaces of an empty folder
  and of one with other files, which stay as they were. Cancel writes
  nothing. With git and a stand-in ssh it also covers ADR 0030: a new
  repository, Make It a Git Repository, Add Remote… with the first push, a
  clone, a refused clone, a `.leyline` file, Rename and Remove. It prints
  `PASS: ui-workspace (<language>)`.
- **The slot loop test,** `scripts/ui-slots.sh [pl|en]`, walks a slot on
  first run (issue #76) against a disposable SSH server in Docker, as
  `ui-ssh.sh` does, with the example's copy and an empty `--logins-state`
  file in `$TMPDIR/leyline-ui-slots.*`. It checks that the copy's logins
  open, makes a space whose SSH defaults name slot `admin` and a resource in
  it, and connects: the picker names the slot and opens its sheet, the
  slot is set up with a synthetic key, the first use asks once and logs in
  with one attempt, the second does not ask, and another key asks again.
  It prints `PASS: a slot on first run (<language>)` and the paths of its
  screenshots.
- **The routes loop test,** `scripts/ui-routes.sh [pl|en]`, as `ui-slots.sh` (issue #78): fw01's external route
  is refused with what to change; nas01 (the lab's `direct` route) and the bastion (its own), pointed at the server in
  the app, connect in one attempt. It prints `PASS: the example's direct route on first run (<language>)`.
- **Connecting from the sidebar** (issue #99): `ui.sh sidebar-hover`, `sidebar-buttons`, `sidebar-press`,
  `sidebar-menu(-run)`, `sidebar-layout`, `sidebar-scroll` (see `ui.sh`); loop test `scripts/ui-sidebar.sh`.
- **The SSH tab:** `ui.sh sidebar-open <object id>` opens a resource row as Return and a double click do,
  `ssh-open <file> <access>` opens an access entry, `new-tab` runs Session › Open in New Tab for the selected
  session or resource,
  `ssh-login [user] [method]` fills in the manual login form (only shown
  when logins cannot be opened), `logins-picker <row> [user] [password]`
  chooses in the picker (`typed-here`, `key:<fp>`,
  `entry:<id>` or `unlock:<vault>`; the password is never logged), `logins-lock`
  locks as a screen lock does, and `ssh-state`,
  `ssh-screen`, `ssh-type <text>`, `ssh-key <key>`, `ssh-resize <w> <h>`,
  `ssh-disconnect`, `ssh-reconnect` and `sessions` drive and read the session.
  **`ssh-screen` writes the visible terminal to the bridge's log,** so never
  use the Debug app for a real session. Identifiers: `ssh.terminal`, `ssh.bar`, `ssh.state`, `ssh.target`,
  `ssh.connect`, `ssh.logInAs`, `ssh.disconnect`, `sidebar.connectWith`, `access.<id>`, `access.<id>.logInAs`
  (a row's context menu; `sidebar.logInAs` is the submenu of several Log In As… items) and `sidebar.access.<resource id>.<access id>` (a row's buttons; `….connectWith` is the one button of a narrow row, and `ui.sh sidebar-width <points>`, `sidebar-fit <object id>` and `sidebar-compact-menu <object id>` narrow the sidebar and read how a row fits). `ssh-log-in-as
  <file> <access>` opens an entry as its Log In As… in the context menu does, and `ssh-tab-log-in-as` is
  Session › Log In As… on the selected tab.
- **Settings:** `ui.sh settings-open`, `settings-state` (each vault, its
  state and mapping, the minutes and the `bw` check), `settings-map-kdbx
  <vault> <path> [key file]` (the sheet's Save, without the open panel),
  `settings-remove <vault>`, `settings-minutes <n>` and `settings-close`;
  for the Logins pane, `settings-pane vaults|logins`, `settings-slots-state`
  (each slot, its state, login and separate logins, and the slot whose
  sheet is open), `settings-slot-key <slot> <user> <fingerprint> [resource
  file]` and `settings-slot-entry <slot> <user> <vault> <id> <field>
  [resource file]` (the sheet's Save; the answer comes once the slot is
  saved, and the panes are read again after it) and `settings-slot-remove
  <slot> [resource file]`; `settings-slot-edit <slot>` opens a slot's sheet
  and `settings-slot-escape` sends Escape to the open sheet. Logins pane identifiers: `settings.logins`,
  `settings.slot.<slot>` with `.status`, `.edit`, `.remove` and `.separate`,
  `settings.slot.editor.*` and `settings.slots.notice`.
  Identifiers: `settings.window`, `settings.form`, `settings.workspace`,
  `settings.vault.<vault>` with `.status`, `.edit` and `.remove`,
  `settings.editor.*`, `settings.notice`, `settings.bw.path`,
  `settings.bw.suggested`, `settings.bw.status`, `settings.minutes` and
  `settings.minutes.stepper`.
- **The SSH loop test,** `scripts/ui-ssh.sh`, starts a disposable OpenSSH
  server in Docker (prototype 5's image `leyline-p5-sshd:local`, built if it
  is missing, in a local Docker context, `orbstack` by default) that listens on
  127.0.0.1 only, with synthetic accounts, passwords and keys made for the
  run. It launches the app with its own known_hosts folder, a synthetic SSH
  agent and logins in memory, never the person's, and checks: a route refused;
  Connect in the resource's details; the first-use fingerprint confirmation, then the picker and a password typed in it, with exactly
  one attempt on the server; Polish and wide text and a resize that the
  server sees; disconnect and reconnect; a wrong password that stops after
  one attempt; an agent key that the workspace suggests, confirmed with one
  click, where only that one of two keys reaches the server; a paused server after the key was confirmed, which says it cannot
  be reached and connects again once it answers; closing a connected tab,
  which leaves no OpenSSH process, connection folder or open record; a
  second tab of the entry from Open in New Tab, with its own login, its own
  connection folder and its own attempt, side by side in a second tab group,
  plain Open going to the tab active last, and closing it ending only its
  session; an
  expected fingerprint that does not match; a changed host key, a hard stop
  with no attempt; the session records, and no password in the bridge's log;
  Open Quickly opening the access entry, which connects with the bound key without asking (run after the agent key and before
  the fingerprint and host key steps, since the changed host key would stop it); then, after relaunching with a
  changed workspace, a changed port asked as a changed address, an expected
  fingerprint added after a confirmation, a hard stop; closing the
  workspace, closing the window and quitting with a session open, which ask
  first; and a login from a vault set up in Settings: the KDBX alias listed as
  not set up and the picker saying so, a relative path refused, the
  synthetic KDBX fixture mapped, the automatic lock time set and refused out
  of range and the stepper reporting the minutes to accessibility, the vault unlocked, the binding confirmed, one attempt with the
  vault's password through the askpass helper, and removing the mapping,
  which drops the binding; and a personal login slot set up in Settings:
  listed as not set up, the picker's offer to set it up opening the Logins
  pane's sheet, Escape and Cancel closing the sheet with the app still
  running, a user name with a space refused, alice's key saved for the
  slot, the sheet's own Save closing it, the binding confirmed with one
  click and one attempt with only that key, another key that drops the
  binding and asks again, and removing the slot; and emergency access: an
  emergency entry refused for auto with a text that names Session › Log In
  As…, which opens the picker, the KDBX entry chosen after unlocking, the
  emergency screen, the confirmation with the mark, one attempt, the
  reminder and a record with `emergency=true`, and a second use that
  shows the emergency screen again without the binding; then the same
  entry in the picker of another resource's entry (opened with its Log In
  As…), which is an ordinary row there: the ordinary binding, no
  emergency screen and `emergency=false`. It removes the
  container, the agent and its files at the end, also after a failure, and
  prints `PASS: SSH tab`. [`ui-ssh-login.sh`](ssh-tab.md#the-login-loop-test) covers logins that cannot work.
- **The terminal protocols loop test,** `scripts/ui-terminal.sh [en|pl]`, starts
  prototype 5's SSH server on 127.0.0.1 with sshd's built-in SFTP turned on
  for the run, and [telnet_lab.py](../scripts/telnet_lab.py), a synthetic Telnet
  server, in a `python:3-alpine` container that publishes no port and is
  reached at its own address, as the web loop's panel. It launches the app
  with `--no-external-apps`, so Screen Sharing is never started, and logins
  in memory, and checks:
  SFTP's first use with the host key, then the picker, one password attempt, the `sftp>`
  prompt and the server's SFTP subsystem, and its end recorded as a working
  session (`ended`, the bar says Disconnected); in that session, the
  terminal's palettes following light and dark, their Increase Contrast variants
  under `settings-terminal contrast on|off`, the theme, size and font of
  Settings › Terminal changing the open terminal and its PTY's size, and
  screenshots (`settings-terminal theme|font|size <value>`,
  `settings-terminal-state`, `settings-terminal-sample`, which shows synthetic
  colour output, and `settings-pane terminal`); an expected fingerprint that does
  not match, a hard stop with no attempt; Telnet's warning, where Cancel makes
  no connection; after Connect Anyway, a login typed by the person, the
  terminal type, an unknown option refused, the window size and a resize that
  the server sees, and the end when the server closes; VNC's question, where
  Cancel opens nothing and Open gives a link with only the host and port; the
  session records; and no password in the bridge's log. It removes both
  containers and its files at the end, also after a failure, and prints
  `PASS: SFTP, Telnet and VNC`.
- **The web tab:** `ui.sh ssh-open <file> <access>` opens a web entry too.
  `web-state`, `web-consent` (the button on the tab's panel), `web-reload`,
  `web-back`, `web-new-tab` (Session › Open in New Tab), `web-login [user]
  [password]` (fills the HTTP login form; the password is never logged),
  `web-paste <text> <element id>` (activates the app and its window, which a page needs to take focus; focuses the element
  and sends ⌘V through the main menu, then puts the pasteboard back) and
  `web-stores-remove` drive and read it. **`web-js <script>` runs a script in
  the page, as the page's own script, and writes its result to the bridge's
  log,** so never open a real panel in the Debug app. Launch flags:
  `--web-state-dir <folder>` for the confirmed keys and `--web-store-salt
  <text>` for stores of the run's own. Identifiers: `web.bar`, `web.back`,
  `web.forward`, `web.reload`, `web.security`, `web.address`, `web.message`,
  `web.panel`, `web.panel.button`, `web.view`, `web.login.user` and
  `web.login.password`.
- **The RDP tab:** `ui.sh ssh-open <file> <access>` opens an RDP entry too.
  `rdp-state` (state, user, switches, the picture's size and the bar's
  words), `rdp-connect`, `rdp-disconnect`, `rdp-stop-sharing`, `rdp-share
  clipboard-on|clipboard-off|folder-off | folder <path>` (the switches for
  the next connection, as the open panel's choice; `folder` only in a
  launch with `--ui-test` and only for a folder under the guard's roots,
  `.build/ui` or `$TMPDIR/leyline-ui-<name>`) and `rdp-type <text>`
  (text as if typed) drive the selected RDP tab. The login goes through
  `logins-picker` as for SSH; no password is logged. Launch flags:
  `--rdp-state-dir <folder>` for the confirmed keys and `--rdp-helper
  <path>` for another helper. Identifiers: `rdp.bar`, `rdp.state`,
  `rdp.target`, `rdp.desktop`, `rdp.shareClipboard`, `rdp.shareFolder`,
  `rdp.stopSharing`, `rdp.disconnect`, `rdp.logInAs` and `rdp.connect`.
- **The RDP loop test,** `scripts/ui-rdp.sh`, runs the tab with the
  stand-in helper (`Tests/LeylineRDPTestHelper`, copied to
  `.build/ui/rdp-test`), so it needs no RDP server: a listener on 127.0.0.1
  takes the app's TCP connections and sends nothing. The stand-in reads the
  typed text `lose-link` as a lost link, the user `mismatch` as another
  certificate and the user `redirect-away` as a server that sends the
  session to another server. In light and dark, English and Polish, it
  checks the first-use question before any login step, the picker with a
  password typed in Leyline, the connected desktop at the tab's size, a
  link lost in the first seconds coming back without a question, the
  reconnect prompt later, both reconnections without a new password
  prompt, the switches off by default and Stop Sharing, the hard stop for a
  changed key, no password in the bridge's log, and the stop for a
  redirection to another server. It saves screenshots
  with `snapshot --window` and lists them in `.build/ui/rdp-shots.txt`.
- **The web loop test,** `scripts/ui-web.sh`, needs panels that are not on
  loopback, because web tabs block loopback by design. It starts a
  disposable container (`python:3-alpine`, in a local Docker context,
  `orbstack` by default) that **publishes no port**: the app reaches it at the
  container's own address on OrbStack's private network, which only this Mac
  can reach. [web_lab.py](../scripts/web_lab.py) serves a synthetic panel over
  HTTPS with a self-signed certificate that can be swapped, a second HTTPS
  port without a rule, and plain HTTP with Basic authentication and a
  download; every response closes its connection. The only server on this
  Mac's loopback is one on 127.0.0.1 and ::1 that must never be reached. The
  certificates and the Basic login are made for the run. It checks: a
  loopback entry refused; first use of the certificate's key; from an HTTPS
  page, fetch, short and numeric addresses, localhost, ::1, 0.0.0.0, an image,
  frames and a WebSocket to loopback all blocked, the page's own origin
  answering, and a port without a rule refused by the system's checks; the
  page unable to move the tab to another origin or to loopback; ⌘V through
  the Edit menu; another resource at the same address with its own store and
  confirmation; Open in New Tab sharing the store with no question, and
  opening the entry again going to its most recently active tab; the two
  tabs in two tab groups side by side, focus between them, drops in the
  middle and at an edge, a group closing with its last tab, and the groups'
  VoiceOver labels; an expected key that does not
  match and a changed certificate, hard stops with no request at the server;
  plain HTTP, nothing loaded before the click, and loopback blocked from it;
  Basic authentication, a rejected login asked again, a second tab of the
  entry using the typed login, only the protected path getting it, and the
  login gone with the entry's last tab; a download refused; logins from the
  synthetic KDBX vault (steps 12 to 19), among them a vault's HTTP login
  that a second tab of the entry does not get and that a lock
  (`logins-lock`, as a screen lock) clears, and Log In As… then Fill Here
  after a fill; no password in the bridge's log.
  It needs the Local Network permission for the Debug app (it says so when
  the app cannot connect), removes the container, its stores and files at the
  end, also after a failure, and prints `PASS: web tab`. **Step 5 (paste)
  needs a person:** macOS does not let the app take focus from the terminal
  that runs the loop, so the step asks for a click on the Debug app's window
  and waits `LEYLINE_UI_WEB_PASTE_WAIT` seconds (30 by default). Without a
  click it is skipped, the run goes on, and the last line names the skipped
  step.
