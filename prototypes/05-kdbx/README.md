# Prototypes 5 and 8: KDBX

Tests how Leyline can read KDBX entries by UUID, and add entries to a database
that people edit by hand. It covers only the KDBX parts. There is no app code
here. Every database is synthetic and is made at run time.

```sh
./run.sh            # needs cargo and keepassxc-cli
./run.sh --update   # also replaces results.txt
```

The script works in a new temporary directory and removes it at the end. It
exits with 0 if the results match [results.txt](results.txt). **That does not
mean that every test passed:** a FAIL is a finding about a method. The test
names below are the ids in that file. Tests that need the KeePassXC window are
in [MANUAL.md](MANUAL.md).

## Recommendation

- **Read** with keepass-rs, by UUID only, and never write with the reader.
- **Add** with method 1, as follows. It is **a candidate, not a pass**: C5, C6 and C9 fail, and the GUI tests have not been run.
  1. Read the file once, and keep those bytes as the base. All work happens on a private copy of them.
  2. With keepass-rs, make a small database with only the new entry and its group. Choose the entry's UUID. Use the real group's UUID and name, with times at the epoch. Add no custom data, and never let KeePassXC save this file.
  3. Run `keepassxc-cli merge` on the private copy, with its own config paths. Passwords go in through stdin.
  4. Compare the copy before and after, with two decoders. Only the new entry and KeePassXC's own fields may differ. Otherwise stop.
  5. Check that the live file is still the base. **Exchange** the files atomically, then check the file that came out. If it is not the base, exchange them back.
  6. Keep the backup and the new file. Later, check that the UUID still exists, and report it if it is gone.
- **If the manual tests fail**, use method 2. It never writes to the main database, but its own file has the same races (S3).

## Results

2026-12-01, macOS 27.2.1 on arm64. Linux is **not tested**.

### Reading

| Tests | Question | Result |
|---|---|---|
| R1 | KDBX 4.1 (AES-KDF, Argon2d, Argon2id), 4.0 (Argon2id) and 3.1 (AES-KDF) open | PASS |
| R2 | A wrong password gives a clear error | PASS for KDBX4. **FAIL for 3.1:** "Padding error" |
| R3 | Reading leaves the bytes, inode, mtime and directory unchanged | PASS |
| R4, R5 | Password and key file (KDBX4, Argon2id, key file made by KeePassXC); a missing or wrong key file | PASS |
| R6, R7, R9, R10 | Renamed, moved and missing entries; two entries with the same title | PASS |
| R8, R12 | An entry in the recycle bin, and one deleted from it | PASS |
| R11 | Custom and protected fields | PASS |
| G1, G2 | A generated database built twice, then with a renamed entry | PASS |
| | Challenge-response | NOT TESTED |

An entry in the recycle bin, or in a group inside it, was deleted by a
person. **Report it as deleted and do not release its secret.** The UUID still
resolves, so the reader must check the parent groups. The bin's name depends
on the language, so find it by `RecycleBinUUID`.

keepass-rs has an optional `challenge_response` feature, which is off here. It
uses HMAC-SHA1 with a YubiKey slot and serial number, through the
`challenge_response` crate (0.5.46, MIT OR Apache-2.0, 2026-04-17). It also
has a software variant. Saving with keepass-rs makes a new challenge.

### Adding, method 1

The fixture sets history, current and old attachments, custom and protected
fields, a custom icon, custom data on the database, a group and an entry,
expiry, tags, colours, auto-type, `QualityCheck`, `PreviousParentGroup`, the
recycle bin, templates, deleted objects and metadata. KeePassXC writes each
fixture last. Two views are compared: the `keepassxc-cli` export, and the
keepass-rs model with the format version, cipher and KDF. The export leaves
out KDBX4 attachments, so KeePassXC checks the current one directly, and
checks the old one by rewriting a copy.

**strict:** nothing but the new entry changes. **data:** KeePassXC's own
fields may change too. These are `KPXC_RANDOM_SLUG` and every stored
`_LAST_MODIFIED`, including those **in existing entries and groups**. A0 shows
that a KeePassXC save without Leyline changes the same fields.

| A1 | 4.1, three KDFs | 4.0 | 3.1 |
|---|---|---|---|
| keepass-rs, strict | PASS | **FAIL:** becomes 4.1 | **FAIL:** cannot save |
| keepass-rs, data | PASS | **FAIL:** becomes 4.1 | **FAIL:** cannot save |
| `add`, strict | FAIL | FAIL | FAIL |
| `add`, data | **FAIL:** parent group times | **FAIL:** same | **FAIL:** same |
| `merge`, strict | FAIL | FAIL | FAIL |
| `merge`, data | PASS | PASS | PASS |

