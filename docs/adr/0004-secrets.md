# 0004: Secrets stay in vaults

- Status: proposed
- Date: 2026-12-01

## Context

KeePassXC is a common personal vault and Vaultwarden, through `bw`, a common
shared one. Both must work well from the first version. A KeePass database may be
generated from another source and must then never be edited.

Teams mix personal accounts, shared accounts with a shared password, and shared
accounts that each person opens with their own SSH key. Some systems need a
password for `sudo` and others do not. Accounts are often not standardised yet,
so people must be able to work without changing the servers or the shared data
first.

## Decision

### References

Shared data holds references, never values:

| Provider | Reference | Notes |
|---|---|---|
| `keepass` | database alias, entry UUID, field | The alias maps to a path locally |
| `vaultwarden` | item UUID, field | Read through `bw` by id, never by name |
| `local` | slot name | Each person maps the slot locally: to a vault entry, Keychain or Secret Service item for a secret, or to a key in the agent for an SSH key |
| `ssh-agent` | public key fingerprint | SSH keys only. The same key for everyone. Only that key is offered to the target |

Names are for people. Leyline never uses one to choose a secret by itself. In
the picker, a person can search by name, and Leyline stores the id. If a generated
database derives its UUIDs from entry names, a rename changes the UUID.
Leyline then reports a missing reference and never guesses a match.

### Accounts and logins

A **login** is one account: a user name with a password, an SSH key or both.
The key is for logging in, and the password for `sudo`, or for logging in when
the login has no key. A password is read only when it is needed. Parts of two
logins are **never combined**, for example a shared user name with someone's
personal password. That also applies to inherited values.

Shared data can suggest a login:

| Case | In shared data | On each person's computer |
|---|---|---|
| Personal account | `account: personal` and a slot | the slot's user name, with a password, a key or both; it can differ for one resource |
| Shared account, shared secret | `account: shared`, usually a user name, and a secret reference. Without a user name, the vault item's own is used, or the picker opens | access to that vault |
| Shared account, personal key | `account: shared`, a user name and a `local` key slot | their own key in the agent |

A suggestion is optional. **Each person's own choice replaces the whole login.**
That choice stays local, so nobody has to standardise accounts first. Several
access entries can offer different logins for one resource. Leyline never
switches between them by itself.

### Choosing a login: auto, picker, manual

After the route and identity checks, Leyline offers three ways in this order.
**Log in as…** opens the picker at any time, and manual entry is always
available there.

1. **Auto** uses the first of these that exists:
   - the login that the person chose for this access entry,
   - the suggestion in shared data,
   - for SSH, the person's local default user name and key for the space, which they can change for one resource.

   The choice remembered for this access entry runs without asking while its
   binding is unchanged. For the other two, the person confirms the first use
   on each target with one click. **For SSH, auto tries the login's key first
   and offers only that key.** It uses a password only if the login has no key.
2. **Picker:** a native search of KeePassXC, Vaultwarden and the keys in the agent. Likely matches come first, such as a login used in the same space, but a person always chooses. The choice is for this time only, or is remembered for this access entry. Elsewhere in the space it is only a suggestion, and its first use on each target needs a click.
3. **Manual:** the person types a user name and password, or chooses a key. It needs no vault item and no setup on the server.

- If auto has nothing to use, the vault is locked or an item is missing, nothing has been sent. Leyline offers to unlock the vault, the picker or manual entry.
- **If the server rejects a login, Leyline stops after that one attempt, shows the error and opens the picker.** It never goes on by itself to the login's password, another key or another account, because more attempts can lock an account. It sends nothing more until the person chooses a login or tries again.
- Helpers give the picker names, user names, URLs and ids, but no secret values. A tool such as `bw` may still return full items to its helper. Claude never gets the picker's contents.
- **A typed password stays only in memory,** for this connection, its account and its `sudo`. Leyline clears it on disconnect, on lock or after the idle timeout, and never saves it by itself. Reconnecting needs it again. Clearing memory is best effort. After a successful login, the person can link an existing item. Leyline offers to save a new one only once that way of saving has passed its tests ([ADR 0009](0009-assisted-entries.md)).
- A program that cannot take a password safely, such as WinBox, gets none, whichever way the login was chosen.

### `sudo`

`sudo` uses the password of the account that logged in. It is optional: some
systems use `NOPASSWD`, for all commands or only for some. If `sudo` needs a
password and the login has none, the same choices apply: the picker, limited
to this account, or typing it.

