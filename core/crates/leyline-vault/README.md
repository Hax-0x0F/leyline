# leyline-vault

Reading secret values from vaults, for Leyline's vault helper
([ADR 0004](../../../docs/adr/0004-secrets.md)). It runs in a helper process,
one for each vault (decided on 2026-12-02), never in code that serves Claude.
It depends on `leyline-sealed`, not on `leyline-core`: a helper gets
references, not a workspace. A value leaves only as a `Delivery` under a
permit ([`leyline-sealed`](../leyline-sealed/README.md)).

It reads KDBX databases and Vaultwarden through `bw`. The helper process is
`leyline-vault-helper`.

## KDBX

keepass-rs 0.18.5 reads the database, by entry UUID only, and never writes
(see [DEPENDENCIES.md](../../DEPENDENCIES.md#kdbx) for the version and its
known risks). A KDBX helper opens the database once, keeps it open while the
vault is unlocked, and answers requests until locking ends it (decided on
2026-12-02; this replaced an earlier decision that it exits after each read).
So the decrypted database, including values in buffers keepass-rs does not
clear (#391), stays in the helper's memory for the whole unlocked period:

1. `KdbxFile::read_file` opens the path read-only and without waiting on a pipe, refuses anything but a regular file and anything over 64 MiB, reads it whole, and refuses a file that changed size while it was read. A file that cannot be read fully is an error, never a missing entry.
2. The outer header is read before any key is derived (`header::check`), and runaway KDF settings are refused (`KdfTooCostly`). The whole header is read to its end field, and a repeated field or KDF setting is refused, because keepass-rs would use the last copy.
3. `KdbxUnlock` is a `TargetSink` for the database's own unlock target. The password arrives as a delivery, reaches keepass-rs only, and a key file is read from its path (at most 1 MiB). A failed unlock leaves only the error kind in the receipt.
4. `OpenKdbx::state(uuid, field)` gives the entry's state and user name without a value; `read(permit, uuid, field)` seals one field under a permit; `search(query, limit)` gives `EntrySummary` metadata.

- **UUIDs:** `KdbxUuid::parse` takes only the 8-4-4-4-12 lower-case form that shared data uses.
- **Recycle bin:** an entry in the bin, or in a group inside it, is `Deleted` and never read.
- **Fields (O2):** the password, and other fields only when they are protected. The title, user name, URL and notes, TOTP fields (`otp`, `TOTP …`, `TimeOtp-…`, `HmacOtp-…`) and plain visible fields are refused.
- **Search** matches only the title, user name, URL and tags, case ignored. A password or any other field is never searched, and a summary holds no value.
- **Errors** are fixed `VaultError` variants. No message from keepass-rs, which could quote a value, is kept. KDBX 3.1 reports a wrong password as a padding error, so it is `WrongKeyOrDamaged`.
- **Duplicate UUIDs** refuse the whole database (`DuplicateIds`); keepass-rs does this itself.

### KDF limits

| Setting | Limit | Measured on 2026-12-02 |
|---|---|---|
| Argon2 memory | 1 GiB | keepass-rs's default: 1 MiB |
| Argon2 lanes | 16 | keepass-rs's default: 4 |
| Argon2 iterations | 256 | keepass-rs's default: 50 |
| Argon2 work (iterations × MiB) | 16 384 | |
| AES-KDF rounds | 2^30 | `keepassxc-cli db-create` 2.8.0: 1 000 000 by default, 6 666 666 for `-t 100` on an Apple M-series Mac |

`keepassxc-cli` 2.8.0 writes KDBX 3.1 with AES-KDF, so its Argon2 defaults
were not measured here; the KeePassXC application's settings are not checked
yet. The limits are `KdfLimits`, and a caller can lower them. A timeout for
unlocking and `RLIMIT_AS` belong to the helper process.

## Vaultwarden (`bw`)

`BwVault` runs the `bw` program from the app's settings (O4), with the rules
decided after prototype 5 (macOS 27.2.1, `bw` 2026.11.1, Vaultwarden 1.37.5):

- **Its own folders:** `HOME`, `TMPDIR` and `BITWARDENCLI_APPDATA_DIR` inside a folder for this vault, each mode 0700.
- **An environment built from nothing:** `PATH` (the folder of `bw`, so the `node` beside it is found, then `/usr/bin:/bin`), `HOME`, `TMPDIR`, `BITWARDENCLI_APPDATA_DIR`, `LANG=C` (what prototype 5 used), `NODE_EXTRA_CA_CERTS` when a CA file is chosen for the vault (O3), and `BW_SESSION` when unlocked. Nothing of the helper's own environment reaches `bw`.
- **The master password** arrives as a delivery for the vault's unlock target and is written into a pipe, which `bw` reads as `--passwordfile /dev/fd/N`. The read end is inherited by clearing close-on-exec just before the start; a helper starts one program at a time, so no other child gets it.
- **The session key** from `login --raw` or `unlock --raw` is sealed under the helper's own permit and delivered into a `SessionKey`, a sink for the helper's session target, which keeps it in memory that is cleared on drop and gives it only to `BW_SESSION`. It must be printable ASCII. `lock` forgets it even if `bw lock` fails.
- **`--nointeraction` first and stdin closed**, so a locked vault or a wrong password fails at once.
- **The program is checked first** (decided on 2026-12-02): `check_program` refuses a `bw` that other users can change: the file and every folder on its path, as given and as linked, must be owned by this user or root and not writable by group or others (a root-owned sticky folder such as `/tmp` is allowed; below a folder others cannot enter, such as a home folder of mode 0700, nothing is reachable). On macOS an access control list that lets anyone write (`write`, `append`, `add_file`, `delete_child` and the like) is refused too, read from `/bin/ls -lde` because `stat` does not show it, and a folder of mode 0700 with an ACL that lets anyone in no longer hides what is below; on Linux the group bits show a POSIX ACL's mask, so the mode check covers it. If `bw` is a script, its interpreter passes the same checks: the program on its `#!` line, and for `/usr/bin/env node`, the `node` that `env` finds in `bw`'s `PATH`. The JavaScript files `bw` loads are not checked. `version()` gives `bw --version` for the settings.
- **A closed set of commands** (`BwCommand`): `config server`, `login`, `unlock`, `lock`, `sync`, `status`, `list items`, `get item <id>`, `--version`. No `serve`, no `--session`, no `--search`.
- **Search** runs `list items` and filters the name, user name and URIs in the helper; the query never becomes an argument (S5). The output holds every value, so it is read into a buffer that is cleared, limited to 16 MiB, and parsed with values borrowed from it; only the one value asked for is copied, straight into `Sealed`.
- **By id:** `item(id)` refuses an id that `list items` has twice (`Ambiguous`, S7). An item in the trash is found with `get item` and is `Deleted`. `read` checks that `get item` returned that id.
- **Fields (O2):** the login's `password` and hidden custom fields only; `username`, `totp`, `notes`, and text fields are refused.
- **Output and time:** every command has a time limit (two minutes by default) and is stopped when it is over the limit or prints more than 16 MiB. `bw`'s own messages are thrown away, and every error is a fixed `VaultError`.
- `sync` runs after unlocking and when asked, never in a loop; the caller decides.

## Limits

- keepass-rs keeps the whole database, values included, in the helper's memory until the helper exits; some of its buffers are not cleared (#391). `Sealed` clears the copy that leaves.
- A key file's contents are a secret too; they stay in the helper.
- `Command::env` copies the session key into memory that std does not clear, the kernel copies it into `bw`, and a process of the same user can read `bw`'s environment (prototype 5, P3). Node.js keeps its own copies. Best effort.
- `bw` itself keeps a vault copy in its data folder; a copy of that folder made while unlocked, with the session key, still opens the vault (ADR 0004).

## Tests

- `src/header/tests.rs`: ordinary settings pass; 64 GiB of memory, a million iterations, 64 lanes, too much work and `u64::MAX` rounds are refused; empty files, other files, KDB 1, every truncation up to the KDF settings, and an unknown KDF.
- `tests/kdbx.rs`, on the committed fixtures: KDBX 4.1 and 3.1 open (R1); a wrong password and a missing or wrong key file (R2, R4, R5); a failed unlock leaves only the error kind; a delivery for another target never unlocks; reading leaves the bytes, inode and modification time unchanged (R3); by UUID only, and only the shared-data form (R6, R7, R9, R10); the recycle bin and a group inside it (R8, R12); protected fields read and every refused kind of field (R11, O2); search on metadata only, where a query equal to a password, protected field, note or TOTP secret matches nothing (S5); a generated database (G1, G2); truncated and half-written files are never `Missing`; a missing file, a folder and a pipe; a file over the limit; runaway KDF settings patched into a real header refused within two seconds; errors of damaged files hold no value (S4); and 2 000 random byte changes in a child process.
- `tests/bw.rs`, against a fake `bw` (`tests/fixtures/fake-bw/bw`, a shell script that records each call and answers from files): the master password only through the pipe, exactly (B1, P1); the session key only in `BW_SESSION` (B2); the environment is exactly the listed variables, and the folders are 0700 (L1); the CA file; the closed command set; a delivery for another target never starts `bw`; by id with the id checked, hidden fields read and every refused field (B9, B10); the trash, a missing item, duplicate ids, an item without a login; the query never in an argument, and a value never matched or shown (S5); wrong value types, broken JSON and `bw`'s error text give fixed errors with no marker (S4); output over the limit and a hang are stopped; lock forgets the key; a bad session key; a wrong password fails at once; a `bw` whose file or folder others can write, or that a link points into such a folder, is refused; the version. Markers are made when the test runs.
- **Not ported yet:** the rows that need a real `bw` and a Vaultwarden server (B3 to B8, B11 to B16, C1, F1 to F3, L2, L3, P0, P2, P3) stay in [prototype 5's kit](../../../prototypes/05-bw/README.md), which runs them against a disposable server. They must pass on Linux before a release for Linux.
- `tests/kdbx_fixtures.rs` builds the KDBX 4.1 fixtures when it is run by hand ([fixtures README](tests/fixtures/kdbx/README.md)).
