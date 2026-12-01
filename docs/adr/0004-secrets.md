# 0004: Secrets stay in vaults

- Status: proposed
- Date: 2026-12-01

## Context

KeePassXC is a common personal vault and Vaultwarden, through `bw`, a common
shared one. Both must work well from the first version. A KeePass database may be
generated from another source and must then never be edited.

## Decision

### References

Shared data holds references, never values:

| Provider | Reference | Notes |
|---|---|---|
| `keepass` | database alias, entry UUID, field | The alias maps to a path locally |
| `vaultwarden` | item UUID, field | Read through `bw` by id, never by name |
| `local` | slot name | Each person maps the slot to their own vault entry, Keychain or Secret Service item. Use it for personal logins |
| `ssh-agent` | public key fingerprint | Only that key is offered to the target |

Names are for people and are never used to look up a secret. If a generated
database derives its UUIDs from entry names, a rename changes the UUID.
Leyline then reports a missing reference and never guesses a match.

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

- The first use of a secret asks the user to bind it to its exact use: workspace (with its mode and location), resource, access, protocol, address and port, route and peer, account, target identity (SSH host key, TLS identity) and secret reference.
- The binding is stored locally. **If any part changes, Leyline asks again before it reads the secret.** Pulled data can never renew a binding.
- A target without a verifiable identity, such as plain HTTP, needs an explicit warning and consent. A route check alone does not prove identity.
- Values are passed by pipe or file descriptor where the program allows it. They never go into arguments, logs or the workspace. A program that only accepts arguments, such as WinBox, gets no password from Leyline.

## Consequences

Leyline, the helper and the program that receives a secret hold it in memory.
Same-user malware is out of scope ([threat model](../threat-model.md)).