In a terminal, **Insert account password** is a shortcut that the user presses:

- It sends the password of this session's account, and only to the active session. It **never adds Enter**: the user presses it after checking the prompt. A password with control characters, such as a line break, is refused, because it could act like Enter.
- The first use of a password for `sudo` on a target needs its own binding, even if the login used only a key. A typed password needs the same confirmation, but is not saved.
- **Leyline never inserts it because of text on the screen.** The server controls that text and can fake a `sudo` prompt.
- Claude's view of the session stops before the password is inserted, and stays paused until the user resumes it ([ADR 0012](0012-shared-views.md)). Before resuming, the user clears anything that should not be seen.
- **Leyline cannot know which program reads the password.** After `ssh`, `su` or a container shell inside the session, it can be another host or account. The shortcut shows the original target and account, and says this. A compromised server can also take the password. In a normal shell, the text is visible but does not run until someone presses Enter.

How Claude uses `sudo` is in [ADR 0006](0006-gateway-and-plans.md).

### KeePassXC

- KDBX is **read-only by default**, and always for generated databases. [ADR 0009](0009-assisted-entries.md) covers adding entries to databases that people edit by hand, which is a requirement. Each such database is enabled locally. Leyline never changes or deletes existing entries, or merges databases.
- The first candidate reads KDBX in a small helper process that holds the unlocked database. `keepass-rs` (MIT) reads KDBX3 and KDBX4 and has an optional challenge-response feature. Key files, KDFs, the released version and its maintenance still need checking.
- `keepassxc-cli` (2.8.0 checked locally) supports key files and YubiKey, but `show` takes an entry name or path, not a UUID. It is a fallback only if it can resolve an entry unambiguously.
- The KeePassXC browser protocol looks up logins **by URL**. It cannot select a given entry for SSH or RDP, so it is at most a later option for web logins. Whether a third-party app may use it was not established.
- **KeeShare** is the first candidate for adding entries: KeePassXC imports them from a separate file that only Leyline writes ([ADR 0009](0009-assisted-entries.md)).
- `keepassxc-cli` reads KeePassXC's configuration when it starts, and may update an old one. A helper always gives it a separate home and configuration directory. Confirm in a prototype that it does not use the user's own.
- An entry in the recycle bin keeps its UUID. Leyline reports it as deleted and never uses its secret.
- SSH keys that KeePassXC adds to the agent work through the `ssh-agent` provider. KeePassXC's agent and Secret Service integrations still need checking in its documentation.
- Leyline opens its own copy of the database, so KeePassXC does not need to be unlocked, and locking KeePassXC does not lock Leyline. Leyline has its own lock and idle timeout. After the file changes it reloads, and asks for the password again if it must.

### Vaultwarden

- Only a helper process runs `bw`. The session key stays in its memory and reaches only `bw`. The master password is never an argument or a file.
- Unlocking or locking Leyline must not disturb another `bw` session. A separate `BITWARDENCLI_APPDATA_DIR` is the first candidate, and prototype 5 decides.

### Binding

- The first use of a secret asks the user to bind it to its exact use: workspace (with its mode and location), resource, access, protocol, address and port, route and peer, account, target identity (SSH host key, TLS identity), secret reference and purpose (login or `sudo`). The first use of an SSH key is confirmed and bound in the same way, by its fingerprint. A local slot is bound to the item or key that it points to, so a new mapping asks again.
- The binding is stored locally. **If any part changes, Leyline asks again before it reads the secret or uses the key.** Pulled data can never renew a binding.
- A target without a verifiable identity, such as plain HTTP, needs an explicit warning and consent. A route check alone does not prove identity.
- Values are passed by pipe or file descriptor where the program allows it. They never go into arguments, logs or the workspace. A program that only accepts arguments, such as WinBox, gets no password from Leyline.

## Consequences

A shared account does not show in the device's log who used it. Personal keys
can, if the device records which key was used. Leyline's local log does not
replace the device's log. When someone leaves a team, shared passwords must be
changed, and that person's keys and accounts removed from the devices.

This ADR can be accepted when prototype 5 has chosen how to read KDBX, shown
that `bw` is isolated, and tested the choice of logins and the `sudo` shortcut.

Leyline, the helper and the program that receives a secret hold it in memory.
Same-user malware is out of scope ([threat model](../threat-model.md)).
