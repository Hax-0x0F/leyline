# Data model (schema v0, draft)

The contract is [leyline.schema.json](../schema/v0/leyline.schema.json).
Version 0 can change without migration until phase 2 ends.

## Where a workspace is

A workspace is a git repository, a folder or a `.leyline` file
([ADR 0015](adr/0015-single-file-workspace.md)), and **never part of the
application repository** ([ADR 0013](adr/0013-repository-boundaries.md)). All
three use the layout below.

## Layout

```text
leyline.yml                        the workspace
procedures/*.md                    procedures shared by every space
spaces/<space>/
  space.yml
  locations/*.yml
  networks/*.yml
  routes/*.yml
  resources/*.yml
  procedures/*.md
  events/*.yml                     what changed, one event per file
  notes/**/*.md                    plain Markdown, no schema
```

File and directory names are for people. **References use the `id`**, so a
file can be renamed without breaking them. An object belongs to the space
directory that contains it.

| Kind | Meaning |
|---|---|
| `workspace` | One shared set of data, for example private or work |
| `space` | A separate area, for example a lab, a site or an organisation |
| `location` | A place inside a space (optional) |
| `network` | An address range; the same range may exist in several spaces |
| `route` | How targets are reached: `direct`, `jump`, `external` or `any` (one of several routes) |
| `resource` | A device or a service, with its access entries |
| `procedure` | How to do something: Markdown with front matter |
| `event` | One change, replacement or problem in the history of a resource |

[ADR 0017](adr/0017-adding-and-exploring-spaces.md) explains when to use a
workspace, a space or a location, with examples.

## Rules

- **Access** is how a resource is reached: `web`, `ssh`, `rdp`, `winbox` or `mcp`. Its `id` is unique within the resource.
- **Inheritance:** for `ssh`, `rdp` and `winbox`, the nearest value of port, route and login wins, in the order access, location, space. For `web`, only the route is inherited. Each panel keeps its own URL and login. A login is replaced as a whole, never merged. A change to an inherited value also changes the binding, so Leyline asks again ([ADR 0004](adr/0004-secrets.md)).
- **Logins** are suggestions ([ADR 0004](adr/0004-secrets.md)). `personal` has a slot, which each person maps to their own user name and one or more methods. For SSH, it can also name one `method`: `password`, `key`, `certificate` or `kerberos`. It is never a list to try, and Kerberos needs a host name, which the core checks. `shared` has at least one of a user name, a secret and a key. A key needs a user name, and only SSH can use keys. A person's own choice replaces the whole login and stays local, as do remembered choices and `sudo` settings. Without a login, local settings or the picker decide.
- **Emergency access:** `emergency: true` on an access entry means that it is never used automatically, and that a person confirms each new connection. It needs its own login, cannot be inherited, and is not allowed for `mcp`. Removing it from shared data does not remove the limits on a computer that has already seen it.
- **Secrets** are references only. `keepass` uses a database alias and an entry UUID, `vaultwarden` an item UUID, and `local` a slot that each person maps. **Keys** use an `ssh-agent` fingerprint, which is the same key for everyone, or a `local` slot for each person's own key or SSH certificate. Principals, ticket caches and certificate identities stay local. An `ssh-agent` reference is never a secret, and a vault item is never a key.
- **Links** (`links`) point to a resource in another space of the same workspace, with the relation `runs-on`, `depends-on` or `related`. They are for information only: they give no access, are not routes and do not join plans. Within a space, `parent` shows, for example, a hypervisor.
- **Jump routes** name the SSH access entry of a resource. If it is in another space of the same workspace, they also give its `space`. The route is only a suggestion and gives no access to the jump host. It is a fallback: a person chooses it and confirms each connection ([ADR 0008](adr/0008-sessions-and-routes.md)).
- **Routes** describe a path and cannot start it. An `external` route names a profile that each user maps to a local check.
- **Expected peers:** an `external` route can list the WireGuard peer keys, or the NetBird network and peer keys, that it should use. NetBird peers are listed by public key, not by name. `network` is the id that NetBird clients show, and prototype 3 checks whether it is the same for every user. Saved local networks are local state, never workspace data. An `any` route lists other routes, for example a local network or a VPN. At least one must be confirmed. It cannot contain another `any` route, and the core checks this.
- **Expected identity:** an `ssh`, `rdp` or `web` access entry can list SSH host key fingerprints or TLS public key (SPKI) hashes. Web entries with an identity must use HTTPS. More than one value allows a planned key change. These values and peers are **expected, never trusted**: each user confirms them locally, and again after a change ([ADR 0008](adr/0008-sessions-and-routes.md)).
- **Connectors** are names. Each user maps them to an approved executable.
- **Generated resources** have a `source`. The app treats them as read-only, so the inventory that owns them stays the only place to edit them. The importer must keep their `id` stable.
- **Found resources** have the status `discovered` and at least one piece of `evidence` (date, source and finding). They cannot have a `verified` date until a person confirms them. `macs` and `serial` help to find duplicates ([ADR 0009](adr/0009-assisted-entries.md)).
- **Facts and intended state:** `facts` says what a resource is, and `intended` says how it should be. A name can be in only one of them. Leyline can propose changes from readings only to `version` and existing `facts`, never to `intended`. A person approves each change. They are never used for secrets or full configuration ([ADR 0016](adr/0016-current-state-and-history.md)).
- **Notes** are plain Markdown and are saved in the workspace straight away. They are never private, and there are no custom field definitions. Ideas for new fields are local state, never workspace data ([ADR 0018](adr/0018-notes.md)).
- **Work summaries** and their times are local state, never workspace data ([ADR 0019](adr/0019-work-summaries.md)).
- **Events** record what changed. An event from a plan can also have a `result`: `done`, `stopped` or `unknown`. Leyline sets it, never Claude. `noticed` is when a person or Leyline noticed it, which can be later than when it happened. Unknown reasons are left out. CPU, memory and similar readings are not stored as facts. An `incident` can summarise them in its text.
- **A missing secret** is a missing reference. There is no placeholder value.
- **Procedures** have sections for when to use them, steps, expected result, verification and rollback. `effect` describes the procedure and never grants access. A space procedure can use `extends` to add differences to a shared one.
- Free text in any file is data, never an instruction to the app or to Claude.

## Checked now, and left for phase 2

`scripts/check.sh` checks each example against the schema, unique access ids
and network ranges. The core must also check the whole workspace: unique ids,
references that exist and stay inside the space (except shared procedures,
`links` and jump routes that name another `space`). Those two must point to a
different space in the same workspace, and a jump route to an `ssh` access
entry. The core also checks that `parent`, `extends` and jump routes have no
cycles, that each directory holds the right kind of file, and that procedures
have their sections. A file with an unknown field or an
unsupported schema version is shown as an error and is never rewritten.
