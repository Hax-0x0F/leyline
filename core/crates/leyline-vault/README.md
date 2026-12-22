# leyline-vault

Reading secret values from vaults, for Leyline's vault helper
([ADR 0004](../../../docs/adr/0004-secrets.md)). It runs in a helper process,
one for each vault (decided on 2026-12-02), never in code that serves Claude.
It depends on `leyline-sealed`, not on `leyline-core`: a helper gets
references, not a workspace. A value leaves only as a `Delivery` under a
permit ([`leyline-sealed`](../leyline-sealed/README.md)).

It reads KDBX databases and Vaultwarden through `bw`. The helper process is
`leyline-vault-helper`. Reading is the default feature `reading`. Without it
the crate has only [the `bw` folders](#the-bw-folders), which the app's FFI
uses, so the app links neither keepass-rs nor a way to run `bw`.

## KDBX

keepass-rs 0.18.5 reads the database, by entry UUID only, and never writes
(see [DEPENDENCIES.md](../../DEPENDENCIES.md#kdbx) for the version and its
known risks). A KDBX helper opens the database once, keeps it open while the
vault is unlocked, and answers requests until locking ends it (decided on
2026-12-02, which replaced an earlier decision that it exits after each read).
So the decrypted database, including values in buffers keepass-rs does not
clear (#391), stays in the helper's memory for the whole unlocked period:

1. `KdbxFile::read_file` opens the path read-only and without waiting on a pipe, refuses anything but a regular file and anything over 64 MiB, reads it whole, and refuses a file that changed size while it was read. A file that cannot be read fully is an error, never a missing entry.
2. The outer header is read before any key is derived (`header::check`), and runaway KDF settings are refused (`KdfTooCostly`). The whole header is read to its end field, and a repeated field or KDF setting is refused, because keepass-rs would use the last copy.
3. `KdbxUnlock` is a `TargetSink` for the database's own unlock target. The password arrives as a delivery, reaches keepass-rs only, and a key file is read from its path (at most 1 MiB). A failed unlock leaves only the error kind in the receipt.
4. `OpenKdbx::state(uuid, field)` gives the entry's state and user name without a value, `read(permit, uuid, field)` seals one field under a permit, and `search(query, limit)` gives `EntrySummary` metadata.

- **UUIDs:** `KdbxUuid::parse` takes only the 8-4-4-4-12 lower-case form that shared data uses.
- **Recycle bin:** an entry in the bin, or in a group inside it, is `Deleted` and never read.
- **Fields (O2):** the password, and other fields only when they are protected. The title, user name, URL and notes, TOTP fields (`otp`, `TOTP …`, `TimeOtp-…`, `HmacOtp-…`) and plain visible fields are refused.
- **Search** matches only the title, user name, URL and tags, case ignored. A password or any other field is never searched, and a summary holds no value.
- **Errors** are fixed `VaultError` variants. No message from keepass-rs, which could quote a value, is kept. KDBX 3.1 reports a wrong password as a padding error, so it is `WrongKeyOrDamaged`.
- **Duplicate UUIDs** refuse the whole database (`DuplicateIds`). keepass-rs does this itself.

### KDF limits

| Setting | Limit | Measured on 2026-12-02 |
|---|---|---|
| Argon2 memory | 1 GiB | keepass-rs's default: 1 MiB |
| Argon2 lanes | 16 | keepass-rs's default: 4 |
| Argon2 iterations | 256 | keepass-rs's default: 50 |
| Argon2 work (iterations × MiB) | 16 384 | |
| AES-KDF rounds | 2^30 | `keepassxc-cli db-create` 2.8.0: 1 000 000 by default, 6 666 666 for `-t 100` on an Apple M-series Mac |

`keepassxc-cli` 2.8.0 writes KDBX 3.1 with AES-KDF, so its Argon2 defaults
were not measured here, and the KeePassXC application's settings are not checked
yet. The limits are `KdfLimits`, and a caller can lower them. A timeout for
unlocking and `RLIMIT_AS` belong to the helper process.

## Vaultwarden (`bw`)

`BwVault` runs the `bw` program from the app's settings (O4), with the rules
decided after prototype 5 (macOS 27.2.1, `bw` 2026.11.1, Vaultwarden 1.37.5):

- **Its own folders:** `HOME`, `TMPDIR` and `BITWARDENCLI_APPDATA_DIR` inside a folder for this vault, each mode 0700.
- **An environment built from nothing:** `PATH` (the folder of `bw`, so the `node` beside it is found, then `/usr/bin:/bin`), `HOME`, `TMPDIR`, `BITWARDENCLI_APPDATA_DIR`, `LANG=C` (what prototype 5 used), `NODE_EXTRA_CA_CERTS` when a CA file is chosen for the vault (O3), and `BW_SESSION` when unlocked. Nothing of the helper's own environment reaches `bw`.
- **The master password** arrives as a delivery for the vault's unlock target and is written into a pipe, which `bw` reads as `--passwordfile /dev/fd/N`. The read end is inherited by clearing close-on-exec just before the start. A helper starts one program at a time, so no other child gets it.
- **The session key** from `login --raw` or `unlock --raw` is sealed under the helper's own permit and delivered into a `SessionKey`, a sink for the helper's session target, which keeps it in memory that is cleared on drop and gives it only to `BW_SESSION`. It must be printable ASCII. `lock` forgets it even if `bw lock` fails.
- **`--nointeraction` first and stdin closed**, so a locked vault or a wrong password fails at once.
- **The program is checked first** (decided on 2026-12-02): `BwVault::new` refuses a `bw` that other users can change, with the rule in [leyline-program-check](../leyline-program-check/README.md), which the app's settings use too. `version()` gives `bw --version` for the settings.
- **A closed set of commands** (`BwCommand`): `config server`, `login`, `unlock`, `lock`, `sync`, `status`, `list items`, `get item <id>`, `--version`. No `serve`, no `--session`, no `--search`.
- **Search** runs `list items` and filters the name, user name and URIs in the helper. The query never becomes an argument (S5). The output holds every value, so it is read into a buffer that is cleared, limited to 16 MiB, and parsed with values borrowed from it. Only the one value asked for is copied, straight into `Sealed`.
- **By id:** `item(id)` refuses an id that `list items` has twice (`Ambiguous`, S7). An item in the trash is found with `get item` and is `Deleted`. `read` checks that `get item` returned that id.
- **Fields (O2):** the login's `password` and hidden custom fields only. `username`, `totp`, `notes`, and text fields are refused.
- **Output and time:** every command has a time limit (two minutes by default) and is stopped when it is over the limit or prints more than 16 MiB. `bw`'s own messages are thrown away, and every error is a fixed `VaultError`.
- `sync` runs after unlocking and when asked, never in a loop. The caller decides.

## The `bw` folders

`bw_folders` lists the folders in Leyline's `bw` folder that the caller does
not name as in use or as the folder of an unlocked vault, and removes one on
a person's request. A folder of an account that is no longer mapped stays
until then ([ADR 0004](../../../docs/adr/0004-secrets.md#vaultwarden)). The
caller decides what is in use ([local state](../../docs/local-state.md#vault-mappings)).
It never runs `bw` and never removes anything by itself.

- **What it lists:** each account folder, named by 64 lowercase hexadecimal characters, and the earlier shared folder, whose `home`, `tmp` and `data` sit directly in Leyline's `bw` folder. It is listed and removed as one, by the name `shared`. Any other entry is not Leyline's and is left alone, such as `program-check`, where Settings run `bw --version` so that the check never makes the shared folder again. Each folder comes with the size of its files and its latest change.
- **By descriptor, no link followed:** Leyline's `bw` folder is opened with `O_NOFOLLOW` and must be a folder of this user. Every step below it is relative to a descriptor, with `O_NOFOLLOW` or `AT_SYMLINK_NOFOLLOW`.
- **A plain tree only:** a folder that is or holds a link, anything but folders and regular files, an item of another user, or more than 32 levels is listed with its `FolderProblem` and never removed. The whole tree is checked before anything goes, and each entry again as it goes.
- **Checked again at removal:** a name in use or of an unlocked vault is refused.
- **A failure part of the way** stops: what went stays gone, the rest stays, and the folder is listed again.

## Limits

- keepass-rs keeps the whole database, values included, in the helper's memory until the helper exits, and some of its buffers are not cleared (#391). `Sealed` clears the copy that leaves.
- A key file's contents are a secret too, and they stay in the helper.
- `Command::env` copies the session key into memory that std does not clear, the kernel copies it into `bw`, and a process of the same user can read `bw`'s environment (prototype 5, P3). Node.js keeps its own copies. Best effort.
- `bw` itself keeps a vault copy in its data folder. A copy of that folder made while unlocked, with the session key, still opens the vault (ADR 0004).

## Tests

- `src/header/tests.rs`: ordinary settings pass. 64 GiB of memory, a million iterations, 64 lanes, too much work and `u64::MAX` rounds are refused. Also covered: empty files, other files, KDB 1, every truncation up to the KDF settings, and an unknown KDF.
- `tests/kdbx.rs`, on the committed fixtures: KDBX 4.1 and 3.1 open (R1). A wrong password and a missing or wrong key file (R2, R4, R5). A failed unlock leaves only the error kind. A delivery for another target never unlocks. Reading leaves the bytes, inode and modification time unchanged (R3). By UUID only, and only the shared-data form (R6, R7, R9, R10). The recycle bin and a group inside it (R8, R12). Protected fields read and every refused kind of field (R11, O2). Search on metadata only, where a query equal to a password, protected field, note or TOTP secret matches nothing (S5). A generated database (G1, G2). Truncated and half-written files are never `Missing`. A missing file, a folder and a pipe. A file over the limit. Runaway KDF settings patched into a real header refused within two seconds. Errors of damaged files hold no value (S4). And 2 000 random byte changes in a child process.
- `tests/bw.rs`, against a fake `bw` (`tests/fixtures/fake-bw/bw`, a shell script that records each call and answers from files): the master password only through the pipe, exactly (B1, P1). The session key only in `BW_SESSION` (B2). The environment is exactly the listed variables, and the folders are 0700 (L1). The CA file. The closed command set. A delivery for another target never starts `bw`. By id with the id checked, hidden fields read and every refused field (B9, B10). The trash, a missing item, duplicate ids, an item without a login. The query never in an argument, and a value never matched or shown (S5). Wrong value types, broken JSON and `bw`'s error text give fixed errors with no marker (S4). Output over the limit and a hang are stopped. Lock forgets the key. A bad session key. A wrong password fails at once. A `bw` whose file or folder others can write, or that a link points into such a folder, is refused. The version. Markers are made when the test runs.
- **Not ported yet:** the rows that need a real `bw` and a Vaultwarden server (B3 to B8, B11 to B16, C1, F1 to F3, L2, L3, P0, P2, P3) stay in [prototype 5's kit](../../../prototypes/05-bw/README.md), which runs them against a disposable server. They must pass on Linux before a release for Linux.
- `tests/bw_folders.rs`, on synthetic folders in a temporary folder: a folder in use is kept and one not in use is listed with its size and removed. A folder of an unlocked vault is neither listed nor removed. The earlier shared folder goes as one and leaves account folders. Other names are left alone. A vault started in `program-check` makes no shared folder. A link in place of a folder, a link inside one, and Leyline's folder given as a link are never followed or removed. A file where a folder belongs. A folder that cannot be written stops the removal part of the way and is listed again. A missing folder.
- `tests/kdbx_fixtures.rs` builds the KDBX 4.1 fixtures when it is run by hand ([fixtures README](tests/fixtures/kdbx/README.md)).
