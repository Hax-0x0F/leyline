# leyline-ffi

A thin adapter that exposes the [core](../../README.md) to the
macOS shell through UniFFI ([ADR 0001](../../../docs/adr/0001-rust-core-native-ui.md)).
The core's own API stays free of UniFFI
([ADR 0010](../../../docs/adr/0010-qt-shell-for-kde.md)). The licence check of
UniFFI is in [DEPENDENCIES.md](../../DEPENDENCIES.md#uniffi).

It copies what the shell shows into plain data types (`src/types.rs`). The
only thing it writes is a note, through the core's
[write API](../../README.md#writing-notes); it never connects, starts a
program or reads a secret.

| Call | Returns |
|---|---|
| `default_limits()` | the core's limits for untrusted workspaces |
| `max_search_words()` | how many different words a search query may have |
| `open_workspace(path, limits)` | an `OpenWorkspace`, read and checked once; fails only if the folder cannot be opened |
| `info()` | the folder, and the id and name from `leyline.yml` |
| `report()` | every problem of the check, with totals |
| `tree()` | spaces, their locations and resources, with problem counts per file, and the shared procedures |
| `overview(space, location_file, event_limit)` | a space's overview, or a location's, named by its file: front page, notes, procedures, problems, newest events |
| `resource(file)` | a resource's fields, history, procedures, problems, and access entries with inherited values and where each comes from |
| `resource_file(id)` | the file of the resource with this id, if exactly one file has it |
| `document(path)` | a note or procedure as Markdown, with a procedure's fields, the file's problems, its `version`, and whether it is `editable` |
| `has_document(path)` | whether `path` is a note or procedure, without copying its text |
| `recent_events(limit)` | the newest events of the workspace |
| `search(query, limit)` | the core's search, with what each match opens |
| `note_writing()` | why notes cannot be written (`WriteRefusal`), if they cannot, and whether the folder is a git working tree |
| `save_note(path, text, base_version, accept_suspected_secrets)` | writes a note; `base_version` is the document's `version`, or `None` for a new note. Returns `SavedNote`: the new version and the workspace read again |
| `delete_note(path, base_version)` | deletes a note that is still that version, and returns the workspace read again |
| `suggest_note_path(folder, title)` | a free path for a new note in `spaces/<space>/notes` or a folder below it |

- **Files identify objects,** locations too. An id can be missing or shared by
  two files in a broken workspace, but a path is unique.
- **Locations in the tree** follow the core: a resource is under a location
  only when its `location` id names exactly one file in the workspace, and
  that file is the location. Otherwise it is listed under its space, and its
  details say why the location cannot be used.
- **The core's queries** decide which documents, notes, front pages,
  titles, events, procedures and problem counts belong to a space, a location
  or a resource ([core queries](../../README.md#queries)). The adapter only
  groups, sorts and copies them.
- **Order:** spaces, locations, resources, notes and shared procedures are
  sorted by name, ignoring case. Procedures list the space's own first, then
  shared ones, each by title. Events keep the core's order: newest first, and
  one day's events in path order.
- **Procedures** of a resource are the core's `resource_procedures`. A space's
  overview lists all of the space's procedures and the shared ones that apply
  to any of its resources; a location's overview lists those that apply to
  its resources.
- **Search** is the core's: every word of the query must be found in the
  same file ([core search](../../README.md#search)). A query with more than
  the core's different words (`max_search_words()`, 32) finds nothing, and
  `SearchOutcome.too_many_words` says so.
- **Inherited values** are the core's `Resolved<T>`, mapped to one enum per
  field (`ResolvedHost`, `ResolvedPort`, `ResolvedRoute`, `ResolvedLogin`),
  because UniFFI does not export generic types.
- A workspace is read once, when it is opened, and **never changes**. A write
  returns a new `OpenWorkspace`, read again from the same folder, which the
  shell uses in place of the old one. Every call that does not write reads
  memory only, so the shell may call it from any thread.
- **Writing:** `open_workspace` keeps the folder open, so a write goes to the
  folder that was read even if it is renamed or moved. A workspace made with
  `OpenWorkspace::new`, from a workspace read some other way, cannot be
  written. `save_note` and `delete_note` read and write files: the shell
  calls them off its main thread, one at a time. Their errors
  (`NoteWriteError`) say why nothing was written: a conflict with the version
  on disk, suspected secrets (the line and kind, never the text), a path
  that is not a note, a link or special file, a read-only or locked note, a
  full disk, or a workspace that cannot be written. One conflict is the
  exception: with `written`, a race left the person's text in place and
  kept the other version in `kept_file`.
- A workspace read again after a write shares the folder's handle with the
  one it replaces, so making it cannot fail once the note is written. A version that is not one of the `version` fields
  is `BadVersion`.

## Building the Swift bindings

`platform/macos/scripts/build-core.sh` builds the static library and runs the
`uniffi-bindgen` program of this crate (feature `bindgen`) on it, so the
bindings always match the library that is linked.

## Tests

`cargo test -p leyline-ffi` runs `tests/ffi.rs` on the macOS shell's example
workspace, the core's fixtures and folders built when the test runs: the tree,
overviews, details, documents, events and search, broken and hostile
workspaces, and a comparison of every inherited value with the core's.
`tests/notes.rs` writes notes in copies of the example workspace: editable
documents, saving and the workspace read again, new notes, conflicts,
suspected secrets, read-only workspaces, deleting, a git working tree and a
folder renamed while it is open.
