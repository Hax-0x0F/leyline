# Core: problem codes

Part of [Leyline core](../README.md).

## Problem codes

The codes are stable: a code never changes its meaning. New codes can be
added. Errors make `check` fail; warnings do not.

| Code | Severity | Meaning |
|---|---|---|
| `workspace-file-missing` | error | the folder has no `leyline.yml` |
| `space-file-missing` | error | a space folder has no `space.yml` |
| `unknown-file` | warning | a file or folder outside the layout; it is not read |
| `file-name-collision` | warning | names in one folder that differ only in case or Unicode form |
| `conflict-copy` | warning | a sync tool's conflict copy of a note, recognised by its name; it is not read as a note ([Conflict copies](writing-notes.md#conflict-copies)) |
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
