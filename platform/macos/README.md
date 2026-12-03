# Leyline for macOS

The first slices of Leyline's macOS shell. It opens a workspace folder through
the Rust core, lets you browse it, edit its notes, and open a resource's SSH
access entry in a terminal tab and its web access entry in a web tab. **The
only thing it writes in a workspace is a note,** through the core, and it
moves notes to the Trash; outside the workspace it keeps drafts of notes, its
own SSH known_hosts, the certificate keys that a person confirmed, each
resource's website data and, in the Keychain, each person's local state for
logins (no secret values). SSH and SFTP log in with a login from a vault
through the core ([Logins](#logins-from-vaults)). It does not call Claude.

## Build and run

```sh
platform/macos/run.sh                          # build a release app and open it
platform/macos/run.sh -- -AppleLanguages '(pl)'  # in Polish
platform/macos/run.sh --debug                  # a Debug app that ui.sh can drive
platform/macos/run.sh --build-only             # build only
```

`run.sh` builds the core's adapter (`core/crates/leyline-ffi`) as a static
library, writes its Swift bindings with UniFFI
(`scripts/build-core.sh`), builds the terminal library libghostty-vt
(`scripts/build-vt.sh`, see [SSH tab](#ssh-tab)), builds the Swift package, wraps it in
`.build/Leyline.app` (or `.build/Leyline Debug.app`) with the bundled example
workspace, the vault helper and OpenSSH's askpass helper in
`Contents/Helpers`, and an ad hoc signature, and opens it.

It needs:

- macOS 26 or later. Checked on macOS 27.2.1 with Xcode 27.2 (Swift 6.4.2) on
  2026-12-02.
- Xcode or its command line tools, for Swift 6.2 or later.
- Rust 1.100.1: rustup selects it from `core/rust-toolchain.toml`.
- The first build downloads the Rust crates in `core/Cargo.lock`, and the
  pinned Zig toolchain and libghostty-vt sources ([DEPENDENCIES.md](DEPENDENCIES.md)),
  which takes a few minutes. Apple silicon only for now.
- `uv`, which runs the script that checks the downloads' minisign signatures.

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
  Each resource found is followed by its access entries, and an entry named in
  the query, by its id, label or protocol, comes first: "pve ssh" opens the
  SSH entry of `pve` ([ADR 0020](../../docs/adr/0020-main-window.md#opening-a-resource)).
- **Check report** (⇧⌘R, or the toolbar button that shows the counts as
  text) lists every problem by file, with its line, field, message and fix.
- **Settings** (⌘,) sets up the open workspace's vaults on this computer,
  the `bw` program and the automatic lock time ([Settings](#settings)).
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

## Editing notes

A note (and a space's front page) can be edited as plain Markdown text in its
reading tab. The core does the writing and decides what is allowed
([core: Writing notes](../../core/docs/writing-notes.md#writing-notes)).

- **Where it is saved:** a bar above the note says where it is saved and who
  gets it: in a git working tree, others after a commit and push; in a plain
  folder, anyone with access may see it at once (ADR 0018). When the
  repository's `.git` is in a folder above the workspace, git may ignore
  the folder, so the bar says both. In a workspace
  that cannot be written, such as one with a newer schema, the bar says why,
  and there is no Edit. Procedures have no bar: only notes are edited.
- **Edit, Save, Cancel:** **Edit** (or File › Edit Note) shows the text in a
  monospaced editor in the same reading column, with undo and find, and
  without smart quotes, dashes or text replacement, so Markdown stays as
  typed. **Save** (⌘S) saves; **Cancel** (or Esc) stops editing, and asks
  before it discards changes. While there are unsaved changes, the tab's
  symbol is a filled pencil, the window's close button has a dot, and the
  subtitle says "Edited".
- **New Note…** (⌘N) asks for a space, preset from the active tab, and a
  title. The note is saved at once, named after the title, with the title as
  its heading, and opens for editing.
- **Secrets:** before each save the core looks for text that looks like a
  secret. An alert lists the lines and what each looks like, never the text.
  **Keep Editing** is the default; **Save Anyway** saves only after that
  choice. This is best effort.
- **Conflicts:** a save names the version that editing started from. If the
  note changed on disk, the alert offers **Save My Text as a Copy** (the
  default: a new note next to it, which opens in its own tab, while this tab
  shows the note on disk), **Keep Editing**, or **Reload and Discard My
  Changes**. If the note was removed: **Save Again**, **Keep Editing** or
  **Discard My Changes**. If a file with the note's name, or a note with a
  similar name, appeared: **Save My Text as a Copy**, **Keep Editing** or
  **Discard My Changes**, with its own text for each. Escape chooses
  **Keep Editing**, here and when Cancel asks to discard changes, where
  no button is the default. A title that reads as a sync tool's conflict
  copy gets a `-` in its file name (`conflicted-copy`), so the note is
  read as a note. Nothing is
  overwritten, and the person's text is never dropped without a choice. In
  one rare race the text is saved after all and the other version is kept
  in a file: the alert says that the text was saved and names the file.
- **Protected notes:** a note that is read-only or locked is not saved; the
  alert says which, and where to change it in the Finder.
- **Unsaved changes:** closing a tab asks **Save**, **Cancel** or **Don't
  Save**. Closing a workspace, closing the window and quitting ask too; with
  several notes, **Review Changes…** asks about each.
- Saves run one at a time, off the main thread. The editor takes no typing
  while its save runs; if its text differs from what was saved anyway, it
  stays in edit mode, based on the version that was written. Closing a tab,
  the window or the app waits for a running save before it asks. After a save, every tab of
  the workspace, the sidebar and the check show the workspace read again; a
  note that is being edited in another tab keeps its text.
- Strings of the editor are in their own catalogue,
  [Notes.xcstrings](Sources/Leyline/Resources/Notes.xcstrings), so other work
  can add strings to Localizable.xcstrings without touching them.
- Explicit saving is used, rather than the autosave that the HIG prefers,
  because a note must pass the check for secrets and reach others only after
  the person chooses (ADR 0018).
- **Drafts:** while a note is edited, its unsaved text is kept as a draft
  about two seconds after a change, off the main thread, in
  `~/Library/Application Support/<bundle id>/Drafts`: on this computer
  only, readable only by the user, left out of backups, and never in the
  workspace, which the core enforces
  ([core: Drafts](../../core/docs/writing-notes.md#drafts)). Save, Cancel, Don't Save and
  Move to Trash remove it. After a crash or a forced quit, opening the
  workspace again opens each note with a draft in the editor, with the text
  not saved and a line that says when it was kept; Save writes it (based on
  the version it was kept from, so a note that changed since is a conflict),
  Cancel discards it. A draft that has no version to start from (it was
  kept after its note was removed) is saved as a new note, so a note that
  is at its path again gives the usual conflict, and the line says so. A
  draft of a note that is gone asks: **Save as New Note**, **Keep for
  Later** (Escape) or **Discard**; if the text looks like it holds a secret,
  the alert lists the lines and kinds, and Cancel keeps the draft. After
  either choice, drafts of a note at that path are kept as usual. Drafts
  of notes that cannot be edited now (a workspace that opens read-only, a
  protected note) stay on disk, and one alert names them. If drafts cannot
  be kept at all (the drafts folder cannot be opened), the editor says so
  under its bar. Drafts of a workspace whose folder was moved or renamed
  are not found ([core: Drafts](../../core/docs/writing-notes.md#drafts)). A Debug
  build takes `--drafts <folder>` instead.
- **Move to Trash** (File menu, ⌘⌫, or the trash button in the bar) asks
  first, then moves the note to the macOS Trash, from where the Finder can
  put it back. It works while the note is not being edited, so ⌘⌫ never
  leaves the editor. The core checks the note before the move and the same
  file after it ([core: Moving a note to the Trash](../../core/docs/writing-notes.md#moving-a-note-to-the-trash)):
  a note that changed since it was read, or while the confirmation was
  open, is not moved, and the alert says that nothing was moved; one that
  changed during the move has its text put back, and the alert says so; if
  another file was moved, the alert says to look in the Trash. If another
  program renamed the note in the workspace at the same moment (a sync
  tool's conflict copy), the alert names its new name, says it was not
  moved, and that another file may be in the Trash. Nothing is ever
  deleted for good. The move is by path; what that leaves open, and File
  Provider folders, are in the core's README.
- **Conflict copies:** a note with a sync tool's conflict copy (Syncthing,
  Dropbox) has a warning under its bar that names the copy. The copy is not
  listed as a note; the check report lists it. Nothing is merged or deleted.
- **Git operations:** while a merge, rebase, cherry-pick or revert is in
  progress in the workspace's repository, the bar warns, and Save, New Note
  and Move to Trash are refused with a message that names the operation. A
  note with conflict markers, on disk or in the text, is not saved either.
  Reading works as usual.

## SSH tab

Version 1 opens a resource's `ssh` access entry in a terminal tab, and
`sftp` and `telnet` entries in the same tab ([below](#sftp-telnet-and-vnc)).
Web entries open in a [web tab](#web-tab), and `vnc` entries in macOS Screen
Sharing. RDP, WinBox and connector entries are listed but do not open yet.

- **Opening** follows [ADR 0020](../../docs/adr/0020-main-window.md#opening-a-resource):
  a single click or the arrow keys only select. Double-click or Return opens
  the only access entry; with several, a menu lists them with the last one
  used on this computer preselected (kept in the app's local preferences,
  never in the workspace). The context menu, **Session › Open Access** (⌘↩)
  and Open Quickly offer each entry directly.
- **Login:** chosen by the core after the host key is confirmed
  ([below](#logins-from-vaults)): auto, the picker or manual entry. OpenSSH
  runs with the options of [prototype 5](../../prototypes/05-logins/README.md),
  so exactly one key or one password is tried: no config file, one
  authentication method, one password prompt, only the chosen public key with
  `IdentitiesOnly`, and no agent or X11 forwarding.
- **The connection** is the system's OpenSSH client (`/usr/bin/ssh`) in a
  pseudo-terminal, started by the shell, never by the core
  ([ADR 0001](../../docs/adr/0001-rust-core-native-ui.md)). Its `HOME` is a
  private folder for the connection, so the person's `~/.ssh` is not read.
  The core only checks the entry and gives its host, port and login
  (`ssh_target`). No secret goes into arguments, the environment, logs or the
  workspace.
- **The terminal** is libghostty-vt with Leyline's own drawing in AppKit
  ([ADR 0008](../../docs/adr/0008-sessions-and-routes.md#terminal), the part
  that is decided), as [prototype 16](../../prototypes/16-terminal/README.md)
  proved it: output is parsed off the main thread, in 4 KiB pieces; the view
  is an accessibility text area that VoiceOver reads; input methods and dead
  keys go through `NSTextInputClient`; the size follows the window. Programs
  cannot read or set the clipboard (OSC 52), and no key is logged. The build
  leaves out Kitty graphics, so the library has no file or shared memory
  calls.
- **The tab** shows the state (connecting, checking the host key, connected,
  ended, failed or stopped) with a symbol and words, the account and address,
  **Disconnect** (⇧⌘D) and **Reconnect…** (⌘R). Reconnecting asks for the
  login again, but not for a host key that is already confirmed.
- **Log In As…** (*Wybierz logowanie…*, no shortcut) connects with the
  picker opened on request (`log_in_as`) instead of letting auto choose:
  **Session › Log In As…** for the selected tab, a button in the tab's bar
  beside Connect, Reconnect and Log In Again, and the resource's context
  menu after its entries (one item, or one per SSH and SFTP entry, named).
  It is the way to use an emergency access entry, which auto refuses with a
  text that names this command. Telnet has none: Leyline gives it no login.
- **Session records:** start, end, resource, access entry, account, method,
  the key's fingerprint and the outcome; never the content or a secret. The
  core has no local log yet, so they are kept in memory for this run
  (`SessionLog`, the seam for the core's log).
- **Ending sessions:** closing a tab, closing its workspace, closing the
  window and quitting ask first while a session runs. A closed tab's OpenSSH
  gets a hang-up, and is killed if it has not ended after 3 s; it is reaped,
  its pseudo-terminal closed, its connection folder in `$TMPDIR` removed and
  its record ended, also after the tab is gone. On quit the folders are
  removed at once.

### Logins from vaults

The shell follows the core's `Logins` ([FFI: Logins](../../core/crates/leyline-ffi/README.md#logins),
[ADR 0004](../../docs/adr/0004-secrets.md)) for SSH and SFTP, with the same
rules for both. The core decides every step; the shell only shows them.

- **Opened per workspace** when it opens, off the main thread (`LoginsHub`), with the Keychain as the store of local state (one generic password item per location, named by the core; no secret values), the vault helper and `bw` paths, and the automatic lock time from the local preference `LeylineAutoLockMinutes` (1 to 240, 15 by default) and the `bw` path from `LeylineBwProgram`, both set in [Settings](#settings). Every vault starts locked. A note saved later reads the workspace again, but its logins stay those of the load, so unlocked vaults stay unlocked; closing the workspace locks them. If logins cannot be opened (no workspace id, local state that cannot be read), the earlier manual form is offered, which needs no secret from Leyline.
- **Locking:** every vault locks and typed passwords are cleared when the screen locks, the Mac sleeps, the person logs out or Leyline quits; `tick` runs every minute for the automatic lock. Open sessions continue.
- **Host key first:** the tab reads and confirms the host key (known, or confirmed on first use), then reports it with `host_key_confirmed` for this connection, address and port. Only then can a password go: before it the core refuses (`host-key-not-confirmed`). A changed or unexpected key stops before any login, as before.
- **Vaults** are set up in [Settings](#settings): until a vault alias is mapped on this computer, a login that names it opens the picker with the reason, and nothing is read or sent.
- **Personal logins** are set up in [Settings](#settings) too: an entry that names a personal login slot that is not set up opens the picker, which offers to set it up; nothing is sent.
- **Steps:** `Confirm` is one screen and one click (account, method, what it uses, address, port and access entry); emergency access has its own screen, with Cancel as the default; a locked vault asks for its password in a secure field, handed to the core as bytes and emptied at once (best effort); the picker (**Log In As…**, *Wybierz logowanie…*) searches the unlocked vaults, lists emergency accounts apart and never remembers them (a vault entry listed under Emergency access takes the emergency path wherever it is chosen: the core decides, not the shell), sizes its labels to the language, offers the agent's keys, unlocking a locked vault, and manual entry: a password typed here, or typed in the terminal at OpenSSH's prompt as before. A vault entry is used with its own user name only. After a rejected login the picker also offers **Try the Same Login Again**. Every refusal and picker reason has EN and PL text (`Logins.xcstrings`).
- **Delivery:** a vault password, or one typed in Leyline, goes to `ssh` only through the askpass helper: `hand_password` returns a socket path, and the tab starts OpenSSH with `SSH_ASKPASS` naming `Contents/Helpers/leyline-askpass`, `SSH_ASKPASS_REQUIRE=force` and `LEYLINE_ASKPASS_SOCKET`. Swift never sees the value. A key is the one key from the agent, as before. A password typed at OpenSSH's prompt stays there.
- **Results:** the login seen as accepted, or OpenSSH's end, is recorded with `finish_attempt`: a rejection stops the entry (the next Connect opens the picker), and emergency access that worked shows the reminder that rules may require changing the password. The session record notes `delivered-password` for a handed password.
- **Telnet and VNC** never get a login from a vault; web logins are not filled yet.

`scripts/logins-e2e.sh` checks this without the app, against prototype 5's
sshd in Docker (OrbStack by default): the FFI, the real vault helper on the
synthetic KDBX fixture, `leyline-askpass` and the system's OpenSSH with the
tab's arguments and environment. It checks that no password goes before a
confirmed host key, that the vault password logs in with exactly one
attempt in the server's log, that a wrong one fails once and stops the
entry, and that a changed host key stops with no attempt
(`Tests/LeylineKitTests/LoginsEndToEndTests.swift`, skipped without the
script). It prints `PASS: logins from a vault, end to end`.

It also starts with nothing mapped, maps the KDBX fixture through the calls
that the Settings window uses (`set_vault_mapping`), logs in with one
attempt, and checks that moving the vault locks it and asks again before
anything is read. A third run has a workspace that asks for a personal
login (`account: personal`, slot `admin`): the picker names the slot, a
login written through `set_login_slot` (user `ops` and the fixture's entry)
is saved in the store at once and logs in with one attempt, and another user
name for the slot drops the binding.

A Debug launch with `--logins-state <file>` uses a store in memory seeded
with a synthetic local state (`leyline.local/1`) instead of the Keychain,
for checking the screens with synthetic vaults. A path to no file gives an
empty store; every loop test (`ui-ssh.sh`, `ui-terminal.sh`, `ui-notes.sh`
and `ui-web.sh`) uses that, so none touches the person's Keychain.

**The Swift tests never use the real Keychain.** `LoginsHub.keychain` is
the store for every workspace opened from then on. In a test run (the
process has loaded XCTest or Swift Testing, `TestRun.isActive`, Debug only)
it is an empty store in memory, and a test may set another before it opens a
workspace. Creating `KeychainLocalState` in a test run stops the run at once
with a message, before any call to the Keychain, and
`Tests/LeylineTests/KeychainGuardTests.swift` checks this. So no test reads
or writes the person's login keychain, and the tests also run for an account
that has no keychain, where a Keychain search never returns.

### Settings

**Leyline › Settings…** (⌘,) opens the standard settings window with two
panes, **Vaults** and **Logins**, in a toolbar that marks the active pane. The
window is titled for its pane, the last pane comes back, and minimise and
zoom are off (HIG, *Settings*, local copy release 2026-09-27: "title the
window for its pane, or *App Name Settings* with one pane; restore the last
pane"). ADR 0004 already puts the automatic lock in "a vaults pane", so
personal logins have a pane of their own instead of another section of a
long form; ADR 0020 says nothing about settings. Each pane is SwiftUI in an
AppKit window (`NSTabViewController` with the toolbar style), and every
call to the core runs off the main thread. Everything here is local to this
computer, never shared data
([ADR 0004](../../docs/adr/0004-secrets.md#the-automatic-lock-setting)).

The **Vaults** pane:

- **Vaults:** for the open workspace (a menu chooses one when several are open), every vault that its secret references or the person's own logins name, and every vault mapped here (`vault_settings`). Each row says which vault it is, where it is on this computer (database and key file, or server, account and CA file), and whether it is *not set up*, *set up, locked* or *set up, unlocked*, as text with a symbol. **Set Up…** and **Change…** open a sheet: a KDBX database file and an optional key file, chosen with an open panel and kept exactly as chosen; or a Vaultwarden server (`https://`), account (e-mail address) and an optional certificate authority file for a self-signed server. The core checks each field as it is typed (`check_vault_mapping`), and **Save** stays off while it refuses one, with the reason as text. Saving goes to the core (`set_vault_mapping`), which saves it in the Keychain at once, drops the vault's bindings, so each use asks again, and locks the vault; the pane says how many bindings went. **Remove…** asks first, then does the same (`remove_vault_mapping`). The workspace is never changed.
- **The bw program:** its path, typed or chosen, with Homebrew's `/opt/homebrew/bin/bw` offered with one click. The vault helper checks it (`bw_program_version`): the pane shows its version, or the refusal as text, such as a file that other users can change. Every open workspace's logins use it for their next Vaultwarden unlock (`set_bw_program`).
- **Automatic lock** (*Automatyczna blokada*): "Lock vaults after [15] minutes without use" (*Blokuj sejfy po [15] min bez użycia*), 1 to 240, with a stepper whose accessibility value is the minutes; another value is refused as text. It keeps the local preference that `LoginsHub` reads and calls `set_auto_lock_minutes` on every open workspace's logins at once. The note says that screen lock, logout and sleep always lock.
- **Quick unlock** is decided ([ADR 0004](../../docs/adr/0004-secrets.md#decided-on-2026-12-03-quick-unlock-on-macos)) but not built, so the pane has no control for it.

The **Logins** pane (*Logowania*) holds the person's own logins for the
workspace's personal login slots (glossary: *Slot*, *Miejsce logowania*;
[FFI: Logins](../../core/crates/leyline-ffi/README.md#logins),
[core: Personal login slots](../../core/docs/local-state.md#personal-login-slots)):

- **The list** (`login_slots`): every slot that the workspace's access entries name, inherited ones too, and every slot set up here. Each row says its name; *not set up on this computer*, *set up*, or *set up, without* a method that the workspace asks for, as text with a symbol; the user name and what each method uses (a vault entry by its vault and id, a key by its fingerprint, never a value); the preferred method; the resources that use it; and whether an emergency access entry uses it.
- **Set Up… / Change…** opens a sheet: the user name, a vault entry chosen from the unlocked vaults' entries (the picker's search, `picker_search`, metadata only; a locked vault can be unlocked from the sheet), an SSH key chosen from the agent's keys by its fingerprint, and a preferred method among those chosen. The core checks it as it is chosen (`check_slot_login`), and **Save** stays off while it refuses it, with the reason as text. Saving goes to the core (`set_login_slot`), which saves it in the Keychain at once and drops each binding, remembered choice and default that the slot no longer gives; the pane says how many. Certificates and tickets are shown and kept, never edited here, since they stay off until their tests pass. **Remove…** asks first (`remove_login_slot`); emergency limits stay.
- **A resource's own login** (glossary: *Separate login*, *Logowanie odrębne*): **Separate Login for a Resource** lists the resources that use the slot, and the same sheet then sets a whole other login for that resource, which replaces the slot there and is never combined with it (`set_separate_login`). It is shown under the slot, with **Change…** and **Remove…**. It is reached from Settings only: a command in every resource's menu would be noise for a rare need, and the picker already leads to the slot.
- **From the picker:** when a login ends in `slot-not-mapped`, the picker names the slot and offers **Set Up Your Login for “admin”…** (*Skonfiguruj swoje logowanie dla „admin”…*). It sends nothing, ends this login, and opens the Logins pane with the slot's sheet; the person connects again after saving.
- **`sudo`:** the core's local state can already hold a vault item for `sudo` in a slot (`LoginSlot.sudo`), and every change here keeps it, but no screen sets it and no `sudo` password is ever sent: the shortcut stays off ([ADR 0004](../../docs/adr/0004-secrets.md#sudo)).

The strings are in `Settings.xcstrings` (EN and PL). `VaultSettingsRules`
and `SlotSettingsRules` (LeylineKit) hold the rules that the tests check:
minutes, paths, what each state shows, and how a slot's login is built from
what was chosen; the core holds every rule about a mapping and a slot.

### Provisional until ADR 0008 is accepted

[ADR 0008](../../docs/adr/0008-sessions-and-routes.md) is proposed, so these
are the safe behaviour of version 1, not its rules. They are marked
*provisional* in the code.

- **Host keys:** Leyline keeps its own known_hosts in
  `~/Library/Application Support/<bundle id>/ssh/`, never the person's
  `~/.ssh/known_hosts`. Each key is stored under a digest of the workspace,
  resource, access entry, host and port (`HostKeyAlias`), so the file holds no
  names or addresses and the same address in two places never shares trust.
  Before the first connection Leyline reads the server's key and shows its
  fingerprint in a confirmation; OpenSSH then runs with
  `StrictHostKeyChecking=yes` and only that key. **A changed key is a hard
  stop with no override** in this version, and nothing is sent. If the
  workspace lists expected fingerprints, they are checked on **every**
  connection: a key that is not one of them is a hard stop, also when a
  person confirmed it earlier (the team may have added the real key since). A
  match never grants trust by itself.
- **No answer is not a changed key:** when the device does not answer or
  offers no key (it is off, the VPN is down, the scan times out after 10 s),
  the tab says that it cannot be reached and **Reconnect…** works again.
- **A changed address is not a first connection:** the store also notes a
  digest of the access entry alone. When its host or port changed since a key
  was confirmed, the question says that the address changed, as a critical
  alert, instead of asking as for a new entry.
- **SSH agent:** an agent whose socket path contains a space, a quote, `%` or
  `~` cannot be passed to OpenSSH safely, so the login form says so and offers
  only a password, before any host key is read.
- **Routes:** an access entry with a route, or a route that cannot be known,
  is refused with "routes are not available yet" before any connection. Route
  selection and route checks wait for ADR 0008.

### SFTP, Telnet and VNC

Added to the manual MVP on 2026-12-02 ([ADR 0002](../../docs/adr/0002-product-scope.md#changed-on-2026-12-02)),
each in a small form. The core gives each entry's host and port (`ssh_target`
with a `kind`, and `vnc_target`); routes are refused as for SSH.

- **SFTP** runs the system's `/usr/bin/sftp` in the terminal tab, with
  `-S /usr/bin/ssh` and exactly the SSH tab's options: the same logins from vaults,
  host key confirmation, Leyline's own known_hosts, expected fingerprints on
  every connection, a changed key as a hard stop, and one login attempt.
  `sftp` has no log option, so OpenSSH's messages stay at `ERROR` and reach
  the terminal; the bar reads its words from what was shown before the login
  was accepted (at most 64 KiB, then nothing more is kept). Those words only
  label the state: the host key check and the one attempt do not depend on
  them. A graphical file browser waits for phase 6.
- **Telnet** uses a small client of Leyline's own, because macOS has none:
  the protocol (option negotiation, RFC 854, 855 and 1143) is in the core
  (`TelnetClient`), and the shell opens the TCP connection with
  Network.framework (`TelnetChannel`). It agrees to echo, suppress go-ahead
  and binary, sends the window size (NAWS) and terminal type, and refuses
  every other option; a too long subnegotiation is dropped. **It is plain
  text:** before each connection a warning asks, with Cancel as the default,
  and the bar stays orange while connected. The person types every login at
  the device's prompt; nothing is filled in, stored or logged, and a
  workspace cannot give a Telnet entry a secret.
- **VNC** opens in macOS Screen Sharing through a `vnc://host:port` link,
  **outside Leyline and for a person only**, after a question that says so.
  The link holds no user name or password: Screen Sharing asks for them. The
  session record notes only that it was opened outside Leyline.

### Not tested yet

**Logins from vaults and the Settings window have not been checked in a GUI
session** (none was available on 2026-12-03): every screen of the flow and
of Settings, VoiceOver, the keyboard, Polish text, light and dark appearance,
Increase Contrast, and the open panel. `ui-ssh.sh` and `ui-terminal.sh`
follow the new steps (the host key first, then the core's picker) and
`ui-ssh.sh` sets up a vault in Settings, but neither has run since. The
Logins pane, its sheet, the two-pane toolbar and the picker's offer to set
up a slot (`ui-ssh.sh` step 15, added on 2026-12-03) have not run in a GUI
session either; they were checked by reading the code and by `swift test`.
The steps added later on 2026-12-03 have not run in a GUI session either:
the slot sheet's Escape, Cancel and Save and the stepper's value in
`ui-ssh.sh` steps 14 and 15, Log In As… and emergency access in its step 16,
and the end of an SFTP session in the first step of `ui-terminal.sh`.
Manual terminal checks (input method candidates, dead keys, VoiceOver
reading, two displays, `fs_usage` for files the library touches), the access
menu with several entries driven by the UI loop (NSMenu tracking), closing a
workspace or quitting with several sessions open (one is tested), and Intel
Macs. For SFTP, Telnet and VNC: a real Telnet device (only the synthetic
server is tested), Screen Sharing itself (the loop test checks the link, not
the app), and file transfers with `get` and `put`.

## Web tab

Version 1 opens a resource's `web` access entry in a tab with WKWebView. The
person types every login: nothing is filled in. It is built as the SSH tab
was: provisional where [ADR 0008](../../docs/adr/0008-sessions-and-routes.md)
is proposed, and no routes.

- **Opening** is the SSH tab's ([ADR 0020](../../docs/adr/0020-main-window.md#opening-a-resource)):
  double-click, Return, the context menu, **Session › Open Access** (⌘↩) and
  Open Quickly. Opening an entry that has a tab goes to that tab.
- **Two views of one device:** **Session › Open in New Tab** (⌥⌘↩) opens
  another tab of the selected web tab's entry, or of the selected resource's.
  Option with double-click or Return in the sidebar, the Option item in the
  context menu, and Option-Return in Open Quickly do the same. The tabs share
  the resource's store, so a sign-in, a confirmed certificate, an HTTP login
  and the plain HTTP consent are not asked again. An SSH entry always goes to
  its one tab. Several tab groups side by side are **not built yet**; the
  tabs are in the one tab bar.
- **The target** comes from the core (`web_target`): scheme, host, port and
  path of the entry's URL. Shared data chooses nothing else. The core refuses
  a URL with a user name or password, a host that is not a plain name or
  address (an international name must use its `xn--` form), port 0, and a
  **loopback host** (`127.0.0.0/8`, `0.0.0.0/8`, `::1`, `::`, their IPv4-mapped
  forms, `localhost` and its subdomains, also written as numbers such as
  `127.1` or `2130706433`).
- **Store:** each resource has its own persistent `WKWebsiteDataStore`, by an
  identifier made from a digest of the workspace and the resource, apart from
  the default store and from every other resource, also when two resources
  have the same address. The space web store of [ADR 0021](../../docs/adr/0021-google-sign-in-and-workspace.md)
  is **not built**: `WebStoreIdentity` is its seam, where a resource that a
  person confirmed locally for its space's store would get the space's
  identifier. Nothing clears a store yet (no Sign out of space).
- **Loopback** ([ADR 0008](../../docs/adr/0008-sessions-and-routes.md#sessions),
  layer 2): every web tab gets a WebKit content rule
  (`WebLoopbackRule`) that blocks every load of the same loopback hosts, by
  any scheme and from the page, a frame, a script, an image, a form or a
  WebSocket. A tab that cannot compile the rule loads nothing. The page also
  cannot move the tab to a loopback address: the tab says that it was
  blocked.
- **Only the resource's origin:** the top-level page stays at the entry's
  origin, or the same host over HTTPS on port 443 when the entry is plain
  HTTP. Any other navigation is stopped and the tab says so; frames may show
  other origins. A link that opens a new window opens in this tab when it is
  the resource's origin. Downloads are refused, with a message. The page's
  alerts, confirmations and prompts are sheets that name its origin, and
  uploading a chosen file works.
- **Certificates:** the system's trust comes first, so a certificate that the
  system trusts for the host is accepted, also after a renewal with a new key.
  One that it does not trust (a private CA or self-signed) needs the person to
  confirm the SHA-256 of its key (`sha256/…`, the form of `identity.tls_spki`),
  for this access entry, host and port only. **A changed key that the system
  does not trust is a hard stop with no override.** Expected keys in the
  workspace are compared on every connection, also for a certificate that
  the system trusts; a match never grants trust by itself. Every other host
  and port keeps the system's checks. The app has
  `NSAllowsArbitraryLoadsInWebContent` (prototype 4: without it WebKit
  refuses a certificate that the tab accepted, and plain HTTP), which
  applies to web views only. WebKit reuses an open connection, so a changed
  certificate is seen on the next connection (prototype 4, T2 and T5).
- **Plain HTTP** and emergency access: the tab shows a warning, and nothing
  loads until the person clicks **Open Anyway** (or **Open**). It asks again
  each time the entry opens, except in a new tab beside an open one where the
  person already agreed. The bar shows an open lock.
- **HTTP authentication** (Basic, Digest): a native sheet names the server's
  origin, shows its realm as the server's own text, and warns when the login
  is sent without encryption. The login goes to WebKit with persistence
  `.none` and is kept in memory, per protection space, while a tab of the
  resource is open; it is gone when the last one closes. Only the resource's
  own origins get it. A rejected login asks again. Client certificates, NTLM
  and Kerberos are refused.
- **The bar:** Back, Forward, Reload or Stop, a lock that says how the
  server's identity was checked, and the address, read-only and selectable.
  **Session** has Back (⌘[), Forward (⌘]) and Stop Loading (⌘.), and ⌘R is
  **Reload Page** in a web tab. The standard Edit menu makes ⌘V and the other
  editing keys work in pages (prototype 4's finding).
- **Local network:** macOS asks once whether Leyline may reach devices on the
  local network (`NSLocalNetworkUsageDescription`, in English and Polish).
  Until it is allowed, a panel cannot be reached. An ad hoc signature changes
  with each build, so a newly built Debug app can be asked again.
- Strings are in their own catalogue,
  [Web.xcstrings](Sources/Leyline/Resources/Web.xcstrings).

### Provisional until ADR 0008 is accepted

Confirmed certificate keys are kept in
`~/Library/Application Support/<bundle id>/web/certificates`, one line per
key under a digest of the workspace, resource, access entry, host and port,
so the file holds no names or addresses (ADR 0004 puts local state in the
keychain, which is not built yet). An entry with a route, or one whose route
cannot be known, is refused before any connection. Website data is in
`~/Library/WebKit/<bundle id>/WebsiteDataStore/<store id>/`.

### Not tested yet

Opening from Open Quickly with Option-Return and from the sidebar with
Option (the menu command is tested), a certificate that the system trusts
(the lab has no CA that the system trusts), a private CA whose certificate
changes but keeps its key, Digest authentication, the page's alerts, uploads,
a real panel (RouterOS WebFig, a NAS), VoiceOver through a whole page, and
Intel Macs.

## What does not work yet

RDP, WinBox and connector sessions, routes, editing other objects and
procedures, quick unlock, filling web logins, Claude, git operations and `.leyline`
workspaces, the right panel, favourites, several tab groups (side by side) and dragging
tabs, and the reading layout. Their menu items are not shown. A
workspace is read once when it opens, and again after a save; reopen it to
see other changes on disk.

## Layout

```text
Package.swift          the Swift package
run.sh                 build and open
Sources/LeylineFFIC/   module map for the C header that UniFFI writes
Sources/LeylineFFI/    the Swift bindings that UniFFI writes (Git ignores them)
Sources/LeylineKit/    logic without AppKit: Markdown blocks, safe text, the
                       sidebar filter, the order of Open Quickly, OpenSSH's
                       and sftp's arguments, host keys, session outcomes,
                       the Telnet connection, the VNC link and the rules
                       of the Settings window
Sources/LeylineTerminal/ the terminal: libghostty-vt, its AppKit view and the PTY
Sources/CGhosttyVT/    module map for libghostty-vt's C headers
Sources/LeylineKit/WebTrust.swift  the web tab's rules: certificate keys,
                       trust decisions, origins, the loopback rule, stores
Sources/Leyline/       the app: AppKit window, sidebar, tabs and menus;
                       SwiftUI for the detail views; LoginsHub and
                       SSHLoginFlow for logins from vaults; Settings
Tests/LeylineKitTests/ Swift tests, also through the core on the example
Tests/LeylineTests/    tests of the app's own logic: reading text, values
fixtures/              the synthetic example workspace
scripts/               check-macos.sh, build-core.sh, build-vt.sh (with minisign_verify.py),
                       ui.sh, uitool.swift, ui-notes.sh, ui-ssh.sh,
                       ui-web.sh, web_lab.py, ui-terminal.sh,
                       telnet_lab.py and logins-e2e.sh
DEPENDENCIES.md        versions and licences of the terminal library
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
  `resource.access.<id>`, `reading.document`, `note.place`, `note.edit`,
  `note.save`, `note.cancel`, `note.editor`, `note.trash`, `note.warning`, `newNote.space`, `newNote.title`,
  `welcome.open` and `welcome.example`.
- **Editing notes:** `ui.sh new-note`, `edit`, `editor` (its state),
  `editor-set <text>`, `editor-append <text>`, `save`, `cancel-edit`,
  `trash`, `drafts` and `window-close` drive the editor. `ui.sh alert` reads the open alert,
  `alert-press <n>` presses its button `n` (from 0) and `alert-field <text>`
  fills its text field.
- **The notes loop test,** `scripts/ui-notes.sh`, copies the example
  workspace to `.build/ui/notes-test`, launches the app in English, and
  checks the files on disk while it edits and saves a note, makes a conflict
  and saves a copy, refuses a suspected secret, creates a note, closes a tab
  with unsaved changes, moves a note to the Trash, refuses to move a note
  that changed on disk, kills the app while a draft is kept and checks that
  it is recovered and written only by Save, and closes the window with
  unsaved changes. Its drafts go to `.build/ui/notes-test/drafts`. macOS
  protects the Trash, so the note that the test moves there may stay in it. It stops an earlier Debug app of
  this checkout first. It prints `PASS: editing notes` when every step
  passed.
- **The SSH tab:** `ui.sh sidebar-open <object id>` opens a resource row as
  Return does, `ssh-open <file> <access>` opens an access entry,
  `ssh-login [user] [method]` fills in the manual login form (only shown
  when logins cannot be opened), `logins-picker <row> [user] [password]`
  chooses in the picker (`typed-terminal`, `typed-here`, `key:<fp>`,
  `entry:<id>` or `unlock:<vault>`; the password is never logged), and `ssh-state`,
  `ssh-screen`, `ssh-type <text>`, `ssh-key <key>`, `ssh-resize <w> <h>`,
  `ssh-disconnect`, `ssh-reconnect` and `sessions` drive and read the session.
  **`ssh-screen` writes the visible terminal to the bridge's log,** so never
  use the Debug app for a real session. Identifiers: `ssh.terminal`,
  `ssh.bar`, `ssh.state`, `ssh.target`, `ssh.connect`, `ssh.logInAs`,
  `ssh.disconnect`, and `access.<id>` and `access.<id>.logInAs` in the
  access menu. `ssh-log-in-as <file> <access>` opens an entry as its Log In
  As… in the context menu does, and `ssh-tab-log-in-as` is Session › Log In
  As… on the selected tab.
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
  agent and logins in memory, never the person's, and checks: a route refused; the first-use
  fingerprint confirmation, then the picker and a password typed in the terminal, with exactly
  one attempt on the server; Polish and wide text and a resize that the
  server sees; disconnect and reconnect; a wrong password that stops after
  one attempt; an agent key that the workspace suggests, confirmed with one
  click, where only that one of two keys reaches the server; a paused server after the key was confirmed, which says it cannot
  be reached and connects again once it answers; closing a connected tab,
  which leaves no OpenSSH process, connection folder or open record; an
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
  reminder and a record with `emergency=true`; then the same entry, listed
  under Emergency access in the picker of an entry without a login (opened
  with its Log In As…), which takes the emergency path too and is never
  remembered. It removes the
  container, the agent and its files at the end, also after a failure, and
  prints `PASS: SSH tab`.
- **The terminal protocols loop test,** `scripts/ui-terminal.sh`, starts
  prototype 5's SSH server on 127.0.0.1 with sshd's built-in SFTP turned on
  for the run, and [telnet_lab.py](scripts/telnet_lab.py), a synthetic Telnet
  server, in a `python:3-alpine` container that publishes no port and is
  reached at its own address, as the web loop's panel. It launches the app
  with `--no-external-apps`, so Screen Sharing is never started, and logins
  in memory, and checks:
  SFTP's first use with the host key, then the picker, one password attempt, the `sftp>`
  prompt and the server's SFTP subsystem, and its end recorded as a working
  session (`ended`, the bar says Disconnected); an expected fingerprint that does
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
  `web-paste <text> <element id>` (activates the window, focuses the element
  and sends ⌘V through the main menu, then puts the pasteboard back) and
  `web-stores-remove` drive and read it. **`web-js <script>` runs a script in
  the page, as the page's own script, and writes its result to the bridge's
  log,** so never open a real panel in the Debug app. Launch flags:
  `--web-state-dir <folder>` for the confirmed keys and `--web-store-salt
  <text>` for stores of the run's own. Identifiers: `web.bar`, `web.back`,
  `web.forward`, `web.reload`, `web.security`, `web.address`, `web.message`,
  `web.panel`, `web.panel.button`, `web.view`, `web.login.user` and
  `web.login.password`.
- **The web loop test,** `scripts/ui-web.sh`, needs panels that are not on
  loopback, because web tabs block loopback by design. It starts a
  disposable container (`python:3-alpine`, in a local Docker context,
  `orbstack` by default) that **publishes no port**: the app reaches it at the
  container's own address on OrbStack's private network, which only this Mac
  can reach. [web_lab.py](scripts/web_lab.py) serves a synthetic panel over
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
  opening the entry again going to its tab; an expected key that does not
  match and a changed certificate, hard stops with no request at the server;
  plain HTTP, nothing loaded before the click, and loopback blocked from it;
  Basic authentication, a rejected login asked again, a second tab using the
  login, only the protected path getting it, and the login gone with the
  resource's last tab; a download refused; no password in the bridge's log.
  It needs the Local Network permission for the Debug app (it says so when
  the app cannot connect), removes the container, its stores and files at the
  end, also after a failure, and prints `PASS: web tab`. It activates the
  Debug app's window to paste, and tries again while another app stays in
  front.
