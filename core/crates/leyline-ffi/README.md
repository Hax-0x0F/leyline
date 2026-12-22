# leyline-ffi

A thin adapter that exposes the [core](../../README.md) to the
macOS shell through UniFFI ([ADR 0001](../../../docs/adr/0001-rust-core-native-ui.md)).
The core's own API stays free of UniFFI
([ADR 0010](../../../docs/adr/0010-qt-shell-for-kde.md)). The licence check of
UniFFI is in [DEPENDENCIES.md](../../DEPENDENCIES.md#uniffi).

It copies what the shell shows into plain data types (`src/types.rs`). In a
workspace it writes notes, which it can also rename or move, through the
core's [write API](../../docs/writing-notes.md#writing-notes), and spaces and
resources from forms
([Writing spaces and resources](../../docs/writing-objects.md#writing-spaces-and-resources)),
also in a `.leyline` file ([`.leyline` files](docs/single-file.md)).
Outside a workspace it writes only the drafts of
notes ([core: Drafts](../../docs/writing-notes.md#drafts)). It never connects or returns a
secret value, but [logins](#logins) start vault helpers, which read vaults in
their own processes, and hand a password to OpenSSH's askpass helper over a
private socket, or write it into an RDP session's pipe, never to the shell.
The one exception is a web login's password, which only the shell can put into a page (`fill_web`).

| Call | Returns |
|---|---|
| `default_limits()` | the core's limits for untrusted workspaces |
| `max_search_words()` | how many different words a search query may have |
| `open_workspace(path, limits)` | an `OpenWorkspace`, read and checked once; fails only if the folder cannot be opened |
| `info()` | the folder, and the id and name from `leyline.yml` |
| `report()` | every problem of the check, with totals |
| `tree()` | spaces, their locations and resources, with problem counts per file, and the shared procedures |
| `overview(space, location_file, event_limit)` | a space's overview, or a location's, named by its file: front page, notes, procedures, problems, newest events |
| `resource(file)` | a resource's fields, history, procedures, problems, and access entries with inherited values and where each comes from |
| `resource_file(id)` | the file of the resource with this id, if exactly one file has it |
| `document(path)` | a note or procedure as Markdown, with a procedure's fields, the file's problems, its `version`, whether it is `editable`, and its sync tools' `conflict_copies` |
| `has_document(path)` | whether `path` is a note or procedure, without copying its text |
| `recent_events(limit)` | the newest events of the workspace |
| `search(query, limit)` | the core's search, with what each match opens |
| `note_writing()` | why notes cannot be written (`WriteRefusal`), if they cannot, whether the folder is a git working tree, and the `git_operation` in progress now, if any |
| `save_note(path, text, base_version, accept_suspected_secrets)` | writes a note; `base_version` is the document's `version`, or `None` for a new note. Returns `SavedNote`: the new version and the workspace read again |
| `check_for_trash(path, base_version)` | checks a note before the shell moves it to the Trash, and returns a `TrashTarget` with its `location` now ([core: Moving a note to the Trash](../../docs/writing-notes.md#moving-a-note-to-the-trash)) |
| `after_trash(target)` | checks the note's file, which the target kept open, after the shell moved it to the Trash, and returns the workspace read again; a changed note has its text put back (`Conflict`), and when another file was moved it stays in the Trash (`LeftInTrash`); a note renamed by another program inside the workspace was not moved (`NotTrashed`, with its path now). Each target is used once |
| `open_drafts(path)` | the drafts folder on this computer, made readable only by the user (`DraftFolder`) |
| `drafts(folder)` | the workspace's drafts (`NoteDrafts`: `save`, `load`, `list`, `remove`), keyed by the folder's real path and the workspace id; a drafts folder inside the workspace is `InsideWorkspace` |
| `suggest_note_path(folder, title)` | a free path for a new note in `spaces/<space>/notes` or a folder below it |
| `edit_space(space)`, `edit_resource(file)` | a space or resource as a form (`SpaceForm`, `ResourceForm` with `AccessForm`s), with the `version` to save against; a generated resource or a file that does not pass its checks is `NotEditable` |
| `save_space(path, form, base_version, accept_suspected_secrets)`, `save_resource(…)` | writes a space or resource as a minimal edit, or a new one when `base_version` is `None`. Returns `SavedObject`: the object's `id`, the access entries' ids (new ones too), the new version and the workspace read again. Errors are `ObjectWriteError`: the note errors, plus `NotAnObject`, `NotEditable` with the field, `BadForm`, `Invalid` with the problems, and `SuspectedSecrets` by field |
| `suggest_space_path(name)`, `suggest_resource_path(space, name)` | a free path for a new space or resource |
| `note_links(note)`, `links_in_text(note, text)` | the links of a saved note, or of unsaved text, resolved: where each is in UTF-8 bytes and UTF-16 units, what it names and what it leads to ([core: Links in notes](../../docs/note-links.md#links-in-notes)) |
| `links_to_fix()` | every link in the notes that is broken, or whose path to an object is out of date |
| `link_to_object(from, id, access)`, `note_link_destination(from, to)`, `markdown_link(text, destination)` | the text of a new link |
| `propose_stale_fixes(note)`, `propose_link_fix(note, destination_start, to)` | a `LinkEdit` that fixes out-of-date paths, or points a broken link at a suggested note; writes nothing |
| `propose_note_move(from, to)` | a `NoteMoveProposal`: the notes that link to the note, with those links fixed, and the note's own links fixed for its new folder; writes nothing |
| `save_link_edits(edits, accept_suspected_secrets)`, `move_note(proposal, accept_suspected_secrets)` | after the person confirms: saves the edits, or moves the note and then saves them, each as an ordinary note save. Returns `LinksSaved`: the notes saved, those that failed, and the workspace read again |
| `ssh_target(file, access_id)` | what the shell needs to open an SSH access entry (`SshTargetOutcome`): host, port and suggested login after inheritance, or why version 1 refuses it (`SshRefusal`, such as a route) |
| `rdp_target(file, access_id)` | what the shell needs to open an RDP access entry (`RdpTargetOutcome`): host, port (3389 when no level sets one) and the expected TLS keys, with the route, host and port rules of `ssh_target` |
| `ssh_user_is_valid(user)` | whether a user name that a person typed can be given to the OpenSSH client |

- **Files identify objects,** locations too. An id can be missing or shared by
  two files in a broken workspace, but a path is unique.
- **Locations in the tree** follow the core: a resource is under a location
  only when its `location` id names exactly one file in the workspace, and
  that file is the location. Otherwise it is listed under its space, and its
  details say why the location cannot be used.
- **The core's queries** decide which documents, notes, front pages,
  titles, events, procedures and problem counts belong to a space, a location
  or a resource ([core queries](../../docs/library.md#queries)). The adapter only
  groups, sorts and copies them.
- **Order:** spaces, locations, resources, notes and shared procedures are
  sorted by name, ignoring case. Procedures list the space's own first, then
  shared ones, each by title. Events keep the core's order: newest first, and
  one day's events in path order.
- **Procedures** of a resource are the core's `resource_procedures`. A space's
  overview lists all of the space's procedures and the shared ones that apply
  to any of its resources, and a location's overview lists those that apply to
  its resources.
- **Search** is the core's: every word of the query must be found in the
  same file ([core search](../../docs/library.md#search)). A query with more than
  the core's different words (`max_search_words()`, 32) finds nothing, and
  `SearchOutcome.too_many_words` says so.
- **Inherited values** are the core's `Resolved<T>`, mapped to one enum per
  field (`ResolvedHost`, `ResolvedPort`, `ResolvedRoute`, `ResolvedLogin`),
  because UniFFI does not export generic types.
- A workspace is read once, when it is opened, and **never changes**. A write
  returns a new `OpenWorkspace`, read again from the same folder, which the
  shell uses in place of the old one. Every call that does not write reads
  memory only, so the shell may call it from any thread.
- **Writing:** `open_workspace` keeps the folder open, so a write goes to the
  folder that was read even if it is renamed or moved. A workspace made with
  `OpenWorkspace::new`, from a workspace read some other way, cannot be
  written. `save_note`, `check_for_trash` and `after_trash` read and write
  files: the shell calls them off its main thread, one at a time. There is
  no call that deletes a note for good: the shell moves it to the Trash. Their errors
  (`NoteWriteError`) say why nothing was written: a conflict with the version
  on disk, suspected secrets (the line and kind, never the text), a path
  that is not a note, a link or special file, a read-only or locked note, a
  full disk, a git operation in progress, git conflict markers, or a
  workspace that cannot be written. One conflict is the
  exception: with `written`, a race left the person's text in place and
  kept the other version in `kept_file`.
- A workspace read again after a write shares the folder's handle with the
  one it replaces, so making it cannot fail once the note is written. A version that is not one of the `version` fields
  is `BadVersion`.

## Building the Swift bindings

`platform/macos/scripts/build-core.sh` builds the static library and runs the
`uniffi-bindgen` program of this crate (feature `bindgen`) on it, so the
bindings always match the library that is linked.

## Tests

`cargo test -p leyline-ffi` runs `tests/ffi.rs` on the macOS shell's example
workspace, the core's fixtures and folders built when the test runs: the tree,
overviews, details, documents, events and search, broken and hostile
workspaces, and a comparison of every inherited value with the core's.
`tests/notes.rs` writes notes in copies of the example workspace: editable
documents, saving and the workspace read again, new notes, conflicts,
suspected secrets, read-only workspaces, a git working tree and a folder
renamed while it is open, moving a note to the Trash, a merge in progress, a
change before the move that is put back, conflict markers and conflict
copies, and drafts outside the workspace. `tests/links.rs` resolves links with
UTF-8 and UTF-16 positions, writes new ones, and saves the fixes for a renamed
resource, a broken link and a moved note, with suspected secrets.

## Logins

`open_logins(workspace, location, keychain, paths, auto_lock_minutes)` returns
`Logins` for one load of a workspace ([core: Logins](../../docs/logins.md#logins),
[ADR 0004](../../../docs/adr/0004-secrets.md)). The shell supplies a
`KeychainStore` (the Keychain on macOS) for local state, and the paths of the
vault helper and the `bw` program. Every vault starts locked.

| Call | What it does |
|---|---|
| `connect`, `try_again` | a person's click: the next `LoginStep` for an access entry, a connection and a `TargetCheck` (address, port, the agent's keys); a `Picker` step with `slot-not-mapped` names the slot, so the shell can offer to set it up |
| `log_in_as` | a person's **Log In As…** (PL *Wybierz logowanie…*): a `Picker` step with `person-asked` for any entry with a login, also an emergency or a stopped one, so a person can choose an emergency login; nothing is read; the choice then goes to `choose`, `manual_key` or `manual_login` with every rule of `connect` (the host key or TLS key first for a password) |
| `tls_identity_confirmed(connection, address, port, spki)` | the shell confirmed the TLS identity of a web origin for this connection: the page came with a certificate that the system trusts, or whose key the person confirmed, and `spki` is its key's `sha256/…`; only then can a web password go to that address and port in this connection, else `web-identity-not-confirmed`. Plain HTTP is never reported, so it is refused until route and peer checks exist (ADR 0004). Web entries are refused for every caller but a person (`web-only-for-a-person`) and take only a password |
| `host_key_confirmed(connection, address, port, fingerprint)` | the shell read the SSH host key for this connection and it is confirmed (known to this person, or confirmed now on first use); only then can a password go to that address and port in this connection, else `host-key-not-confirmed` (decided on 2026-12-02) |
| `choose`, `manual_key`, `manual_login` | a picker choice or manual entry; a vault entry is used with its own user name only (decided on 2026-12-02: never another account's name with its password; an entry without one asks for manual entry); a typed password goes in as bytes, is sealed at once and is for that connection and account only |
| `confirm_binding(token)` | the one click of a `Confirm` step; saves the binding in the keychain |
| `confirm_emergency_connection(token)` | the emergency screen, for this connection only |
| `Ready { token, attempt }` | one attempt: `AttemptInfo` gives the exact user name (and the same as `ShownText`), the method, the key's fingerprint, whether Leyline delivers a password (`delivers_password`), whether it was typed, and emergency access; never a value |
| `hand_password(token)` | reads the attempt's vault password, or takes the one typed for its connection, and waits up to two minutes on a private unix socket for OpenSSH's askpass helper to ask once; returns only the socket's path, for `LEYLINE_ASKPASS_SOCKET` ([core: Handing a password to OpenSSH](../../docs/logins.md#handing-a-password-to-openssh)). `HandFailure` (`Locked`, `Missing`, `Stale`, `Unavailable`, `Socket`, `UnknownToken`): nothing was sent |
| `hand_rdp_password(token, pipe, matched_key, session_attempt)` | a ready RDP attempt only: writes its vault password, or the one typed for its connection, into `pipe`, the write end of the RDP session's password pipe, which the shell opened and closes; a descriptor that is not a pipe gets nothing. Only when `matched_key` is the TLS key that the attempt was chosen for (the shell reports it with `tls_identity_confirmed` before `connect`; an RDP password is refused without it, `rdp-identity-not-confirmed`), and once per `session_attempt` (0 for the first connection, then each reconnection), after the session reported that the server presented that key. A reconnection reads the vault again under a new permit with every check of the first. A typed password is kept, sealed in the core, for the session's connection and account (decided on 2026-12-09, as the Windows client does), and each reconnection gets a copy under a new permit, with no new prompt; another key clears it, and so do `disconnect`, `lock_all`, the idle time (`tick`) and the end of the attempt (`finish_attempt`, `cancel_attempt`), after which a reconnection gets `Unavailable`. `NotMatched`: another key, or an attempt that already had it; `Pipe`: the value did not go into a pipe. No value comes back. `hand_password` and `fill_web` refuse an RDP attempt |
| `fill_web(token, sink)` | a ready web attempt only: reads its vault password, or takes the one typed for its connection, and gives it once to the shell's `WebFillSink` (`fill(password) -> bool`), which makes its last checks and puts it into the page or into Leyline's own window for HTTP authentication. **The only call that gives the shell a secret**: the bytes cross into the shell, whose copies Leyline does not clear (best effort). The connection then counts as filled, and `connect` and `try_again` open the picker with `already-filled` until `disconnect` (ADR 0004: auto fills once per connection). An attempt of auto made before another one filled is refused here with `AlreadyFilled`, under the same lock that records the fill, and nothing is read; a person's own choice may fill again. `NotFilled`: the sink did not put it in, and nothing is recorded. `hand_password` refuses a web attempt, and `fill_web` any other |
| `finish_attempt(token, result)` | records the server's answer (`Accepted`, `Rejected`, `Unknown`) with `record` for a key and `record_delivery` for a handed password; a rejection or unknown stops the entry, kept in the keychain; returns `AttemptRecord`: `stopped`, `nothing_sent` (the program never asked for the password, so nothing is recorded) and `emergency_use` for the reminder |
| `cancel_attempt(token)` | drops an attempt whose program never started; a handed password that the helper already took is recorded as unknown, and the stop is saved in local state |
| `disconnect(connection)` | the connection ended: its typed password, its confirmed host key or TLS key and its filled mark are forgotten |
| `picker_search(resource_file, query, limit)` | metadata of unlocked vaults; an entry that is the secret of an emergency account on the same resource is listed apart, and `choose` for that resource takes the emergency path (the core's `EmergencyRecord::names_item`, one rule for both). The emergency secret of another resource is an ordinary entry. Without a resource (a slot's everyday login) an emergency secret of any resource is listed apart |
| `unlock_kdbx(alias, password)`, `unlock_vaultwarden(password)` | starts the vault's helper and unlocks it; the helper keeps the open database or session key, the core keeps nothing of the password |
| `quick_unlock_key(vault)` | the name of the vault's quick unlock item: a digest of where an unlock of `vault` goes on this computer (the KDBX file and key file, or the default Vaultwarden server and account), never of its alias, so a pull cannot choose which item the shell reads; `None` if it is not mapped |
| `quick_unlock(vault, key, password)` | a person clicked **Unlock with Touch ID** (ADR 0004, decided on 2026-12-03): the password from the item `key` goes in as a typed one does, and the core keeps nothing of it. Refused with nothing sent when the vault is no longer mapped where `key` was named for (`MappingChanged`), and when `bw` is logged out (`NeedsTypedPassword`): a stored password only goes to `bw unlock`, never to `bw login`. `WrongPassword` means the stored password was rejected |
| `lock_all(event)`, `tick()` | locking on a person's request, screen lock, logout and sleep (always, with no setting), and after the idle time without a vault read; locking ends the helpers at once, also during an unlock or a search, and clears typed passwords; `tick` also clears typed passwords not used for the idle time and locks a vault whose helper sent something nobody asked for |
| `set_auto_lock_minutes(minutes)` | the idle time of vaults and typed passwords, a local app setting of 1 to 240 minutes (15 by default); other values are refused, also by `open_logins` |
| `vault_statuses()` | which vaults are mapped and unlocked |
| `vault_settings()` | for the settings: every vault that the workspace's references or the person's own logins name, and every vault mapped here (`VaultSetting`: `kdbx:<alias>`, `vaultwarden` or `vaultwarden:<alias>`, its kind, whether the workspace names it, its mapping, whether it is unlocked, and its `quick_unlock_key` when an unlock can open it); KDBX aliases first. Never a value |
| `set_vault_mapping(vault, mapping)`, `remove_vault_mapping(vault)` | a person maps a vault in the settings (`VaultMappingValue`: a KDBX file and key file, or a Vaultwarden server, e-mail address and CA file), or removes the mapping. **Local state only**, saved in the keychain at once; if the save fails, nothing changes (`MappingFailure::LocalState`). A change drops every binding of the vault's items (ADR 0004: a new mapping asks again) and returns how many (`MappingSaved`); confirmation steps for its items that wait for a click are dropped; the vault is locked, and an unlock that started before the change ends as `Cancelled`. A path is stored exactly as chosen |
| `login_slots()` | for the settings: every personal login slot that the workspace's access entries name (inherited ones too) and every slot this person set up (`LoginSlotRow`: its name, whether the workspace names it, the resources that name it, the methods shared data names, whether an emergency entry names it, `SlotStatus` `NotSetUp`, `SetUp` or `MissingMethods`, where a resource with its own login is checked against that login, its login and its separate logins). Metadata only: a vault entry by its vault, id and field, a key by its fingerprint |
| `set_login_slot(name, login)`, `remove_login_slot(name)` | a person sets up a slot (`SlotLoginValue`: a user name, methods, each a vault entry chosen in the picker or a key from the agent by its fingerprint, and a preferred method), or removes it. **Local state only**, saved in the keychain at once; if the save fails, nothing changes (`SlotFailure::LocalState`). A change drops each confirmed use, remembered choice and default that the slot no longer gives (ADR 0004: a new mapping asks again), and confirmation steps through the slot that wait for a click; `SlotSaved` says how many. Emergency limits and stops stay. Its per-resource preferences, `sudo` item, separate logins and certificate and ticket mappings (which the shell cannot set up yet) are kept |
| `set_separate_login(name, resource_file, login)`, `remove_separate_login(name, resource)` | a resource's own login for a slot, which replaces the whole slot there (ADR 0004: "it can differ for one resource"); the slot must be set up. Same rules as `set_login_slot`. `remove_separate_login` also takes a resource id, for a resource the workspace no longer has |
| `check_slot_login(name, login)` | the core's rules for a slot's login, without saving: `None`, or a `SlotCheck` (a name that is not a short name, a user name OpenSSH cannot take, no method, two of one, a preferred method the login lacks, a fingerprint that is not `SHA256:` and 43 characters of base64, a vault that is not `kdbx:<alias>` or `vaultwarden`) |
| `check_vault_mapping(mapping)` | the core's rules for a mapping, without saving: `None`, or a `MappingCheck` (an empty or relative path, a control character, a server that is not `https://` or has a user name, query or fragment, an account that is not an e-mail address, and so on) |
| `set_bw_program(program)` | the `bw` program changed in the settings; the next Vaultwarden unlock uses it |
| `pending_emergency_changes()`, `confirm_emergency_change(change)` | emergency marks that shared data dropped, waiting for a person |
| `reload(workspace)` | the same workspace read again after a write in the app, a pull or a conflict: its emergency marks are remembered and saved first, then the choice of logins sees its entries; unlocked vaults, choices, bindings and stops stay, and an attempt chosen before sends nothing. Another workspace id is refused, and the earlier load stays |
| `carried_over_from()` | the earlier id, mode and location when local state was carried over because the workspace id or mode changed or the folder moved: limits were kept and every binding dropped, so the shell tells the person why each use asks again |
| `bw_program_version(paths, program)` | the `bw` version for the settings, after refusing a program that other users can change |
| `check_bw_program(program)` | whether a `bw` program passes that same check (`leyline_program_check::check_program`, which the vault helper applies too; the app links `leyline-vault` only without `reading`), without running it, so the settings offer Homebrew's `bw` only when it would be accepted |
| `unused_bw_folders(bw_data, keychain, open, remembered)` | for the settings: the `bw` folders that no mapped account uses, with size, last change and why one cannot be removed (`BwFolders::Listed`); `Unsure` when a local state cannot be read, so every folder is kept; `Unreadable` when Leyline's `bw` folder is not a plain folder. `open` are the logins of the open workspaces, `remembered` the locations of the open and remembered ones ([local state](../../docs/local-state.md#vault-mappings)) |
| `remove_bw_folders(bw_data, keychain, open, remembered, names)` | a person removed these folders: in use is checked again, and each is removed or refused on its own (`BwRemoval`). It never runs `bw` and never removes anything by itself |

- **Only a person:** no call takes a caller, so the shell cannot act as a plan, connector or anything else.
- **No value comes back:** no call returns a secret, its length or whether it has control characters. `fill_web` gives one to the shell's sink, for a ready web attempt only. Untrusted names come as `ShownText`, cut and flagged.
- **Tokens** belong to one `Logins`. A token of an earlier load, or one already used, is refused.
- **Worker-only:** `open_logins`, the unlocks, `connect`, `try_again`, `log_in_as`, `choose`, `manual_login`, `manual_key`, `confirm_emergency_connection`, `picker_search`, `hand_password`, `hand_rdp_password`, `fill_web`, `finish_attempt`, `vault_settings`, `set_vault_mapping`, `remove_vault_mapping`, `login_slots`, `set_login_slot`, `remove_login_slot`, `set_separate_login`, `remove_separate_login`, `reload`, `bw_program_version`, `unused_bw_folders` and `remove_bw_folders` read the keychain or ask a helper, which can take seconds. `check_bw_program` reads the file system, so it runs off the main thread too. The other calls wait for those, so the shell calls everything off its main thread except the five below. `fill_web` calls its sink on the same worker thread, and `Logins` stays busy until the sink returns.
- **Main thread allowed:** `lock_all`, `tick`, `set_auto_lock_minutes`, `check_vault_mapping` and `check_slot_login` never wait for a helper or another call. Locking stops each helper at once, and an unlock in progress then fails as `Cancelled` and unlocks nothing.
- **Quick unlock** (Touch ID) is the shell's: it keeps the vault password in a Keychain item named by `quick_unlock_key`, reads it only after a person's click, and hands it to `quick_unlock` ([macOS: Quick unlock](../../../platform/macos/docs/quick-unlock.md)). The core never asks for it, stores it or returns it. A KDBX database that needs a hardware key cannot be unlocked at all: keepass-rs is built without its challenge-response feature, and a mapping has no field for one.

- **SFTP** gets exactly SSH's rules. Telnet is refused with `plain-text-typed-only` and VNC with `opens-outside-leyline`.

Tests (`tests/logins.rs`): a binding confirmed once and saved, then auto is
ready, also after loading again. A key attempt recorded, a rejection that
stops the entry (kept after loading again) and a try again that clears it.
A typed password that goes once through the askpass socket and is then
gone. A handed password never asked for, which records nothing. A rejected
handed password that stops the entry. Disconnecting, which forgets the
typed password and the host key. A token used twice or from an earlier load
is refused. No value in any result. Emergency access refused for auto.
`log_in_as` opening the picker for an emergency, an ordinary and a web entry. An emergency account's vault item chosen for another entry, which gets the emergency screen. Local state carried over after a mode change, without bindings and with its
limits. Locking during an unlock that never ends. A hand-over cancelled after the helper asked, whose stop holds after a new load. An SSH password refused
until a host key is confirmed for that connection, address and port.
Vaults start locked, and unlock failures (no helper, no mapping). A quick unlock named by the mapping, refused with another item's name or after a remap, and the same name for each way the default Vaultwarden account is named. The idle time refused outside 1 to 240 minutes. The settings' list of named and mapped vaults. A mapping saved at once and read again, which the helpers then know. Remapping or removing a mapping, which drops the vault's bindings in the keychain. Invalid mappings and unknown vaults, which change nothing. A keychain that refuses the save, which leaves the mapping and its binding as they were. A mapping changed during an unlock, which cancels it. Each Vaultwarden account unlocked in its own `bw` folder, so a remap never reaches the old account's `bw`. And the check without saving. Personal login slots (`mod slots`): a slot the workspace names is listed and the picker's `slot-not-mapped` names it. A slot set up through the FFI is saved at once, read again by a new load, and logs in after one click. A method the slot lacks opens the picker. Invalid slots, an unknown resource and a separate login of a slot that is not set up change nothing. A change drops the confirmed use and a confirmation that waits for a click. Removing a slot. A resource's own login and removing it. A keychain that refuses the save leaves the slot unset.

`tests/rdp_logins.rs`: the RDP target. No RDP password without a TLS key confirmed for that connection, address and port (an SSH host key, another port or connection). A typed password that goes into the matched session's pipe and never to the askpass helper, not twice for one session attempt, and again to each matched reconnection. Another key in a reconnection, `disconnect`, `lock_all` and `cancel_attempt`, after which it goes no more (a unit test in `src/logins.rs` checks that the end of the attempt clears it in the core). Another key at the first delivery, which gets nothing and drops the attempt. A descriptor that is not a pipe. And, with a synthetic vault helper, a reconnection that reads the vault again once per matched attempt, nothing after a lock, and a result recorded once.

`tests/bw_folders.rs`: folders mapped by open logins and by a remembered location are kept and the others, the earlier shared folder included, listed and removed, each refusal with its reason. An unreadable state keeps every folder. An unlocked vault's folder is refused as unlocked, and after a remap the old account's folder goes. A link and a linked `bw` folder are reported.

`tests/web_logins.rs`: no web password without a TLS key confirmed for that connection, address and port (plain HTTP, another port or connection, an SSH host key). A typed password that goes once into the fill sink and never to the askpass helper, after which `connect` and `try_again` open the picker with `already-filled` while a person's own choice may fill again, and a cancelled fill that is recorded as unknown and stops the entry. A sink that refuses, which records nothing. A rejected fill that stops the entry. Two ready attempts of auto for one connection, with a synthetic vault helper, of which only the first fills. And an SSH attempt that never goes into a page.
