# leyline-ffi: `.leyline` files

Part of [leyline-ffi](../README.md).

## Opening and saving a `.leyline` file

`open_file(path, store_path, backups, limits)` opens a `.leyline` file as an
`OpenFile` ([core: Writing in a `.leyline` file](../../../docs/single-file.md#writing-in-a-leyline-file)).
`store_path` is the local store of bases and backups, outside the file's
folder, and `backups` is how many backups it keeps, a setting the shell shows.
Opening records the base and cleans up after a save that did not finish. A
refused file, such as one encrypted with age, is `FileOpenError::Refused`
with the problem.

| Call on `OpenFile` | Returns |
|---|---|
| `path()`, `version()` | the path it was opened at, and its version as opened or last saved |
| `workspace()` | an `OpenWorkspace` to show, as for a folder; its `note_writing()` says whether the file can be changed, `edit_space` and `edit_resource` give forms, and `file()` leads back to the `OpenFile` |
| `leftovers()` | the files that a stopped save left, found at opening; one that was not `removed` holds a version that is nowhere else |
| `volume()` | `FileVolume`: `Local`, `Network`, `Synced` or `Unknown`, the file system, whether it can replace the file in one step (`ExchangeSupport`), and `blocked`: why a save could not replace the file (`WriteBlock`: `ReadOnlyFolder`, or `Unsafe` with its kind), as far as can be told when it is read |
| `note_change(path, text, base_version, accept_suspected_secrets)`, `note_removal(path, base_version)`, `space_change(…)`, `resource_change(…)` | a `PendingChange` checked as in a folder, with the errors of a folder write (`NoteWriteError`, `ObjectWriteError`); writes nothing |
| `save(change)` | `SavedFile`: the file's version, the changed file's version and the workspace in the saved file |
| `save_copy(change, to)` | saves the change as a new file at `to` and gives its version; the opened file stays as it was. A copy into the store is `StoreInside` |
| `in_store()`, `save_whole_copy(to)` | whether the file is in the store, such as an opened backup; it opens read-only with `ReadOnlyReason::InStore`, and only a copy of it as it is can be saved |
| `drafts(folder)` | the file's drafts, outside the file's folder; `OpenWorkspace::drafts` on its workspace gives the same |

`save` fails with `FileSaveError`. `NoExchange`, `ReadOnlyFolder` and `Unsafe` with `ReadOnlyFile` or `Locked` leave the change for `save_copy`. `TooLarge` names the size and the limit. `NoExchange` means that the volume cannot
replace the file, so only `save_copy` can save the change. After a
`Conflict` nothing was overwritten. It carries `FileConflict`: the
comparison by object, field and section, and whether the file on disk is an
older version that this run of Leyline opened or replaced at that path (`restored_older`). `open_file` keeps that history for each path for as long as the app runs, so a file opened again after a conflict still knows it. `Edit` means that the
change was checked against another version of its file: check it again.
A note is removed from a file for good, as a file has no Trash. The shell
asks first, and the old version stays in the backups. Renaming and moving
notes, and the Trash calls, work only in a folder. A folder call on a file's
workspace, such as `save_note`, is `NotWritable` with `Archive`.

## Tests

`tests/single_file.rs` opens `.leyline` files built when the test runs: a
note saved and removed, a resource edited through the file's workspace, a
conflict with its comparison and a copy, leftovers, the volume and drafts,
and a read-only and an encrypted file.
