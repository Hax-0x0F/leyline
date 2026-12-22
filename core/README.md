# Leyline core

The Rust core of Leyline ([ADR 0001](../docs/adr/0001-rust-core-native-ui.md)).
This first slice reads a workspace folder or a `.leyline` file, checks it against
[schema v0](../schema/v0/leyline.schema.json) and the rules in the
[data model](../docs/data-model.md), searches it, and resolves the values that
access entries inherit. **It writes notes,** which it can also rename or
move with the links to it fixed after a confirmation
([Writing notes](docs/writing-notes.md#writing-notes),
[Links in notes](docs/note-links.md#links-in-notes)), **and spaces,
locations and resources** with their access entries, as minimal edits of
their files
([Writing spaces and resources](docs/writing-objects.md#writing-spaces-and-resources)),
**and procedures:** their front matter from a form, their text as a note's
([Writing procedures](docs/writing-objects.md#writing-procedures)).
It deletes a location, resource or procedure, or a space with its contents, and clears
the references to it in the same change
([Deleting](docs/writing-objects.md#deleting-spaces-locations-and-resources)).
In a workspace folder it writes each file in place. In a `.leyline` file
it makes the same changes with the same checks and saves the whole file,
and never overwrites a conflict that it finds. Renaming and moving notes
work only in a folder
([Writing in a `.leyline` file](docs/single-file.md#writing-in-a-leyline-file)).
Outside workspaces it writes only the drafts of notes, in a folder that the
shell chooses ([Drafts](docs/writing-notes.md#drafts)).
In a git workspace it commits, pulls and pushes with the git program the
person chose, each after a person's click, and merges with the person
resolving conflicts ([Git](docs/git.md#committing-pulling-and-pushing)).

## Layout

```text
core/
  Cargo.toml            the Cargo workspace
  rust-toolchain.toml   the exact Rust release
  deny.toml             licence, ban and source rules for cargo-deny
  DEPENDENCIES.md       every dependency, its version and licence
  crates/
    leyline-core/       library: no UI code; starts no programs but the
                        person's git, with feature `git`
      tests/            integration tests
      tests/fixtures/   synthetic workspaces
    leyline-cli/        the `leyline` command
    leyline-sealed/     secret values in memory, and their delivery to one target
    leyline-vault/      reading vault values, for the vault helper (KDBX and bw)
    leyline-program-check/  the check that other users cannot change `bw`,
                        shared by the vault helper and the app
    leyline-vault-protocol/  frames and messages between the app and its vault helpers
    leyline-vault-helper/    the vault helper program, one process for each vault
    leyline-helpers/    starting vault helpers and the channel to them, and
                        handing one password to OpenSSH's askpass helper
    leyline-askpass/    OpenSSH's askpass helper program
```

The crates use edition 2024, the current Rust edition. `rust-toolchain.toml`
pins one exact release (1.100.1) with rustfmt and clippy, so formatting and
lints give the same result on every computer and in CI. rustup selects it in
`core/` by itself, and `scripts/check.sh` fails if another `rustc` is used.
`rust-version` is the same release, because no other one is tested.

## Problem codes

The codes are stable: a code never changes its meaning. New codes can be
added. Errors make `check` fail, but warnings do not.

| Code | Severity | Meaning |
|---|---|---|
| `workspace-file-missing` | error | the folder has no `leyline.yml` |
| `space-file-missing` | error | a space folder has no `space.yml` |
| `unknown-file` | warning | a file or folder outside the layout; it is not read |
| `file-name-collision` | warning | names in one folder that differ only in case or Unicode form |
| `conflict-copy` | warning | a sync tool's conflict copy of a note, recognised by its name; it is not read as a note ([Conflict copies](docs/writing-notes.md#conflict-copies)) |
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
| `archive-age-encrypted` | error | the whole file is encrypted with age ([ADR 0024](../docs/adr/0024-encrypted-leyline-files.md), proposed), which this version cannot read |
| `archive-unsupported` | error | a compression method other than stored and deflate, an archive split across files, unknown flags, an archive comment, or a Unix extra field |
| `archive-damaged` | error | truncated or damaged data, data outside the entries, overlapping entries, or headers, sizes or checksums that disagree |

Each `archive-*` code refuses the whole `.leyline` file, so nothing in it is
read (`Code::refuses_archive`).

The words of each problem, what is wrong and how to fix it, are texts in
[`message.rs`](crates/leyline-core/src/message.rs): a stable id, an English
template and named arguments. The CLI prints the English. A shell gets the id
and the arguments and keeps its own translations by id, so the English has
one home and each language has one place in its shell. What is wrong inside a
refused `.leyline` file, and words from the system or the YAML reader, stay
in English.

## Run and test

`cargo test` in `core/` runs the tests, and `scripts/check.sh` runs every check. What each test file covers is in [tests](docs/tests.md).

## Topics

| Page | Covers |
|---|---|
| [Library](docs/library.md) | reading a workspace, inherited values, queries, search, untrusted input, `.leyline` files and checks |
| [Git](docs/git.md) | commit, pull and push with the person's git: the runner, the checks before each operation, push sheets, conflicts merged by object and field, counts in words, SSH, a token for an HTTPS remote and what remains |
| [Writing notes](docs/writing-notes.md) | where a write may go, secrets, saving, the Trash, git, drafts and conflict copies |
| [Writing and deleting spaces, locations, resources and procedures](docs/writing-objects.md) | forms, ids, the checks before a write, the minimal edit of a file, what it refuses, procedures, and deletion with cleared references |
| [Saving `.leyline` files](docs/single-file.md) | notes, spaces and resources in a file, the save with a lock, hash check, backup and exchange, comparing three versions, the local store, volumes, crashes and what remains |
| [Links in notes](docs/note-links.md) | finding, resolving and writing links in notes; proposals that fix them; renaming or moving a note |
| [Bindings](docs/bindings.md) | what a binding holds and when it stops being valid |
| [Local state](docs/local-state.md) | vault mappings and personal login slots kept on this computer |
| [Logins](docs/logins.md) | choosing a login, vault helpers, handing a password to OpenSSH, emergency memory, secrets in memory |
| [The `leyline` command](docs/command-line.md) | commands, exit codes and JSON output |
| [Tests](docs/tests.md) | what each test file checks |
