# Core: library

Part of [Leyline core](../README.md).

## Library

The API does not depend on UniFFI, GTK or Qt
([ADR 0010](../../docs/adr/0010-qt-shell-for-kde.md)). The main types:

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
| `Binding`, `BindingField`, `BindingDigest` | the exact use of a secret, key, certificate or ticket that a person confirmed, which fields differ between two uses, and a digest of one ([Bindings](bindings.md#bindings)) |
| `LocalState`, `LocalStateStore`, `load_local_state`, `save_local_state`, `MemoryStore` | each person's own choices on this computer, kept in the platform's keychain through a store the shell supplies ([Local state](local-state.md#local-state)) |
| `LoginChooser`, `Request`, `Caller`, `Next`, `UsableLogin` | the choice of a login: the next step for one connection, a confirmation, the picker, unlocking, typing a password, a refusal or one ready attempt ([Logins](logins.md#logins)) |
| `open_for_logins`, `EmergencyMemory`, `Observed`, `EmergencyUse` | local state opened for choosing logins, with the workspace's emergency marks remembered and saved first; removals a person confirms; the record of an emergency use ([Emergency memory](logins.md#emergency-memory)) |
| `VaultHelpers`, `BwPaths`, `AutoLockIdle` | the vaults behind their helpers, unlocking, and the automatic lock ([Vault helpers](logins.md#vault-helpers)) |
| `VaultView`, `AgentView`, `Vault`, `RefState`, `VaultError`, `MetadataText` | what the choice sees of vaults and the agent (metadata only), and, with feature `vault`, reading one value for one permit |
| `Limits` | limits for untrusted input, with defaults |
| `Source`, `SourceKind`, `FolderSource`, `ArchiveSource` | where files come from: a folder or a `.leyline` file |
| `FolderId`, `Source::folder_id()`, `FolderSource::try_clone()` | the folder that a workspace was read from, so that a write goes only there |
| `Document::version`, `Version` | the SHA-256 of the bytes read, as `sha256:<hex>` ([Writing notes](writing-notes.md#writing-notes)) |
| `Workspace::can_write()`, `writable(&folder)` | whether notes can be written, or the `NotWritable` reason |
| `Workspace::save_note(&folder, &NoteChange, &Limits)` | writes a note and returns `Saved`: its new `version` and the workspace read again |
| `Workspace::save_object(&folder, &ObjectChange, &Limits)`, `SpaceForm`, `ResourceForm`, `AccessForm` | writes a space or resource from a form and returns `SavedObject`: its `id`, the access entries' ids, the new `version` and the workspace read again ([Writing spaces and resources](writing-objects.md#writing-spaces-and-resources)) |
| `Workspace::suggest_space_path(name, &Limits)`, `suggest_resource_path(space, name, &Limits)` | a free path for a new space or resource |
| `Workspace::save_procedure(&folder, &ProcedureChange, &Limits)`, `ProcedureForm`, `new_procedure_text(title)` | writes a procedure's front matter from a form, its text after the front matter, or both, and returns `SavedProcedure` ([Writing procedures](writing-objects.md#writing-procedures)) |
| `Workspace::move_procedure(&folder, from, to, version, &Limits)`, `suggest_procedure_path(space, title, &Limits)` | renames or moves a procedure with its id; a free path for a new one in a space, or among the shared ones |
| `Workspace::delete_note(&folder, path, version, &Limits)` | deletes a note which is still that version, and returns the workspace read again |
| `Workspace::suggest_note_path(folder, title, &Limits)` | a free path for a new note in a notes folder, named after its title |
| `Workspace::is_git_working_tree()` | whether the folder had `.git` at its top level when it was read |
| `Workspace::git_operation(&folder)`, `GitOperation` | the merge, rebase, cherry-pick or revert in progress now, if any ([Git operations](writing-notes.md#git-operations-and-conflict-markers)) |
| `conflict_markers(text)` | the line where a complete set of git conflict markers starts, if any |
| `Workspace::check_for_trash(&folder, path, version, &Limits)`, `after_trash(&folder, &check, trashed, &Limits)`, `TrashCheck` | the checks before and after the shell moves a note to the Trash ([Moving a note to the Trash](writing-notes.md#moving-a-note-to-the-trash)) |
| `Workspace::conflict_copies(path)` | the sync tools' conflict copies of a note ([Conflict copies](writing-notes.md#conflict-copies)) |
| `Drafts`, `WorkspaceDrafts`, `Draft`, `DraftError`, `MAX_DRAFT_TEXT` | unsaved text of notes, kept outside the workspace ([Drafts](writing-notes.md#drafts)) |
| `NoteChange`, `Base`, `SecretCheck` | what to write, what it was based on (`New` or `Read(version)`), and whether to look for secrets |
| `WriteError`, `Conflict`, `ConflictKind`, `NotANote`, `NotWritable`, `Unsafe` | why a write was refused, including `GitOperation`, `ConflictMarkers` and `LeftInTrash`; the file on disk is then as it was |
| `suspected_secrets(text)`, `SuspectedSecret`, `SecretKind` | the best-effort look for secrets before a save ([ADR 0018](../../docs/adr/0018-notes.md)) |

An `ObjectFile` keeps `raw`, every field as written, including fields and
schema versions that this version does not know, so nothing is lost. Its
typed `object` is `Some` only when the file passed every check of a single
file.

### Inherited values

`resolve_resource` follows the inheritance rules of the
[data model](../../docs/data-model.md#rules). Each value of an access entry is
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

### Colour and description

`Space`, `Location` and `Resource` have `colour: Option<Colour>`, and a
`Resource` has `description: Option<String>` ([data
model](../../docs/data-model.md#rules), ADR 0033). `Colour` has seven
values. `Colour::parse` refuses a hex value and any other name, and a file
that holds one has an `invalid-value` problem.

`Workspace::effective_colour(&id)` gives the colour a resource shows, with
the level that set it (`EffectiveColour`): its own, else its location's, else
its space's. It gives `None` when none has one, and also when the resource's
location is named but cannot be read, or the space file has errors, because
that file might set the colour: it never skips a level, as `resolve_resource`
does not. `ResolvedResource::colour` holds the same value. A location does not
take its space's colour.

### Reachability

`reachability` (ADR 0033, section 5) checks whether something answers a TCP
connection to an access entry's address and port. It closes the connection
when the handshake ends, sends no data and never logs in. **"Reachable" means
that something answered, not that it is the right device.**

- `reachability_plan(&ResolvedAccess)` says what to do for an entry: connect to a `ReachabilityTarget`, or skip it with a `ReachabilityReason`. A `direct` route or none is checked, at `host` and `port` (the protocol's default when none is set: 22 for `ssh` and `sftp`, 23, 3389, 5900, and 8291 for WinBox, which the [MikroTik manual](https://manual.mikrotik.com/docs/management-tools/winbox.md) gives. A web entry uses its URL's host and port, else 443 or 80). A `jump`, `external` or `any` route, and a route that cannot be read, give unknown with the reason ("Not checked: behind a jump host"). An `mcp` entry is never checked. A loopback or unspecified address is never checked, as a web entry never opens one: not by its spelling, and not through a name that resolves to it.
- `check_reachability_targets` and `probe_reachability` do the connecting: **at most 8 at a time, 3 seconds each (name lookup included), no retry**. The core has no async runtime, so they run on plain threads, and add no dependency. A name is looked up on a helper thread, so a slow resolver cannot hold a check past its limit. That thread ends when the resolver does.
- `ReachabilityBoard` keeps the results **in memory only**: never in the workspace, an event, a history or local state. `check_resources(&workspace, &ids, ReachabilitySettings)` plans, checks and stores every entry of the resources. The shell triggers it: when a workspace opens, when a resource is selected, and every 2 minutes for the resources it shows. `reachability_summary` gives a resource's mark: reachable if any entry answered, unreachable if some were checked and none answered, else unknown.
- **The off switch** is local state for each workspace on this computer ([local state](local-state.md#reachability-switch)). Off, `ReachabilitySettings { on: false, .. }` connects to nothing, gives "Checks off" for every entry and clears the board.
- A `ReachabilityReason` has an English `text()`, such as "Port 22 refused", "No answer in 3 s" or "Checks off", and a variant for a shell that translates.

**Local Network permission on macOS** (a hypothesis, not tested: the dialog was not brought up on purpose). macOS asks for this permission when an app connects to an address on the local network, so the first check could bring the dialog up before the person's first Connect. `LocalNetwork::AfterFirstConnect` prevents it: a target whose address is private (10/8, 172.16/12, 192.168/16), link-local, multicast, in 100.64/10, or IPv6 unique local or link-local (`is_local_network`), or whose name ends in `.local`, is not connected to, and is unknown with "Not checked until the first Connect". A name is looked up first and the address it gives counts. The lookup goes through the system resolver, which is not the app's own connection (also a hypothesis). The shell switches to `LocalNetwork::Allowed` after the person's first Connect to a local address, which is when the dialog may appear and the person answers it. The core cannot ask macOS whether the permission is granted: there is no public call for it. If it is denied, a connection to a local address fails, as "No route to the host" (also a hypothesis), which cannot be told from a real missing route.

### Terminal settings

`TerminalSettings` holds the terminal's two palettes (16 ANSI colours, background, foreground, cursor and selection each), the font's name and its size (ADR 0033, section 7). They are **local settings of this computer, never workspace data**. The core does no I/O: `encode` and `decode` give and read JSON (`leyline.terminal/1`, read strictly: an unknown field, a colour that is not `#rrggbb` or a size outside 8 to 48 refuses it), and the shell keeps the bytes in its preferences. The defaults are SF Mono at 13 pt and palettes whose contrast the tests check: foreground on background 16.83 (light) and 14.92 (dark), each ANSI colour on the background at least 5.06 and 4.84, foreground on selection 13.30 and 9.58 (`terminal.rs` lists them). Each default palette has a fixed Increase Contrast variant with the same hues and lightness changed only: text on the background 21.00, each ANSI colour on the background at least 7.53, text on selection 13.70 (light) and 12.87 (dark). The variants are not stored and `leyline.terminal/1` has no field for them. A shell shows them in place of the stored palettes while the system asks for more contrast. Colours 16 to 255 have no variant.

### Queries

What a shell shows of a workspace comes from these rules, so every shell
shows the same thing. Indexes by path, by space folder and of events are
built once, when the workspace is read.

- **Documents** are found by their exact path, with `/` between parts. `document_with_id` answers only when exactly one file has the id, because a broken workspace can have the same id twice. The lists of a space are in the workspace's order (path order within each folder), and include files with errors.
- **Spaces** are the folders under `spaces/` that hold at least one file that was read. A space without a readable `space.yml` is still listed, with `space_file` `None`.
- **Front page:** a space's `notes/README.md`, exactly so spelled ([data model](../../docs/data-model.md#rules)). `notes(folder)` includes it, and `Document::is_front_page` tells it apart.
- **Titles:** a note's title is the text of its first level-1 ATX heading (`#` and a space) that is not in a fenced code block or indented code, as CommonMark reads it. A closing sequence of `#` is removed only after a space or tab, so `# C#` is `C#`. A line ends at LF, CR LF or a bare CR. A tab moves to the next multiple of four columns. And a fence closes only with the same character, at least as many, and nothing after it. An object's title is its `name`, or a procedure's `title`, as written, also in a file with errors. Otherwise, when that is empty or only white space, and for a file that cannot be read, it is the file name without its extension.
- **Procedures of a resource:** the procedures of its space, then the shared ones, that name it in `applies_to.resources` or name its `platform` in `applies_to.platforms`, exactly as written ([data model](../../docs/data-model.md#rules), decided on 2026-12-02). A procedure or resource whose file does not pass the checks of a single file (it has no typed object) takes no part. Errors that only the whole-workspace check finds, such as a duplicate id or a reference to another space, do not remove it, and a procedure that names an id that several resources have applies to each of them. `applies_to.versions` and `applies_to.tags` do not narrow the list. Each group is in the workspace's order.
- **Events:** only events whose file passes the checks of a single file, newest first. Errors that only the whole-workspace check finds do not remove an event. `noticed` is a date (`YYYY-MM-DD`), so text order is date order, and events of one day are in path order. `resource_events(id)` is every event whose `resource` is the id, in any space, also when the id is not unique or the event is in the wrong space, which `check` reports.
- **Problems by file:** `Report::counts_by_file` counts each problem once, by its file. A space's total holds its folder and every file in it. Everything else, including problems with no file, is outside the spaces. Count once and keep the result: each call goes through every problem.

These answers borrow from the workspace, so a binding copies what it shows,
as the [FFI adapter](../crates/leyline-ffi/README.md) does.

### Search

`Workspace::search` looks in names, titles, ids, addresses, network ranges,
tags, access entry ids, labels, protocols, hosts and URLs, notes, and procedure text,
as written, so it also finds objects in files with errors.

- The query is split into **words** at white space. Each word counts once, whatever its case, so `router router` is `router`. A query with no words finds nothing.
- **At most 32 different words** (`MAX_WORDS`). A query with more finds nothing and sets `SearchResults::too_many_words`, so a caller can say why. `leyline search` then cannot run. Repeated words count once.
- **Every word must be found in the same file,** in any of those fields or lines, and in any order. Words in different files never combine. Matching ignores case, Unicode form (NFC) and characters that are not shown (Unicode `Default_Ignorable_Code_Point`, such as a zero-width space, a soft hyphen or a byte order mark), in the query and in the text. A word matches any part of a value, so `rout` finds `router01`.
- **Each field or line of a matching file that holds at least one word is a match.** Matches are in path order, and within a file in field order, then line order, and stop at the limit, with `truncated` set.
- **No phrases yet:** words are never kept together, also in quotes, which are part of a word. `last handshake` also finds a file with the two words on different lines, and `"last handshake"` looks for `"last` and `handshake"`.
- Lines of Markdown end at LF or CR LF. A bare CR does not end a line in search, so such a file is searched as one long line. The time grows with the number of words (at most 32) times the size of the text.

### Reading through a source

The core decides, and a `Source` does the input and output. A source lists a
folder and reads a file, and nothing else. `FolderSource` reads a local or
mounted folder. A platform can supply its own source instead, for example a
sandboxed app that gets a folder through a picker. `ArchiveSource` reads a
`.leyline` file ([below](#leyline-files)). The core never starts programs such as `ssh`, `bw`,
`keepassxc-cli` or Claude Code. Those belong in adapters behind their own
small interfaces. The one exception is the person's chosen `git`, with its
`ssh`, for commit, pull and push, behind the feature `git`
([Git](git.md#committing-pulling-and-pushing)).

### Untrusted input

A workspace can come from anyone with write access to it, so reading it:

- reads only the files that the layout gives, and reports every other file or folder as `unknown-file` without reading it. `.git` at the top level, `.DS_Store` files, and a `._name` file next to a file `name` (which macOS writes on FAT, exFAT and some network shares) are skipped silently. A `.leyline` file reads them as unknown files.
- never follows a symbolic link. `FolderSource` opens every part of a path with `O_NOFOLLOW` relative to the folder above it, so a link that replaces a file or folder while the workspace is read is not followed either.
- reads only regular files with one link. Hard links, devices, sockets and pipes are reported and not read.
- stops at the limits below, which a caller can lower.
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
folder ([ADR 0015](../../docs/adr/0015-single-file-workspace.md)). The core reads
it once into memory and never extracts it to disk. **It checks the whole
archive before any of its content is used.** If any check fails, the archive
is refused as a whole: the workspace is empty, its report has one problem
with an `archive-*` code, and `Report::refused()` and `Report::read_only()`
are true. The checks:

- **one end record, at the end, and no archive comment.** Leyline writes none, and a comment could hide a second central directory that readers which take the last end record would use. No data before the first entry, between entries, between the last entry and the central directory, or after the end.
- **parts that agree.** The central directory has exactly the entries that the end record counts, and each entry's local header has the same name, flags, method, checksum and sizes. With a data descriptor, a value in the local header may be zero, and the descriptor must match, but a stored entry must give its real compressed size, because stored data has no end of its own and a streaming reader would scan it for a descriptor. Entries do not overlap, and none reaches into the central directory.
- **stored and deflate only.** No encryption (traditional, strong or AES), no archive split across files, and no unknown general purpose flags.
- **only files and folders.** Symbolic links, reparse points, devices, pipes and sockets are refused, even though nothing is ever extracted. A Unix file type in the upper half of the external attributes is checked whatever host wrote the entry, as other readers use it, and it must agree with the name: a folder ends with `/`, a file does not. Unix extra fields that carry a mode or a link target (`0x756e`, `0x000d`) are refused.
- **safe names.** UTF-8, marked as UTF-8 unless it is plain ASCII. No absolute paths, drive letters, `.` or `..` parts, empty parts, backslashes or control characters, and no Info-ZIP Unicode path field, which could give a second name.
- **unique names.** No name twice, no names that differ only in case or Unicode form (NFC and NFD), also in a folder part, and no name that is both a file and a folder. A folder workspace uses the same rule for `file-name-collision`.
- **limits.** The file size, the entry count (the same limit as files and folders) and the path length. The unpacked size of each entry (the file size limit) and of all of them. And the compression ratio of each entry that unpacks to more than 1 MiB. Smaller entries are bounded by the size limits, and a short note with a long repeated line can compress more than 100 times, so the ratio never applies with the default file size limit. The recorded sizes are checked before anything is inflated, and never trusted: each entry is inflated into a buffer one byte larger than its recorded size, and its real size and CRC-32 must match. Deflate data must end exactly at the end of the entry. A deflate entry with no bytes at all, not even an empty deflate stream, is refused, as Info-ZIP does.

ZIP64 is read, because a large workspace can have more than 65 535 files.
Names are kept in a tree by part, so checking them costs time in proportion
to their length, however deep a path is. The path length limit bounds the
depth, and the tree is dropped without recursion.

An archive that passes is read through the same walk and checks as a folder.
One thing differs: saving rewrites the whole archive, so **a file that is
not read makes the workspace read-only**. That is a file outside the layout,
including `.git`, `.DS_Store` and `__MACOSX`, which a folder skips or only
warns about ([data model](../../docs/data-model.md#files-outside-the-layout)),
any other file that the walk skips, such as one left unread by `too-deep`,
`too-many-files` or `workspace-too-large`, and a file whose content cannot be
decoded or parsed. A nested
archive is just an unknown file, and is never unpacked.

`SingleFile` opens a `.leyline` file for editing and saves it
([Saving `.leyline` files](single-file.md)). A file encrypted with age
([ADR 0024](../../docs/adr/0024-encrypted-leyline-files.md), proposed) is
refused as a newer format (`archive-age-encrypted`). `ArchiveSource::file_paths` lists
every file in an archive, and `ArchiveSource::bytes` gives its bytes.

### Checks

Each file is checked against schema v0 itself: the schema file is embedded
as it is and evaluated by a small JSON Schema evaluator. Loading the schema
fails if it uses a keyword that the evaluator does not support. Then the
rules that JSON Schema cannot express for one object: unique access ids,
names in both `facts` and `intended`, and valid network ranges (no bits set
after the prefix).

The workspace checks are: unique ids across the workspace. References that
exist and name the right kind of object. References that stay inside their
space, except `links` and jump routes that name another `space` (which must
be a different space of the workspace) and `extends` (which must name a shared
procedure). Jump routes that name an existing `ssh` access entry. `any` routes
that do not contain another `any` route. No cycles in `parent`, `extends` or
routes (a jump route whose jump host is reached through the same route, or
`any` routes that lead back). A host name, not an IP address, for SSH entries
whose login, set or inherited, uses Kerberos. Each directory holding the
right kind of file. And procedures that have their sections. A shared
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
