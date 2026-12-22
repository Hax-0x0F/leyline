# Core: saving `.leyline` files

Part of [Leyline core](../README.md).

## Saving a `.leyline` file

The core saves a `.leyline` file as
[ADR 0015](../../docs/adr/0015-single-file-workspace.md) describes. Opening
and saving are on for local volumes since prototype 12 items 1 to 3 passed
([results](../../docs/prototypes/12-to-16.md#results-opening-again-saving-and-comparing-2026-12-08)).
Synced folders, network shares and converting between modes are not tested
([below](#volumes)).

```rust
let store = SaveStore::open(&app_support.join("single-file"), DEFAULT_BACKUPS)?;
let mut file = SingleFile::open(path, &limits)?;
store.keep_base(file.path(), file.source().bytes())?;
let leftovers = file.clean_leftovers(&store, &limits)?;
let workspace = file.workspace(&limits);
let Some(note) = workspace.document("spaces/lab/notes/plan.md") else { return Ok(()) };
let change = file.note_change(
    &NoteChange {
        path: &note.path,
        text: "# Plan\n\nNew text.\n",
        base: Base::Read(note.version),
        secrets: SecretCheck::Look,
    },
    &limits,
)?;
match file.save(&change.edits(), &store, &limits) {
    Ok(saved) => {}                      // file.workspace(&limits) reads the new version
    Err(SaveError::NoExchange) => {}     // offer file.save_copy(&change.edits(), &to, &limits)
    Err(SaveError::Conflict(c)) => {}    // show c.comparison; nothing was overwritten
    Err(other) => {}
}
```

### Writing in a `.leyline` file

A change is checked first and saved second, so that one checked change can
be saved in place or as a copy:

- `SingleFile::note_change` checks a note as `Workspace::save_note` does in a folder ([Writing notes](writing-notes.md#writing-notes)). It checks the place in the layout, a new note's name, the size, secrets, the version the text was based on and UTF-8 on disk. The byte order mark and CR LF breaks are kept.
- `SingleFile::note_removal` checks that the note is still the version that was read. The note is removed for good: it stays only in the backups of the store until they are pruned. There is no Trash for a file inside an archive, so the shell asks before it removes a note.
- `SingleFile::object_change` checks a space or resource as `Workspace::save_object` does ([Writing spaces and resources](writing-objects.md#writing-spaces-and-resources)): the form, a generated resource, secrets in every text field, the minimal edit of the YAML text, and the result read again with the whole workspace.
- Each gives a `FileChange`: the path, the new bytes (none for a removal), the version the change was based on, the file's new version, and for an object its id and access entries' ids. `FileChange::edits` gives what `SingleFile::save` and `save_copy` take.
- `SingleFile::can_write` says whether the file can be changed at all: not when it opens read-only, for the reasons that `Report::read_only_reasons` gives.
- `SingleFile::check_writable` says whether a save could replace the file, as far as can be told without one: a read-only volume or a folder where no file can be made (`ReadOnlyFolder`), or a link, a hard link, a read-only or a locked file (`Unsafe`). The shell says so when the file opens, and only a copy can then be saved.

What differs from a folder:

- **Two kinds of conflict.** A change based on another version of its file than the opened archive holds is a `WriteError::Conflict`, as in a folder. A change of the whole file on disk since it was opened is found by the save: `SaveError::Conflict` with the comparison ([Conflicts](#conflicts)). Neither is overwritten.
- **Names** that differ only in case or Unicode form are compared with the paths in the archive (`SimilarName`), because the archive refuses such names. A new space whose folder holds files in the archive is an `Exists` conflict.
- **No git.** A `.leyline` file is never a git working tree, so conflict markers are ordinary text, as in a folder outside git.
- **Not yet in a file:** renaming and moving notes with the links to them ([Links in notes](note-links.md#links-in-notes)), and the check for the Trash.

Drafts are kept outside the file, as for a folder ([Drafts](writing-notes.md#drafts)).

### How a save works

1. **Build.** The edits are applied to the files that were opened, and each must match the version it names (`SaveError::Edit`). The new archive is written in memory and read back with the same checks as opening. It must not be refused (`Invalid`) or open read-only (`WouldBeReadOnly`). A file that opens read-only is never saved (`ReadOnly`). An archive over `max_archive_size` is `TooLarge`, with its size and the limit, before the reader's own check.
2. **Write a private temporary file** next to the original, named `.<file name>.<pid>-<time>-<n>.leyline-tmp`, with the original's permission bits. It is synced (`F_FULLFSYNC` on macOS) and read back. A full disk gives `NoSpace`, and the temporary file is removed. A read-only volume, or a folder where no file can be made, gives `ReadOnlyFolder`.
3. **Lock and check.** The original is opened without following a link and locked with `flock`. A lock that another copy of Leyline holds gives `Locked`. A link, a file with more than one hard link, a read-only or locked file is refused (`Unsafe`). Its SHA-256 must still be the version that was opened, else the save is a conflict.
4. **Keep a backup** of the original's bytes in the store. If that fails, nothing is replaced (`Backup`).
5. **Exchange** the temporary file and the original in one step: `renameatx_np` with `RENAME_SWAP` on macOS, `renameat2` with `RENAME_EXCHANGE` on Linux. The replaced file is read again. If it is not the version that was opened, another program wrote in the meantime, so the two are exchanged back and the save is a conflict.
6. **Without an exchange** (`NoExchange`) nothing is replaced. `SingleFile::save_copy` saves the same edits as a new file, with a rename that refuses to replace, a hard link where such renames are missing, or, where hard links are missing too (exFAT), a file made with an exclusive create and written in place ([finding](../../docs/findings/single-file.md#exfat-has-no-rename-without-replace-and-no-hard-links)).

### The archive that is written

Only the subset of ZIP that opening reads: stored entries, files only, sorted
by path, UTF-8 names, mode `0644`, a fixed date, no comment, no data
descriptors, ZIP64 only where a value needs it. Stored data changes only where
a file changed, which helps sync tools that copy only the changed blocks. The
same files always give the same bytes. Folder entries of the opened file are
not kept, because the layout needs none.

Because entries are stored, a file that another program compressed can open
within `max_archive_size` and still be too large once Leyline writes it.
Such a save is refused up front with `TooLarge`, which names the size, rather
than compressed: compression would change every block after a change, which
sync tools then copy again, and it would add a deflate writer to the core.
Workspaces are text, so the 256 MiB default is far away.

### Conflicts

A conflict (`SaveError::Conflict`) names what is at the path now, with its
bytes, and nothing was overwritten. It also says:

- `restored_older`: the file on disk is a version that this open file started from or replaced (`SingleFile::earlier`, and `SingleFile::remember` carries them to the same path opened again). A sync tool or a person probably put an older version back. A version in the store's base or backups is not enough, because another copy of Leyline on this computer shares the store and may have saved it after this file was opened ([finding](../../docs/findings/single-file.md#an-older-version-that-a-sync-tool-restores-looks-like-a-change-made-elsewhere)). Its differences look like changes made elsewhere, so taking them would undo saved work. The shell must say so.
- `comparison`: `compare_versions` of the version that was opened, the new one and the one on disk.
- `written` and `kept`: a rare race, as for notes. Another program changed the file between the check and the exchange, and the exchange back failed. The new version is then in place, and the other one is kept under the temporary name.

The same comparison (`compare_sources`, for any three sources) merges the
conflicts of a git workspace by object and field ([Git](git.md#merging-by-object-and-field)),
which next to it compares each field and section as written.
`compare_versions(base, mine, theirs, &limits)` compares **objects by id and
top-level field**, so a moved object file is still the same object, and its
path is the field `(file)`. **Markdown is compared by section:** the text
before the first heading, then each ATX heading with its text, outside fenced
code. Blank lines at the end of a section do not count. Every other file is
compared by its bytes.

Each difference is `Mine`, `Theirs`, `Both` (the same change on each side) or
a `Conflict`: the same field or section changed differently (`Both`), a
deletion against a change (`DeletedAndChanged`), or no base (`NoBase`).
Without a base, whole objects and notes are compared, and every difference
needs a choice. A change that no field or section shows, such as a YAML
comment, is reported for the whole object or note. An object or note added
on both sides with the same fields or sections but other bytes is a
`Conflict` (`Both`), as taking either side would drop the other's bytes. A side that changed a
field or section and also a comment elsewhere in the same object is listed for the field or
section only. Nothing is combined: the person reviews the result before it is saved.

### The store

`SaveStore` is local state ([ADR 0013](../../docs/adr/0013-repository-boundaries.md)),
in a folder that the shell chooses, such as the app's folder in the user's
Library, made readable only by the user (`0700`). A store in the file's folder,
or in a folder above it, is refused (`StoreInside`), because a sync tool would
pick it up. A file inside the store, such as a backup that a person opened to
get a deleted note back, is refused the same way, by device and inode: a
change saved there would later be pruned. `SingleFile::in_store` tells the
shell, which opens such a file read-only and offers a copy elsewhere
(`SingleFile::save_copy` with no edits).

Each `.leyline` file has a folder named by the SHA-256 of the path it was
opened at, with `base.leyline` (the version last opened or saved) and backups
named by time and version. `keep` sets how many backups stay. The macOS shell shows
it in Settings › Files, and File › Show Backups in Finder shows a file's
backups (`SaveStore::folder_of`, [macOS](../../platform/macos/docs/editing-leyline-files.md#editing-leyline-files)). Pruning removes only a backup whose bytes still have the
version in its name, so one that a person or a program changed is kept. The
store's own temporary files that a crash left (`.<pid>-<n>.tmp`) are removed
at the next backup once they are an hour old. A moved or copied file has another path, so it starts
without a base or backups. Opening replaces the base with the opened
version, because the base is the version this person started from. An
earlier saved version is then only in the backups.

### After a crash

`clean_leftovers` looks at the temporary files of this file, named exactly
as a save names them. Those of a neighbour such as `<name>.old.leyline` are
not its own. It removes only
those whose bytes are the file on disk, a backup or the base, each read under
a lock just before it is removed. It lists the others, which hold a version
that is nowhere else, for a person. A temporary file that a running save holds
locked, or one that is gone, is left out. One that cannot be opened or
locked for another reason, such as too many open files, is kept and listed
without a version. Every lock is given up with `LOCK_UN` before its file
is closed, because a program that Leyline starts holds a copy of each open
file for a moment and would keep the lock
([finding](../../docs/findings/single-file.md#a-started-program-keeps-a-closed-files-lock-for-a-moment)).
A stop at any step leaves the file as the old or the new
version, and the next save works (`src/single_file/tests.rs`).

### What remains

- **Other programs and sync tools** may ignore the lock. A program that writes into the file in place before the exchange is detected. One that keeps the file open and writes after the exchange writes into the old file, which the save then removes.
- **The race that remains:** a change between the exchange and the read of the replaced file is still detected and put back. If the exchange back fails, the new version stays and the other is kept.
- **Another computer** on a shared or synced folder may not see the lock, and a sync tool can later restore or duplicate a version. A restored version that this run of Leyline had open is marked. Any other looks like a change made elsewhere.
- **File systems without an exchange** never replace the file: HFS+, exFAT and FAT on macOS were tested. Network shares were not ([below](#synced-folders-and-network-shares)).
- **What a rename does not keep:** the file's owner, extended attributes, access control lists and Finder tags.
- **ZIP64 fields of entries** are written only for values over 4 GiB, which the default limits never reach. Tests cover the ZIP64 end record (over 65 535 files), not those fields.

### Volumes

`SingleFile::volume` says what the core can tell about the file's volume:

- `kind`: `Local`. `Network`, where macOS's `statfs` lacks `MNT_LOCAL` or Linux's file system type is NFS, SMB, 9P, AFS, Ceph or Lustre. `Synced`, for a path under `~/Library/CloudStorage` (File Provider, such as Dropbox) or `~/Library/Mobile Documents` (iCloud Drive), or a folder above the file with Syncthing's default marker `.stfolder`. Or `Unknown`, such as a FUSE file system. A sync tool with other places or another marker is not found.
- `file_system`: the name on macOS (`apfs`, `exfat`, `smbfs`), the type number on Linux.
- `exchange`: `Yes` for APFS, `No` for HFS+, exFAT and FAT, where every save ends with `NoExchange` and only a copy can be saved ([finding](../../docs/findings/single-file.md#common-file-systems-on-macos-cannot-exchange-two-files)), and `Unknown` elsewhere.

Saving is allowed on every kind. On `Network` and `Synced` it is not tested,
so the shell says so ([below](#synced-folders-and-network-shares)).

Sources, read on 2026-12-08: Syncthing's FAQ and configuration
(<https://docs.syncthing.net/users/faq.html>, `markerName`, docs for v2.1.0),
Dropbox's help on macOS and File Provider
(<https://help.dropbox.com/installs/macos-support-for-expected-changes>,
updated 2025-03-14), and `statfs(2)` on macOS. Apple does not document the
iCloud Drive path ([finding](../../docs/findings/single-file.md#icloud-drives-folder-is-found-by-an-undocumented-path)).
The kind is only a hint for the shell and blocks nothing.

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
