# 0023: Editing spaces, locations and resources in the app

- Status: proposed
- Date: 2026-12-08
- Issue: #55

## Context

Until now the core wrote only notes ([ADR 0018](0018-notes.md)). A person
who adds a resource or changes an access entry has to edit YAML by hand.
Issue #55 asks for the same in the app, with the same checks and version
check as for notes, while the file stays readable and editable by hand.
Workspace files are shared and reviewed in git
([ADR 0003](0003-workspace-data.md)), so a save that reformats a whole file
hides the real change in a diff. Secrets stay in vaults
([ADR 0004](0004-secrets.md)).

The user decided on 2026-12-08 that an existing file changes by a minimal
edit.

## Decision

### What is written

- `spaces/<space>/space.yml`, `spaces/<space>/locations/<name>.yml` and `spaces/<space>/resources/<name>.yml`, in a folder or git workspace, and in a `.leyline` file ([ADR 0015](0015-single-file-workspace.md)). A new space makes its folder.
- Procedures, added for issue #98: `spaces/<space>/procedures/<name>.md` and the shared `procedures/<name>.md`. A form holds `title`, `effect`, `owner`, and `applies_to.platforms` and `applies_to.resources`. The front matter changes by the minimal edit below, and every other field of it stays. The text after the front matter is edited and replaced as a note's ([ADR 0018](0018-notes.md)). A new procedure starts with the five sections that the check expects, with English headings. A rename or move keeps its id, and is refused if the result would not pass the checks.
- A form holds the fields a person changes. A space and a location: name, description, tags and defaults. A resource: name, type, category, platform, version, model, serial, status, location, parent, address, tags, its links to resources in other spaces and its access entries. An access entry: label, protocol, host, port, URL, login, route, connector and the emergency mark.
- Every other field stays as it is: `facts`, `intended`, `macs`, `evidence`, `verified`, an access entry's `identity`, and fields that the form does not know.
- Ids: a new space, location or resource gets a new random UUID (version 4). A new access entry gets a slug made from its protocol (`ssh`, then `ssh-2`), because the schema makes an access entry's `id` a slug unique within its resource. Ids of existing objects never change.
- A new file's name comes from the object's name, by the rules for a new note's name, and is unique in its folder.

### Deleting

Added after the user's decision of 2026-12-14 (issues #92 and #93).

- A location, a resource or a procedure is deleted with its file, and a space with everything in its folder: resources, locations, networks, routes, notes, procedures and events.
- References to what goes are cleared, not refused: a resource's `parent` (it moves to the top level), the `location` of a resource or network, links from other spaces, an evidence item's `resource`, items of a procedure's `applies_to.resources`, and a `route` or `any` option that names a route that goes. A procedure's `extends` that names a shared procedure that goes is removed too. An event of a resource that goes, an `undo` event of an event that goes, and a jump route through a resource that goes, go too, because they cannot be without it.
- One confirmation lists everything that changes besides the object, and for a space how many of each kind go. All of it is written as one change, and each changed file is a minimal edit as below.
- In a folder, the files go to the system Trash, as notes do. In a `.leyline` file they are gone for good, and the confirmation says so. Undo puts the files and the cleared references back while the app runs.
- Note text is never changed: a link in a note to an object that went is a link to fix.
- The page tabs of a deleted object close. A live session tab of a deleted resource keeps running until the person closes it, and the confirmation says how many sessions are open (user, 2026-12-14).
- Local state stays: keychain items and login choices that name a deleted resource are not removed (user, 2026-12-14).
- Redo asks again when the plan differs from the one the person confirmed.

### How a file changes

- **Minimal edit.** Only the text of the values that change is replaced, at the positions that the reader records. A field whose value the form did not change is not touched, even one the form cannot tell from a missing field, such as `tags: []`. Comments, key order, indentation, the quoting of a changed value where it still fits, a byte order mark and CR LF breaks are kept.
- A field that is added goes after the last field of its mapping, in that mapping's indentation. A list item that is added goes before the next item that stays, above the comments on lines of their own just above it, or after the last one, with the file's own indentation of lists. A field or item that is removed takes its lines with it: a comment at the end of one of those lines, and a comment on a line of its own between them, go too. A comment on a line of its own outside those lines stays, also one just above a removed item.
- A value written in flow style on one line, such as `login: {account: personal, slot: admin}`, is written again in flow style on that line. An empty flow list or mapping that gets items becomes a block one.
- A new file uses one fixed order of fields, block style and two spaces of indentation: `schema`, `kind`, `id`, `name`, `type`, then the other fields as the core's writing page lists them.
- After the edit, the new text is read again. It must give exactly the intended object, or nothing is written.

### What is refused

Each refusal writes nothing, and says which field and why. The person can
make that change by hand.

- A `.leyline` file and every workspace that opens read-only, as for notes.
- A generated resource, one with `source`: its inventory owns it ([data model](../data-model.md#rules)).
- A file that does not pass the checks of a single file: a form cannot show it.
- A result with any error in its file, by the checks of a single file and of the whole workspace, such as a reference to a missing route. The diagnostics are returned.
- A text field that looks like a secret, by the check for notes, until the person chooses to save anyway. The user decided on 2026-12-08 that this covers every text field of the file, also one that the form does not show. The person is told that such a field must be fixed by hand.
- A flow collection written over several lines, and a block scalar (`|` or `>`).
- A change of the order of a list's items, and the removal of the first field of a list item, which sits on the line of its `-`.
- A form based on another version than the file on disk: a conflict, as for notes.
- Deleting a generated resource. Its inventory owns it.
- A deletion that would have to clear a reference in a file that cannot be changed here: a generated resource, or a field refused above. The refusal names the file.
- A deletion whose result would have an error that the workspace did not have, such as an `any` route left with one option.
- A deletion based on another version of any file that goes or changes: a conflict.

## Consequences

A save shows in a diff as the lines that changed. Hand formatting survives
editing in the app, and every refusal leaves the file as it was. The core
now has to track where each value sits in the text. A case the edit gets
wrong ends as a refusal, because the result is read again before it is
written. Some hand-written forms can only be edited by hand. A comment above a
removed item can stay behind, and a comment inside it goes with it.

Revisit this if people often meet a refusal in a file the app wrote, or if
a deletion is often refused for a file it would have to change.

## Rejected alternatives

- **Rewrite the whole file in one canonical form.** It drops comments and reorders keys, so every save looks like a rewrite in git.
- **Rewrite flow collections and block scalars when they change.** It would change a line nobody touched, or the layout of text, without telling the person.
- **A YAML library that keeps formatting.** Not evaluated for this decision. It would be a second YAML reader next to the strict one that checks files, and widen the code that untrusted files reach.
- **A UUID for a new access entry.** The schema makes it a slug, and links in notes use it (`&access=ssh`), so a readable id is kept.
