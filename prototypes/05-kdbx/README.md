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
- **Method 2, `merge`**, is the best candidate for direct writing. It is **not a pass**: C5, C6 and C9 fail, the comparison still has [gaps](docs/results.md#what-the-comparison-still-cannot-see), and the GUI tests have not been run. It also needs a change to [ADR 0004](../../docs/adr/0004-secrets.md), which rules out merging. The tested steps are:
  1. Read the file once, and keep those bytes as the base. All work happens on a private copy of them.
  2. With keepass-rs, make a small database with only the new entry and its group. Choose the entry's UUID. Use the target group's UUID and name, with times at the epoch. Add no custom data, and never let KeePassXC save this file.
  3. Run `keepassxc-cli merge` on the private copy, with its own config paths. Passwords go in through stdin.
  4. Compare the copy before and after, with two decoders. Only the new entry and the [exact KeePassXC fields](docs/results.md#the-comparison) may differ. Otherwise stop.
  5. Check that the live file is still the base. **Exchange** the files atomically, then check the file that came out. If it is not the base, exchange them back.
  6. Keep the backup and the new file. Later, check that the UUID still exists, and report it if it is gone.
- **Method 3, a separate database**, never writes to the main one, but its own file has the same races (S3). Method 4, adding the entry by hand, was not tested.

## What the KeeShare tests need

None of this is built yet. [Prototype 8](../../docs/prototypes.md) lists the
cases to run.

- **Environment:** a physical Mac, and a Linux virtual machine on KVM, as in [docs/testing.md](../../docs/testing.md). Each needs a separate account or machine where possible, and a recorded KeePassXC build that supports KeeShare. It is not known whether any part can be tested without the window, so plan for a person to run it.
- **Files:** a throwaway main database with history on, and a target group in Import mode. The share file has its own throwaway password, and only the test program writes it. Make everything at run time, and find out first which share formats and settings KeePassXC accepts.
- **A share writer** that only adds entries it created, never reuses another entry's UUID, replaces the file atomically, and can stop at each step. It also has to write a newer version of an entry, delete one, and restore an older file.
- **Checks:** who writes each file (hashes and times before and after each step), a full comparison of the main database that also deals with [its remaining gaps](docs/results.md#what-the-comparison-still-cannot-see), and a lookup by UUID in it. An entry stays pending until that lookup succeeds. Add existing entries that an import could change by mistake.
- **Observation:** when KeePassXC imports (unlocked, locked, closed, then unlocked), when it saves the main database, and what it shows. Include history turned off, a wrong password, and a group that is deleted and created again.
- **Reset and cleanup:** a script that creates, resets and removes only its own files.

## Not tested

- KeeShare in any mode.
- Damage to 4.0 and 3.1 files, and the other points in [what the comparison still cannot see](docs/results.md#what-the-comparison-still-cannot-see).
- Removing a group, in A0.
- The KeePassXC window, sync tools, AutoOpen and challenge-response: see [MANUAL.md](MANUAL.md).
- Linux, network file systems, ACLs, a full disk and a power failure. Some file systems have no atomic exchange. Leyline must then refuse to write, not fall back to Rename.
- Databases that another program wrote last. KeePassXC's first save also writes default values, so the comparison may refuse to add. XML elements that neither program knows are not covered: from the source, both drop them.
- Twofish and ChaCha20, large databases, and `merge` with a key file.
- A target group that was deleted or is in the recycle bin. Leyline must check this first, because `merge` follows the UUID.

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

## Topics

| Page | Covers |
|---|---|
| [Results](docs/results.md) | reading, adding directly, the comparison, gaps, conflicts and a separate database |
| [Versions and sources](docs/versions-and-sources.md) | tool versions and the pages read |
