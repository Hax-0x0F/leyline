# Core: local state

Part of [Leyline core](../README.md).

## Local state

Each person's own choices on this computer: what their slots map to, their
defaults, remembered choices, confirmed bindings, entries stopped after a
rejected login, emergency marks they have seen, and where their vault aliases
point ([ADR 0004](../../docs/adr/0004-secrets.md#decided-on-2026-12-02-not-built-yet),
[ADR 0013](../../docs/adr/0013-repository-boundaries.md)). It is never read from
a workspace, and nothing in a workspace can name or change it. **It holds no
secret values.**

- **Where:** the platform's keychain, decided on 2026-12-02: the Keychain on macOS, Secret Service or `KWallet` on Linux. The core does no keychain I/O. A shell supplies a `LocalStateStore` that loads and saves one item's bytes, and `MemoryStore` stands in for it in tests. The adapters for each keychain come with the shells.
- **One item for each location, never named by shared data** (`StoreKey::for_place`, decided on 2026-12-02 after review B1): service `Leyline local state`, an account that is the SHA-256 of the location only (so no path names an item, and a pull cannot move the state to another item). The item also has a label for people. The workspace id and mode are inside the state. A second item (`StoreKey::for_workspace_id`) names the location where each workspace id was last saved, so a moved folder finds its state.
- **Carried over, never dropped:** if the item at the location names another workspace id or mode (a pull changed the id, `.git` was added or removed), or if there is no item but the same id was saved at another location (a moved folder or a copy), `load_local_state` gives `Loaded::CarriedOver`. The state moves to the new place (`LocalState::carried_to`) with its emergency marks, stops, choices and mappings, and **without any binding**, since each names the old place. A git remote's key binding is dropped too. So nothing is used without a person confirming it again. `open_for_logins` saves it at once and reports `carried_from`. Only when both the location and the id changed before it is opened again does a workspace start empty. The threat model names this limit.
- **Format `leyline.local/1`:** a JSON object with `format`, `workspace` and the parts that are set. `login_slots` (user name, at most one mapping per method, preferred method, per-resource preference, `sudo` item, and `resources`: a whole other login for one resource). `secret_slots`, `key_slots`, `space_defaults`, `resource_defaults` and `choices` (by `<resource id>/<access id>`). `bindings`, `stopped`, `last_access` (for each resource id, the id of the access entry opened last on this computer, which a double click opens again, [ADR 0020](../../docs/adr/0020-main-window.md#opening-a-resource)). `emergency` (marked entries, accounts with both slot and item, accounts waiting to be chosen again). `kdbx` aliases (database and key file paths), `vaultwarden` aliases (server, e-mail, CA file) and `default_vaultwarden`. And `git`: the author of commits, and for each remote URL its public key file, the person's description of who reads it and whether this computer pushed to it ([Git](git.md#local-state)). [tests/fixtures/local-state/alice.json](../crates/leyline-core/tests/fixtures/local-state/alice.json) shows every part.
- **Read strictly:** a state is read, written again and compared, so a field this version does not know, anywhere, refuses it (`Damaged`). The format has no place for a value, so a `password` or `token` field cannot be smuggled in, and `last_access` holds only slugs. Also refused: more than 4 MiB (`TooLarge`), a newer format (`NewerFormat`), another workspace or location, or a binding of one (`OtherWorkspace`), a `local` slot where an item belongs, and two mappings of one method in a slot or in a resource's own login for it.
- **Never empty by mistake:** `load_local_state` gives `Loaded::Ready` with an empty state only when no item exists, neither at the location nor for the workspace id. A state that cannot be read, or a locked keychain, gives `Loaded::Unreadable`: callers must not act as if it were empty, because its stops, bindings and emergency marks are unknown, and it is never overwritten.
- **No lost change:** `save_local_state` takes the version the state was loaded from (the SHA-256 of its bytes, or `Absent`), reads the item again, and refuses with `Changed` if it differs. A keychain has no compare-and-swap, so a write between that read and the save is not detected. Leyline writes local state from one place.
- **Stops are kept** for every caller, so after a restart nothing tries an entry again by itself until a person does (decided on 2026-12-02).

### Reachability switch

`reachability_off` turns the reachability checks off for one workspace on this computer
([ADR 0033](../../docs/adr/0033-main-window-layout-and-look.md#5-how-reachability-is-checked)).
It is in the workspace's local state, so a workspace cannot change it for anyone.
`LocalState::reachability_on` and `set_reachability_on` read and change it. The
FFI has `Logins::reachability_checks_on` and `set_reachability_checks_on`. On is the default and
is not stored. The state's format is still `leyline.local/1`, but a version that
does not know the field refuses a state that has it (`Damaged`), as for any field
(see "Read strictly" above). The results of the checks are never part of local state.

### Vault mappings

Where each vault alias points on this computer
([ADR 0004](../../docs/adr/0004-secrets.md#references)): a KDBX alias to a
database file and an optional key file, and the default Vaultwarden account
(references name no Vaultwarden alias yet) to a server, an e-mail address and
an optional CA file. A mapping is local state, so it is saved in the keychain
and **never comes from shared data**: `named_vaults(&workspace)` only lists
the aliases that a workspace's secret references name (in resources and in
the defaults of spaces and locations), and `LocalState::named_vaults` those
that the person's own logins name.

- `LocalState::set_mapping(&vault, VaultMapping)` and `remove_mapping(&vault)` change it. **A new mapping asks again:** a change, or a removal, drops every binding that names an item of that vault, so no secret is read from the new place until a person confirms the use. Emergency marks, stops and remembered choices stay. The same mapping again changes nothing. `MappingChange` says whether it changed and how many bindings went.
- **Checked, never changed:** `VaultMapping::check` refuses an empty or relative path, a control character, a path over 4,096 bytes and a server that is not `https://` (`bw` refuses plain HTTP). The check also refuses a server address with a user name, query, fragment, space or bad port, an account that is not one e-mail address, an alias that is not a slug, and a mapping of the other kind of vault (`MappingProblem`). **A path is stored exactly as the person chose it:** not resolved, made canonical or trimmed, and the core does not look at the file.
- **Each Vaultwarden account has its own `bw` folder:** `VaultwardenAccount::bw_folder` is a digest of the server and the account, and the FFI runs `bw` in that folder inside the app's `bw` folder. `bw` stays logged in to one account in its folder, so a remapped vault starts logged out in a new folder and logs in to the new account. The folder of an account that is no longer mapped stays on disk until the person removes it.
- **As built: removing old `bw` folders** (issue #10). Settings › Vaults lists the folders that no mapped account uses and removes one or all after a person confirms. Nothing goes by itself, and `bw` never runs for it. A folder is **in use**, and kept, if a Vaultwarden account, under any alias, is mapped in the local state of an open workspace or of a remembered one (in the shell's list of recent workspaces), or if its vault is unlocked now. An open workspace's state is read from its loaded logins, a remembered one's from the keychain item of its location. **When unsure, keep:** if any of those states cannot be read (a locked keychain, a damaged or newer item), nothing is listed or removed. The earlier shared folder (its `home`, `tmp` and `data` directly in the app's `bw` folder) is never in use. Removal stays inside the app's `bw` folder and refuses anything but a plain tree of this user ([leyline-vault](../crates/leyline-vault/README.md#the-bw-folders)). **A limit:** a workspace that is neither open nor in the recent list, such as one cleared from it, does not count. Removing its account's folder loses only `bw`'s login and cache: the next unlock needs a typed password and a new `bw login`, as after a remap.
- The first mapping of the default Vaultwarden account is kept under the alias `default` (`default-2` and so on if that is taken), which `default_vaultwarden` names.

Tests (`tests/vault_mapping.rs`): remapping an alias drops its bindings only, and a key file counts. The same mapping changes nothing. The default Vaultwarden account, also by its alias. Removing keeps stops, choices and emergency marks. An attempt chosen before a remap is never read (`Stale`). `src/mapping.rs` pins the quick unlock item names and checks that each account has its own `bw` folder, which the CA file does not change. The Vaultwarden accounts of a location's stored state are read under any alias, and a damaged one is an error. Invalid mappings change nothing. A path round-trips byte for byte through the store. And a workspace that names an alias, or tries to give a path in a reference, a resource or a file that looks like local state, maps nothing.

### Personal login slots

What each person's personal login slots map to on this computer
([ADR 0004](../../docs/adr/0004-secrets.md#accounts-and-logins)): shared data
says `account: personal` and a slot, and each person gives the slot a user
name, one or more methods (a vault item for a password, a key by its
fingerprint, and in the model a certificate identity or a ticket) and a
preferred one. A slot is local state, so it is saved in the keychain and
**never comes from shared data**: `named_login_slots(&workspace)` only lists
the slots that the workspace's access entries name, inherited ones
included, with the resources that name each, the methods that shared data
names for it, in all and on each resource, and whether an emergency entry
names it.

- `LocalState::set_login_slot(name, SlotLogin)` and `remove_login_slot(name)` change the slot. Its per-resource preferences, `sudo` item and separate logins stay when it is changed. `SlotLogin::check` refuses a name that is not the schema's slug, a user name that `ssh_user_is_valid` refuses, no method, two of one method, a preferred method the slot lacks, a fingerprint that is not `SHA256:` and 43 characters of base64, and a KDBX alias that is not a slug (`SlotProblem`). The same login again changes nothing.
- **A resource's own login** (ADR 0004: "it can differ for one resource"): `set_separate_login(name, resource, SlotLogin)` and `remove_separate_login`. It replaces the whole slot on that resource, so its user name and methods are never combined with the slot's, and the slot's `sudo` item does not apply there (`LoginSlot::for_resource`). It needs the slot set up (`NotSetUp`). The per-resource preference of a method is still kept for the slot itself.
- **A new mapping asks again** (ADR 0004: "a local slot is bound to the item or key that it points to"). A change drops what the slot no longer gives: each binding made through the slot whose user name, item or key it no longer has, or whose `sudo` item it no longer has. It also drops each remembered choice and local default (for a resource or a space) that came from it and that it no longer gives. A change of the preferred method alone drops nothing, since every binding names its method. Removing a slot, or a separate login, drops all of those that came from it. `SlotChange` says how many of each went. A binding of a `local` key slot with the same name is kept while that key slot gives it.
- **Emergency limits stay** (ADR 0004, decided on 2026-12-02: the slot name and what it pointed to are both remembered, and either keeps the limits). Nothing is removed from the emergency record, and where the slot was an emergency account, or one waiting to be chosen again, its new user name and credentials on that resource are remembered too. So a changed slot is still recognised, also with another user name. Stops stay.
- The choice of logins uses `for_resource`: the method named in shared data, else the separate login's preferred method, or the slot's preference for this resource and then its preferred method. Then its key, then its password. A method the slot lacks opens the picker (`MethodNotInSlot`) and nothing is sent.

Tests (`tests/slots.rs`): a slot never comes from shared data, and the workspace's slots are listed by name only. A slot set up through the core logs in after one click. A method that shared data names and the slot lacks opens the picker and reads nothing. The preferred method when shared data names none, and shared data's method before it. Invalid slots and a separate login of a slot that is not set up change nothing. A changed key or user name drops the binding and asks again, a changed preference alone keeps it, and the same login again changes nothing. Remembered choices and defaults from the slot go, others and stops stay. Removing a slot. A resource's own login, never combined with the slot, and removing it. Slots and separate logins round-trip through the store, which refuses a value. `tests/emergency.rs` has a changed, removed and separate slot that keeps its emergency limits, also after loading again.
