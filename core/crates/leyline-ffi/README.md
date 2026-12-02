# leyline-ffi

A thin, read-only adapter that exposes the [core](../../README.md) to the
macOS shell through UniFFI ([ADR 0001](../../../docs/adr/0001-rust-core-native-ui.md)).
The core's own API stays free of UniFFI
([ADR 0010](../../../docs/adr/0010-qt-shell-for-kde.md)). The licence check of
UniFFI is in [DEPENDENCIES.md](../../DEPENDENCIES.md#uniffi).

It copies what the shell shows into plain data types (`src/types.rs`) and
never writes, connects, starts a program or reads a secret.

| Call | Returns |
|---|---|
| `default_limits()` | the core's limits for untrusted workspaces |
| `open_workspace(path, limits)` | an `OpenWorkspace`, read and checked once; fails only if the folder cannot be opened |
| `info()` | the folder, and the id and name from `leyline.yml` |
| `report()` | every problem of the check, with totals |
| `tree()` | spaces, their locations and resources, with problem counts per file, and the shared procedures |
| `overview(space, location_file, event_limit)` | a space's overview, or a location's, named by its file: front page, notes, procedures, problems, newest events |
| `resource(file)` | a resource's fields, history, procedures, problems, and access entries with inherited values and where each comes from |
| `resource_file(id)` | the file of the resource with this id, if exactly one file has it |
| `document(path)` | a note or procedure as Markdown, with a procedure's fields and the file's problems |
| `has_document(path)` | whether `path` is a note or procedure, without copying its text |
| `recent_events(limit)` | the newest events of the workspace |
| `search(query, limit)` | the core's search, with what each match opens |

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
  the core's 32 different words finds nothing; `SearchOutcome` has no field
  for that reason yet, because adding one changes the Swift bindings.
- **Inherited values** are the core's `Resolved<T>`, mapped to one enum per
  field (`ResolvedHost`, `ResolvedPort`, `ResolvedRoute`, `ResolvedLogin`),
  because UniFFI does not export generic types.
- A workspace is read once, when it is opened. Every call after that reads
  memory only, so the shell may call it from any thread.

## Building the Swift bindings

`platform/macos/scripts/build-core.sh` builds the static library and runs the
`uniffi-bindgen` program of this crate (feature `bindgen`) on it, so the
bindings always match the library that is linked.

## Tests

`cargo test -p leyline-ffi` runs `tests/ffi.rs` on the macOS shell's example
workspace, the core's fixtures and folders built when the test runs: the tree,
overviews, details, documents, events and search, broken and hostile
workspaces, and a comparison of every inherited value with the core's.