Taken strictly, **no method passes for every format**. `merge` changes only
KeePassXC's own fields. keepass-rs changes nothing in 4.1, but its README
calls writing experimental, and 4.0 is what KeePassXC writes when a database
uses no 4.1 feature.

| Tests | Question | Result |
|---|---|---|
| A2 | keepass-rs saves the 4.1 AES-KDF fixture without an edit, and nothing changes | PASS |
| A3 | Public custom data in the header is kept, all three methods | PASS |
| A4 | `merge`, when the group in the small database has new times | **FAIL:** the real group is renamed and moved, and its notes and times change |
| A5 | `merge` keeps the database custom data, small database without custom data | PASS |
| A6 | The same, when KeePassXC saved the small database | **FAIL:** the main database's custom data is deleted |
| A7 | `merge` keeps a live entry that is also in `DeletedObjects` | PASS |
| U1 | `add`: compare the UUIDs before and after in a private copy | PASS |
| U2 | `show --all` prints the UUID of an entry path | PASS |
| U3, U4 | `show` tells entries with the same title apart, or accepts a UUID | **FAIL** |
| U5 | `add` accepts a title with a slash | **FAIL** |
| V1 | Process arguments contain no entry value or password | **FAIL for `add`** (title, username and URL, not the password), PASS for `merge` |

- **A6 depends on timing.** KeePassXC sets `_LAST_MODIFIED` to the time of reading, in whole seconds. If the small database opens in a later second and has custom data, `merge` deletes keys that it does not have. A slow KDF makes this likely, so A5 and A6 wait 2.5 s between the two passwords.
- **UUIDs:** `merge` needs no lookup, because Leyline chooses the UUID. For `add`, U1 is reliable only in a private copy. U2 finds one entry by path, so it is ambiguous after U3.
- **Every `keepassxc-cli` start reads the KeePassXC config, and can migrate it.** Always set `KPXC_CONFIG`, `KPXC_CONFIG_LOCAL` and `HOME`, as [src/kx.rs](src/kx.rs) does. Its messages follow the system language, so never parse them.

### Conflicts

[src/commit.rs](src/commit.rs) can stop between its steps. A test places the
other writer, or a process exit, at an exact point. **Rename** replaces
whatever is at the target. **Exchange** (`RENAME_SWAP`, `RENAME_EXCHANGE`)
swaps the two files.

| Tests | Event | Rename | Exchange |
|---|---|---|---|
| C1 | None; the backup matches the old file | PASS | PASS |
| C2 | A change before the check | PASS | PASS |
| C3 | A change between the check and the replacement | **FAIL:** lost, also from the backup | PASS: undone |
| C4 | An atomic replacement by a sync tool in the same gap | **FAIL:** lost | PASS: undone |
| C5 | A stale version arrives after the commit | **FAIL** | **FAIL:** only our copy has the entry |
| C6 | A late in-place write through an old file handle | **FAIL:** lost | **FAIL:** lost |
| C7 | A process exit at each step: a complete live file and a valid backup | PASS | PASS |
| C11 | An exit right after replacing another writer's change | **FAIL:** lost | PASS: kept in the temporary file |

| Tests | Question | Result |
|---|---|---|
| C8 | Exchange, three writers: every version still exists | PASS |
| C9 | Exchange, three writers: every change is in the live file | **FAIL:** one is only in the temporary file |
| C10 | An exclusive `flock` stops `keepassxc-cli` | **FAIL:** it writes anyway |
| F1 | A read-only file is refused, by the commit and by `add` | PASS |
| F2, F3 | A read-only directory; a file with a second hard link | PASS: refused, unchanged |
| M1, M3 | Permissions and symlinks, by the commit and by `add` | PASS |
| M2 | Extended attributes | PASS for the commit, **FAIL for `add`** |

**No test here makes the race go away.** Exchange finds a replacement in the
gap and undoes it. These risks remain:

- Until the undo, or until recovery after a crash, the live file does not have the other change. A program can read it, save it or sync it.
- A third writer can need a manual merge (C8, C9).
- A program can still replace our version later (C5). Leyline can only notice that the UUID is gone.
- A program that writes in place through an old handle can lose its change (C6). Keeping the swapped-out file instead of deleting it might save that write. This is not tested.
- Locks only help between programs that use them (C10).

