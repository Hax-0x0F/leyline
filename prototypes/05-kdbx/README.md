# Prototypes 5 and 8: KDBX

Tests how Leyline can read KDBX entries by UUID, and add entries to a database
that people edit by hand. It covers only the KDBX parts. There is no app code
here. Every database is synthetic and is made at run time.

```sh
./run.sh            # needs cargo and keepassxc-cli
./run.sh --update   # also replaces results.txt
```

**Exit code 0 from `run.sh` means "matches [results.txt](results.txt)", not
"everything passed".** That file holds 98 PASS and 37 FAIL. A FAIL is a finding
about a method, except in N0 to N9, which test the comparison itself. The test names below are the ids in that file. The script works
in a new temporary directory and removes it at the end. Tests that need the
KeePassXC window are in [MANUAL.md](MANUAL.md).

## Status and recommendation

- **Writing to the main database stays unavailable until a method passes.** No method in [ADR 0009](../../docs/adr/0009-assisted-entries.md) has passed, and there is no interim feature for adding entries.
- **KeeShare in Import mode is method 1 and the next one to test. This branch did not test it.** [What its tests need](#what-the-keeshare-tests-need) is listed below.
- **Read** with keepass-rs, by UUID only, and never write with the reader.
- **Method 2, `merge`**, is the best candidate for direct writing. It is **not a pass**: C5, C6 and C9 fail, the comparison still has [gaps](#what-the-comparison-still-cannot-see), and the GUI tests have not been run. It also needs a change to [ADR 0004](../../docs/adr/0004-secrets.md), which rules out merging. The tested steps are:
  1. Read the file once, and keep those bytes as the base. All work happens on a private copy of them.
  2. With keepass-rs, make a small database with only the new entry and its group. Choose the entry's UUID. Use the target group's UUID and name, with times at the epoch. Add no custom data, and never let KeePassXC save this file.
  3. Run `keepassxc-cli merge` on the private copy, with its own config paths. Passwords go in through stdin.
  4. Compare the copy before and after, with two decoders. Only the new entry and the [exact KeePassXC fields](#the-comparison) may differ. Otherwise stop.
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
fields may change too, but only as in [the comparison](#the-comparison). These
are `KPXC_RANDOM_SLUG` in the database's custom data, and every stored
`_LAST_MODIFIED`, including those **in existing entries, history items and
groups**. N0 and A0 show that a KeePassXC save without Leyline changes the same
fields.

Every fixture also has user data with names like these fields. The names are
`KPXC_RANDOM_SLUG_NOTES`, `_LAST_MODIFIED_BY_USER` and
`x/custom_data/_LAST_MODIFIED`. They are in database custom data, and in the
string fields and attachments of an entry and a history item. Those fields and
attachments also use the exact names. Except in 3.1, they are also in the
custom data of a group, an entry and a history item, with the exact name
`KPXC_RANDOM_SLUG`, which is user data there. KDBX 3.1 cannot hold custom data
in those three places: from the source, KeePassXC then writes KDBX 4. The
harness stops if a lookalike is not in its exact place in both views, or if a
custom data or string value is wrong. N6 covers attachment contents, only in
the rich fixture.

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
| A3 | Public custom data in the header is kept, with lookalike and exact names, all three methods | PASS |
| A4 | `merge`, when the group in the small database has new times | **FAIL:** the group in the main database is renamed and moved, and its notes and times change |
| A5 | `merge` keeps the database custom data, small database without custom data | PASS |
| A6 | The same, when KeePassXC saved the small database | **FAIL:** the main database's custom data is deleted, with the lookalikes |
| A7 | `merge` keeps a live entry that is also in `DeletedObjects`, and nothing else changes | PASS |
| U1 | `add`: compare the UUIDs before and after in a private copy | PASS |
| U2 | `show --all` prints the UUID of an entry path | PASS |
| U3, U4 | `show` tells entries with the same title apart, or accepts a UUID | **FAIL** |
| U5 | `add` accepts a title with a slash | **FAIL** |
| V1 | Process arguments contain no entry value or password | **FAIL for `add`** (title, username and URL, not the password), PASS for `merge` |

- **A6 depends on timing.** KeePassXC sets `_LAST_MODIFIED` to the time of reading, in whole seconds. If the small database opens in a later second and has custom data, `merge` deletes keys that it does not have. A slow KDF makes this likely, so A5 and A6 wait 2.5 s between the two passwords.
- **UUIDs:** `merge` needs no lookup, because Leyline chooses the UUID. For `add`, U1 is reliable only in a private copy. U2 finds one entry by path, so it is ambiguous after U3.
- **Every `keepassxc-cli` start reads the KeePassXC config, and can migrate it.** This includes `--version` and `--help`. Always set `KPXC_CONFIG`, `KPXC_CONFIG_LOCAL` and `HOME`. `run.sh` only finds the program. [src/kx.rs](src/kx.rs) is the only place that starts it, with an empty environment and all three paths inside the directory made by `mktemp -d`. Its messages follow the system language, so never parse them.

### The comparison

Each place is a list of parts, not a joined path, so a `/` in a name cannot
imitate another place. Two values at one place stop the harness. Whole values
are compared, and only the printed ones are cut. **These changes are allowed,
and every other change is real:**

| Field | Exact place | Allowed change |
|---|---|---|
| `KPXC_RANDOM_SLUG` value | database custom data, views A and B | one valid slug to another: 128 to 1022 lower-case hex digits, an even number |
| its modification time (KDBX 4.1 only) | the same | one valid time to another |
| `_LAST_MODIFIED` value | custom data of the database, a group, an entry or a history item, **view B only** | one valid date to another, such as `Tue Dec 1 21:10:44 2026 GMT` |

- **Times:** a new time must lie between the end of the first reading and the start of the second, in whole seconds. If the clock is changed in between, a correct save can fail.
- **Missing or extra fields:** a field that is added, removed or malformed, or has the wrong day of the week, is a real change. The source shows that KeePassXC can add both fields to a file that does not have them. The fixtures already have them, so the comparison does not allow this. It also removes `_LAST_MODIFIED` when no other custom data is left, but then something else was removed too.
- **View A** does not skip elements. In the same four places, it replaces only the `_LAST_MODIFIED` value, and only if it is the time of that export, because KeePassXC sets it while reading. The harness stops unless view B has exactly the values stored in the file's XML, in the same places. keepass-rs decrypts that XML too, so this does not check its decryption.
- **Source of these rules** (2.8.0): `Database::saveAs` uses `randomUIntRange(64, 512)`, whose upper limit is excluded, and writes the bytes as hex. `CustomData::set` and `updateLastModified` run for each item that `KdbxXmlReader` reads, and use `QDateTime::toString()`. `KdbxXmlWriter` writes the modification times of items only for the database, in 4.1. N0 checks the places against a real save. The length limits come from the source only.
- **The added object** must be missing before, present after, and in exactly one group. Before, a method could hide changes to an existing entry by naming it as the new one.

| Tests | Negative control: a save by KeePassXC, then damage to a copy, which both programs read again | Cases |
|---|---|---|
| N0 | Positive control: a save changes exactly the fields above | 1 |
| N1 | Custom data with lookalike names, and the exact slug name outside the database: removed, or changed to other text, a valid slug or the current date | 60 |
| N2 | String fields with lookalike and exact names, in an entry and a history item: the same damage | 40 |
| N3 | `_LAST_MODIFIED` in each of the four places: removed, malformed, too old or in the future | 32 |
| N4 | The slug removed or malformed, or its time missing or wrong | 11 |
| N5 | Each time of the root group, its expiry flag and its usage count | 7 |
| N6 | Attachments of an entry with lookalike and exact names: removed, or new contents | 10 |
| N7 | The protected flag of a current and an old field, and of the attachments | 3 |
| N8 | An existing or missing object named as the added one, or the wrong kind | 4 |
| N9 | Changes only the data in memory: view B without a stored `_LAST_MODIFIED` value, or with a wrong one, fails the check | 8 |

In N1 to N7, the damage must appear in each expected view, and no other real
change may appear. All of them use the 4.1 AES-KDF fixture, because keepass-rs
cannot save 4.0 or 3.1. The custom data and field checks for old versions use
only the second of three history items.

**The controls do catch the old rules.** Each rule below was restored alone in
a temporary copy on 2026-12-01, and `run.sh` was run there:

| Restored rule | Result |
|---|---|
| The substring match in `bookkeeping()` | N1, N2, N3, N4 and N6 fail. **114 of the 175 damaged cases in N1 to N9 gave no real change at all:** 44 in N1, 24 in N2, 32 in N3, 11 in N4 and 3 in N6. No other result changed. |
| View A skips every element with the key `_LAST_MODIFIED` | The fixture check stops the harness. With that check turned off in the copy, N2 and N6 fail. |
| Any time of the root group may change | N5 fails, with all 7 cases missed. |

### Other gaps that were closed

- **A2 and S1** ignored changes to KeePassXC's own fields, although only keepass-rs saves those files. Now nothing else may change.
- **A3, A5 and A6** searched the printed text. They now use exact places, and A5 and A6 cover all the database's custom data, not only `LAB_DB`. A3 to A6 still test only what their descriptions say, except A4, which covers the whole database.
- **A7** passed if the entry existed, even if something else had changed.
- **Protected flags:** the JSON of keepass-rs leaves them out. View B now has them for current and old fields, and for attachments. View A shows them only for fields.
- **The slug in view B** changed between text and bytes, because keepass-rs reads a value as base64 when it can. View B now turns it back into the same text.
- **Lists of children** are found by their exact place, not by the end of a path, so a field named `entries` is an ordinary value. Text split by comments is read as a whole, and output that is not UTF-8 stops the harness instead of being changed.
- **Attachments:** A0, A2 and the check before each commit test now also check them with KeePassXC, in the rich fixtures.
- **keepass-rs finding:** `add_attachment` with a name that already exists removes **every** name in that entry that shares the old contents. The first version of N6 ran into this. No method here uses this call.

### What the comparison still cannot see

This is a best-effort check, not a guarantee.

- **XML that neither program knows**, and differences that both programs read as the same, such as some repeated elements. The stored XML is used only to check `_LAST_MODIFIED`.
- **A valid new slug, or a valid date in the allowed time,** that another program wrote in the same place cannot be told apart from KeePassXC's own.
- **The header** is compared only as far as keepass-rs models it, plus the KDF id. That id is found by its first `$UUID` text and not by reading the header fields.
- **Attachments:** KeePassXC checks only `now.txt` and `old.txt`, and only in the rich fixtures. For the others, A0 and A1 print "not checked", and keepass-rs alone reads the contents. `manual add` never checks them with KeePassXC. N6 does not damage the attachments of a history item.
- **The new entry's own values** are not part of the comparison. A1 checks four of them. `manual add` checks only that its UUID is new and is in one group.
- **A file that KeePassXC did not save last** can be refused, because KeePassXC adds fields.
- **The fixtures** do not have every possible name or value. Public header data has lookalikes only in A3.

### The history of the A0 control

A0 is a control: it shows what a KeePassXC save changes without Leyline. Its
condition changed twice during development, before the first commit, and once
more after a separate decision by the user to change the tests:

| Version | KeePassXC does | Allowed changes |
|---|---|---|
| First | adds an empty group, removes it, then deletes it from the recycle bin | none, not even in KeePassXC's own fields |
| Second | adds an empty group, then removes it | `DeletedObjects` and KeePassXC's own fields |
| Third, the first one committed | only adds a group | that group, **any** time field of its parent (the root), and KeePassXC's own fields |
| **Current** | only adds a group | that group, and only the changes in [the comparison](#the-comparison). Attachments must also be correct in KeePassXC in the rich fixtures |

- **Why it changed before the first commit:** the first version failed on the rich fixtures, because every save changes KeePassXC's own fields and the deletion added a `DeletedObjects` item. It then stopped on a plain fixture: KeePassXC had made a recycle bin with a localised name, so the path `Recycle Bin/Probe` did not exist. The second version wrongly assumed that a removed group is deleted at once. It moves to the recycle bin, so all five tests failed. The third and current versions do not use the bin.
- **Effect of the first two changes:** all five A0 tests changed from FAIL to PASS, so the totals went from 76 PASS and 42 FAIL to 81 and 37. No other result changed. A0 no longer covers removing a group.
- **Why it changed again:** the third version assumed that adding a group changes the times of its parent. **It does not.** No time of the root group changed in any of the five tests, before or after this change. The source agrees: `Group::setParent` marks only the new group as modified. The exception hid possible losses and was not needed, so no time is allowed now, not even the current one (N5).
- **Effect of the latest changes to the comparison and the fixtures:** the 17 N tests are new, and all pass. **None of the 118 earlier results changed**, so the totals went from 81 PASS and 37 FAIL to 98 and 37. A0 and the "data" results of `merge` now also cover the lookalikes. A6 still fails, and now shows that `merge` deletes the lookalikes too. While the controls were being written, N2, N6 and N7 failed once. The printed changes showed that the damage had been found, so the error was in the harness: N2 did not expect the protected flag of a removed field, N7 expected a place for the flag that did not match the one for its field, and N6 removed more names than intended, as described above. The comparison's rules were not relaxed. Only the place of that flag, the list of expected places and the damage in N6 changed.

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
- **Checks:** who writes each file (hashes and times before and after each step), a full comparison of the main database that also deals with [its remaining gaps](#what-the-comparison-still-cannot-see), and a lookup by UUID in it. An entry stays pending until that lookup succeeds. Add existing entries that an import could change by mistake.
- **Observation:** when KeePassXC imports (unlocked, locked, closed, then unlocked), when it saves the main database, and what it shows. Include history turned off, a wrong password, and a group that is deleted and created again.
- **Reset and cleanup:** a script that creates, resets and removes only its own files.

## Not tested

- KeeShare in any mode.
- Damage to 4.0 and 3.1 files, and the other points in [what the comparison still cannot see](#what-the-comparison-still-cannot-see).
- Removing a group, in A0.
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
- Source files at tag 2.8.0: `src/core/Merger.cpp`, `CustomData.cpp`, `Config.cpp`, `Database.cpp`, `Group.cpp`; `src/crypto/Random.cpp`; `src/format/KdbxXmlReader.cpp`, `KdbxXmlWriter.cpp`, `KeePass2Writer.cpp`; `src/cli/keepassxc-cli.cpp`, `Add.cpp`, `Merge.cpp`; `src/gui/Application.cpp`, `DatabaseWidget.cpp`

## Files

| File | Content |
|---|---|
| `run.sh` | Builds, runs, compares and cleans up |
| `src/main.rs` | The tests, and the helpers for MANUAL.md |
| `src/commit.rs` | Backup, check and replacement, with stops between the steps |
| `src/diff.rs` | The two views and their comparison |
| `src/controls.rs` | The tests of the comparison, N0 to N9 |
| `src/fixture.rs` | Synthetic databases, with the lookalike data and its check |
| `src/kx.rs` | `keepassxc-cli` with its own config |
