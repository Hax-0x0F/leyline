# Core: writing notes

Part of [Leyline core](../README.md).

## Writing notes

The first write in Leyline: a note in a **folder workspace**, including a
folder that is a git working tree
([ADR 0003](../../docs/adr/0003-workspace-data.md),
[ADR 0018](../../docs/adr/0018-notes.md)). Nothing else is written: no objects,
procedures or `.leyline` files. A save never commits, stages, pulls or
pushes. A person does that from the git sheets
([Git](git.md#committing-pulling-and-pushing)).

```rust
let folder = FolderSource::open(path)?;
let workspace = Workspace::read(&folder, &limits);
let Some(note) = workspace.document("spaces/lab/notes/backups.md") else { return Ok(()) };
let saved = workspace.save_note(
    &folder,
    &NoteChange {
        path: &note.path,
        text: "# Backups\n\nNightly at 03:00.\n",
        base: Base::Read(note.version),
        secrets: SecretCheck::Look,
    },
    &limits,
)?;
// saved.workspace is the workspace read again, with the new text.
```

### Where a write may go

- **Only notes:** `spaces/<space>/notes/…/<name>.md`, decided by the same layout rules as reading, within the limits on path length and note folders. The space must be one that was read. Anything else is `NotANote`.
- **A new note's** folders and name below `notes/` must not start with `.` or a space. They must not end with a dot or a space (before `.md` for the name), be longer than 255 bytes, have a device name that Windows reserves before the first dot (`CON`, `PRN`, `AUX`, `NUL`, `COM1` to `COM9`, `LPT1` to `LPT9`, in any case). Nor may they hold a control character, an invisible formatting character (bidirectional controls, zero-width characters and the like) or one of `\ : * ? " < > |`, which other systems refuse. A new note's missing folders under `notes/` are made, and removed again if the write fails. The space folder is never made. A new folder or name that differs from one in its folder only in case or Unicode form is refused (`SimilarName`), so `Saved::path` is always the path on disk.
- **Never through a link.** Every folder from the top folder down is opened with `O_NOFOLLOW` relative to the one above it, as reading does. A link, a file with more than one hard link, a socket, device or pipe, or a file where a folder belongs, is refused (`Unsafe`).
- **Not a protected note.** A rename needs only the folder's write permission, so it would replace a note which was made read-only. A note without its owner's write bit, or that the access check (`faccessat` with `W_OK`) says cannot be written, is refused (`Unsafe::ReadOnlyFile`), for an edit and for a delete. So is a locked note (`Unsafe::Locked`): the immutable or append-only flag on macOS, or "not permitted" from the access check on Linux.
- **Not every workspace.** A `.leyline` file is not written through a folder (`NotWritable::Archive`): it is saved as a whole file ([Writing in a `.leyline` file](single-file.md#writing-in-a-leyline-file)). A workspace that opens read-only for any reason that `Report::read_only_reasons` gives, one read from a source other than a folder, and a `FolderSource` for another folder than the one read (by device and inode, so a renamed folder is still the same).
- **A file that is not UTF-8** is not replaced (`NotText`), even when its version matches. The new text must fit within the file size limit (`TooLarge`), so that it can be read back.

### Secrets

Before each save the core looks for text that looks like a secret
(`suspected_secrets`): the start of a private key, a word such as
`password`, `token`, `secret` or `hasło`, also after `_` as in
`DB_PASSWORD`, followed by `=` and a value of at least four characters, or
by `:` and a value in quotes or one that looks like a secret, or by one to
three words, `:` and one value
that ends the line and looks like a secret (`hasło do routera: …`), lines
of device configuration in lower case such as `enable secret …`,
`username … password 7 …`, `snmp-server community …`,
`pre-shared-key ascii-text …`, `key-string …`, and the keys of
`tacacs-server` and `radius-server`, a password on a database client's
command line (`mysql … -p…`), a user name and password
in an address, tokens in well-known forms and bearer tokens, password
hashes in crypt form with their whole structure and Cisco "type 7"
passwords, and the start of a private key or a `PuTTY` key file. To keep
false alarms rare in ordinary text, a line of device configuration must
end after its value (or `RO`, `RW` or `encrypted`), and its value must
have a type digit before it (`secret 5`, `8` or `9`, `password 0` or `7`)
or look like a secret: a digit, or at least 8 characters of at least two
kinds. `Password policy: overview` or `password required for console
access` raise no alarm; a password written in plain words, such as `The
Wi-Fi password is …`, is missed. A text over the file size limit is
refused before the look, which would take long on it. It refuses the write with `SuspectedSecrets`,
which gives the line and kind of each place, never the text. The shell shows
them, and only a person's choice to save anyway sends the write again with
`SecretCheck::Accepted`. That is never the default
([ADR 0018](../../docs/adr/0018-notes.md)). **This is best effort:** it misses
other forms, can raise false alarms, and a saved secret can stay in copies
and history.

### How a note is written

1. **Check.** The file at the path is read as reading does, and its SHA-256 is compared with the version that the change names. `Base::New` needs nothing at the path, and no name in the folder that differs only in case or Unicode form (`SimilarName`). Otherwise the write is a `Conflict`: `Changed` (with the version now on disk, if it can be read), `Removed` (the note or its folder is gone) or `Exists`.
2. **Write a private temporary file** in the note's own folder, named `.leyline-<pid>-<time>-<n>.tmp`, created with `O_EXCL` and `O_NOFOLLOW`. The data is written and flushed with `F_FULLFSYNC` on macOS (where plain `fsync` stops at the drive's cache) or `fsync` elsewhere. A failed write, such as a full disk (`NoSpace`), removes it.
3. **Keep what the file had:** its permission bits (not set-id or sticky bits), its group where the system allows it, a UTF-8 byte order mark, and CR LF line breaks if every line break in it was CR LF. In that case the new text's LF and CR LF become CR LF, and a bare CR stays. A file with mixed or LF breaks gets the text exactly as given. A new note gets `0666` less the umask.
4. **Put it in place in one step:**
   - **A changed note** is *exchanged* with the temporary file (`renameatx_np` with `RENAME_SWAP` on macOS, `renameat2` with `RENAME_EXCHANGE` on Linux). The file that was replaced is then read: if it is not the version that the change was based on, another program changed the note in the meantime, so the two are exchanged back and the write is a `Changed` conflict. A link swapped in is exchanged back too, and refused as `Unsafe`.
   - **A new note** is renamed with `RENAME_EXCL` on macOS or `RENAME_NOREPLACE` on Linux, which refuses to replace a file that appeared since the check (`Exists`).
   - **Where the file system has neither** (some network and FUSE file systems), the path is checked once more just before a plain `rename`.
5. **Sync the folder,** and the folders above any new ones, so that the rename survives a crash. A file system that cannot sync a folder does not fail the write, because the note is already in place.
6. **Read the workspace again** from the same folder, so documents, search and the check show the new text and any other change on disk. `Saved::workspace` is that workspace, and the old one is unchanged.

**Deleting** checks the version too, then renames the note to a temporary
name in one step and reads what was moved. Only the version that was read is
removed. A note which changed in the meantime is put back with a rename that
does not replace anything. If a new note took its place, the changed one is
kept under the temporary name, which the `Conflict` gives in `kept`. Folders
that become empty stay. `delete_note` removes the file for good. The shells
move a note to the Trash instead ([below](#moving-a-note-to-the-trash)).

### Moving a note to the Trash

Deleting a note in a shell moves it to the system Trash after a confirmation
([ADR 0018](../../docs/adr/0018-notes.md)). The Trash is the platform's: the
macOS Trash, or the freedesktop trash in GNOME and KDE, each with its own
record of where a file came from so that it can be put back. The core starts
no programs and calls no platform API
([ADR 0001](../../docs/adr/0001-rust-core-native-ui.md)), so **the shell moves
the file, between two checks of the core**:

1. `check_for_trash` checks the note as a delete does: the workspace can be written, no git operation is in progress, the note is still the version that was read, it has no conflict markers in a git working tree, and it is not read-only or locked. It **opens the note's file and keeps it open**, and returns a `TrashCheck` with the note's `location` now, found from the folder handle that the workspace was read through (`F_GETPATH` on macOS, `/proc/self/fd` on Linux), so a renamed workspace folder is followed.
2. The shell moves exactly that file to the Trash with the platform API. On one volume this is a rename, so the same file lands in the Trash.
3. `after_trash` looks at the file that it kept open, **never at the Trash**, which the system may not let it read: macOS protects `~/.Trash`. The note counts as deleted only if that file left its path, still has a name (a move keeps it, while another program's delete or replacement leaves it with none), **is no longer inside the workspace folder**, and still has the version that was read. Where the file is now comes from the open file itself (`F_GETPATH` on macOS, `/proc/self/fd` on Linux), compared with the workspace folder's path from its own handle. A file that is still in the workspace under another name was renamed by another program before the move: a sync tool that resolved a conflict by renaming the note to a conflict copy and putting another device's version at its path. Or it was renamed by an editor that saves by renaming the old file to a backup. The result is then `NotTrashed`, with the note's path now: the note was not moved, and the move may have taken the other file, which is then in the Trash. A file that changed in place, before or right after the move, has its text written back at the note's path as a new file that replaces nothing, and the result is a `Changed` conflict. The changed file is in the Trash as well. If the file has no name left, the move took another file (one that a sync tool put at the path by a rename, say), and the result is `LeftInTrash`: nothing is put in the workspace. So is a changed note whose path a new file took. If the note is still at its path, it was not moved, and the result is an error.

Why the check is split: a check inside the core and a move by the shell
cannot be one step. A change between them is not prevented, but it is always
found after the move, and then its text is back in its place or it is in the
Trash with an error, never lost silently. Doing the move in the core instead,
with a rename to a folder of its own, would detect the race the same way, but
the file would then not be in the Trash that people know, and Finder's Put
Back would not work. A volume without a Trash, such as some network shares,
makes the shell's move fail, and nothing changes: the shell never deletes for
good instead. A trash on another file system, which copies the file and
deletes it, leaves the kept file with no name, so such a move reports
`LeftInTrash` although the right file went to the Trash.

What these checks cannot see:

- **The move is by path.** The core checks by handle, but the platform's Trash API takes a path. If a folder on that path is replaced with a link in the instant between the check and the move, by someone who can write in that folder, the move can take a file outside the workspace. `after_trash` then finds the note still at its path and reports that it was not moved. The other file is in the Trash, not deleted for good. Neither the macOS nor the freedesktop Trash API takes a handle, so this window stays.
- **A file that left the workspace by another program's move.** If another program moves the note out of the workspace folder (not to the Trash) at the same moment and puts another file at its path. Then the core cannot tell that from the shell's move without reading the Trash, which it never does.
- **File Provider and cloud folders.** In a folder that a File Provider extension manages (iCloud Drive, Dropbox and others on macOS), the provider decides what a Trash move does: a move, a copy and delete, or a move to the provider's own trash. A copy and delete reports `LeftInTrash` (see above). A move reports success only if the file left the workspace folder. This was not tested against a real cloud account.

### Git operations and conflict markers

In a git working tree, every write (save, new note, delete and the check for
the Trash) is refused with `GitOperation` while a merge, rebase (also
`git am`), cherry-pick or revert is in progress
([ADR 0003](../../docs/adr/0003-workspace-data.md)). The core reads names in the
git directory before each write, as git's own prompt does, and starts no
git and reads none of its settings for this check: `rebase-merge` or
`rebase-apply`, `MERGE_HEAD`,
`CHERRY_PICK_HEAD` and `REVERT_HEAD`. `.git` is found as for
`is_git_working_tree`. A `.git` file (`gitdir: <path>`, in a linked worktree
or a submodule) is followed to the folder it names. A `.git` that cannot be
read, or names a folder that is missing, shows no operation, as git would
fail there too. A link named `.git` is not a repository.

A note which holds git conflict markers is refused too (`ConflictMarkers`,
with the line), whether they are in the new text or in the file on disk.
Markers are a complete set: a line `<<<<<<<` (alone or with a space and a
label), a later line `=======`, and a later line `>>>>>>>`, so a setext
heading's `=======` is not one. Outside git, markers are ordinary text.
Reading is never affected. The person resolves the conflict in Leyline's
merge sheet, which writes through `GitWorkspace::save_resolution`, the only
write allowed during a merge ([Git](git.md#pull-and-conflicts)), or with git
or another editor, then saves in Leyline.

**What a waiting merge counts.** A file that holds markers is read as broken,
which would count the conflict as an error of the workspace. During a merge,
`check_this_computers_side` runs the check a second time with each such file
read with this computer's side only. The app's counts, space overview and
check report come from it, so a real error still counts, also in a conflicted
file. The conflicted resource's page still says why its file cannot be read.
Two limits: an error only in the other side shows once the merge is finished,
and markers that were committed before the merge are not counted while it
waits. `check`, the CLI and `finish_merge` are unchanged.

### Drafts

While a note is edited, a shell keeps its unsaved text as a **draft** at
short intervals, so that it can be recovered after a crash or quit
([ADR 0018](../../docs/adr/0018-notes.md)), in a folder workspace and in a
`.leyline` file alike. A draft is local state
([ADR 0013](../../docs/adr/0013-repository-boundaries.md)) and is never written
to the workspace: only Save writes a note.

- `Drafts::open(path)` opens the drafts folder that the shell chooses, such as the app's folder in `~/Library/Application Support`, and makes it readable only by the user (`0700`).
- `Drafts::for_workspace(&folder, path, id)` gives the drafts of one workspace, in a folder named by the SHA-256 of the workspace folder's path and its id. **A drafts folder that is the workspace folder or inside it is refused** (`InsideWorkspace`), compared by device and inode up to the top of the file system, so a draft can never be picked up by git or a sync tool with the workspace.
- `WorkspaceDrafts::save(note, base, text)` keeps one file per note, named by the SHA-256 of its path, as JSON with the note's path, the version that editing started from, the time and the text. It writes a private temporary file (`0600`), syncs it and renames it over the older draft. `load`, `list` and `remove` read and remove them, and `remove` also removes the workspace's folder when it is empty.
- Drafts are read as untrusted local files: never through a link, only regular files with one link, at most 24 MiB of JSON for at most 4 MiB of text (`MAX_DRAFT_TEXT`), in the format `leyline.draft/1`, and only when the note's path matches the file name.
- A draft can hold text that the check for secrets would have stopped. It stays on this computer, readable only by the user, until Save or Cancel removes it.
- `Drafts::for_file(&file, id)` gives the drafts of a `.leyline` file, named by the SHA-256 of the file's path (`SingleFile::path`) and its id. A drafts folder that is the file's folder or inside it is refused (`InsideWorkspace`), where a sync tool that copies the file would copy the drafts too. A moved or copied file has another path, as below.
- **A moved or renamed workspace folder:** the drafts folder of a workspace is named after the workspace folder's path, so after the folder is moved or renamed, drafts kept before are not found there. They are not lost: they stay in the drafts folder, readable only by the user, until they are removed by hand. A shell cannot show them, because the name of their folder does not say which workspace they belong to.

### Conflict copies

A sync tool that finds a file changed on two computers keeps both and gives
one a new name. In a notes folder, the walk recognises only the patterns that
[ADR 0003](../../docs/adr/0003-workspace-data.md) confirmed:

- **Syncthing:** `<name>.sync-conflict-<YYYYMMDD>-<HHMMSS>-<modifiedBy>.md`, exactly so: eight digits, six digits and letters or digits.
- **Dropbox:** the words `conflicted copy`, in any case. The note is the name without the parentheses that hold them, as in `backups (Alex's conflicted copy 2026-12-02).md`. Without such parentheses the copy belongs to no known note.

`suggest_note_path` never gives a name with these patterns: a title such as
"What to do with a conflicted copy" becomes `What to do with a
conflicted-copy.md`, and `.sync-conflict-` in a title becomes
`-sync-conflict-`, so the new note is read as a note.

A copy is **not read as a note**: it is not a document, is not searched and
cannot be written. The check reports it as `conflict-copy` (a warning) with
the note in `related`, and `conflict_copies(path)` lists a note's copies so a
shell can warn at the note. Nothing is merged or deleted. Other names, such as
those of OneDrive, Nextcloud or Google Drive, are ordinary notes. Like any
file that is not read, a copy in a `.leyline` file makes it read-only.

### What remains

These steps detect every change that is made before the last check, and on
file systems with an exchange, also every change made before the exchange.
They cannot rule out every loss:

- **The race that remains.** With an exchange, a change that lands between the exchange and the moment the replaced file is read, and the exchange back, is still kept. The core never deletes a file that is not the version it expects, and gives its temporary name in `Conflict::kept` if it cannot put it back. If the exchange back itself fails, for example because the folder became read-only, the new text stays at the path: the conflict then has `written` set, `current` is the new text's version, and the other version is in `kept`. Without an exchange, a change made in the short time between the last check and the rename is overwritten. Tests make such changes at each step (`src/write/tests.rs`).
- **Another computer.** On a shared or network folder, a change made on another computer may not be visible here yet, and a sync tool can later restore or duplicate an older version. This cannot prevent every race between computers ([ADR 0003](../../docs/adr/0003-workspace-data.md)). A sync tool's conflict copy with a known name is reported at its note ([Conflict copies](#conflict-copies)). One with another name is read as an ordinary note.
- **Programs that write in place.** A program that keeps the note open and writes into it after the exchange writes into the old file, which the core then deletes or keeps.
- **What a rename does not keep:** the file's owner (the note becomes the writer's), extended attributes, access control lists and Finder tags, and hard links (which the core refuses anyway).
- **A crash** between the temporary file and the rename can leave a `.leyline-*.tmp` file. The note itself is either the old or the new version. The check reports the left file as `unknown-file`. It is never removed without a person.
- **Git:** a write in a git working tree is an ordinary change in the working tree. `is_git_working_tree` looks for `.git` in the workspace folder and in each folder above it, and stops where another file system is mounted, as git does by default. It does not read git's settings, so a folder that git ignores still counts. `git_repository` says whether the `.git` is at the workspace's top level (`AtTop`) or above it (`Above`). In the second case the repository may ignore the workspace's folder, as a repository of settings in a home folder often ignores a synced folder, so a shell does not promise that only a commit and push reach others. A git operation that starts between the check of the git directory and the rename is not detected.
