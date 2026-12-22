# macOS: SSH tab

Part of [Leyline for macOS](../README.md).

## SSH tab

Version 1 opens a resource's `ssh` access entry in a terminal tab, and
`sftp` and `telnet` entries in the same tab ([below](#sftp-telnet-and-vnc)).
Web entries open in a [web tab](web-tab.md#web-tab), and `vnc` entries in macOS Screen
Sharing. RDP entries open in an [RDP tab](rdp.md#the-rdp-tab). WinBox and
connector entries are listed but do not open yet.

- **Opening** follows [ADR 0020](../../../docs/adr/0020-main-window.md#opening-a-resource):
  a single click or the arrow keys only select. Double-click, Return and
  **Session › Open Access** (⌘↩) open the entry opened last for the
  resource on this computer, and the first time its first entry that opens
  (issue #99). An entry becomes the last one only after it **connected**
  (SSH, SFTP and Telnet logged in, a web page loaded, RDP connected, and a VNC
  entry once the person agreed to open Screen Sharing, since Leyline cannot
  see more): a refused or unreachable attempt is not repeated by the next
  double click. The last
  entry is local state in the core (`last_access`,
  [Local state](../../../core/docs/local-state.md#local-state)), never
  workspace data. A resource row shows a button for each entry that opens, with the protocol's symbol and a help tag with the host or URL, on hover
  and on the selected row. One click opens that entry, and emergency access
  is orange. The resource's name keeps its room first (up to 150 pt): in a
  row too narrow for the buttons, one button opens the entries as a menu, and
  in a narrower one there is none (`SidebarCell.fitAccessory`). The context
  menu's **Connect With** lists every entry for the keyboard and VoiceOver.
  **Log In As…** is one item for one entry and a submenu for several. **Connect** next to the entry in the resource's
  details and Open Quickly offer each entry directly too. An entry that has tabs goes to the one that was
  active last, in whichever tab group it is.
- **A second tab:** **Session › Open in New Tab** (⌥⌘↩) opens another tab
  of the selected SSH, SFTP or Telnet tab's entry, or of the selected
  resource's. Option with double-click, Return or an entry's button in the sidebar, the
  Option item in Connect With, Option-click on Connect, and
  Option-Return in Open Quickly do the same. **Each tab is its own session:** every connect draws its own
  connection id (`LoginsHub.newConnection`), so the tab has its own login
  flow, attempt, session record and connection folder, and a password typed
  in one tab is never used in another (the core keeps it to its
  connection). The core decides the host key question per connection: a
  key already confirmed for the entry is not asked again. Closing one tab
  ends only its session. Two tabs side by side are a matter of
  [tab groups](../README.md#what-works).
- **Login:** chosen by the core after the host key is confirmed
  ([below](#logins-from-vaults)): auto, the picker or manual entry. OpenSSH
  runs with the options of [prototype 5](../../../prototypes/05-logins/README.md),
  so exactly one key or one password is tried: no config file, one
  authentication method, one password prompt, only the chosen public key with
  `IdentitiesOnly`, and no agent or X11 forwarding.
- **The connection** is the system's OpenSSH client (`/usr/bin/ssh`) in a
  pseudo-terminal, started by the shell, never by the core
  ([ADR 0001](../../../docs/adr/0001-rust-core-native-ui.md)). Its `HOME` is a
  private folder for the connection, so the person's `~/.ssh` is not read.
  The core only checks the entry and gives its host, port and login
  (`ssh_target`). No secret goes into arguments, the environment, logs or the
  workspace.
- **The terminal** is libghostty-vt with Leyline's own drawing in AppKit
  ([ADR 0008](../../../docs/adr/0008-sessions-and-routes.md#terminal), the part
  that is decided), as [prototype 16](../../../prototypes/16-terminal/README.md)
  proved it: output is parsed off the main thread, in 4 KiB pieces. The view
  is an accessibility text area that VoiceOver reads. Input methods and dead
  keys go through `NSTextInputClient`. The size follows the window. Programs
  cannot read or set the clipboard (OSC 52), and no key is logged. The build
  leaves out Kitty graphics, so the library has no file or shared memory
  calls. Palettes, font and size: [the terminal's look](terminal.md).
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
- **The session status line** (`ConnectionBar`, ADR 0033, section 3) says
  the state in words with its symbol, then the time connected, the address,
  the route ("Direct": the core opens no other) and the encryption ("Encrypted
  (SSH)", "Not encrypted (Telnet)"), with Disconnect, Connect or Reconnect and
  Log In As… on the right. It is one line where there is room. It is laid out
  by hand and is as high as its contents at its width: the parts wrap inside
  the room the icon and the buttons leave (never below 120 pt), at any window
  width, in EN and PL. Nothing is cut with an ellipsis or clipped. Both texts
  carry their words as the accessibility value (`ssh.state`, `ssh.target`).
  Tests lay the line out in a window at several widths.
- **While the tab's overlay is up** (no session and an empty terminal, or
  connecting), the line says the state only and has no buttons: the overlay
  has the error, Connect or Reconnect, Log In As… and Close.
- **Key exchange** (issue #49): once an SSH login is accepted, the line's
  encryption part names the key exchange that OpenSSH negotiated, such as
  "Encrypted (SSH, key exchange mlkem768x25519-sha256)" ("wymiana kluczy" in PL, the
  [glossary](../../../docs/glossary/working-on-connections.md#key-exchange)'s
  term). It shows the name only, raises no notification,
  and stays until the next Connect. SFTP tabs do not name it, because
  `sftp` keeps no log file and the debug line would reach the terminal.
  OpenSSH logs the name at debug level 1 (`ssh -v`, `LogLevel=DEBUG1`) as
  `debug1: kex: algorithm: <name>`, from `choose_kex()` in `kex.c`. That
  level also logs the server's version text before the host key is checked,
  and the tab reads the outcome from the same log, so the tab keeps
  `LogLevel=VERBOSE` and adds `LogVerbose=kex.c:choose_kex():*`. This writes
  the one line to the log file and nothing to the terminal. The name comes
  from the client's own list, and `SSHKeyExchange` shows it only if it is a
  plain algorithm name. If a later OpenSSH renames `choose_kex()`, the line
  is missing and nothing else changes. Evidence: `man ssh` and
  `man ssh_config` (`-v`, `-E`, `LogLevel`, `LogVerbose`) of OpenSSH 10.5p1
  on macOS 27.2, pages dated 11 July 2026, and a throwaway `sshd` on
  127.0.0.1 with `KexAlgorithms` set to `mlkem768x25519-sha256` and to
  `curve25519-sha256`, both on 2026-12-08.
- **Session records:** start, end, resource, access entry, account, method,
  the key's fingerprint and the outcome, but never the content or a secret. The
  core has no local log yet, so they are kept in memory for this run
  (`SessionLog`, the seam for the core's log).
- **Ending sessions:** closing a tab, closing its workspace, closing the
  window and quitting ask first while a session runs, in any tab group. A closed tab's OpenSSH
  gets a hang-up, and is killed if it has not ended after 3 s. It is reaped,
  its pseudo-terminal closed, its connection folder in `$TMPDIR` removed and
  its record ended, also after the tab is gone. On quit the folders are
  removed at once.

### Logins from vaults

The shell follows the core's `Logins` ([FFI: Logins](../../../core/crates/leyline-ffi/README.md#logins),
[ADR 0004](../../../docs/adr/0004-secrets.md)) for SSH and SFTP, with the same
rules for both. The core decides every step, and the shell only shows them.

- **Opened per workspace** when it opens, off the main thread (`LoginsHub`), with the Keychain as the store of local state (one generic password item per location, named by the core, with no secret values). It gets the vault helper and `bw` paths, and the automatic lock time from the local preference `LeylineAutoLockMinutes` (1 to 240, 15 by default) and the `bw` path from `LeylineBwProgram`, both set in [Settings](#settings). Every vault starts locked. A write in the app, a pull or a conflict reads the workspace again, and `LoginsHub.reload` gives the same logins the new load (`Logins.reload`: its emergency marks are remembered first), so an entry added or changed in the app logs in at once and unlocked vaults stay unlocked. A login waits for that reload. A reload that changes no value a login reads keeps the attempts already chosen, so an RDP reconnection or a deferred **Fill Here** still sends its password. Any other reload ends them, and the person connects again ([core/docs/logins.md](../../../core/docs/logins.md#emergency-memory)). If the core refuses the new load, for example because the workspace id changed, the logins are opened again. Closing the workspace locks them. If logins cannot be opened (no workspace id, local state that cannot be read), the manual form is offered, which needs no secret from Leyline, and its note says why. A failure is kept for automatic callers (HTTP authentication, a Git remote, the object editor's choices, a web page's automatic fill), so a declined Keychain prompt does not come back by itself. A person's action opens them once more: connecting, **Log In As…**, filling a page by hand and the Settings window. So a Keychain that was locked, or a prompt that was declined, does not leave the workspace without slots and vaults until it is reopened.
- **Locking:** every vault locks and typed passwords are cleared when the screen locks, the Mac sleeps, the person logs out or Leyline quits. `tick` runs every minute for the automatic lock. Open sessions continue. Logging out and quitting also delete the [quick unlock](quick-unlock.md) items.
- **Host key first:** the tab reads and confirms the host key (known, or confirmed on first use), then reports it with `host_key_confirmed` for this connection, address and port. Only then can a password go: before it the core refuses (`host-key-not-confirmed`). A changed or unexpected key stops before any login, as before.
- **Vaults** are set up in [Settings](#settings): until a vault alias is mapped on this computer, a login that names it opens the picker with the reason, and nothing is read or sent.
- **Slots** are set up in [Settings](#settings) too: an entry that names a slot that is not set up opens the picker, which offers to set it up, and nothing is sent. Web and RDP entries use the slot's password, whatever method the slot prefers for SSH. A slot without a password opens the picker there.
- **Steps:** `Confirm` is one screen and one click (account, method, what it uses, protocol, for a web entry the address with its scheme ([ADR 0028](../../../docs/adr/0028-slots-on-web-and-rdp.md)), then address, port and access entry). Emergency access has its own screen, with Cancel as the default, which on the first use also shows the binding (method, what it uses), so one click confirms both and no second screen follows (issue #5). Both screens give the facts in one order (account, method, what it uses, protocol, web address, target with its port and access entry), and every use and the reminder after it show the port (issue #4). A locked vault asks for its password in a secure field, handed to the core as bytes and emptied at once (best effort), or offers **Unlock with Touch ID** when [quick unlock](quick-unlock.md) is ready for it. The picker (**Log In As…**, *Wybierz logowanie…*) searches the unlocked vaults, lists apart the emergency accounts of the same resource and never remembers them. A vault entry listed under Emergency access takes the emergency path: the core decides, not the shell, and the emergency secret of another resource is an ordinary entry. The picker sizes its labels to the language, offers the agent's keys, unlocking a locked vault, and manual entry: **Type a password** (`Wpisz hasło`), the one way to type a password, in the sheet's Password field (decided on 2026-12-14, issue #89). Typing at OpenSSH's prompt is left only in the manual login form, used when the core's logins cannot be opened. Above the fields the sheet has at most one line, why it opened. The search field shows only when a vault is unlocked, focus starts in the first field that needs typing. **Connect** (**Fill** on a web tab) is dimmed until the user name can be used, and a refused name says why under the field. **Remember** shows only for a vault entry, and its reason stays on the sheet. With no agent key a note under the pop-up says where keys come from (the agent the app was started with, and `~/.ssh/config` is never read) and how to add one with `ssh-add`. A line at the bottom says that Leyline tries the chosen login only once. A vault entry is used with its own user name only. After a rejected login the picker also offers **Try the Same Login Again**. Every refusal and picker reason has EN and PL text (`Logins.xcstrings`).
- **Delivery:** a vault password, or one typed in Leyline, goes to `ssh` only through the askpass helper: `hand_password` returns a socket path, and the tab starts OpenSSH with `SSH_ASKPASS` naming `Contents/Helpers/leyline-askpass`, `SSH_ASKPASS_REQUIRE=force` and `LEYLINE_ASKPASS_SOCKET`. Swift never sees the value. A key is the one key from the agent, as before. A password typed at OpenSSH's prompt stays there.
- **Results:** the login seen as accepted, or OpenSSH's end, is recorded with `finish_attempt`: a rejection stops the entry (the next Connect opens the picker), and emergency access that worked shows the reminder that rules may require changing the password. The session record notes `delivered-password` for a handed password.
- **Why a login was refused** (issue #94): after `Permission denied (<methods>)` the tab reads the server's list of methods (`SSHRefusal`). A password for a server that lists only `publickey` was never asked for by OpenSSH, so nothing was sent and the core records nothing: the bar says that the server accepts only keys and a password cannot work, apart from a wrong password. A key for a server without `publickey`, and a server with none of Leyline's methods, have their own words. After a refusal the bar offers one button, **Log In Again…**. When nothing was sent it opens the picker, because auto would choose the same login. Every failed connection has the same red symbol, and a hard stop has the octagon. With no session the terminal hides its cursor, and an empty one is covered by the overlay.

### Keyboard-interactive

A server that asks for the password only through keyboard-interactive (decided on 2026-12-14, issue #94) gets the password typed in the picker, or a vault's, for its single password prompt. One run of OpenSSH never offers both `password` and `keyboard-interactive`: after a refused password it would try the other, a second attempt. So the tab always runs `password` first. If the server's list has `keyboard-interactive` but not `password`, OpenSSH ended without asking for the password, and the tab connects once more with `PreferredAuthentications=keyboard-interactive` and the same handed password, which is still waiting on its socket: one password, one attempt, two connections.

- `leyline-askpass` answers only a prompt that asks for the password (`Password:`, `Password for <name>:`, `<name>'s password:`, in English, after OpenSSH's `(user@host)`). For a one-time code or any other question it does not connect, so nothing leaves Leyline. OpenSSH sends an empty answer, which the server refuses, and the bar says that the server asked for something other than the password.
- A password followed by a code: the password goes once to this server, the code gets an empty answer, and the bar says that the server asked more than one question. The log line `num_prompts N`, forced with `LogVerbose=sshconnect2.c:input_userauth_info_req():*`, counts the questions, and it holds no question or answer.
- A server whose password prompt is in another language is refused like a code. SFTP follows the same order, but has no log file, so it cannot tell a second question from a wrong password.
- Checked with OpenSSH 10.5p1 (the system's `ssh`, man pages `ssh(1)` and `ssh_config(5)`) and Alpine's OpenSSH 10.3p1 with PAM on 2026-12-14. `scripts/ssh-auth-e2e.sh` runs these cases against `fixtures/sshd-auth` without the app, and `scripts/ui-ssh-login.sh` drives them in the app, in EN and PL.
- **Telnet and VNC** never get a login from a vault. Web tabs fill logins from the same `Logins` ([Web tab](web-tab.md#logins-from-vaults)).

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
for checking the screens with synthetic vaults. A path to no file, or to an
empty file, gives an empty store, as for a new person. Every loop test (`ui-ssh.sh`, `ui-terminal.sh`, `ui-notes.sh`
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

The tests also keep their own local preferences. `LocalDefaults.store` is
the standard user defaults in the app, and in a test run a suite of its own
(`leyline.tests.local-defaults`), emptied when the run starts. The lists of
open and recent workspaces, the last access entry and the Settings choices
go there, so a test run never touches the person's settings.

### The login loop test

`scripts/ui-ssh-login.sh` starts the disposable server of
`fixtures/sshd-auth` in Docker (a local context, `orbstack` by default,
127.0.0.1 only), whose methods it switches with `leyline-mode`, with a
synthetic account and password and an SSH agent that holds no key, made for
the run. Logins are in memory. In English, then in Polish, it checks:

1. the login sheet without agent keys: one way to type a password, no search
   without an unlocked vault, focus in the user name, Connect dimmed until
   there is one, Remember hidden with its reason, one attempt only, where keys
   come from, `~/.ssh/config` not read, and `ssh-add`.
2. a server that accepts only keys: no attempt reaches the server, and the
   bar offers one button, no cursor and a note over the empty terminal.
3. (English only) a server that takes the password only through
   keyboard-interactive: Log In Again… opens the picker, and one attempt
   logs in.
4. a server that asks for a one-time code: refused, nothing sent.
5. a host that does not resolve and a closed port: the same error colour,
   and the entry is named "SSH", not "SSH (ssh)".

`scripts/ssh-auth-e2e.sh` runs the server cases against the core without the
app. The loop removes the container, the agent and its files at the end, also
after a failure, and prints `PASS: SSH logins say why they cannot work`.

### Settings

**Leyline › Settings…** (⌘,) opens the standard settings window with two
panes, **Vaults** and **Logins**, in a toolbar that marks the active pane. The
window is titled for its pane, the last pane comes back, minimise and zoom
are off, and it is as high as the pane's content, up to the screen, where
the pane scrolls (HIG, *Settings*, local copy release 2026-09-27: "panes fit
their content"). ADR 0004 already puts the automatic lock in "a vaults pane", so
personal logins have a pane of their own instead of another section of a
long form, and ADR 0020 says nothing about settings. Each pane is SwiftUI in an
AppKit window (`NSTabViewController` with the toolbar style), and every
call to the core runs off the main thread. Everything here is local to this
computer, never shared data
([ADR 0004](../../../docs/adr/0004-secrets.md#the-automatic-lock-setting)).

The **Vaults** pane:

- **Vaults:** for the open workspace (a menu chooses one when several are open), every vault that its secret references or the person's own logins name, and every vault mapped here (`vault_settings`). Each row says which vault it is, where it is on this computer (database and key file, or server, account and CA file), and whether it is *not set up*, *set up, locked* or *set up, unlocked*, as text with a symbol. **Set Up…** and **Change…** open a sheet: a KDBX database file and an optional key file, chosen with an open panel and kept exactly as chosen, or a Vaultwarden server (`https://`), account (e-mail address) and an optional certificate authority file for a self-signed server. The core checks each field as it is typed (`check_vault_mapping`), and **Save** stays off while it refuses one, with the reason as text. Saving goes to the core (`set_vault_mapping`), which saves it in the Keychain at once, drops the vault's bindings, so each use asks again, and locks the vault. The pane says how many bindings went. **Remove…** asks first, then does the same (`remove_vault_mapping`). The workspace is never changed.
- **The bw program:** its path, typed or chosen, with Homebrew's `/opt/homebrew/bin/bw` offered with one click only when it passes the core's check that other users cannot change it (`check_bw_program`: owner, write permissions, ACLs, folders and interpreter, read off the main thread). `bw` is never run to decide it. With this check, a Homebrew that belongs to another user is not offered and then refused (issue #4, F6). The vault helper checks it (`bw_program_version`): the pane shows its version, or the refusal as text, such as a file that other users can change. Every open workspace's logins use it for their next Vaultwarden unlock (`set_bw_program`).
- **Old bw folders** (issue #10): when the core lists `bw` folders that no mapped account uses (`unused_bw_folders`), a short line under the program says how many and their size, with **Show…**. The sheet lists each folder (*Account folder* and the start of its digest, or *Earlier shared folder*) with its size and last change, or why Leyline does not remove it (a link, another user's file). **Remove…** on a row and **Remove All…** ask first: a confirmation with **Remove** and **Cancel**, and no default button, so the person reads it (HIG, *Alerts*, Apple's page read on 2026-12-06: "you don't want to make a Cancel button the default button", local copy release 2026-09-27). The core checks again and removes (`remove_bw_folders`). A refusal is shown as text. **Done** closes the sheet. Nothing is removed by itself. When the core cannot tell which folders are in use, no line is shown and every folder stays ([local state](../../../core/docs/local-state.md#vault-mappings)).
- **Automatic lock** ([glossary](../../../docs/glossary/data.md#automatic-lock)): "Lock vaults after [15] minutes without use" (the PL text is in `Settings.xcstrings`), 1 to 240, with a stepper whose accessibility value is the minutes. Another value is refused as text. It keeps the local preference that `LoginsHub` reads and calls `set_auto_lock_minutes` on every open workspace's logins at once. The note says that screen lock, logout and sleep always lock.
- **Quick unlock:** on a Mac with Touch ID, a switch for each vault that a quick unlock can open, off by default ([Quick unlock](quick-unlock.md#screens)). A build without a provisioning profile says that it cannot keep vault passwords behind Touch ID.

The **Logins** pane (*Logowania*) holds the person's own logins for the
workspace's personal login slots (glossary: *Slot*, *Miejsce logowania*,
[FFI: Logins](../../../core/crates/leyline-ffi/README.md#logins),
[core: Personal login slots](../../../core/docs/local-state.md#personal-login-slots)):

- **The list** (`login_slots`): every slot that the workspace's access entries name, inherited ones too, and every slot set up here. Each row says its name. It says *not set up on this computer*, *set up*, or *set up, without* a method that the workspace asks for, as text with a symbol (on a resource with its own login, that login is checked instead of the slot's). It says the user name and what each method uses (a vault entry by its vault and id, a key by its fingerprint, never a value). It says the preferred method, the resources that use it and whether an emergency access entry uses it.
- **Set Up… / Change…** opens a sheet: the user name, a vault entry chosen from the unlocked vaults' entries (the picker's search, `picker_search`, metadata only), an SSH key chosen from the agent's keys by its fingerprint, and a preferred method among those chosen. A locked vault can be unlocked from the sheet. The core checks it as it is chosen (`check_slot_login`), and **Save** stays off while it refuses it, with the reason as text. Saving goes to the core (`set_login_slot`), which saves it in the Keychain at once and drops each binding, remembered choice and default that the slot no longer gives. The pane says how many. Certificates and tickets are shown and kept, never edited here, since they stay off until their tests pass. **Remove…** asks first (`remove_login_slot`). Emergency limits stay.
- **A resource's own login** ([glossary](../../../docs/glossary/data.md#separate-login)): **Separate Login for a Resource** lists the resources that use the slot. The same sheet then sets a whole other login for that resource, which replaces the slot there and is never combined with it (`set_separate_login`). It is shown under the slot, with **Change…** and **Remove…**. It is reached from Settings only: a command in every resource's menu would be noise for a rare need, and the picker already leads to the slot.
- **From the picker:** when a login ends in `slot-not-mapped`, the picker names the slot and offers **Set Up Your Login for “admin”…** (*Skonfiguruj swoje logowanie dla „admin”…*). It sends nothing, ends this login, and opens the Logins pane with the slot's sheet. The person connects again after saving.
- **`sudo`:** the core's local state can already hold a vault item for `sudo` in a slot (`LoginSlot.sudo`), and every change here keeps it, but no screen sets it and no `sudo` password is ever sent: the shortcut stays off ([ADR 0004](../../../docs/adr/0004-secrets.md#sudo)).

The strings are in `Settings.xcstrings` (EN and PL). `VaultSettingsRules`,
`BwFolderRules` and `SlotSettingsRules` (LeylineKit) hold the rules that the tests check:
minutes, paths, what each state shows, and how a slot's login is built from
what was chosen, and the core holds every rule about a mapping and a slot.

### Provisional until ADR 0008 is accepted

[ADR 0008](../../../docs/adr/0008-sessions-and-routes.md) is proposed, so these
are the safe behaviour of version 1, not its rules. They are marked
*provisional* in the code.

- **Host keys:** Leyline keeps its own known_hosts in
  `~/Library/Application Support/<bundle id>/ssh/`, never the person's
  `~/.ssh/known_hosts`. Each key is stored under a digest of the workspace,
  resource, access entry, host and port (`HostKeyAlias` in LeylineKit), so
  the file holds no names or addresses and the same address in two places
  never shares trust. Before the first connection Leyline reads the server's
  key and shows its fingerprint in a confirmation. OpenSSH then runs with
  `StrictHostKeyChecking=yes` and only that key. Each connection gets its own
  known_hosts with that one key under the host as OpenSSH looks it up
  (`[host]:port` for a port other than 22). OpenSSH gets no `HostKeyAlias`,
  because it would name the alias in the password prompt
  (`user@leyline-…'s password:`). Any other name finds no key, so the check
  is as strict as before. Checked on 2026-12-08 with OpenSSH 10.5p1 and a
  throwaway sshd with synthetic keys, for ssh and sftp: the right key led to
  `synthuser@127.0.0.1's password:`, and a wrong key, no key or the key under
  another name were refused before any prompt. **A changed key is a hard
  stop with no override** in this version, and nothing is sent. If the
  workspace lists expected fingerprints, they are checked on **every**
  connection: a key that is not one of them is a hard stop, also when a
  person confirmed it earlier (the team may have added the real key since). A
  match never grants trust by itself.
- **Key type and size** (issue #48): the confirmation, and the alert of a
  changed key for both keys, say the algorithm and size, such as "1024-bit
  RSA" ("RSA 1024-bitowy"). The size of an RSA key comes from its modulus.
  A short note follows an RSA key below 2048 bits. It informs and never
  blocks. On the confirmation it follows the key line and says that the
  person can still connect. On the stops (changed key, not expected) each
  key line sits directly above its fingerprint, and the note comes after the
  fingerprint, worded without connecting, since the stop offers only OK. `KeyStrength` in LeylineKit also has notes for DSA and SHA-1
  signatures, for web and RDP certificates later. SSH shows neither:
  Leyline confirms no DSA host key and accepts RSA only with SHA-2
  signatures ([crypto findings](../../../docs/findings/crypto.md#weak-keys-and-signatures)).
- **Exact text in alerts** (issue #4, F5): NSAlert hyphenates its narrow
  informative text, which put a `-` into fingerprints and ids. The host key
  alerts and the binding and emergency screens give such lines in an
  accessory view (`AlertFacts`) with hyphenation off. A fingerprint has its
  own monospaced, selectable line, 400 pt wide, so it fits on one line. A
  longer line breaks only at a space or between characters, with no mark. The
  lines start at the left edge of the informative text (6 pt of padding in the
  accessory view, checked on the laid-out alert in `HostKeyAlertTests`).
- **No answer is not a changed key:** when the device does not answer or
  offers no key (it is off, the VPN is down, the scan times out after 10 s),
  the tab says that it cannot be reached and **Reconnect…** works again. A
  host name that does not resolve has its own message, read from
  `ssh-keyscan`'s errors. A **port that refuses** has another: the device
  answered and refused, so the port may be wrong or the service down.
  `ssh-keyscan` writes the same line for a refusal as for a server that
  closes at once, so after a scan without a key the app connects to the
  port itself (`SSHLocal.refusesConnections`, 3 s) and calls it a refusal
  only if every address refuses. After any network failure the bar offers no
  **Log In As…**, and Session › Log In As… is dimmed: a login would not help.
- **A changed address is not a first connection:** the store also notes a
  digest of the access entry alone. When its host or port changed since a key
  was confirmed, the question says that the address changed, as a critical
  alert, instead of asking as for a new entry.
- **SSH agent:** an agent whose socket path contains a space, a quote, `%` or
  `~` cannot be passed to OpenSSH safely, so the login form says so and offers
  only a password, before any host key is read.
- **Routes:** an access entry whose route is `direct`, which has nothing to
  check yet, connects as one without a route. Any other route, or one that
  cannot be read or known, is refused before any connection, with "Leyline
  does not check routes yet" and what the person can change (issue #78).
  Route selection and route checks wait for ADR 0008.

### SFTP, Telnet and VNC

Added to the manual MVP on 2026-12-02 ([ADR 0002](../../../docs/adr/0002-product-scope.md#changed-on-2026-12-02)),
each in a small form. The core gives each entry's host and port (`ssh_target`
with a `kind`, and `vnc_target`), and routes are refused as for SSH.

- **SFTP** runs the system's `/usr/bin/sftp` in the terminal tab, with
  `-S /usr/bin/ssh` and exactly the SSH tab's options: the same logins from vaults,
  host key confirmation, Leyline's own known_hosts, expected fingerprints on
  every connection, a changed key as a hard stop, and one login attempt.
  `sftp` has no log option, so OpenSSH's messages stay at `ERROR` and reach
  the terminal, and the bar reads its words from what was shown before the login
  was accepted (at most 64 KiB, then nothing more is kept). Those words only
  label the state: the host key check and the one attempt do not depend on
  them. A graphical file browser waits for phase 6.
- **Telnet** uses a small client of Leyline's own, because macOS has none:
  the protocol (option negotiation, RFC 854, 855 and 1143) is in the core
  (`TelnetClient`), and the shell opens the TCP connection with
  Network.framework (`TelnetChannel`). It agrees to echo, suppress go-ahead
  and binary, sends the window size (NAWS) and terminal type, and refuses
  every other option, and a too long subnegotiation is dropped. **It is plain
  text:** before each connection a warning asks, with Cancel as the default,
  and the bar stays orange while connected. The person types every login at
  the device's prompt, and nothing is filled in, stored or logged, and a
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
session either. They were checked by reading the code and by `swift test`.
The steps added later on 2026-12-03 have not run in a GUI session either:
the slot sheet's Escape, Cancel and Save and the stepper's value in
`ui-ssh.sh` steps 14 and 15, Log In As… and emergency access in its step 16,
and the end of an SFTP session in the first step of `ui-terminal.sh`.
`ui-ssh.sh` step 5d, a second SSH tab of one entry in its own tab group
(added on 2026-12-04), has not run either: it was written in a herdr pane,
where the loop tests do not run, and checked by `swift test`
(`SessionTabsTests`, `SecondTabTests`, `TabGroupsTests`) and reading the
code. Two SSH tabs of one entry confirming a first-use host key at the
same moment, and a second tab while the first waits at the picker, have
not been tried.

The one emergency screen with its binding (issue #5, 2026-12-04) has not run
in a GUI session either: `ui-ssh.sh` step 16 checks that the first use shows
the screen once, with the binding, and no binding screen after it, and that
a second use shows it without the binding. VoiceOver and the Polish text of
that screen were checked by reading the code only.
The fixes of issue #10 (2026-12-04) were written in a herdr pane and checked
by `swift test` only: the picker's section headers can no longer be chosen
(`pickerHeadersAreNeverTheChoice`), and the binding and emergency screens
show the port as plain digits and the access entry by its title
(`theConfirmationsShowThePortAndTheEntryTitle`). VoiceOver in the picker's
pop-up and both screens in a GUI session are still to check. The Settings
rows' VoiceOver labels (`SettingsLabelsTests`) have a check in `ui-ssh.sh`
step 15 that has not run yet.
Manual terminal checks (input method candidates, dead keys, VoiceOver
reading, two displays, `fs_usage` for files the library touches), the access
menu with several entries driven by the UI loop (NSMenu tracking), closing a
workspace or quitting with several sessions open (one is tested), and Intel
Macs. For SFTP, Telnet and VNC: a real Telnet device (only the synthetic
server is tested), Screen Sharing itself (the loop test checks the link, not
the app), and file transfers with `get` and `put`.
