# Leyline core

The Rust core of Leyline ([ADR 0001](../docs/adr/0001-rust-core-native-ui.md)).
This first slice reads a workspace folder or a `.leyline` file, checks it against
[schema v0](../schema/v0/leyline.schema.json) and the rules in the
[data model](../docs/data-model.md), searches it, and resolves the values that
access entries inherit. **The only thing it writes in a workspace is a note
in a workspace folder** ([Writing notes](#writing-notes)); outside workspaces
it writes only the drafts of notes, in a folder that the shell chooses
([Drafts](#drafts)).

## Layout

```text
core/
  Cargo.toml            the Cargo workspace
  rust-toolchain.toml   the exact Rust release
  deny.toml             licence, ban and source rules for cargo-deny
  DEPENDENCIES.md       every dependency, its version and licence
  crates/
    leyline-core/       library: no UI code, starts no programs
      tests/            integration tests
      tests/fixtures/   synthetic workspaces
    leyline-cli/        the `leyline` command
    leyline-sealed/     secret values in memory, and their delivery to one target
    leyline-vault/      reading vault values, for the vault helper (KDBX and bw)
    leyline-vault-protocol/  frames and messages between the app and its vault helpers
    leyline-vault-helper/    the vault helper program, one process for each vault
    leyline-helpers/    starting vault helpers and the channel to them, and
                        handing one password to OpenSSH's askpass helper
    leyline-askpass/    OpenSSH's askpass helper program
```

The crates use edition 2024, the current Rust edition. `rust-toolchain.toml`
pins one exact release (1.100.1) with rustfmt and clippy, so formatting and
lints give the same result on every computer and in CI. rustup selects it in
`core/` by itself; `scripts/check.sh` fails if another `rustc` is used.
`rust-version` is the same release, because no other one is tested.

## Library

The API does not depend on UniFFI, GTK or Qt
([ADR 0010](../docs/adr/0010-qt-shell-for-kde.md)). The main types:

| Item | What it does |
|---|---|
| `Workspace::open(path, &Limits)` | reads a workspace folder through `FolderSource` |
| `Workspace::open_archive(path, &Limits)` | reads a `.leyline` file through `ArchiveSource`, in memory |
| `Workspace::read_archive(bytes, &Limits)` | the same, for a `.leyline` file already in memory |
| `Workspace::read(&dyn Source, &Limits)` | reads a workspace from any source |
| `Workspace::check()` | returns a `Report`: every problem, sorted by file and line |
| `Workspace::search(query, limit)` | returns `SearchResults`; every word of the query must match ([Search](#search)) |
| `Workspace::documents()` | every file read, as a `Document` with its space, kind and content |
| `Workspace::document(path)` | the document at this path, exactly as written |
| `Workspace::document_with_id(id)` | the document with this id, if exactly one has it |
| `Workspace::spaces()`, `space_file(folder)`, `space_documents(folder)` | the space folders, a space's `space.yml`, and every file of a space |
| `Workspace::notes(folder)`, `front_page(folder)` | a space's notes, and its front page |
| `Workspace::space_procedures(folder)`, `shared_procedures()` | a space's procedure files, or the shared ones |
| `Workspace::resource_procedures(&document)` | the procedures that apply to a resource ([Queries](#queries)) |
| `Workspace::events()`, `space_events(folder)`, `resource_events(id)` | events as `EventFile`s (the event and its file), newest first |
| `Document::title()`, `is_note()`, `is_procedure()`, `is_front_page()` | what a person calls the file, and what it is |
| `Procedure::applies_to_resource(id, platform)` | whether a procedure names a resource or its platform |
| `Workspace::identity()` | the workspace id and name from `leyline.yml` |
| `Workspace::find_resource(query)` | the id of the resource with this id, or with a name that only one resource has |
| `Workspace::resolve_resource(&id)` | a `ResolvedResource`: what each access entry uses, and where each value comes from |
| `ssh_target(&ResolvedAccess)` | the host, port and suggested login of an `ssh` access entry, or an `SshRefusal`: version 1 refuses an entry with a route or an unknown value, and a host or user that the OpenSSH client could read as an option (provisional until ADR 0008); `ssh_host_is_valid`, `ssh_user_is_valid` check one value |
| `web_target(&ResolvedAccess)` | the scheme, host, port and path of a `web` access entry's URL, its suggested user name and expected certificate keys, or a `WebRefusal`: version 1 refuses an entry with a route or an unknown route, a URL with a user name or password, a host that is not a plain name or address, port 0, and a loopback host in any form, also written as numbers (provisional until ADR 0008, loopback decided there); `host_is_loopback` checks one host |
| `check_file(name, bytes, &Limits)` | checks one object file on its own, without references |
| `ResolvedAccess`, `Resolved<T>`, `Place` | one access entry; each value is `Set` with its `Place`, `NotSet` or `Unknown` |
| `Report` | `problems`, file counts, `unreadable`, `source`, `errors()`, `warnings()`, `passed()`, `read_only()`, `read_only_reasons()`, `refused()`, `counts_by_file()`, `problems_in_file(path)`, `problems_in_space(folder)` |
| `ProblemsByFile`, `ProblemCounts` | errors and warnings counted once by file, with totals for a file, a space and everything outside the spaces |
| `ReadOnly` | why a workspace would open read-only: `Refused`, `NewerSchema` or `NotRead`, with `as_str()` |
| `Diagnostic` | `code`, `file`, `line`, `column`, `pointer`, `message`, `hint`, `related` |
| `Code` | the stable problem codes below, with `as_str()` and `severity()` |
| `model::*` | typed objects that follow schema v0: `Resource`, `Access`, `Login`, `Route` and the rest |
| `SecretRef::field()`, `KeyRef::fingerprint()` | the field that holds a secret, with the schema's default (`Password` for KeePassXC, `password` for Vaultwarden), and the fingerprint of an `ssh-agent` key. `Login`, `SecretRef`, `KeyRef`, `LoginMethod` and `Id` can be compared, ordered, hashed and serialized back to the form of a workspace file |
| `Binding`, `BindingField`, `BindingDigest` | the exact use of a secret, key, certificate or ticket that a person confirmed, which fields differ between two uses, and a digest of one ([Bindings](#bindings)) |
| `LocalState`, `LocalStateStore`, `load_local_state`, `save_local_state`, `MemoryStore` | each person's own choices on this computer, kept in the platform's keychain through a store the shell supplies ([Local state](#local-state)) |
| `LoginChooser`, `Request`, `Caller`, `Next`, `UsableLogin` | the choice of a login: the next step for one connection, a confirmation, the picker, unlocking, typing a password, a refusal or one ready attempt ([Logins](#logins)) |
| `open_for_logins`, `EmergencyMemory`, `Observed`, `EmergencyUse` | local state opened for choosing logins, with the workspace's emergency marks remembered and saved first; removals a person confirms; the record of an emergency use ([Emergency memory](#emergency-memory)) |
| `VaultHelpers`, `BwPaths`, `AutoLockIdle` | the vaults behind their helpers, unlocking, and the automatic lock ([Vault helpers](#vault-helpers)) |
| `VaultView`, `AgentView`, `Vault`, `RefState`, `VaultError`, `MetadataText` | what the choice sees of vaults and the agent (metadata only), and, with feature `vault`, reading one value for one permit |
| `Limits` | limits for untrusted input, with defaults |
| `Source`, `SourceKind`, `FolderSource`, `ArchiveSource` | where files come from: a folder or a `.leyline` file |
| `FolderId`, `Source::folder_id()`, `FolderSource::try_clone()` | the folder that a workspace was read from, so that a write goes only there |
| `Document::version`, `Version` | the SHA-256 of the bytes read, as `sha256:<hex>` ([Writing notes](#writing-notes)) |
| `Workspace::can_write()`, `writable(&folder)` | whether notes can be written, or the `NotWritable` reason |
| `Workspace::save_note(&folder, &NoteChange, &Limits)` | writes a note and returns `Saved`: its new `version` and the workspace read again |
| `Workspace::delete_note(&folder, path, version, &Limits)` | deletes a note that is still that version, and returns the workspace read again |
| `Workspace::suggest_note_path(folder, title, &Limits)` | a free path for a new note in a notes folder, named after its title |
| `Workspace::is_git_working_tree()` | whether the folder had `.git` at its top level when it was read |
| `Workspace::git_operation(&folder)`, `GitOperation` | the merge, rebase, cherry-pick or revert in progress now, if any ([Git operations](#git-operations-and-conflict-markers)) |
| `conflict_markers(text)` | the line where a complete set of git conflict markers starts, if any |
| `Workspace::check_for_trash(&folder, path, version, &Limits)`, `after_trash(&folder, &check, trashed, &Limits)`, `TrashCheck` | the checks before and after the shell moves a note to the Trash ([Moving a note to the Trash](#moving-a-note-to-the-trash)) |
| `Workspace::conflict_copies(path)` | the sync tools' conflict copies of a note ([Conflict copies](#conflict-copies)) |
| `Drafts`, `WorkspaceDrafts`, `Draft`, `DraftError`, `MAX_DRAFT_TEXT` | unsaved text of notes, kept outside the workspace ([Drafts](#drafts)) |
| `NoteChange`, `Base`, `SecretCheck` | what to write, what it was based on (`New` or `Read(version)`), and whether to look for secrets |
| `WriteError`, `Conflict`, `ConflictKind`, `NotANote`, `NotWritable`, `Unsafe` | why a write was refused, including `GitOperation`, `ConflictMarkers` and `LeftInTrash`; the file on disk is then as it was |
| `suspected_secrets(text)`, `SuspectedSecret`, `SecretKind` | the best-effort look for secrets before a save ([ADR 0018](../docs/adr/0018-notes.md)) |

An `ObjectFile` keeps `raw`, every field as written, including fields and
schema versions that this version does not know, so nothing is lost. Its
typed `object` is `Some` only when the file passed every check of a single
file.

### Inherited values

`resolve_resource` follows the inheritance rules of the
[data model](../docs/data-model.md#rules). Each value of an access entry is
taken from the nearest level that sets it:

| Protocol | port | route | login |
|---|---|---|---|
| `ssh`, `rdp`, `winbox` | entry, location, space | entry, location, space | entry, location, space |
| `ssh`, `rdp`, `winbox` with `emergency` | entry, location, space | entry, location, space | entry only |
| `web` | not allowed | entry, location, space | entry only |
| `mcp` | entry only | entry only | entry only |

- Each field is resolved on its own, so a port can come from the location and the login from the space. A protocol uses only its own defaults: `rdp` never uses the `ssh` defaults.
- A login comes as a whole from one place. A login on the entry replaces the inherited one completely, and parts of two logins are never combined.
- The host is the entry's `host`, or else the resource's `address`. A `web` entry has its URL instead of a host and a port.
- URL, connector and expected identity are always the entry's own.

Each value is a `Resolved<T>`:

- `Set { value, from }`: `from` is a `Place` with the level (`Access`, `Resource`, `Location` or `Space`), the id of the object that holds the value (the resource for `Access` and `Resource`), its file, a JSON Pointer to the value and its line.
- `NotSet`: no level sets it. Local settings, the picker or the program decide, as the data model describes. The core never fills in a default such as port 22.
- `Unknown { level }`: a level that could set the value does not resolve or cannot be read. **The resolver never skips such a level**, because it might set the value. This happens when the resource's `location` does not resolve, its file has errors, or the space's `space.yml` is missing or has errors. A value that the entry sets itself, or that its protocol never inherits, is still known.

A route is a `Reference` with the id, and the name and file of the route that
it names. If the nearest route does not resolve, it is still the value, with
its `problem`: a route from farther away is never used instead. The resource's
`location` and `space` are given with their problems too. A problem is one of
`not-found`, `duplicate-id`, `wrong-kind`, `outside-space`,
`file-has-errors` and `file-missing` (only for `space.yml`).
`ResolvedResource::complete()` is true when every value is known and every
reference resolves.

The types own their data and hold no references, so a platform binding can
copy them as they are. `Resolved<T>` is the only generic type: UniFFI does
not export generic types, so a UniFFI adapter maps it to one concrete type for
each field, such as a resolved host, port, route and login.

A workspace indexes its objects by id once, when it is read, so
`find_resource` and `resolve_resource` do not read through the whole
workspace again on each call.

### Queries

What a shell shows of a workspace comes from these rules, so every shell
shows the same thing. Indexes by path, by space folder and of events are
built once, when the workspace is read.

- **Documents** are found by their exact path, with `/` between parts. `document_with_id` answers only when exactly one file has the id, because a broken workspace can have the same id twice. The lists of a space are in the workspace's order (path order within each folder), and include files with errors.
- **Spaces** are the folders under `spaces/` that hold at least one file that was read. A space without a readable `space.yml` is still listed, with `space_file` `None`.
- **Front page:** a space's `notes/README.md`, exactly so spelled ([data model](../docs/data-model.md#rules)). `notes(folder)` includes it; `Document::is_front_page` tells it apart.
- **Titles:** a note's title is the text of its first level-1 ATX heading (`#` and a space) that is not in a fenced code block or indented code, as CommonMark reads it: a closing sequence of `#` is removed only after a space or tab, so `# C#` is `C#`; a line ends at LF, CR LF or a bare CR; a tab moves to the next multiple of four columns; and a fence closes only with the same character, at least as many, and nothing after it. An object's title is its `name`, or a procedure's `title`, as written, also in a file with errors. Otherwise, when that is empty or only white space, and for a file that cannot be read, it is the file name without its extension.
- **Procedures of a resource:** the procedures of its space, then the shared ones, that name it in `applies_to.resources` or name its `platform` in `applies_to.platforms`, exactly as written ([data model](../docs/data-model.md#rules), decided on 2026-12-02). A procedure or resource whose file does not pass the checks of a single file (it has no typed object) takes no part. Errors that only the whole-workspace check finds, such as a duplicate id or a reference to another space, do not remove it, and a procedure that names an id that several resources have applies to each of them. `applies_to.versions` and `applies_to.tags` do not narrow the list. Each group is in the workspace's order.
- **Events:** only events whose file passes the checks of a single file, newest first; errors that only the whole-workspace check finds do not remove an event. `noticed` is a date (`YYYY-MM-DD`), so text order is date order, and events of one day are in path order. `resource_events(id)` is every event whose `resource` is the id, in any space, also when the id is not unique or the event is in the wrong space, which `check` reports.
- **Problems by file:** `Report::counts_by_file` counts each problem once, by its file. A space's total holds its folder and every file in it. Everything else, including problems with no file, is outside the spaces. Count once and keep the result: each call goes through every problem.

These answers borrow from the workspace, so a binding copies what it shows,
as the [FFI adapter](crates/leyline-ffi/README.md) does.

### Search

`Workspace::search` looks in names, titles, ids, addresses, network ranges,
tags, access entry ids, labels, protocols, hosts and URLs, notes, and procedure text,
as written, so it also finds objects in files with errors.

- The query is split into **words** at white space. Each word counts once, whatever its case, so `router router` is `router`. A query with no words finds nothing.
- **At most 32 different words** (`MAX_WORDS`). A query with more finds nothing and sets `SearchResults::too_many_words`, so a caller can say why; `leyline search` then cannot run. Repeated words count once.
- **Every word must be found in the same file,** in any of those fields or lines, and in any order. Words in different files never combine. Matching ignores case, Unicode form (NFC) and characters that are not shown (Unicode `Default_Ignorable_Code_Point`, such as a zero-width space, a soft hyphen or a byte order mark), in the query and in the text. A word matches any part of a value, so `rout` finds `router01`.
- **Each field or line of a matching file that holds at least one word is a match.** Matches are in path order, and within a file in field order, then line order, and stop at the limit, with `truncated` set.
- **No phrases yet:** words are never kept together, also in quotes, which are part of a word. `last handshake` also finds a file with the two words on different lines, and `"last handshake"` looks for `"last` and `handshake"`.
- Lines of Markdown end at LF or CR LF; a bare CR does not end a line in search, so such a file is searched as one long line. The time grows with the number of words (at most 32) times the size of the text.

### Reading through a source

The core decides; a `Source` does the input and output. A source lists a
folder and reads a file, and nothing else. `FolderSource` reads a local or
mounted folder. A platform can supply its own source instead, for example a
sandboxed app that gets a folder through a picker. `ArchiveSource` reads a
`.leyline` file ([below](#leyline-files)). The core never starts programs such as `ssh`, `bw`,
`keepassxc-cli` or Claude Code; those belong in adapters behind their own
small interfaces.

### Untrusted input

A workspace can come from anyone with write access to it, so reading it:

- reads only the files that the layout gives, and reports every other file or folder as `unknown-file` without reading it. `.git` at the top level, `.DS_Store` files, and a `._name` file next to a file `name` (which macOS writes on FAT, exFAT and some network shares) are skipped silently. A `.leyline` file reads them as unknown files;
- never follows a symbolic link. `FolderSource` opens every part of a path with `O_NOFOLLOW` relative to the folder above it, so a link that replaces a file or folder while the workspace is read is not followed either;
- reads only regular files with one link. Hard links, devices, sockets and pipes are reported and not read;
- stops at the limits below, which a caller can lower;
- accepts only UTF-8 text, and one YAML document per file of mappings, sequences and scalars. Anchors and aliases, tags, duplicate keys and keys that are not text are refused. Plain scalars follow the YAML 1.2 core schema, so `yes` is text and `7.24.7` is text, while `10` is a number and `true` is a boolean. Quote a value to keep it as text.

| Limit | Default |
|---|---|
| one file | 1 MiB |
| all files together | 256 MiB |
| files and folders looked at | 200 000 |
| folders under `notes/` | 16 levels |
| path length | 1024 bytes |
| YAML nesting | 32 levels |
| YAML values in one file | 50 000 |
| `.leyline` file, before it is unpacked | 256 MiB |
| unpacked size of one entry for each compressed byte, for entries over 1 MiB; it applies only when the file size limit is raised above 1 MiB, and with the defaults the size limits bound a ZIP bomb | 100 |

### `.leyline` files

A `.leyline` file is a ZIP archive with the same layout as a workspace
folder ([ADR 0015](../docs/adr/0015-single-file-workspace.md)). The core reads
it once into memory and never extracts it to disk. **It checks the whole
archive before any of its content is used.** If any check fails, the archive
is refused as a whole: the workspace is empty, its report has one problem
with an `archive-*` code, and `Report::refused()` and `Report::read_only()`
are true. The checks:

- **one end record, at the very end, and no archive comment.** Leyline writes none, and a comment could hide a second central directory that readers which take the last end record would use. No data before the first entry, between entries, between the last entry and the central directory, or after the end;
- **parts that agree.** The central directory has exactly the entries that the end record counts, and each entry's local header has the same name, flags, method, checksum and sizes. With a data descriptor, a value in the local header may be zero, and the descriptor must match; but a stored entry must give its real compressed size, because stored data has no end of its own and a streaming reader would scan it for a descriptor. Entries do not overlap, and none reaches into the central directory;
- **stored and deflate only.** No encryption (traditional, strong or AES), no archive split across files, and no unknown general purpose flags;
- **only files and folders.** Symbolic links, reparse points, devices, pipes and sockets are refused, even though nothing is ever extracted. A Unix file type in the upper half of the external attributes is checked whatever host wrote the entry, as other readers use it, and it must agree with the name: a folder ends with `/`, a file does not. Unix extra fields that carry a mode or a link target (`0x756e`, `0x000d`) are refused;
- **safe names.** UTF-8, marked as UTF-8 unless it is plain ASCII. No absolute paths, drive letters, `.` or `..` parts, empty parts, backslashes or control characters, and no Info-ZIP Unicode path field, which could give a second name;
- **unique names.** No name twice, no names that differ only in case or Unicode form (NFC and NFD), also in a folder part, and no name that is both a file and a folder. A folder workspace uses the same rule for `file-name-collision`;
- **limits.** The file size, the entry count (the same limit as files and folders), the path length, the unpacked size of each entry (the file size limit) and of all of them, and the compression ratio of each entry that unpacks to more than 1 MiB. Smaller entries are bounded by the size limits, and a short note with a long repeated line can compress more than 100 times, so the ratio never applies with the default file size limit. The recorded sizes are checked before anything is inflated, and never trusted: each entry is inflated into a buffer one byte larger than its recorded size, and its real size and CRC-32 must match. Deflate data must end exactly at the end of the entry. A deflate entry with no bytes at all, not even an empty deflate stream, is refused, as Info-ZIP does.

ZIP64 is read, because a large workspace can have more than 65 535 files.
Names are kept in a tree by part, so checking them costs time in proportion
to their length, however deep a path is. The path length limit bounds the
depth, and the tree is dropped without recursion.

An archive that passes is read through the same walk and checks as a folder.
One thing differs: saving rewrites the whole archive, so **a file that is
not read makes the workspace read-only**. That is a file outside the layout,
including `.git`, `.DS_Store` and `__MACOSX`, which a folder skips or only
warns about ([data model](../docs/data-model.md#files-outside-the-layout)),
any other file that the walk skips, such as one left unread by `too-deep`,
`too-many-files` or `workspace-too-large`, and a file whose content cannot be
decoded or parsed. A nested
archive is just an unknown file, and is never unpacked.

The core reads `.leyline` files but cannot save them yet: saving waits for
prototype 12 ([prototypes](../docs/prototypes.md)).

### Checks

Each file is checked against schema v0 itself: the schema file is embedded
as it is and evaluated by a small JSON Schema evaluator. Loading the schema
fails if it uses a keyword that the evaluator does not support. Then the
rules that JSON Schema cannot express for one object: unique access ids,
names in both `facts` and `intended`, and valid network ranges (no bits set
after the prefix).

The workspace checks are: unique ids across the workspace; references that
exist and name the right kind of object; references that stay inside their
space, except `links` and jump routes that name another `space` (which must
be a different space of the workspace) and `extends` (which must name a shared
procedure); jump routes that name an existing `ssh` access entry; `any` routes
that do not contain another `any` route; no cycles in `parent`, `extends` or
routes (a jump route whose jump host is reached through the same route, or
`any` routes that lead back); a host name, not an IP address, for SSH entries
whose login, set or inherited, uses Kerberos; each directory holding the
right kind of file; and procedures that have their sections. A shared
procedure belongs to no space, so its `applies_to.resources` can name a
resource in any space.

The Kerberos and route cycle checks use inherited values, resolved as
[above](#inherited-values), with one difference. A resource's `location` that
no object has counts as no location, because a location that does not exist
sets nothing, and `missing-reference` already reports it. So the space's
login and route are still checked behind it. A location whose file has errors,
that is of another kind, that is in another space or whose id is not unique
might set values, so the checks do not guess: they skip the values that it
could set until it can be read. `resolve_resource` and `leyline show` report
`Unknown` in every one of these cases.

Procedure sections are level-2 headings that start with "When to use",
"Steps", "Expected result", "Verification" and "Rollback". A procedure that
`extends` another one adds only differences, so it is not checked for them.

## Writing notes

The first write in Leyline: a note in a **folder workspace**, including a
folder that is a git working tree
([ADR 0003](../docs/adr/0003-workspace-data.md),
[ADR 0018](../docs/adr/0018-notes.md)). Nothing else is written: no objects,
procedures or `.leyline` files, and the core never commits, stages, pulls or
pushes.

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
- **A new note's** folders and name below `notes/` must not start with `.` or a space, end with a dot or a space (before `.md` for the name), be longer than 255 bytes, have a device name that Windows reserves before the first dot (`CON`, `PRN`, `AUX`, `NUL`, `COM1`–`COM9`, `LPT1`–`LPT9`, in any case), or hold a control character, an invisible formatting character (bidirectional controls, zero-width characters and the like) or one of `\ : * ? " < > |`, which other systems refuse. A new note's missing folders under `notes/` are made, and removed again if the write fails; the space folder is never made. A new folder or name that differs from one in its folder only in case or Unicode form is refused (`SimilarName`), so `Saved::path` is always the path on disk.
- **Never through a link.** Every folder from the top folder down is opened with `O_NOFOLLOW` relative to the one above it, as reading does. A link, a file with more than one hard link, a socket, device or pipe, or a file where a folder belongs, is refused (`Unsafe`).
- **Not a protected note.** A rename needs only the folder's write permission, so it would replace a note that was made read-only. A note without its owner's write bit, or that the access check (`faccessat` with `W_OK`) says cannot be written, is refused (`Unsafe::ReadOnlyFile`), for an edit and for a delete. So is a locked note (`Unsafe::Locked`): the immutable or append-only flag on macOS, or "not permitted" from the access check on Linux.
- **Not every workspace.** A `.leyline` file is refused (`NotWritable::Archive`): saving one waits for prototype 12 ([ADR 0015](../docs/adr/0015-single-file-workspace.md)). So is a workspace that opens read-only for any reason that `Report::read_only_reasons` gives, one read from a source other than a folder, and a `FolderSource` for another folder than the one read (by device and inode, so a renamed folder is still the same).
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
`SecretCheck::Accepted`; that is never the default
([ADR 0018](../docs/adr/0018-notes.md)). **This is best effort:** it misses
other forms, can raise false alarms, and a saved secret can stay in copies
and history.

### How a note is written

1. **Check.** The file at the path is read as reading does, and its SHA-256 is compared with the version that the change names. `Base::New` needs nothing at the path, and no name in the folder that differs only in case or Unicode form (`SimilarName`). Otherwise the write is a `Conflict`: `Changed` (with the version now on disk, if it can be read), `Removed` (the note or its folder is gone) or `Exists`.
2. **Write a private temporary file** in the note's own folder, named `.leyline-<pid>-<time>-<n>.tmp`, created with `O_EXCL` and `O_NOFOLLOW`. The data is written and flushed with `F_FULLFSYNC` on macOS (where plain `fsync` stops at the drive's cache) or `fsync` elsewhere. A failed write, such as a full disk (`NoSpace`), removes it.
3. **Keep what the file had:** its permission bits (not set-id or sticky bits), its group where the system allows it, a UTF-8 byte order mark, and CR LF line breaks if every line break in it was CR LF (the new text's LF and CR LF become CR LF; a bare CR stays). A file with mixed or LF breaks gets the text exactly as given. A new note gets `0666` less the umask.
4. **Put it in place in one step:**
   - **A changed note** is *exchanged* with the temporary file (`renameatx_np` with `RENAME_SWAP` on macOS, `renameat2` with `RENAME_EXCHANGE` on Linux). The file that was replaced is then read: if it is not the version that the change was based on, another program changed the note in the meantime, so the two are exchanged back and the write is a `Changed` conflict. A link swapped in is exchanged back too, and refused as `Unsafe`.
   - **A new note** is renamed with `RENAME_EXCL` on macOS or `RENAME_NOREPLACE` on Linux, which refuses to replace a file that appeared since the check (`Exists`).
   - **Where the file system has neither** (some network and FUSE file systems), the path is checked once more just before a plain `rename`.
5. **Sync the folder,** and the folders above any new ones, so that the rename survives a crash. A file system that cannot sync a folder does not fail the write, because the note is already in place.
6. **Read the workspace again** from the same folder, so documents, search and the check show the new text and any other change on disk. `Saved::workspace` is that workspace; the old one is unchanged.

**Deleting** checks the version too, then renames the note to a temporary
name in one step and reads what was moved. Only the version that was read is
removed. A note that changed in the meantime is put back with a rename that
does not replace anything; if a new note took its place, the changed one is
kept under the temporary name, which the `Conflict` gives in `kept`. Folders
that become empty stay. `delete_note` removes the file for good; the shells
move a note to the Trash instead ([below](#moving-a-note-to-the-trash)).

### Moving a note to the Trash

Deleting a note in a shell moves it to the system Trash after a confirmation
([ADR 0018](../docs/adr/0018-notes.md)). The Trash is the platform's: the
macOS Trash, or the freedesktop trash in GNOME and KDE, each with its own
record of where a file came from so that it can be put back. The core starts
no programs and calls no platform API
([ADR 0001](../docs/adr/0001-rust-core-native-ui.md)), so **the shell moves
the file, between two checks of the core**:

1. `check_for_trash` checks the note as a delete does: the workspace can be written, no git operation is in progress, the note is still the version that was read, it has no conflict markers in a git working tree, and it is not read-only or locked. It **opens the note's file and keeps it open**, and returns a `TrashCheck` with the note's `location` now, found from the folder handle that the workspace was read through (`F_GETPATH` on macOS, `/proc/self/fd` on Linux), so a renamed workspace folder is followed.
2. The shell moves exactly that file to the Trash with the platform API. On one volume this is a rename, so the same file lands in the Trash.
3. `after_trash` looks at the file that it kept open, **never at the Trash**, which the system may not let it read: macOS protects `~/.Trash`. The note counts as deleted only if that file left its path, still has a name (a move keeps it; another program's delete or replacement leaves it with none), **is no longer inside the workspace folder**, and still has the version that was read. Where the file is now comes from the open file itself (`F_GETPATH` on macOS, `/proc/self/fd` on Linux), compared with the workspace folder's path from its own handle. A file that is still in the workspace under another name was renamed by another program before the move: a sync tool that resolved a conflict by renaming the note to a conflict copy and putting another device's version at its path, or an editor that saves by renaming the old file to a backup. The result is then `NotTrashed`, with the note's path now: the note was not moved, and the move may have taken the other file, which is then in the Trash. A file that changed in place, before or right after the move, has its text written back at the note's path as a new file that replaces nothing, and the result is a `Changed` conflict; the changed file is in the Trash as well. If the file has no name left, the move took another file (one that a sync tool put at the path by a rename, say), and the result is `LeftInTrash`: nothing is put in the workspace. So is a changed note whose path a new file took. If the note is still at its path, it was not moved, and the result is an error.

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

- **The move is by path.** The core checks by handle, but the platform's Trash API takes a path. If a folder on that path is replaced with a link in the instant between the check and the move, by someone who can write in that folder, the move can take a file outside the workspace. `after_trash` then finds the note still at its path and reports that it was not moved; the other file is in the Trash, not deleted for good. Neither the macOS nor the freedesktop Trash API takes a handle, so this window stays.
- **A file that left the workspace by another program's move.** If another program moves the note out of the workspace folder (not to the Trash) at the same moment and puts another file at its path, the core cannot tell that from the shell's move without reading the Trash, which it never does.
- **File Provider and cloud folders.** In a folder that a File Provider extension manages (iCloud Drive, Dropbox and others on macOS), the provider decides what a move to the Trash does: a move, a copy and delete, or a move to the provider's own trash. A copy and delete reports `LeftInTrash` (see above); a move reports success only if the file left the workspace folder. This was not tested against a real cloud account.

### Git operations and conflict markers

In a git working tree, every write (save, new note, delete and the check for
the Trash) is refused with `GitOperation` while a merge, rebase (also
`git am`), cherry-pick or revert is in progress
([ADR 0003](../docs/adr/0003-workspace-data.md)). The core reads names in the
git directory before each write, as git's own prompt does, and never starts
git or reads its settings: `rebase-merge` or `rebase-apply`, `MERGE_HEAD`,
`CHERRY_PICK_HEAD` and `REVERT_HEAD`. `.git` is found as for
`is_git_working_tree`; a `.git` file (`gitdir: <path>`, in a linked worktree
or a submodule) is followed to the folder it names. A `.git` that cannot be
read, or names a folder that is missing, shows no operation, as git would
fail there too. A link named `.git` is not a repository.

A note that holds git conflict markers is refused too (`ConflictMarkers`,
with the line), whether they are in the new text or in the file on disk.
Markers are a complete set: a line `<<<<<<<` (alone or with a space and a
label), a later line `=======`, and a later line `>>>>>>>`, so a setext
heading's `=======` is not one. Outside git, markers are ordinary text.
Reading is never affected. The person resolves the conflict with git or
another editor, then saves in Leyline.

### Drafts

While a note is edited, a shell keeps its unsaved text as a **draft** at
short intervals, so that it can be recovered after a crash or quit
([ADR 0018](../docs/adr/0018-notes.md)). A draft is local state
([ADR 0013](../docs/adr/0013-repository-boundaries.md)) and is never written
to the workspace: only Save writes a note.

- `Drafts::open(path)` opens the drafts folder that the shell chooses, such as the app's folder in `~/Library/Application Support`, and makes it readable only by the user (`0700`).
- `Drafts::for_workspace(&folder, path, id)` gives the drafts of one workspace, in a folder named by the SHA-256 of the workspace folder's path and its id. **A drafts folder that is the workspace folder or inside it is refused** (`InsideWorkspace`), compared by device and inode up to the top of the file system, so a draft can never be picked up by git or a sync tool with the workspace.
- `WorkspaceDrafts::save(note, base, text)` keeps one file per note, named by the SHA-256 of its path, as JSON with the note's path, the version that editing started from, the time and the text. It writes a private temporary file (`0600`), syncs it and renames it over the older draft. `load`, `list` and `remove` read and remove them; `remove` also removes the workspace's folder when it is empty.
- Drafts are read as untrusted local files: never through a link, only regular files with one link, at most 24 MiB of JSON for at most 4 MiB of text (`MAX_DRAFT_TEXT`), in the format `leyline.draft/1`, and only when the note's path matches the file name.
- A draft can hold text that the check for secrets would have stopped. It stays on this computer, readable only by the user, until Save or Cancel removes it.
- **A moved or renamed workspace folder:** the drafts folder of a workspace is named after the workspace folder's path, so after the folder is moved or renamed, drafts kept before are not found there. They are not lost: they stay in the drafts folder, readable only by the user, until they are removed by hand. A shell cannot show them, because the name of their folder does not say which workspace they belong to.

### Conflict copies

A sync tool that finds a file changed on two computers keeps both and gives
one a new name. In a notes folder, the walk recognises only the patterns that
[ADR 0003](../docs/adr/0003-workspace-data.md) confirmed:

- **Syncthing:** `<name>.sync-conflict-<YYYYMMDD>-<HHMMSS>-<modifiedBy>.md`, exactly so: eight digits, six digits and letters or digits.
- **Dropbox:** the words `conflicted copy`, in any case. The note is the name without the parentheses that hold them, as in `backups (Alex's conflicted copy 2026-12-02).md`; without such parentheses the copy belongs to no known note.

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

- **The race that remains.** With an exchange, a change that lands between the exchange and the moment the replaced file is read, and the exchange back, is still kept: the core never deletes a file that is not the version it expects, and gives its temporary name in `Conflict::kept` if it cannot put it back. If the exchange back itself fails, for example because the folder became read-only, the new text stays at the path: the conflict then has `written` set, `current` is the new text's version, and the other version is in `kept`. Without an exchange, a change made in the short time between the last check and the rename is overwritten. Tests make such changes at each step (`src/write/tests.rs`).
- **Another computer.** On a shared or network folder, a change made on another computer may not be visible here yet, and a sync tool can later restore or duplicate an older version. This cannot prevent every race between computers ([ADR 0003](../docs/adr/0003-workspace-data.md)). A sync tool's conflict copy with a known name is reported at its note ([Conflict copies](#conflict-copies)); one with another name is read as an ordinary note.
- **Programs that write in place.** A program that keeps the note open and writes into it after the exchange writes into the old file, which the core then deletes or keeps.
- **What a rename does not keep:** the file's owner (the note becomes the writer's), extended attributes, access control lists and Finder tags, and hard links (which the core refuses anyway).
- **A crash** between the temporary file and the rename can leave a `.leyline-*.tmp` file. The note itself is either the old or the new version. The check reports the left file as `unknown-file`; it is never removed without a person.
- **Git:** a write in a git working tree is an ordinary change in the working tree. `is_git_working_tree` looks for `.git` in the workspace folder and in each folder above it, and stops where another file system is mounted, as git does by default; it does not read git's settings, so a folder that git ignores still counts. `git_repository` says whether the `.git` is at the workspace's top level (`AtTop`) or above it (`Above`). In the second case the repository may ignore the workspace's folder, as a repository of settings in a home folder often ignores a synced folder, so a shell does not promise that only a commit and push reach others. A git operation that starts between the check of the git directory and the rename is not detected.

## Bindings

A `Binding` is one exact use of a secret, key, certificate or ticket
([ADR 0004](../docs/adr/0004-secrets.md#binding)). The first use asks the
person, and **any change to any field asks again** before the secret is read
or the key used. Pulled data never renews one: a binding is built from what
Leyline is about to do and compared with the ones the person confirmed. This
slice only describes and compares bindings; when to build one and where
confirmed ones are kept come with the choice of logins and local state.

| Field | What it is |
|---|---|
| `workspace` | the workspace id, how it is kept (`folder`, `git`, `archive`) and where this computer opened it |
| `resource`, `access`, `protocol` | the resource, its access entry and protocol |
| `address`, `port` | where the connection goes after the route check; the port the program will really use, never a default the core fills in |
| `route`, `peer` | the route id and the confirmed `WireGuard` or `NetBird` peer, if any |
| `identity` | the SSH host key or TLS SPKI hash that the person confirmed, or `not-verifiable` (plain HTTP, `WinBox`) |
| `account`, `method` | the user name and the one login method |
| `credential` | a vault item (`VaultItem`: a KeePassXC entry or Vaultwarden item with its field, never a `local` slot), a key fingerprint, a certificate identity (CA fingerprint, key id, principals, critical options, extensions) or a ticket (principal, cache, service) |
| `slot` | the local slot the credential was mapped from. What it points to is the credential, so a new mapping asks again |
| `purpose`, `emergency` | logging in or `sudo`, and the emergency mark |

- `Binding::changed_fields(&other)` lists the `BindingField`s that differ, so the question can say what changed.
- A `VaultItem` always writes out its field, with the provider's default, so `field: Password` and no field are the same item. A `local` slot is refused, also when local state is read.
- `Binding::digest()` is a SHA-256 over a canonical encoding: the bytes `leyline.binding/1` and a zero byte, then for each field in the order above its tag (0 to 16), the length of its bytes as 8 bytes big-endian, and the bytes. Text and lists are length-prefixed, an optional value starts with 0 or 1, and each kind of peer, identity and credential starts with its own tag, so text moved from one field to another never gives the same digest. The digest is not secret; the choice of logins will derive the target of a permit from it ([`leyline-sealed`](crates/leyline-sealed/README.md)).
- A new field of `Binding` does not compile until it is encoded and listed in `BindingField`.

## Local state

Each person's own choices on this computer: what their slots map to, their
defaults, remembered choices, confirmed bindings, entries stopped after a
rejected login, emergency marks they have seen, and where their vault aliases
point ([ADR 0004](../docs/adr/0004-secrets.md#decided-on-2026-12-02-not-built-yet),
[ADR 0013](../docs/adr/0013-repository-boundaries.md)). It is never read from
a workspace, and nothing in a workspace can name or change it. **It holds no
secret values.**

- **Where:** the platform's keychain, decided on 2026-12-02: the Keychain on macOS, Secret Service or `KWallet` on Linux. The core does no keychain I/O. A shell supplies a `LocalStateStore` that loads and saves one item's bytes; `MemoryStore` stands in for it in tests. The adapters for each keychain come with the shells.
- **One item for each location, never named by shared data** (`StoreKey::for_place`, decided on 2026-12-02 after review B1): service `Leyline local state`, an account that is the SHA-256 of the location only (so no path names an item, and a pull cannot move the state to another item), and a label for people. The workspace id and mode are inside the state. A second item (`StoreKey::for_workspace_id`) names the location where each workspace id was last saved, so a moved folder finds its state.
- **Carried over, never dropped:** if the item at the location names another workspace id or mode (a pull changed the id, `.git` was added or removed), or there is no item but the same id was saved at another location (a moved folder or a copy), `load_local_state` gives `Loaded::CarriedOver`: the state moves to the new place (`LocalState::carried_to`) with its emergency marks, stops, choices and mappings, and **without any binding**, since each names the old place. So nothing is used without a person confirming it again. `open_for_logins` saves it at once and reports `carried_from`. Only when both the location and the id changed before it is opened again does a workspace start empty; the threat model names this limit.
- **Format `leyline.local/1`:** a JSON object with `format`, `workspace` and the parts that are set: `login_slots` (user name, at most one mapping per method, preferred method, per-resource preference, `sudo` item, and `resources`: a whole other login for one resource), `secret_slots`, `key_slots`, `space_defaults`, `resource_defaults`, `choices` (by `<resource id>/<access id>`), `bindings`, `stopped`, `emergency` (marked entries, accounts with both slot and item, accounts waiting to be chosen again), `kdbx` aliases (database and key file paths), `vaultwarden` aliases (server, e-mail, CA file) and `default_vaultwarden`. [tests/fixtures/local-state/alice.json](crates/leyline-core/tests/fixtures/local-state/alice.json) shows every part.
- **Read strictly:** a state is read, written again and compared, so a field this version does not know, anywhere, refuses it (`Damaged`); the format has no place for a value, so a `password` or `token` field cannot be smuggled in. Also refused: more than 4 MiB (`TooLarge`), a newer format (`NewerFormat`), another workspace or location, or a binding of one (`OtherWorkspace`), a `local` slot where an item belongs, and two mappings of one method in a slot or in a resource's own login for it.
- **Never empty by mistake:** `load_local_state` gives `Loaded::Ready` with an empty state only when no item exists, neither at the location nor for the workspace id. A state that cannot be read, or a locked keychain, gives `Loaded::Unreadable`: callers must not act as if it were empty, because its stops, bindings and emergency marks are unknown, and it is never overwritten.
- **No lost change:** `save_local_state` takes the version the state was loaded from (the SHA-256 of its bytes, or `Absent`), reads the item again, and refuses with `Changed` if it differs. A keychain has no compare-and-swap, so a write between that read and the save is not detected; Leyline writes local state from one place.
- **Stops are kept** for every caller, so after a restart nothing tries an entry again by itself until a person does (decided on 2026-12-02).

### Vault mappings

Where each vault alias points on this computer
([ADR 0004](../docs/adr/0004-secrets.md#references)): a KDBX alias to a
database file and an optional key file, and the default Vaultwarden account
(references name no Vaultwarden alias yet) to a server, an e-mail address and
an optional CA file. A mapping is local state, so it is saved in the keychain
and **never comes from shared data**: `named_vaults(&workspace)` only lists
the aliases that a workspace's secret references name (in resources and in
the defaults of spaces and locations), and `LocalState::named_vaults` those
that the person's own logins name.

- `LocalState::set_mapping(&vault, VaultMapping)` and `remove_mapping(&vault)` change it. **A new mapping asks again:** a change, or a removal, drops every binding that names an item of that vault, so no secret is read from the new place until a person confirms the use. Emergency marks, stops and remembered choices stay. The same mapping again changes nothing. `MappingChange` says whether it changed and how many bindings went.
- **Checked, never changed:** `VaultMapping::check` refuses an empty or relative path, a control character, a path over 4,096 bytes, a server that is not `https://` (`bw` refuses plain HTTP), a server address with a user name, query, fragment, space or bad port, an account that is not one e-mail address, an alias that is not a slug, and a mapping of the other kind of vault (`MappingProblem`). **A path is stored exactly as the person chose it:** not resolved, made canonical or trimmed, and the core does not look at the file.
- The first mapping of the default Vaultwarden account is kept under the alias `default` (`default-2` and so on if that is taken), which `default_vaultwarden` names.

Tests (`tests/vault_mapping.rs`): remapping an alias drops its bindings only, and a key file counts; the same mapping changes nothing; the default Vaultwarden account, also by its alias; removing keeps stops, choices and emergency marks; an attempt chosen before a remap is never read (`Stale`); invalid mappings change nothing; a path round-trips byte for byte through the store; and a workspace that names an alias, or tries to give a path in a reference, a resource or a file that looks like local state, maps nothing.

### Personal login slots

What each person's personal login slots map to on this computer
([ADR 0004](../docs/adr/0004-secrets.md#accounts-and-logins)): shared data
says `account: personal` and a slot, and each person gives the slot a user
name, one or more methods (a vault item for a password, a key by its
fingerprint, and in the model a certificate identity or a ticket) and a
preferred one. A slot is local state, so it is saved in the keychain and
**never comes from shared data**: `named_login_slots(&workspace)` only lists
the slots that the workspace's access entries name, inherited ones
included, with the resources that name each, the methods that shared data
names for it, and whether an emergency entry names it.

- `LocalState::set_login_slot(name, SlotLogin)` and `remove_login_slot(name)` change the slot; its per-resource preferences, `sudo` item and separate logins stay when it is changed. `SlotLogin::check` refuses a name that is not the schema's slug, a user name that `ssh_user_is_valid` refuses, no method, two of one method, a preferred method the slot lacks, a fingerprint that is not `SHA256:` and 43 characters of base64, and a KDBX alias that is not a slug (`SlotProblem`). The same login again changes nothing.
- **A resource's own login** (ADR 0004: "it can differ for one resource"): `set_separate_login(name, resource, SlotLogin)` and `remove_separate_login`. It replaces the whole slot on that resource, so its user name and methods are never combined with the slot's, and the slot's `sudo` item does not apply there (`LoginSlot::for_resource`). It needs the slot set up (`NotSetUp`). The per-resource preference of a method is still kept for the slot itself.
- **A new mapping asks again** (ADR 0004: "a local slot is bound to the item or key that it points to"). A change drops what the slot no longer gives: each binding made through the slot whose user name, item or key it no longer has, or whose `sudo` item it no longer has, and each remembered choice and local default (for a resource or a space) that came from it and that it no longer gives. A change of the preferred method alone drops nothing, since every binding names its method. Removing a slot, or a separate login, drops all of those that came from it. `SlotChange` says how many of each went. A binding of a `local` key slot with the same name is kept while that key slot gives it.
- **Emergency limits stay** (ADR 0004, decided on 2026-12-02: the slot name and what it pointed to are both remembered, and either keeps the limits). Nothing is removed from the emergency record, and where the slot was an emergency account, or one waiting to be chosen again, its new user name and credentials on that resource are remembered too, so a changed slot is still recognised, also with another user name. Stops stay.
- The choice of logins uses `for_resource`: the method named in shared data, else the separate login's preferred method, or the slot's preference for this resource and then its preferred method; then its key, then its password. A method the slot lacks opens the picker (`MethodNotInSlot`) and nothing is sent.

Tests (`tests/slots.rs`): a slot never comes from shared data, and the workspace's slots are listed by name only; a slot set up through the core logs in after one click; a method that shared data names and the slot lacks opens the picker and reads nothing; the preferred method when shared data names none, and shared data's method before it; invalid slots and a separate login of a slot that is not set up change nothing; a changed key or user name drops the binding and asks again, a changed preference alone keeps it, and the same login again changes nothing; remembered choices and defaults from the slot go, others and stops stay; removing a slot; a resource's own login, never combined with the slot, and removing it; slots and separate logins round-trip through the store, which refuses a value. `tests/emergency.rs` has a changed, removed and separate slot that keeps its emergency limits, also after loading again.

## Logins

`LoginChooser` decides which login a connection uses
([ADR 0004](../docs/adr/0004-secrets.md#choosing-a-login-auto-picker-manual)).
It reads nothing and starts nothing: it sees shared data through a
`ResolvedResource`, the person's choices through `LocalState`, and vaults and
the agent through `VaultView` and `AgentView`, which give only whether an
item exists, is locked, deleted or ambiguous, its user name, and whether a
key is in the agent. `next(&local, &Request, &vaults, &agent)` returns one
`Next`:

| Step | When |
|---|---|
| `Confirm { login, binding, account }` | the exact use is not bound yet: one screen and one click confirm the binding and the first use on this target |
| `ConfirmEmergency { login, screen }` | a person picked emergency access: the screen shows the target, the account and the entry |
| `Unlock { vault }` | the vault of the login is locked |
| `Picker { reason, prefill_user }` | nothing can be used, and why (`PickerReason`) |
| `TypePassword { user, connection }` | the person types a password for this connection |
| `Refused(RefusedReason)` | nothing is sent |
| `Ready(ReadyAttempt)` | one attempt with one user name and one method |

**Callers.** A `Request` names its `Caller`: a person (`Connect`, `TryAgain`
or `Pick(Picked)`), an approved plan, a reconnect, a background read, a
connector, delegated work or a read grant. Only a person confirms, unlocks,
picks or types: every other caller gets `Refused(NeedsPerson(step))` where a
person would be asked, so it can use only a login that a person already bound
for this exact target, and never a local default. A login from the picker
exists only inside `PersonAction::Pick`. `ApprovedPlan` can be made only by
the core's own approval record, which comes with plans (phase 5); until then
no plan can be built outside the core's tests.

**Rules, in the order they apply:**

0. A `sudo` purpose is refused for every caller: the shortcut stays off, and no `sudo` password is sent before prototype 2 passes ([ADR 0006](../docs/adr/0006-gateway-and-plans.md)).
1. Web entries are refused until web logins are built (prototype 4); `mcp` entries have no login. SFTP runs over SSH and follows exactly SSH's rules (since the macOS shell's SFTP uses them, 2026-12-03): its own binding, a password only after a confirmed host key, and the person's local defaults. Telnet never gets a login (`PlainTextTypedOnly`): it is plain text, and the person types it at the device. VNC never gets one (`OpensOutsideLeyline`): it opens in the system's viewer, and Leyline sends nothing.
1a. A person's `LogInAs` (**Log in as…**) opens the picker (`PersonAsked`) for any entry with a login, also a stopped or an emergency one, and reads nothing. What the person then picks goes through the rules below.
2. An entry stopped after a rejected login opens the picker for a person's `Connect` and is refused for every other caller. `TryAgain` and `Pick` are new attempts; the stop is cleared when one works.
3. An entry marked emergency, in shared data or remembered on this computer, is refused unless a person picked the login (or an approved plan showed the account), before any vault is asked.
4. Auto takes the first that exists, and never the next one: the choice remembered for this entry, the suggestion in shared data, and for SSH (and SFTP) and a person only, their default for the resource, else for the space. A suggestion from a level that cannot be read (`Resolved::Unknown`) opens the picker.
5. A suggestion is mapped to one login and never combined: a personal slot, or the resource's own login for it, which replaces the whole slot there (the method named in shared data, else the slot's preference for this resource, its preferred method, its key, its password; a method the slot lacks opens the picker); a shared login with a key (the key; a `secret` is kept for `sudo` and not read); a shared login with only a user name opens the picker with the name filled in; a shared secret uses the item's user name if shared data has none, and opens the picker if they differ. User names are compared exactly, with case.
6. A former emergency login that waits to be chosen again opens the picker.
7. A method that is off on this platform opens the picker; `MethodsOn::default()` is a password and a key. Certificates and Kerberos stay off until their tests pass.
8. `WinBox` never gets a password, however it was chosen.
8a. An SSH (or SFTP) password, from a vault or typed, is refused (`HostKeyNotConfirmed`) unless the target's identity is a confirmed SSH host key; nothing is read (decided on 2026-12-02). A key, certificate or ticket sends no password, so its own rules apply.
9. A login that is a remembered emergency account on this resource (same user name, and the same item, key, certificate or ticket, or the same slot) is emergency access on any entry. **A vault entry chosen in the picker that is an emergency account's secret on any resource** (`EmergencyRecord::names_item`, the same KDBX entry or Vaultwarden item whatever its field) is emergency access too: the picker lists it apart, so it never becomes an ordinary login, is never remembered and is recorded as an emergency use. A key is not treated so, since one key often serves many accounts.
10. A key must be in the agent, else the picker; the login's password is never tried instead. A vault item is checked again; a typed password must be there for this connection and account. A vault item chosen in the picker, or a remembered choice of one without a slot, is used only with the item's own user name: another name opens the picker (`ItemUserDiffers`), and an item without one too (`NoUserName`), so a person who wants another name uses manual entry (decided on 2026-12-02).
11. A use that is not bound asks (`Confirm`). A typed password is not bound; a key typed by hand is bound like any key.
12. Reconnecting never goes through a jump host: added with routes.
13. Otherwise `Ready`.

Every `Request` carries an `Observed` for its workspace and location
([Emergency memory](#emergency-memory)); without one that covers the place,
the step is `Refused(NotObserved)`.

**Results.** `record` (or, with feature `vault`, `record_delivery` and
`record_without_value`) takes the server's answer, and returns an
`EmergencyUse` when emergency access worked: access entry, account, address
and method, for the local log and the reminder that rules may require
changing the password. `Rejected` and `Unknown`
stop the entry for every caller, and the stop is kept in local state.
`Accepted` clears it, and remembers a picked login for this entry only if the
person asked and it is not emergency access.

**Permits** (feature `vault`). `issue(attempt)` turns a ready
attempt into a single-use `leyline_sealed::Permit` for its target: the
binding's digest and the generation of the load it was chosen in (`Binding::target_id`), so a
`sudo` use and a login never share a target, and a reload makes older permits
useless. `read(vault, local, permit, ticket, generation)` is the only way the
core reads a vault value: it refuses and withdraws a permit of another
ticket, an older generation, or a binding no longer confirmed, then calls
`Vault::read`, which consumes the permit and returns a `Delivery` for that
target. A typed password is kept as `Sealed` for its connection and account
only, and `typed_delivery` seals it under its permit once. `disconnect`,
`lock_all` and `expire` clear typed passwords: `expire` after the automatic
lock time, the same 1 to 240 minute setting as the vaults (`set_typed_idle`),
counted from the password's last use, which is each time the chooser finds
it for an attempt. `typed_passwords()` gives a handle that clears them from
another thread while the chooser is busy, so a lock never waits for a login
being chosen. Clearing memory is best effort.

**Untrusted text.** User names on confirmation screens come as
`MetadataText`: cut to 256 characters, and flagged when they hold control,
invisible or direction-changing characters. The binding keeps the exact
name.

**Feature `vault`.** Everything that can reach a value (`Vault`, permits,
deliveries, typed passwords) compiles only with it. It is on by default; a
crate that serves Claude depends on `leyline-core` without it.

## Vault helpers

`VaultHelpers` (feature `vault`) is the core's `Vault` and `VaultView` over
the vault helpers ([leyline-vault-helper](crates/leyline-vault-helper/README.md),
decided on 2026-12-02):

- **One helper per unlocked vault.** The caller starts it with `leyline_helpers::start_vault_helper` and hands the channel to `unlock_kdbx` or `unlock_vaultwarden`, with the password as a delivery for the channel; it goes into the helper once, and the core keeps nothing of it. The helper keeps the opened database or `bw` session key.
- **Metadata only:** `state` and `search` ask the helper; values come only from `Vault::read`, sealed under the permit. A vault that this computer does not map is `NotMapped`; a locked one is `Locked`; a helper that breaks the protocol is dropped, and its vault is locked.
- **Mapped vaults** are given when the helpers are made, and again with `set_known` after a person changes a mapping; a vault no longer mapped is `NotMapped`. The caller locks a vault whose mapping changed, so no helper keeps the old database or account.
- **Locking** ends the helper, and its memory goes with it: `lock`, `lock_all` (a person, screen lock, logout, sleep), and `expire(now)` after the idle time without a vault read. The idle time is `AutoLockIdle`, a local app setting of 1 to 240 minutes (15 by default, never shared data); `from_minutes` refuses other values, and `set_idle` changes it. Screen lock, logout and sleep always lock. `expire` also locks a vault whose helper sent something nobody asked for.
- **Locking wins at once.** `VaultHelpers` is shared between threads. The map of open helpers is behind a lock held only for a moment, never across a request, and each helper's channel has its own lock. Locking takes helpers out of the map and kills them with their `Stopper`, so a search, read or unlock in progress ends at once; an unlock in progress returns `UnlockError::Cancelled` and installs nothing, and a value read after the lock is dropped. A `bw` helper that is not busy runs `bw lock` first, on its own thread, within 10 seconds; for Leyline the vault is locked at once. `lock`, `lock_all` and `expire` never wait for a helper.
- **Quick unlock** is not designed; it would supply the same password delivery from the keychain.
- `&VaultHelpers` is also a `Vault` and a `VaultView`, so a caller that shares the helpers (the FFI keeps them in an `Arc`) reads through `LoginChooser::read` without exclusive access.

## Handing a password to OpenSSH

A vault password, or one the person typed in Leyline, reaches `ssh` by
[prototype 5](../prototypes/05-logins/README.md)'s method: `SSH_ASKPASS`
with `SSH_ASKPASS_REQUIRE=force`, and an askpass helper that fetches the
value once over a private unix socket. It is never an argument or an
environment value, and the shell never sees it. ADR 0001 keeps program
starts out of the core, and the ADRs do not say where the socket and helper
live, so **the smallest design was chosen (2026-12-03, for the maintainer to
confirm):**

- **The socket and its sink** are in `leyline-helpers` (`askpass::AskpassHandoff`), next to the vault helpers' channel: it makes a folder of mode 0700 in the temporary folder it is given, a socket of mode 0600 in it, and waits on a thread (two minutes) for one connection. That connection gets the delivery through a `TargetSink` for the attempt's target (`AttemptTicket::target`), then the socket is removed; a second ask finds nothing. A value with a line break or a zero byte is refused, because the askpass protocol would cut it. Without a connection, `finish` cancels the delivery (`NotSent`). The peer is not checked: the folder's mode keeps other users out, and same-user malware is out of scope.
- **The helper program** is its own crate, [`leyline-askpass`](crates/leyline-askpass/README.md): no dependency on the workspace code or `leyline-sealed`, core dumps off, and it prints the value or nothing.
- **The shell starts `ssh`** (ADR 0001) with `SSH_ASKPASS`, `SSH_ASKPASS_REQUIRE=force` and `LEYLINE_ASKPASS_SOCKET`; the FFI's `hand_password` reads the value and returns only the socket's path ([FFI: Logins](crates/leyline-ffi/README.md#logins)).
- **A password the program never asked for** (it ended first, for example on a host key it refused) left nothing, so nothing is recorded and the entry is not stopped. A key login that did not finish is recorded as `Unknown`, as the core says, because a key may have been offered.

Tests (`tests/vault_helpers.rs`, with a thread as the helper): unlock sends the password once and keeps the helper; metadata as often as needed; one read through a permit; locking ends the helper; a wrong password; the idle lock; the idle time only from 1 to 240 minutes, changed while unlocked; an unknown vault and a locked one; a broken helper locks its vault; locking during a search that never ends, and during an unlock that never ends (the unlock is `Cancelled` and installs nothing); a helper that writes frames nobody asked for is locked by `expire`; a vault whose mapping went is `NotMapped`.

## Emergency memory

**The mark only adds limits** ([ADR 0004](../docs/adr/0004-secrets.md#emergency-access)).
`open_for_logins(store, &workspace, &place, generation)` loads the person's
local state, adds every access entry marked `emergency` and the accounts its
login uses, **saves it**, and only then returns the `Observed` that
`LoginChooser::next` needs. A shell calls it after each load and each pull,
with a generation that a reload increases; no other code makes an
`Observed`, so no login is chosen from a workspace whose marks were not
remembered. A state that cannot be read or saved gives an `OpenError`, and
nothing is chosen.

- **Accounts** are recognised on their resource by user name and the vault item, key, certificate or ticket, and for a personal login also by its slot (decided on 2026-12-02: either keeps the limits). A shared login without a user name is recognised by its item. A typed password has no reference, so the same account typed by hand is not recognised (ADR 0004 names this limit).
- **Shared data cannot remove a mark.** If the mark goes, the entry is renamed or removed, or its login moves to another entry, `EmergencyMemory::pending_removals` lists the remembered entry and every limit stays. `confirm_removed` is called after a person confirms: the mark goes, and each account on that resource that no entry still marks waits until a person chooses it again (`PickerReason::ChooseAgain`). A resource that cannot be read is not listed, so its limits stay.
- A computer that never saw the mark cannot be protected by it.

## Secrets in memory

`leyline-sealed` is a separate, small crate that depends only on `zeroize`
([its README](crates/leyline-sealed/README.md)). A password, token,
passphrase or session key exists in Rust only as its `Sealed` type, and
leaves only once, to the target it was approved for
([ADR 0004](../docs/adr/0004-secrets.md)). The choice of logins uses it
behind feature `vault` ([Logins](#logins)), and
[`leyline-vault`](crates/leyline-vault/README.md) seals values read from KDBX
databases and from `bw` with it. `scripts/check_boundaries.py` fails if a
crate that serves Claude depends on any of these crates or turns on
`leyline-core`'s `vault` feature. Every workspace crate says whether it
serves Claude (`[package.metadata.leyline] serves-claude`); a crate that does
not say fails the check, and so does a workspace where no crate serves
Claude. The `leyline` CLI serves Claude, because Claude can run it through
Bash, so it uses `leyline-core` without `vault` (decided on 2026-12-02). The
workspace's `leyline-core` dependency has no default features; the FFI asks
for `vault`. A build of the whole workspace unifies features, so a release
of the CLI or another crate that serves Claude is built with `-p` alone. It is a crate of its own, not a module of
`leyline-core`, so that vault helpers can use it without linking the
workspace code, and so that a crate that serves Claude can be refused any
path to a secret by its dependencies alone.

## The `leyline` command

```text
leyline check [--json] <path>
leyline search [--json] [--limit <n>] <path> <word>...
leyline show [--json] <path> <resource>
```

`path` is a workspace folder, or a `.leyline` file (by its extension). A
folder whose name ends in `.leyline` is still read as a folder. `check` also
takes one `.yml` or `.md` object file, which
is checked on its own without references to other files. `search` finds files
that have every word, as [above](#search): the words can be separate
arguments or one quoted argument, which is the same. It shows at most
`--limit` matches (200 by default), and `query` in its JSON output is the
words joined by one space. `show` lists the
access entries of one resource, named by its id or by a name that only one
resource of the workspace has, exactly as written. For each entry it shows the
host, port, route and login (a `web` entry: URL, route and login), and where
each value comes from, with the file and line.

Text output replaces control characters and bidirectional formatting
characters from the workspace, so a file cannot change the terminal.

### Exit codes

| Code | `check` | `search` | `show` |
|---|---|---|---|
| 0 | no errors; warnings are allowed | at least one match | every value is known and every reference resolves |
| 1 | one or more errors | no match | shown, but some values are unknown or a reference does not resolve |
| 2 | could not run: wrong arguments, or a path that cannot be opened | could not run, the query is empty or has more than 32 different words, or the `.leyline` file was refused | could not run: the `.leyline` file was refused, no resource or several resources match, the id is not a resource or is not unique, or the resource's file has errors |

### JSON output

Each JSON document has a `format` with a version. A change that removes or
changes a field gets a new version; new fields can be added to the same one.
Fields with no value are `null`.

`leyline check --json`:

```json
{
  "format": "leyline.check/1",
  "target": "workspace",
  "workspace": {"id": "11111111-1111-4111-8111-111111111101", "name": "Example workspace"},
  "source": "folder",
  "passed": false,
  "read_only": false,
  "refused": false,
  "read_only_reasons": [],
  "summary": {"files": 23, "objects": 21, "notes": 2, "errors": 1, "warnings": 0},
  "problems": [
    {
      "code": "missing-reference",
      "severity": "error",
      "file": "spaces/lab/resources/vm01.yml",
      "line": 7,
      "column": 1,
      "field": "parent",
      "pointer": "/parent",
      "message": "`parent` names 11111111-1111-4111-8111-111111111109, but no object in this workspace has that id.",
      "hint": "Check the id, or add the missing resource. References use ids, never names.",
      "related": []
    }
  ]
}
```

- `target` is `workspace` or `file`. `workspace` is `null` for a file, or if `leyline.yml` could not be read.
- `source` is `folder` or `archive` (a `.leyline` file), or `null` for a file.
- `read_only` is true if a file has a newer schema version or an unknown field. Such files are kept as they are and never rewritten, so an editor would open the workspace read-only. A `.leyline` file is also read-only if it was refused, or if it holds a file that was not read or whose content could not be decoded or parsed (any problem from the walk that skips a file, such as `unknown-file`, `too-deep` or `read-failed`, or a file with `not-utf8` or YAML errors), because saving rewrites the whole archive and would lose it.
- `read_only_reasons` lists why, each once: `refused`, `newer-schema` and `not-read`.
- `refused` is true if a `.leyline` file was refused as a whole. Then `problems` has its one `archive-*` problem, and nothing else was read.
- `file` is relative to the workspace, with `/` between parts, or `null` for the workspace as a whole. For a single file it is the path as given.
- `line` and `column` start at 1. `pointer` is a JSON Pointer (RFC 6901) to the field, and `field` is the same path for people.
- `related` lists other places involved, such as the other file with the same id, each with `file` and `line`.

`leyline search --json`:

```json
{
  "format": "leyline.search/1",
  "query": "router01",
  "matches": [
    {
      "file": "spaces/lab/resources/router01.yml",
      "line": 4,
      "space": "lab",
      "kind": "resource",
      "id": "11111111-1111-4111-8111-111111111107",
      "name": "router01",
      "field": "name",
      "text": "router01"
    }
  ],
  "truncated": false,
  "problems": {"errors": 0, "warnings": 0}
}
```

`kind` is the object kind, or `note`. `field` is `text` for a line of Markdown.
`problems` counts what `check` would report, because matches can be missing
from files with errors.

`leyline show --json`, with one access entry shortened:

```json
{
  "format": "leyline.show/1",
  "resource": {
    "id": "11111111-1111-4111-8111-111111111134",
    "name": "server02",
    "file": "spaces/site/resources/server02.yml",
    "space": {"folder": "site", "id": "11111111-1111-4111-8111-111111111110", "name": "Site", "file": "spaces/site/space.yml", "problem": null},
    "location": null
  },
  "complete": true,
  "access": [
    {
      "id": "ssh",
      "label": null,
      "protocol": "ssh",
      "emergency": false,
      "host": {
        "state": "set",
        "value": "server02.example.com",
        "level": "access",
        "from": {"level": "access", "id": "11111111-1111-4111-8111-111111111134", "file": "spaces/site/resources/server02.yml", "line": 9, "field": "access[0].host", "pointer": "/access/0/host"}
      },
      "port": {
        "state": "set",
        "value": 2201,
        "level": "space",
        "from": {"level": "space", "id": "11111111-1111-4111-8111-111111111110", "file": "spaces/site/space.yml", "line": 7, "field": "defaults.ssh.port", "pointer": "/defaults/ssh/port"}
      },
      "route": {
        "state": "set",
        "value": {"id": "11111111-1111-4111-8111-111111111121", "name": "Local network", "file": "spaces/site/routes/local.yml", "problem": null},
        "level": "space",
        "from": {"level": "space", "id": "11111111-1111-4111-8111-111111111110", "file": "spaces/site/space.yml", "line": 8, "field": "defaults.ssh.route", "pointer": "/defaults/ssh/route"}
      },
      "login": {"state": "not-set", "value": null, "level": null, "from": null},
      "url": null,
      "connector": null,
      "identity": null
    }
  ],
  "problems": {"errors": 0, "warnings": 0}
}
```

- Each of `host`, `port`, `route` and `login` has a `state`: `set`, `not-set` or `unknown`. `value` and `from` are `null` unless it is `set`. `level` is the level that sets the value, or for `unknown` the level that cannot be read.
- `from` says where the value is written: `level` is `access`, `resource` (the address), `location` or `space`, and `id` is the id of the object in `file`. `line`, `field` and `pointer` are as in `check`.
- A login has the shape of the workspace file, with every field: `{"account": "personal", "slot", "method"}` or `{"account": "shared", "user", "secret", "key"}`. A secret is `{"provider": "keepass", "database", "entry", "field"}`, `{"provider": "vaultwarden", "item", "field"}` or `{"provider": "local", "slot"}`, and a key `{"provider": "ssh-agent", "fingerprint"}` or `{"provider": "local", "slot"}`. These are references; the workspace never holds a secret.
- A route `value`, `location` and `space` have a `problem`, as in [Inherited values](#inherited-values), or `null`. `space.id` and `space.name` are `null` when `space.yml` is missing.
- `identity` is `{"ssh": [...], "tls_spki": [...]}` or `null`.
- `complete` decides the exit code. `problems` counts what `check` would report.

When a command cannot run, `--json` prints
`{"format": "leyline.error/1", "error": "..."}` and exits with 2. Errors in the
arguments are always printed as text by the argument parser.

## Problem codes

The codes are stable: a code never changes its meaning. New codes can be
added. Errors make `check` fail; warnings do not.

| Code | Severity | Meaning |
|---|---|---|
| `workspace-file-missing` | error | the folder has no `leyline.yml` |
| `space-file-missing` | error | a space folder has no `space.yml` |
| `unknown-file` | warning | a file or folder outside the layout; it is not read |
| `file-name-collision` | warning | names in one folder that differ only in case or Unicode form |
| `conflict-copy` | warning | a sync tool's conflict copy of a note, recognised by its name; it is not read as a note ([Conflict copies](#conflict-copies)) |
| `link-not-followed` | error | a symbolic link; it is never followed |
| `hard-link` | error | a file with more than one hard link; it is not read |
| `special-file` | error | a device, socket, pipe or other special file |
| `file-too-large` | error | a file over the size limit |
| `too-many-files` | error | more files and folders than the limit; reading stopped |
| `workspace-too-large` | error | the files add up to more than the limit; reading stopped |
| `too-deep` | error | note folders nested deeper than the limit |
| `path-too-long` | error | a path longer than the limit |
| `file-name-not-utf8` | error | a file name that is not UTF-8 |
| `not-utf8` | error | file content that is not UTF-8 |
| `read-failed` | error | the system could not read a file or folder |
| `yaml-syntax` | error | the YAML cannot be parsed |
| `yaml-empty` | error | the file or front matter is empty |
| `yaml-duplicate-key` | error | the same key twice in one mapping |
| `yaml-alias` | error | a YAML anchor or alias |
| `yaml-tag` | error | a YAML tag |
| `yaml-multiple-documents` | error | more than one YAML document in a file |
| `yaml-too-deep` | error | YAML nested deeper than the limit |
| `yaml-too-many-nodes` | error | more YAML values than the limit |
| `yaml-unsupported-value` | error | a value with no JSON form, such as a list as a key or `.inf` |
| `not-a-mapping` | error | the top level is not a mapping of fields |
| `front-matter-missing` | error | a procedure without front matter |
| `schema-missing` | error | no `schema` field |
| `unsupported-schema-version` | error | a schema version this version does not read; kept as it is, read-only |
| `kind-missing` | error | no `kind` field |
| `unknown-kind` | error | a `kind` that schema v0 does not have |
| `wrong-kind` | error | a kind that does not belong in its directory |
| `unknown-field` | error | a field that schema v0 does not define anywhere; kept as it is, read-only |
| `field-not-allowed` | error | a field that schema v0 knows, where it is not allowed |
| `missing-field` | error | a required field is missing |
| `invalid-value` | error | a value of the wrong type, form or range |
| `duplicate-access-id` | error | two access entries of a resource with the same id |
| `facts-intended-overlap` | error | a name in both `facts` and `intended` |
| `invalid-cidr` | error | a network range that is not valid |
| `duplicate-id` | error | two objects with the same id |
| `missing-reference` | error | a reference to an id that no object has |
| `wrong-reference-kind` | error | a reference to an object of the wrong kind |
| `reference-outside-space` | error | a reference that leaves its space where that is not allowed |
| `same-space-reference` | error | a link or jump route whose `space` is its own space |
| `unknown-access` | error | a jump route names an access entry its resource does not have |
| `jump-access-not-ssh` | error | a jump route names an access entry that is not SSH |
| `nested-any-route` | error | an `any` route lists another `any` route |
| `route-cycle` | error | routes that depend on each other in a loop |
| `parent-cycle` | error | resources that are each other's parent in a loop |
| `extends-cycle` | error | procedures that extend each other in a loop |
| `extends-not-shared` | error | a procedure extends one that is not shared |
| `kerberos-needs-host-name` | error | a Kerberos login on an entry without a host name |
| `procedure-missing-section` | warning | a procedure is missing one of its sections |
| `archive-too-large` | error | a `.leyline` file over the size limit |
| `archive-too-many-entries` | error | a `.leyline` file with more entries than the limit |
| `archive-path-too-long` | error | an entry name longer than the limit |
| `archive-file-too-large` | error | an entry that unpacks to more than the file size limit |
| `archive-unpacked-too-large` | error | entries that unpack to more than the total size limit |
| `archive-ratio-too-high` | error | an entry over 1 MiB compressed more than the ratio limit allows, as in a ZIP bomb |
| `archive-unsafe-path` | error | an absolute name, a drive letter, `.`, `..` or empty parts, a backslash, a control character, or a second name |
| `archive-name-not-utf8` | error | an entry name that is not UTF-8, or not marked as UTF-8 |
| `archive-duplicate-name` | error | a name twice, names that differ only in case or Unicode form, or a file and a folder with one name |
| `archive-link` | error | a symbolic link or reparse point |
| `archive-special-file` | error | a device, pipe, socket or other special file |
| `archive-encrypted` | error | an encrypted entry |
| `archive-unsupported` | error | a compression method other than stored and deflate, an archive split across files, unknown flags, an archive comment, or a Unix extra field |
| `archive-damaged` | error | truncated or damaged data, data outside the entries, overlapping entries, or headers, sizes or checksums that disagree |

Each `archive-*` code refuses the whole `.leyline` file, so nothing in it is
read (`Code::refuses_archive`).

## Tests

`cargo test` in `core/` runs:

- unit tests in each module;
- `tests/examples.rs`: every valid schema example passes, and every invalid one fails with the one code listed for it;
- `tests/workspace.rs`: the fixture workspaces, search, and a source in memory;
- `tests/queries.rs`: documents by path and by space, front pages and titles, procedures and events of a resource, problems by file, and search with several words, on the `queries` fixture with duplicate and missing ids, files with errors, unknown files and an event in the wrong space;
- `tests/inheritance.rs`: every inheritance rule on the `inheritance` fixture, every reference that does not resolve on `inheritance-broken`, and the
  checks of inherited values behind a location that does not resolve on `inheritance-check`;
- `tests/hostile.rs`: bad YAML, YAML bombs, huge and binary files, links in and out of the workspace, hard links, sockets, limits and layout problems, all built in a temporary folder when the test runs;
- `tests/references.rs`: the defaults of `field`, which are the schema's own; every form of login serializes back to the form it was read in, and passes the schema; references as keys of a set; the hint for a KeePassXC UUID without hyphens;
- `tests/binding.rs`: rows K1 to K4 of prototype 5: each of its 13 bound fields changed alone asks again, and so do the method, slot, purpose and emergency mark; a remapped slot; `sudo` bound apart; no `local` slot as an item, also from JSON; a default field is the same item; every part of a certificate identity and a ticket; identity kinds and peers; text moved between fields, lists and empty values; a round trip through JSON. `src/binding/tests.rs` has row K6, the control: leaving one field out of the digest hides a change to that field only, and a fixed digest, computed apart from Rust, keeps the encoding from drifting;
- `tests/slots.rs`: personal login slots ([Personal login slots](#personal-login-slots));
- `tests/local_state.rs`: local state: every part round-trips and matches the committed fixture; an empty state; a newer format is neither read nor overwritten; damaged, truncated, nested, oversized and hand-edited states are refused; a field that could hold a value is refused at every depth; one state per workspace and location; a save never overwrites a change; stops survive a restart; a locked keychain is unreadable, never empty;
- `tests/logins.rs`: rows M1 to M29, W1 and K1 in context of prototype 5 on the `logins` fixture (prototype 5's workspace in schema v0, with alice and bob in `tests/support/`), and the caller rules: `sudo` refused for every caller, web entries refused, SFTP refused until it is wired, Telnet and VNC never get a login, `WinBox` never gets a password, callers other than a person never confirm and never use a local default, stops for every caller across a restart, permits that are stale, of another ticket or of another chooser, a `sudo` sink that never sees a login value, nothing read before `Ready`, typed passwords per connection and account, cleared on disconnect, lock and the automatic lock time since their last use, also from another thread, untrusted user names cut and flagged; `tests/emergency_rules.rs`: rows E1, E2, E4 and E5, a mark remembered locally, a marked entry refused before its vault is asked, `LogInAs` opening the picker for an emergency, an ordinary and a stopped entry (and refused for web), and an emergency account's item picked for another resource, which takes the emergency path, is never remembered and is recorded, whatever its field; `src/logins/tests.rs`: E3 and E6, with an approved plan; `tests/emergency.rs`: rows E7 to E12 on copies of the fixture, limits after a pull without calling `observe`, marks saved before any choice, a removed resource, a personal login kept by slot and by key, the record of an emergency use, and a state of another workspace or one that cannot be read;
- `tests/write.rs`: every rule of writing and deleting notes: versions and conflicts, new folders, links, hard links and sockets on the path, paths outside the notes, read-only workspaces and `.leyline` files, read-only and locked notes, new folders with similar names, the size checked before secrets, secrets, sizes and text that is not UTF-8, CR LF and byte order marks, permissions, Unicode names, a git working tree, suggested names, two writers with one version, and a write that fails because the process may not write more (`ulimit -f`, as when the disk is full);
- `src/write/tests.rs`: races, with hooks between the steps of a write: a change, a link or a removal just before the note is put in place, with and without an exchange, a third change during the exchange back, an exchange back that fails (the text was written), and changes while a note is deleted;
- `tests/trash.rs`: the checks before and after a move to the Trash, with a rename standing in for the shell's move and a Trash that cannot be read: a renamed workspace folder, a change in place before or after the move (put back), a note replaced by a rename and a new file at the note's path (left in the Trash), a note that was not moved, protected notes, links, objects and a merge in progress;
- `tests/git_state.rs`: each operation in progress refuses save, create and delete, also with the repository above the workspace and in a linked worktree with a relative or absolute `gitdir`; writing works again after it; a broken `.git` file and a link named `.git`; conflict markers in the text and on disk, and as plain text outside git;
- `tests/drafts.rs`: keeping, loading, listing and removing drafts; permissions; a drafts folder inside the workspace, also through a link; workspaces and notes kept apart; damaged, linked, hard-linked and misnamed draft files; a linked folder of drafts; sizes, paths and Unicode;
- `tests/conflict_copies.rs`: copies are not notes and not searched, are reported at their note (front pages and missing notes too), nothing is merged or deleted, procedures are not copies, and a copy makes a `.leyline` file read-only;
- `tests/archive.rs`: `.leyline` files built byte by byte when the test runs (`tests/zipkit/`): every fixture as an archive in several valid forms gives the same result as its folder, and hostile archives are refused: ZIP bombs (ratio, sizes that lie, many entries, overlapping entries, a nested archive), unsafe and colliding names, links, special files, encryption, every truncation, damaged data, headers that disagree, data outside the entries, an ambiguous end record, a comment that hides a second directory, a stored entry that hides a second entry from streaming readers, link modes from any host, a 30 000-folder-deep name, and 3 000 random changes to a valid archive;
- `leyline-sealed`: see [its README](crates/leyline-sealed/README.md#tests);
- `leyline-vault`: see [its README](crates/leyline-vault/README.md#tests);
- `leyline-vault-protocol`, `leyline-helpers`, `leyline-vault-helper`, `leyline-askpass`: see their READMEs;
- `leyline-cli/tests/cli.rs`: exit codes, text and JSON output of each command, search with several words, and terminal control characters;
- `leyline-cli/tests/archive.rs`: `check`, `search` and `show` on `.leyline` files give the same results as on the folders, and a refused file.

Fixtures are synthetic: made-up UUIDs, `example.com` and the documentation
address ranges ([ADR 0013](../docs/adr/0013-repository-boundaries.md)).
