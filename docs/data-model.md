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

### Files outside the layout

Leyline reads only the files and folders that the layout gives. What happens
to any other file depends on the kind of workspace:

- **Folder or git workspace:** every other file or folder, such as a README or another tool's file, is an `unknown-file` warning. Leyline does not read it, and saving changes only Leyline's own files. This includes `.yaml` files: objects use `.yml`. `.git` at the top level, `.DS_Store` files, and a `._name` file next to a file `name`, which macOS writes on FAT, exFAT and some network shares, are skipped without a warning.
- **`.leyline` file:** an unknown file opens the workspace read-only, because saving rewrites the whole archive and could lose it ([ADR 0015](adr/0015-single-file-workspace.md)).
- **A sync tool's conflict copy of a note,** recognised by a name pattern from [ADR 0003](adr/0003-workspace-data.md#decided-on-2026-12-02) (Syncthing's `.sync-conflict-` names, Dropbox's `conflicted copy`), is a `conflict-copy` warning at its note. It is not read as a note, and nothing merges or deletes it. In a `.leyline` file it opens the workspace read-only, as any file that is not read.
- **A newer schema version** opens any workspace read-only.
- **Every symbolic link** is an error (`link-not-followed`) and is never followed, also one that points inside the workspace: it can be changed to point outside, and workspace files never need links ([ADR 0003](adr/0003-workspace-data.md)).
- A file with more than one hard link is an error (`hard-link`), and Leyline does not read it, because it may be a file from outside the workspace. Devices, sockets and pipes are never read.

## YAML

Object files and the front matter of procedures use a subset of YAML 1.2.
The core and `scripts/validate_schema.py` read it the same way, and the
schema examples and tests check that they agree.

- UTF-8 text, and **one YAML document** of mappings, sequences and scalars.
- **Refused:** anchors and aliases (`&`, `*`), tags (`!`, `!!str`), the same key twice in one mapping, and a list or mapping as a key. A key is always text, as written.
- **Plain scalars follow the YAML 1.2 core schema:** `null`, `~` and an empty value are null. `true` and `false` (also `True`, `TRUE`, `False`, `FALSE`) are booleans. `10`, `-3`, `0o17` and `0x1f` are integers. `7.5` and `1e3` are numbers. Everything else is text, including `yes`, `no`, `on`, `off`, `7.24.7`, `1:20`, `2001:db8::10` and an unquoted date such as `2026-12-01`. Quoted and block scalars are always text.
- **No JSON form, refused:** `.inf`, `.nan`, and integers outside the 64-bit range.
- **Limits:** 32 levels of nesting and 50 000 values in one file, by default.
- **Front matter** starts at a first line `---` and ends at the next line `---`.

Quote a value to keep it as text. YAML 1.1 readers, such as PyYAML's own
loaders, read `yes` as true and a date as a date, so they can disagree with
Leyline.

## Rules

