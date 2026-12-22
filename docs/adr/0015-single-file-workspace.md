# 0015: A single file as a working format

- Status: accepted
- Date: 2026-12-01
- Note: opening and saving `.leyline` files are on for local volumes since prototype 12 items 1 to 3 passed on 2026-12-08 ([results](../prototypes/12-to-16.md#results-opening-again-saving-and-comparing-2026-12-08)). Converting between modes, synced folders and network shares are not tested.
- Amends: [0003](0003-workspace-data.md)
- Note: optional encryption of a `.leyline` file is proposed in [0024](0024-encrypted-leyline-files.md).

## Context

A workspace should work with git, a folder or **one file that opens and saves
like a KeePass database**. ADR 0003 uses a single file only for export.

## Decision

A `.leyline` file is a ZIP archive with the same YAML and Markdown files, in
the same layout, as a workspace directory ([data model](../data-model.md)).
Schema and ids are the same in every mode.

| Mode | Best for | Working together |
|---|---|---|
| Git repository | teams, history | changes are compared and merged per file |
| Folder | local work, a network share | no git history; conflicts are harder to detect |
| `.leyline` file | one person, moving data, copies | one editor at a time; Leyline compares changes made elsewhere per object, but cannot rule out losing one |

- Git stays the recommendation for teams. Leyline can convert between the modes in both directions. Ids stay the same, but **git history does not move into the file**. Converting creates a new workspace copy and never changes the source.
- The file holds references, never secrets. Approvals, trusted identities and secret bindings stay on each computer. Bindings also include the mode and location of the workspace, so a moved or copied file asks for each of them again.
- The first version has no encryption. The file can still reveal an inventory and notes. Encryption would need its own ADR.

### Opening

The archive is untrusted input. Leyline reads it **without extracting it to
disk**, and checks all of it before it shows any of it:

- limits on file size, entry count, path length, unpacked size and compression ratio,
- only regular files in the documented layout, and no absolute paths, `..`, backslashes, links, encrypted entries or special files,
- no duplicate names, including ones that differ only in case or Unicode form,
- the same schema checks as a directory. Unknown files or a newer schema version open read-only, and are never dropped on save.

Claude Code gets the content through the gateway. No unpacked copy is made for
its file tools.

### Saving

1. Build the new archive in a private temporary file in the same directory, flush it and read it back.
2. Take an advisory lock for other copies of Leyline, and check that the original still has the hash from when it was opened. Other programs and sync tools may ignore the lock.
3. Keep a backup. Replace the file with an atomic exchange where the system supports it, then check the version that was replaced. If it is not the expected one, keep both and show a conflict.
4. If an exchange is not possible, **offer to save a copy** and do not replace the original.

After a crash, Leyline checks the remaining files before it deletes any of
them. Backups follow a local limit that the user can see.

Tests of writing KeePass databases showed that **these steps cannot rule out
losing a change**. A sync tool can still restore an older version, or a program
can write through a file it already had open.

### Conflicts

Leyline keeps the last saved version in private local storage. If the file
changed elsewhere, it compares the base, its own version and the other version
**by object id and field**, and Markdown text by section. It can combine
changes that do not touch each other, but the user reviews the result before
it is saved. Any other change, including a deletion on one side and an edit on
the other, needs a choice. Without a base, the user compares whole objects.
Nothing is overwritten silently.

## Clarifications (2026-12-02)

- **Unknown files depend on the kind of workspace.** In a `.leyline` file, an unknown file opens the workspace read-only, because saving rewrites the whole archive and could lose it. In a folder or git workspace, an unknown file, such as a README or another tool's file, is only a warning: Leyline does not read it, and saving changes only its own files. A newer schema version opens any workspace read-only ([data model](../data-model.md#files-outside-the-layout)).

## Rejected alternatives

- **SQLite:** it is hard to review, and changes between copies are harder to compare.
- **One large YAML file:** a small conflict affects everything.
- **Unpacking into a working folder:** it leaves copies of the data on disk and creates a second place to edit.
