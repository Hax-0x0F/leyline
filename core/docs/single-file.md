# Core: saving `.leyline` files

Part of [Leyline core](../README.md).

## Saving a `.leyline` file

The core can save a `.leyline` file as
[ADR 0015](../../docs/adr/0015-single-file-workspace.md) describes. **The app
does not use it yet:** opening and saving `.leyline` files stays off until
prototype 12 passes, and `Workspace::save_note` and `save_object` still refuse
an archive (`NotWritable::Archive`). The results are in
[prototype 12](../../docs/prototypes/12-to-16.md#12-single-file-workspace-gates-adr-0015).

```rust
let store = SaveStore::open(&app_support.join("single-file"), DEFAULT_BACKUPS)?;
let mut file = SingleFile::open(path, &limits)?;
store.keep_base(file.path(), file.source().bytes())?;
let old = file.source().read("spaces/lab/notes/plan.md", limits.max_file_size)?;
let saved = file.save(
    &[FileEdit::Put {
        path: "spaces/lab/notes/plan.md",
        bytes: b"# Plan\n\nNew text.\n",
        base: Base::Read(Version::of(&old)),
    }],
    &store,
    &limits,
)?;
```

`FileEdit` writes bytes. The checks that a folder write makes on a note or an
object (secrets, forms, names) are not part of it: the layer that turns a form
or a note into bytes must make them first.

### How a save works

1. **Build.** The edits are applied to the files that were opened, and each must match the version it names (`SaveError::Edit`). The new archive is written in memory and read back with the same checks as opening. It must not be refused (`Invalid`) or open read-only (`WouldBeReadOnly`). A file that opens read-only is never saved (`ReadOnly`).
2. **Write a private temporary file** next to the original, named `.<file name>.<pid>-<time>-<n>.leyline-tmp`, with the original's permission bits. It is synced (`F_FULLFSYNC` on macOS) and read back. A full disk gives `NoSpace`, and the temporary file is removed.
3. **Lock and check.** The original is opened without following a link and locked with `flock`. A lock that another copy of Leyline holds gives `Locked`. A link, a file with more than one hard link, a read-only or locked file is refused (`Unsafe`). Its SHA-256 must still be the version that was opened, else the save is a conflict.
4. **Keep a backup** of the original's bytes in the store. If that fails, nothing is replaced (`Backup`).
5. **Exchange** the temporary file and the original in one step: `renameatx_np` with `RENAME_SWAP` on macOS, `renameat2` with `RENAME_EXCHANGE` on Linux. The replaced file is read again. If it is not the version that was opened, another program wrote in the meantime, so the two are exchanged back and the save is a conflict.
6. **Without an exchange** (`NoExchange`) nothing is replaced. `SingleFile::save_copy` saves the same edits as a new file, with a rename that refuses to replace, or a hard link where such renames are missing.

### The archive that is written

Only the subset of ZIP that opening reads: stored entries, files only, sorted
by path, UTF-8 names, mode `0644`, a fixed date, no comment, no data
descriptors, ZIP64 only where a value needs it. Stored data changes only where
a file changed, which helps sync tools that copy only the changed blocks. The
same files always give the same bytes. Folder entries of the opened file are
not kept, because the layout needs none.

### Conflicts

A conflict (`SaveError::Conflict`) names what is at the path now, with its
bytes, and nothing was overwritten. It also says:

- `restored_older`: the file on disk is a version that this computer kept earlier, a backup or the base. A sync tool or a person probably put an older version back. Its differences look like changes made elsewhere, so taking them would undo saved work. The shell must say so.
- `comparison`: `compare_versions` of the version that was opened, the new one and the one on disk.
- `written` and `kept`: a rare race, as for notes. Another program changed the file between the check and the exchange, and the exchange back failed. The new version is then in place, and the other one is kept under the temporary name.

`compare_versions(base, mine, theirs, &limits)` compares **objects by id and
top-level field**, so a moved object file is still the same object, and its
path is the field `(file)`. **Markdown is compared by section:** the text
before the first heading, then each ATX heading with its text, outside fenced
code; blank lines at the end of a section do not count. Every other file is
compared by its bytes.

Each difference is `Mine`, `Theirs`, `Both` (the same change on each side) or
a `Conflict`: the same field or section changed differently (`Both`), a
deletion against a change (`DeletedAndChanged`), or no base (`NoBase`).
Without a base, whole objects and notes are compared, and every difference
needs a choice. A change that no field or section shows, such as a YAML
comment, is reported for the whole object or note. Nothing is combined: the
person reviews the result before it is saved.

### The store

`SaveStore` is local state ([ADR 0013](../../docs/adr/0013-repository-boundaries.md)),
in a folder that the shell chooses, such as the app's folder in the user's
Library, made readable only by the user (`0700`). A store in the file's folder,
or in a folder above it, is refused (`StoreInside`), because a sync tool would
pick it up.

Each `.leyline` file has a folder named by the SHA-256 of the path it was
opened at, with `base.leyline` (the version last opened or saved) and backups
named by time and version. `keep` sets how many backups stay; the shell shows
it as a setting. A moved or copied file has another path, so it starts
without a base or backups.

### After a crash

`clean_leftovers` looks at the temporary files of this file. It removes only
those whose bytes are the file on disk, a backup or the base, each read under
a lock just before it is removed. It lists the others, which hold a version
that is nowhere else, for a person. A temporary file that a running save holds
locked is left out. A stop at any step leaves the file as the old or the new
version, and the next save works (`src/single_file/tests.rs`).

### What remains

- **Other programs and sync tools** may ignore the lock. A program that writes into the file in place before the exchange is detected. One that keeps the file open and writes after the exchange writes into the old file, which the save then removes.
- **The race that remains:** a change between the exchange and the read of the replaced file is still detected and put back. If the exchange back fails, the new version stays and the other is kept.
- **Another computer** on a shared or synced folder may not see the lock, and a sync tool can later restore or duplicate a version. A restored version that this computer kept is marked; one it never kept looks like any other change.
- **File systems without an exchange** never replace the file: HFS+, exFAT and FAT on macOS were tested; network shares were not ([below](#synced-folders-and-network-shares)).
- **What a rename does not keep:** the file's owner, extended attributes, access control lists and Finder tags.
- **ZIP64 fields of entries** are written only for values over 4 GiB, which the default limits never reach. Tests cover the ZIP64 end record (over 65 535 files), not those fields.

### Synced folders and network shares

herdr runs on one computer, so a synced folder that two computers write, or a
network share, cannot be tested there. A person runs
`crates/leyline-core/tests/manual/save-on-shared-folders.sh` with synthetic
data:

1. On computer A: `save-on-shared-folders.sh init <folder>` in the synced folder or share.
2. On A and B at the same time: `save-on-shared-folders.sh run <folder> A` (and `B`). Each makes 50 saves at random times and prints `saved`, `conflict`, `locked` or `no-exchange` for each.
3. When sync has settled: `save-on-shared-folders.sh check <folder>` on both. Record the counts, whether the file opens, any conflict copies of the sync tool, and whether the lines in `spaces/probe/notes/log.md` equal the `saved` lines of both computers. A missing line is a lost save.

Run it on: iCloud Drive, Dropbox, Syncthing, an SMB share from macOS and
Linux, and an NFS share from Linux. The results of two processes on one
computer are in
[prototype 12](../../docs/prototypes/12-to-16.md#results-opening-again-saving-and-comparing-2026-12-08).
