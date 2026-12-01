# Prototypes 5 and 8: KDBX

Tests how Leyline can read KDBX entries by UUID, and add entries to a database
that people edit by hand. It covers only the KDBX parts. There is no app code
here. Every database is synthetic and is made at run time.

```sh
./run.sh            # needs cargo and keepassxc-cli
./run.sh --update   # also replaces results.txt
```

**Exit code 0 from `run.sh` means "matches [results.txt](results.txt)", not
"everything passed".** That file holds 81 PASS and 37 FAIL. A FAIL is a finding
about a method. The test names below are the ids in that file. The script works
in a new temporary directory and removes it at the end. Tests that need the
KeePassXC window are in [MANUAL.md](MANUAL.md).

## Status and recommendation

- **Writing to the main database stays unavailable until a method passes.** No method in [ADR 0009](../../docs/adr/0009-assisted-entries.md) has passed, and there is no interim feature for adding entries.
- **KeeShare in Import mode is method 1 and the next one to test. This branch did not test it.** [What its tests need](#what-the-keeshare-tests-need) is listed below.
- **Read** with keepass-rs, by UUID only, and never write with the reader.
- **Method 2, `merge`**, is the best candidate for direct writing. It is **not a pass**: C5, C6 and C9 fail, the [comparison has blind spots](#the-a0-control-and-the-blind-spots), and the GUI tests have not been run. It also needs a change to [ADR 0004](../../docs/adr/0004-secrets.md), which rules out merging. The tested steps are:
  1. Read the file once, and keep those bytes as the base. All work happens on a private copy of them.
  2. With keepass-rs, make a small database with only the new entry and its group. Choose the entry's UUID. Use the target group's UUID and name, with times at the epoch. Add no custom data, and never let KeePassXC save this file.
  3. Run `keepassxc-cli merge` on the private copy, with its own config paths. Passwords go in through stdin.
  4. Compare the copy before and after, with two decoders. Only the new entry and KeePassXC's own fields may differ. Otherwise stop.
  5. Check that the live file is still the base. **Exchange** the files atomically, then check the file that came out. If it is not the base, exchange them back.
  6. Keep the backup and the new file. Later, check that the UUID still exists, and report it if it is gone.
- **Method 3, a separate database**, never writes to the main one, but its own file has the same races (S3). Method 4, adding the entry by hand, was not tested.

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

### Adding directly: keepass-rs, `add` and `merge` (method 2)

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
that a KeePassXC save without Leyline changes the same fields. Read
[the blind spots](#the-a0-control-and-the-blind-spots) before relying on a
"data" PASS.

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
| A4 | `merge`, when the group in the small database has new times | **FAIL:** the group in the main database is renamed and moved, and its notes and times change |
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
- **Every `keepassxc-cli` start reads the KeePassXC config, and can migrate it.** This includes `--version` and `--help`. Always set `KPXC_CONFIG`, `KPXC_CONFIG_LOCAL` and `HOME`. `run.sh` only finds the program. [src/kx.rs](src/kx.rs) is the only place that starts it, with an empty environment and all three paths inside the directory made by `mktemp -d`. Its messages follow the system language, so never parse them.

### The A0 control and the blind spots

A0 is a control: it shows what a KeePassXC save changes without Leyline. Its
condition changed twice during development, before the first commit:

| Version | KeePassXC does | Allowed changes |
|---|---|---|
| First | adds an empty group, removes it, then deletes it from the recycle bin | none, not even in KeePassXC's own fields |
| Second | adds an empty group, then removes it | `DeletedObjects` and KeePassXC's own fields |
| **Current** | only adds a group | that group, **any** time field of its parent (the root), and KeePassXC's own fields |

- **Why it changed:** the first version failed on the rich fixtures, because every save changes KeePassXC's own fields and the deletion added a `DeletedObjects` item. It then stopped on a plain fixture: KeePassXC had made a recycle bin with a localised name, so the path `Recycle Bin/Probe` did not exist. The second version wrongly assumed that a removed group is deleted at once. It moves to the recycle bin, so all five tests failed. The current version does not use the bin.
- **Effect on the results:** all five A0 tests changed from FAIL to PASS, so the totals went from 76 PASS and 42 FAIL to 81 and 37. No other result changed. A0 no longer covers removing a group.

**Yes, a real loss could go unnoticed.** These gaps were checked on 2026-12-01
in a temporary copy of the code, with made-up values. The tests were
deliberately **not** changed:

- **Root group times, A0 only:** a wrong creation or expiry time, or expiry flag, on the root group still passes. A1 does not allow changes to a parent's times, and `add` fails because of them.
- **KeePassXC's own fields, A0 and every "data" result in A1:** the comparison looks for text in the path, not for an exact key. It ignores any path that contains `KPXC_RANDOM_SLUG` or `/custom_data/_LAST_MODIFIED`. Losing a user's field such as `KPXC_RANDOM_SLUG_NOTES`, or custom data such as `_LAST_MODIFIED_BY_USER`, would **still pass**. Deleting one of KeePassXC's own fields also passes. A2, A4, A5, A6, S1, `manual add` and the check before each commit test use the same comparison.
- **What still shows it:** A0 and the A1 "data" results print these changes, but `results.txt` holds only PASS or FAIL. The A1 "strict" result has no exception for these fields, but it already fails for `add` and `merge`, so one more loss does not change it.
- **Attachments in A0:** only keepass-rs checks their contents. A1 also checks them with KeePassXC.

The fixtures have no such user fields, so **these results do not show that such
fields are kept**. Before method 2 can pass, the comparison must use exact
keys, values and places, and the fixtures need lookalike fields. That changes
the test, so it needs a separate decision.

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

### Adding to a separate database (method 3)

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

## What the KeeShare tests need

None of this is built yet. [Prototype 8](../../docs/prototypes.md) lists the
cases to run.

- **Environment:** a physical Mac, and a Linux virtual machine on KVM, as in [docs/testing.md](../../docs/testing.md). Each needs a separate account or machine where possible, and a recorded KeePassXC build that supports KeeShare. It is not known whether any part can be tested without the window, so plan for a person to run it.
- **Files:** a throwaway main database with history on, and a target group in Import mode. The share file has its own throwaway password, and only the test program writes it. Make everything at run time, and find out first which share formats and settings KeePassXC accepts.
- **A share writer** that only adds entries it created, never reuses another entry's UUID, replaces the file atomically, and can stop at each step. It also has to write a newer version of an entry, delete one, and restore an older file.
- **Checks:** who writes each file (hashes and times before and after each step), a full comparison of the main database without the blind spots above, and a lookup by UUID in it. An entry stays pending until that lookup succeeds. Add existing entries that an import could change by mistake.
- **Observation:** when KeePassXC imports (unlocked, locked, closed, then unlocked), when it saves the main database, and what it shows. Include history turned off, a wrong password, and a group that is deleted and created again.
- **Reset and cleanup:** a script that creates, resets and removes only its own files.

## Not tested

- KeeShare in any mode.
- Looking up and comparing user fields that look like KeePassXC's own: see [the blind spots](#the-a0-control-and-the-blind-spots).
- The KeePassXC window, sync tools, AutoOpen and challenge-response: see [MANUAL.md](MANUAL.md).
- Linux, network file systems, ACLs, a full disk and a power failure. Some file systems have no atomic exchange. Leyline must then refuse to write, not fall back to Rename.
- Databases that another program wrote last. KeePassXC's first save also writes default values, so the comparison may refuse to add. XML elements that neither program knows are not covered: from the source, both drop them.
- Twofish and ChaCha20, large databases, and `merge` with a key file.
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
