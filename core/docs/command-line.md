# Core: the leyline command

Part of [Leyline core](../README.md).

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
that have every word, as [above](library.md#search): the words can be separate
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
changes a field gets a new version, while new fields can be added to the same one.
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
- `read_only` is true if a file has a newer schema version or an unknown field. Such files are kept as they are and never rewritten, so an editor would open the workspace read-only. A `.leyline` file is also read-only if it was refused, or if it holds a file that was not read or whose content could not be decoded or parsed (any problem from the walk that skips a file, such as `unknown-file`, `too-deep` or `read-failed`, or a file with `not-utf8` or YAML errors). Saving rewrites the whole archive and would lose it.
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
- A login has the shape of the workspace file, with every field: `{"account": "personal", "slot", "method"}` or `{"account": "shared", "user", "secret", "key"}`. A secret is `{"provider": "keepass", "database", "entry", "field"}`, `{"provider": "vaultwarden", "item", "field"}` or `{"provider": "local", "slot"}`, and a key `{"provider": "ssh-agent", "fingerprint"}` or `{"provider": "local", "slot"}`. These are references, and the workspace never holds a secret.
- A route `value`, `location` and `space` have a `problem`, as in [Inherited values](library.md#inherited-values), or `null`. `space.id` and `space.name` are `null` when `space.yml` is missing.
- `identity` is `{"ssh": [...], "tls_spki": [...]}` or `null`.
- `complete` decides the exit code. `problems` counts what `check` would report.

When a command cannot run, `--json` prints
`{"format": "leyline.error/1", "error": "..."}` and exits with 2. Errors in the
arguments are always printed as text by the argument parser.