After a crash, Leyline must look for the temporary file **before** it deletes
anything (C11). A backup makes recovery possible but prevents nothing. The one
made before the gap does not have a change from inside it (C3). `fsync` is
called on the files and their directories, but only a process exit was tested,
not a power failure.

### Adding, method 2

| Tests | Question | Result |
|---|---|---|
| S1 | Three adds keep earlier entries, and `keepassxc-cli` reads them | PASS |
| S2 | The main database, with no write access to it or its directory, is read and stays unchanged | PASS |
| S3 | A save by hand in the separate database, inside the gap | **FAIL with Rename**, PASS with Exchange |
| | AutoOpen in KeePassXC | NOT TESTED |

AutoOpen, from the 2.8.0 documentation: `AutoOpen` must be a child of the root
group, with exactly that name. In each entry, the URL is the database path
(`{DB_DIR}` works), the username is the key file path, and the password is the
database password. `IfDevice` limits it to some computers. This means that:

- A person must add the AutoOpen entry, because Leyline never writes to the main database.
- Anyone who can open the main database can open the second one.
- Nothing found in the documentation makes the second database read-only, so people can edit it and cause conflicts.
- keepass-rs does not set the dates in `Meta` for a new database. KeePassXC then shows the time of reading, so Leyline must set them, as S1 does.

## Not tested

- The KeePassXC window, sync tools, AutoOpen and challenge-response: see [MANUAL.md](MANUAL.md).
- Linux, network file systems, ACLs, a full disk and a power failure. Some file systems have no atomic exchange. Leyline must then refuse to write, not fall back to Rename.
- Databases that another program wrote last. KeePassXC's first save also writes default values, so the comparison may refuse to add. XML elements that neither program knows are not covered: from the source, both drop them.
- Twofish and ChaCha20, KeeShare, large databases, and `merge` with a key file.
- A target group that was deleted or is in the recycle bin. Leyline must check this first, because `merge` follows the UUID.

## Versions and sources

Checked on 2026-12-01.

| Part | Version | Licence |
|---|---|---|
| keepass-rs | 0.18.5, 2026-11-30 | MIT |
| KeePassXC, with `keepassxc-cli` | 2.8.0, 2026-10-21, commit `1c2f23e` | GPL-2.0 or GPL-3.0; run as a program, no code copied |
| Rust | 1.100.1 | |

**All 108 crates in the lockfile, with their licences, are in
[DEPENDENCIES.txt](DEPENDENCIES.txt).** Some of them are only for other
platforms. Most are MIT or Apache-2.0. `sha1_smol` is BSD-3-Clause, `zlib-rs`
is Zlib, and one crate also needs Unicode-3.0. This harness turns on the
`serialization` feature of keepass-rs, which dumps protected values. **Never
turn it on in the app.**

**keepass-rs maintenance:** the repository is active and not archived. It has
17 open issues and pull requests, and two people made most of the commits.
There were seven releases on 2026-11-30, with fixes for attachments and for
reading fields. The API changes often, so pin the exact version, and run this
harness again before each update. Open issues that matter here: #391 (some
buffers with secrets are not cleared), #395 (a malformed header can crash the
parser), #373 (no KDBX 4.0 saving) and #389 (history order).

- <https://crates.io/crates/keepass/0.18.5> and <https://github.com/sseemayer/keepass-rs>, with its issues
- <https://crates.io/crates/challenge_response>
- <https://github.com/keepassxreboot/keepassxc/releases/tag/2.8.0>
- AutoOpen and save methods: <https://github.com/keepassxreboot/keepassxc/blob/2.8.0/docs/topics/DatabaseOperations.adoc>
- Config paths: <https://github.com/keepassxreboot/keepassxc/blob/2.8.0/docs/topics/AdminOptions.adoc> and [UserInterface.adoc](https://github.com/keepassxreboot/keepassxc/blob/2.8.0/docs/topics/UserInterface.adoc)
- Source files at tag 2.8.0: `src/core/Merger.cpp`, `CustomData.cpp`, `Config.cpp`, `Database.cpp`; `src/cli/keepassxc-cli.cpp`, `Add.cpp`, `Merge.cpp`; `src/gui/Application.cpp`, `DatabaseWidget.cpp`

## Files

| File | Content |
|---|---|
| `run.sh` | Builds, runs, compares and cleans up |
| `src/main.rs` | The tests, and the helpers for MANUAL.md |
| `src/commit.rs` | Backup, check and replacement, with stops between the steps |
| `src/diff.rs` | The two views and their comparison |
| `src/fixture.rs` | Synthetic databases |
| `src/kx.rs` | `keepassxc-cli` with its own config |