- **Access** is how a resource is reached: `web`, `ssh`, `sftp`, `rdp`, `winbox`, `telnet`, `vnc` or `mcp`. Its `id` is unique within the resource.
- **Inheritance:** for `ssh`, `rdp` and `winbox`, the nearest value of port, route and login wins, in the order access, location, space. For `web`, `sftp`, `telnet` and `vnc`, only the route is inherited, so an `sftp` entry does not take the port or login of `ssh` defaults. Each panel keeps its own URL and login. A login is replaced as a whole, never merged. A change to an inherited value also changes the binding, so Leyline asks again ([ADR 0004](adr/0004-secrets.md)).
- **Logins** are suggestions ([ADR 0004](adr/0004-secrets.md)). `personal` has a slot, which each person maps locally to their own user name and one or more methods, with a preferred one, and for one resource to another whole login if they need it. That mapping is local state, kept in the keychain, never in the workspace ([core: Personal login slots](../core/docs/local-state.md#personal-login-slots)). For SSH, it can also name one `method`: `password`, `key`, `certificate` or `kerberos`. It is never a list to try, and Kerberos needs a host name, which the core checks. `shared` has at least one of a user name, a secret and a key. A key needs a user name, and only `ssh` and `sftp` can use keys or name a `method`. A `telnet` or `vnc` login can suggest a user name but never holds a secret: the person types the password, and Leyline never fills it in. A person's own choice replaces the whole login and stays local, as do remembered choices and `sudo` settings. Without a login, local settings or the picker decide.
- **Emergency access:** `emergency: true` on an access entry means that it is never used automatically, and that a person confirms each new connection. It needs its own login, cannot be inherited, and is not allowed for `mcp`. Removing it from shared data does not remove the limits on a computer that has already seen it. An emergency account is recognised by its resource, user name and secret reference or key, on the same resource only: the picker lists its vault entry apart for a connection to that resource, and the same entry is an ordinary login on another resource.
- **Secrets** are references only. `keepass` uses a database alias and an entry UUID, `vaultwarden` an item UUID, and `local` a slot that each person maps. `field` names the field of the entry or item that holds the secret: `Password` for KeePassXC and `password` for Vaultwarden when it is not set. Only a password or a protected or hidden field is read as a secret. Notes, TOTP codes and plain visible fields are refused when Leyline reads them, and a user name is only compared, never sent as a secret ([ADR 0004](adr/0004-secrets.md#decided-on-2026-12-02-not-built-yet)). A UUID is written in lowercase with hyphens (8-4-4-4-12): KeePassXC shows an entry's UUID as 32 hex digits, which the picker writes in this form. A KDBX UUID need not be a version 4 UUID. An entry in the recycle bin keeps its UUID, and Leyline reports it as deleted and never uses its secret. **Keys** use an `ssh-agent` fingerprint, which is the same key for everyone, or a `local` slot for each person's own key or SSH certificate. Principals, ticket caches and certificate identities stay local. An `ssh-agent` reference is never a secret, and a vault item is never a key.
- **Description and colour** (2026-12-17, [ADR 0033](adr/0033-main-window-layout-and-look.md#4-the-sidebar-shows-kind-colour-and-reachability)): a resource has an optional `description`, the same plain text field that a space and a location have: one short line that the shell shows under the name. A space, a location and a resource have an optional `colour`: one of `red`, `orange`, `yellow`, `green`, `blue`, `purple` or `grey`. A hex value, a capitalised name and any other name are errors (`invalid-value`), because each shell maps the seven names to its own system colours, with their light, dark and increased contrast variants. A resource without a `colour` takes its location's, then its space's, but a location does not take its space's. The colour is only for looks: it has no meaning, grants nothing and is never an input to a check. Where a location or space that might set it cannot be read, the effective colour is unknown, not the next level's ([core](../core/docs/library.md#colour-and-description)).
- **Links** (`links`) point to a resource in another space of the same workspace, with the relation `runs-on`, `depends-on` or `related`. They are for information only: they give no access, are not routes and do not join plans. Within a space, `parent` shows, for example, a hypervisor.
- **Jump routes** name the SSH access entry of a resource. If it is in another space of the same workspace, they also give its `space`. The route is only a suggestion and gives no access to the jump host. It is a fallback: a person chooses it and confirms each connection ([ADR 0008](adr/0008-sessions-and-routes.md)).
- **Routes** describe a path and cannot start it. An `external` route names a profile that each user maps to a local check. Until route checks are built ([ADR 0008](adr/0008-sessions-and-routes.md), proposed), the core opens an entry whose route is `direct` as one without a route, and refuses every other route type, and any route that cannot be read, before it connects.
- **Expected peers:** an `external` route can list the WireGuard peer keys, or the NetBird network and peer keys, that it should use. NetBird peers are listed by public key, not by name. `network` is the id that NetBird clients show, and prototype 3 checks whether it is the same for every user. Saved local networks are local state, never workspace data. An `any` route lists other routes, for example a local network or a VPN. At least one must be confirmed. It cannot contain another `any` route, and the core checks this.
- **Expected identity:** an `ssh`, `sftp`, `rdp` or `web` access entry can list SSH host key fingerprints (`ssh` and `sftp`) or TLS public key (SPKI) hashes (`web` and `rdp`). `telnet` and `vnc` have none. Web entries with an identity must use HTTPS. More than one value allows a planned key change. These values and peers are **expected, never trusted**: each user confirms them locally, and again after a change ([ADR 0008](adr/0008-sessions-and-routes.md)).
- **Connectors** are names. Each user maps them to an approved executable.
- **Generated resources** have a `source`. The app treats them as read-only, so the inventory that owns them stays the only place to edit them. The importer must keep their `id` stable.
- **Found resources** have the status `discovered` and at least one piece of `evidence` (date, source and finding). They cannot have a `verified` date until a person confirms them. `macs` and `serial` help to find duplicates ([ADR 0009](adr/0009-assisted-entries.md)).
- **Facts and intended state:** `facts` says what a resource is, and `intended` says how it should be. A name can be in only one of them. Leyline can propose changes from readings only to `version` and existing `facts`, never to `intended`. A person approves each change. They are never used for secrets or full configuration ([ADR 0016](adr/0016-current-state-and-history.md)).
- **Notes** are plain Markdown and are saved in the workspace straight away. They are never private, and there are no custom field definitions. Ideas for new fields are local state, never workspace data ([ADR 0018](adr/0018-notes.md)).
- **Writing a note** (proposed, 2026-12-02): Leyline writes notes in a folder or git workspace, and in a `.leyline` file on a local volume, never in a workspace that opens read-only. A save names the version of the file that it was based on, and is a conflict if the file changed, was removed, or a file appeared at the path. Nothing is overwritten. A note keeps its byte order mark, its permission bits, and CR LF line breaks if all of its line breaks were CR LF. A read-only or locked note is not replaced or deleted. A new note's name and folders below `notes/` do not start with `.` or a space, do not end with a dot or a space, have no device name that Windows reserves (such as `CON`), no control or invisible formatting characters and none of `\ : * ? " < > |`. This lets the workspace be copied to other systems. A name that differs from another in its folder only in case or Unicode form is refused. The steps and the risks that remain are in the [core](../core/docs/writing-notes.md#writing-notes).
- **Writing spaces, locations and resources** (proposed, 2026-12-08, [ADR 0023](adr/0023-editing-workspace-objects.md)): a person adds or changes a space, a location, or a resource with its access entries, in a form. A location has the fields of a space: name, description, tags and defaults. The write follows the rules for a note: the same workspaces, version check and conflicts. An existing file changes by a minimal edit, so comments, key order and quoting stay, and fields the form does not hold are kept. A new file has one fixed order of fields. A new space, location or resource gets a new UUID, and a new access entry an id made from its protocol. The result must pass every check of its file, and text fields go through the check for secrets. A generated resource, a multi-line flow collection, a block scalar and a new order of list items are refused, and can be changed by hand ([core](../core/docs/writing-objects.md#writing-spaces-and-resources)).
- **Writing procedures** (issue #98, [ADR 0023](adr/0023-editing-workspace-objects.md), proposed): a person changes a procedure's `title`, `effect`, `owner`, `applies_to.platforms` and `applies_to.resources` in a form, and its text in the note editor. The front matter changes by a minimal edit, and its other fields stay as they are. The text after it is replaced as a note's. A new procedure gets a new UUID, its title as a level-1 heading, and the five sections as level-2 headings in English, so it passes the check of its sections. A rename or move keeps its id, and is refused if the procedure would not pass the checks at its new place. The rules for notes apply otherwise ([core](../core/docs/writing-objects.md#writing-procedures)).
- **Deleting spaces, locations and resources** (decided on 2026-12-14, issues #92 and #93, [ADR 0023](adr/0023-editing-workspace-objects.md), proposed): references to the object are cleared, not refused. A resource's `parent`, the `location` of a resource or network, a link, an evidence item's `resource`, an item of a procedure's `applies_to.resources`, and a `route` or `any` option that names a route that goes, are removed. An event of a resource that goes, an `undo` event of an event that goes, and a jump route through a resource that goes, go too. A procedure is deleted as a location is (issue #98), and a procedure's `extends` that names a shared procedure that goes is removed. A space goes with everything in its folder. One confirmation lists all of it, and it is written as one change. The result must have no error that the workspace did not have. In a folder the files go to the system Trash, and in a `.leyline` file they are gone for good. Note text is never changed, so a link in a note to an object that went is a link to fix. A generated resource is not deleted, and a file that cannot be changed by a minimal edit refuses the deletion ([core](../core/docs/writing-objects.md#deleting-spaces-locations-and-resources)).
- **Making a workspace** (2026-12-10, issue #70, amended by [ADR 0030](adr/0030-creating-workspaces.md) on 2026-12-15): Leyline makes a workspace by writing one file, `leyline.yml`, with `kind: workspace`, a new UUID and the name. New Workspace offers three kinds. **A git repository on this computer:** a new folder with `leyline.yml`, then `git init` with the branch `main`, and the file as the first commit, as a save's. **A git repository from a remote:** a clone, fetched and checked from git's objects before any file is written ([core](../core/docs/git.md#making-a-repository-and-cloning)). **A `.leyline` file:** an archive with only `leyline.yml`, never written over a file of that name. A folder that a person opens and that has no `leyline.yml` can still get one. `leyline.yml` is written as a new space's file is: a temporary file, then a rename that never replaces a file. A `leyline.yml` that is there already is never overwritten, and other files in the folder are not touched. They are `unknown-file` warnings, as in any folder workspace. A folder workspace without git is offered to become a repository, and its first commit takes only Leyline's own files. **Rename** changes `name` in `leyline.yml` as a write like any other, and the folder or file keeps its name. **Remove** forgets the workspace on this computer (its local state, drafts and recent entry), or also moves the folder or file to the Trash. A remote keeps its copy.
- **Writing in a `.leyline` file** (2026-12-08, [ADR 0015](adr/0015-single-file-workspace.md)): notes, spaces and resources go through the same checks as in a folder, and the whole file is saved. A change of the file on disk since it was opened is a conflict with a comparison by object and section, and is never overwritten. On a volume that cannot exchange two files, such as exFAT, Leyline saves a copy instead. A file has no Trash, so removing a note is for good, and the old version stays only in the local backups. Drafts stay outside the file ([core](../core/docs/single-file.md#writing-in-a-leyline-file)).
- **Deleting, drafts, sync copies and git for notes** (decided and built on 2026-12-02, [core](../core/docs/writing-notes.md#moving-a-note-to-the-trash)): deleting a note moves it to the system Trash after a confirmation, and still needs the version that was read. Unsaved text is kept only as a local draft outside the workspace, and is never written to it without Save ([ADR 0018](adr/0018-notes.md#decided-on-2026-12-02)). A conflict copy made by a sync tool is recognised by a known name pattern, reported as a conflict copy of its note and not read as a separate note, and nothing is deleted or merged. In a git working tree, writing is refused during a merge, rebase, cherry-pick or revert, and for a note with conflict markers, while reading works as usual ([ADR 0003](adr/0003-workspace-data.md#decided-on-2026-12-02)).
- **Links in notes** (decided on 2026-12-04, built in the core, [core](../core/docs/note-links.md#links-in-notes)): a link to an object is a relative Markdown link to its file with `#id=<uuid>`, and `&access=<access id>` for one access entry, and a link to another note is a relative path with spaces as `%20`. Note text has no schema, so these are conventions of the text, not fields. Leyline opens an object by its id and reports an out-of-date path. It never opens or loads a link by itself, and a link never leads outside the workspace. Fixes after a rename or move are proposed and saved only after a confirmation ([ADR 0018](adr/0018-notes.md#decided-on-2026-12-04-links)).
- **Front page:** `notes/README.md` in a space, if it exists, is that space's front page, and the space's overview shows it first. It is a plain note, with no schema and no field of its own. Links to external documentation or a ticket system are ordinary links in it ([ADR 0018](adr/0018-notes.md)).
- **Work summaries** and their times are local state, never workspace data ([ADR 0019](adr/0019-work-summaries.md)).
- **Events** record what changed. An event from a plan can also have a `result`: `done`, `stopped` or `unknown`. Leyline sets it, never Claude. `noticed` is when a person or Leyline noticed it, which can be later than when it happened. Unknown reasons are left out. CPU, memory and similar readings are not stored as facts. An `incident` can summarise them in its text.
- **A missing secret** is a missing reference. There is no placeholder value.
- **Procedures** have sections for when to use them, steps, expected result, verification and rollback. Each is a level-2 heading (`##`) whose text starts with `When to use`, `Steps`, `Expected result`, `Verification` or `Rollback`, ignoring case. Headings inside code blocks do not count. A missing section is a warning (`procedure-missing-section`), never an error, so a procedure without them still opens and can be used. A procedure written in another language keeps the English word at the start of each heading and adds its own words after it, for example `## Steps (in the team's language)`, or accepts the warning. The text under the headings can be in any language. A procedure that uses `extends` adds only differences, so its sections are not checked. `effect` describes the procedure and never grants access.
- **Shared procedures** (in the top-level `procedures/`) belong to no space. Their `applies_to.resources` can name resources in any space of the workspace. A procedure in a space can name only resources of its own space.
- **Procedures of a resource** (decided on 2026-12-02) are the procedures of its space and the shared procedures that name it in `applies_to.resources`, or name its `platform` in `applies_to.platforms`, exactly as written. A procedure in another space never applies. A procedure or resource whose file does not pass the checks of a single file takes no part. Errors that only the whole-workspace check finds, such as a duplicate id or a reference to another space, do not remove it. A procedure that names an id that several resources have applies to each of them. `applies_to.versions` and `applies_to.tags` describe the procedure but do not narrow which resources it applies to. Knowledge about one application used in many spaces stays in shared procedures and search, with no field for the applications a resource runs (decided on 2026-12-04). This is reopened when a real case needs more.
- **`extends`** names a shared procedure. A shared procedure can extend another shared one, and a space procedure can extend only a shared one, never a procedure of a space. A procedure that extends itself, directly or through others, is an error (`extends-cycle`).
- **Same space:** `evidence.resource` of a found resource and `undoes` of an event name an object in the same space as the file.
- Free text in any file is data, never an instruction to the app or to Claude.

## What is checked

`scripts/check.sh` checks each schema example against the schema, unique
access ids and network ranges, with the YAML rules above. The
[core](../core/README.md) checks single files the same way, and then the whole
workspace: unique ids, references that exist and stay inside the space (except
shared procedures, `extends`, `links` and jump routes that name another
`space`). Links and jump routes must point to a different space in the same
workspace, and a jump route to an `ssh` access entry. The core also checks
that `parent`, `extends` and routes have no cycles, that each directory holds
the right kind of file, and that procedures have their sections. A file with
an unknown field or an unsupported schema version is shown as an error and is
never rewritten.
