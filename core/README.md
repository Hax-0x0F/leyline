# Leyline core

The Rust core of Leyline ([ADR 0001](../docs/adr/0001-rust-core-native-ui.md)).
This first slice reads a workspace folder, checks it against
[schema v0](../schema/v0/leyline.schema.json) and the rules in the
[data model](../docs/data-model.md), and searches it. **It never writes.**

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
| `Workspace::read(&dyn Source, &Limits)` | reads a workspace from any source |
| `Workspace::check()` | returns a `Report`: every problem, sorted by file and line |
| `Workspace::search(query, limit)` | returns `SearchResults` |
| `Workspace::documents()` | every file read, as a `Document` with its space, kind and content |
| `Workspace::identity()` | the workspace id and name from `leyline.yml` |
| `check_file(name, bytes, &Limits)` | checks one object file on its own, without references |
| `Report` | `problems`, file counts, `errors()`, `warnings()`, `passed()`, `read_only()` |
| `Diagnostic` | `code`, `file`, `line`, `column`, `pointer`, `message`, `hint`, `related` |
| `Code` | the stable problem codes below, with `as_str()` and `severity()` |
| `model::*` | typed objects that follow schema v0: `Resource`, `Access`, `Login`, `Route` and the rest |
| `Limits` | limits for untrusted input, with defaults |
| `Source`, `FolderSource` | where files come from |

An `ObjectFile` keeps `raw`, every field as written, including fields and
schema versions that this version does not know, so nothing is lost. Its
typed `object` is `Some` only when the file passed every check of a single
file.

### Reading through a source

The core decides; a `Source` does the input and output. A source lists a
folder and reads a file, and nothing else. `FolderSource` reads a local or
mounted folder. A platform can supply its own source instead, for example a
sandboxed app that gets a folder through a picker, or a reader for `.leyline`
archives later. The core never starts programs such as `ssh`, `bw`,
`keepassxc-cli` or Claude Code; those belong in adapters behind their own
small interfaces.

### Untrusted input

A workspace can come from anyone with write access to it, so reading it:

- reads only the files that the layout gives, and reports every other file or folder as `unknown-file` without reading it. `.git` at the top level and `.DS_Store` files are skipped silently;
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

Procedure sections are level-2 headings that start with "When to use",
"Steps", "Expected result", "Verification" and "Rollback". A procedure that
`extends` another one adds only differences, so it is not checked for them.

## The `leyline` command

```text
leyline check [--json] <path>
leyline search [--json] [--limit <n>] <path> <query>
```

`check` takes a workspace folder, or one `.yml` or `.md` object file, which
is checked on its own without references to other files. `search` finds text
in names, titles, ids, addresses, network ranges, tags, access entry ids,
labels, hosts and URLs, notes, and procedure text. It ignores case and Unicode
form, and shows at most `--limit` matches (200 by default).

Text output replaces control characters and bidirectional formatting
characters from the workspace, so a file cannot change the terminal.

### Exit codes

| Code | `check` | `search` |
|---|---|---|
| 0 | no errors; warnings are allowed | at least one match |
| 1 | one or more errors | no match |
| 2 | could not run: wrong arguments, or a path that cannot be opened | could not run, or the query is empty |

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
  "passed": false,
  "read_only": false,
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
- `read_only` is true if a file has a newer schema version or an unknown field. Such files are kept as they are and never rewritten, so an editor would open the workspace read-only.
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

## Tests

`cargo test` in `core/` runs:

- unit tests in each module;
- `tests/examples.rs`: every valid schema example passes, and every invalid one fails with the one code listed for it;
- `tests/workspace.rs`: the fixture workspaces, search, and a source in memory;
- `tests/hostile.rs`: bad YAML, YAML bombs, huge and binary files, links in and out of the workspace, hard links, sockets, limits and layout problems, all built in a temporary folder when the test runs;
- `leyline-cli/tests/cli.rs`: exit codes, text and JSON output, and terminal control characters.

Fixtures are synthetic: made-up UUIDs, `example.com` and the documentation
address ranges ([ADR 0013](../docs/adr/0013-repository-boundaries.md)).
