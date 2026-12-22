# Core: writing and deleting spaces, locations, resources and procedures

Part of [Leyline core](../README.md).

## Writing spaces and resources

A person adds or changes a space, a location, or a resource with its access
entries, in a form ([ADR 0023](../../docs/adr/0023-editing-workspace-objects.md), proposed).
The write goes the same way as a note's
([Writing notes](writing-notes.md#writing-notes)): the same refusal of a
read-only workspace, the same version check, private temporary file, flush
and replace in one step, and the same conflicts. A save never commits,
stages, pulls or pushes. Only a person's click does that
([Git](git.md#committing-pulling-and-pushing)). In a `.leyline` file the
same checks and the same minimal edit make the new file, and the whole
archive is saved
([Writing in a `.leyline` file](single-file.md#writing-in-a-leyline-file)).

```rust
let folder = FolderSource::open(path)?;
let workspace = Workspace::read(&folder, &limits);
let Some(document) = workspace.document("spaces/lab/resources/router01.yml") else { return Ok(()) };
let Some(Object::Resource(resource)) = document.object() else { return Ok(()) };
let mut form = ResourceForm::of(resource);
form.address = Some("192.0.2.2".to_owned());
form.access.push(AccessForm::new(Protocol::Ssh));
let saved = workspace.save_object(
    &folder,
    &ObjectChange {
        path: &document.path,
        form: ObjectForm::Resource(&form),
        base: Base::Read(document.version),
        secrets: SecretCheck::Look,
    },
    &limits,
)?;
// saved.id, saved.access (the entries' ids, new ones too), saved.version,
// and saved.workspace, read again.
```

### Where a write may go

- **Only** `spaces/<space>/space.yml`, `spaces/<space>/locations/<name>.yml` and `spaces/<space>/resources/<name>.yml`, decided by the layout rules of reading. Anything else is `NotAnObject::OutsideLayout`, and a form of the other kind is `WrongKind`.
- A location or resource needs a space that was read (`NoSuchSpace`). A new space makes its folder, and `spaces/` if it is missing. A folder that is on disk already, even without a readable `space.yml`, is an `Exists` conflict that names it, so its files never join the new space. A new location makes `locations/`, a new resource `resources/`. Folders made for a write that fails are removed again.
- A new space folder, location or resource file name follows the rules for a new note's name (`BadName`), and one that differs from another in its folder only in case or Unicode form is a `SimilarName` conflict.
- `suggest_space_path(name)`, `suggest_location_path(space, name)` and `suggest_resource_path(space, name)` give a free path from a name, as `suggest_note_path` does: `Switch 01` becomes `spaces/lab/resources/Switch 01.yml`, then `Switch 01 2.yml`.

### Forms

`SpaceForm`, `LocationForm` and `ResourceForm`, with `AccessForm` for each
access entry, hold the fields a person changes. `SpaceForm::of`,
`LocationForm::of` and `ResourceForm::of` make one from an object that was
read. A location has the same fields as a space: name, description, `colour`,
tags and `defaults`, which its resources inherit before the space's
([data model](../../docs/data-model.md#rules), Inheritance).

- **Text fields:** `None` or an empty text leaves the field out. Tags and lists: an empty list leaves the field out. `defaults` that set nothing are left out.
- **A field the form did not change** stays as it was read, even where the form cannot tell it from a missing field, such as `tags: []`, `access: []` or `defaults: {}`. Only a field whose value differs from the one read is written.
- **Colour and description** (ADR 0033): a form's `colour` is one of the seven `Colour` values, so a hex value or another name cannot be written. One in a file is an `invalid-value` problem. A resource's `description` is a text field like the others, so `None` or an empty text leaves it out, and it goes through the check for secrets. Both are written as a minimal edit: a field added to an existing file follows the last field, comments and key order stay, and a removed one takes only its lines.
- **Status:** `active` is the default, so it is written only when the file already has `status`, or the status is another one.
- **Access entries** are in the form's order. An entry with an `id` keeps the rest of its fields, such as `identity`. An entry that is not in the form is removed. An entry without an `id` is new, and one with an id that the file does not have is refused (`NoSuchAccess`).
- **Links** (issue #97) are in the form's order. An empty list leaves the field out. A changed link is edited in place, a new one goes at the end, and a removed one takes its lines. A new order is refused, as for access entries.
- **Fields the form does not hold** stay as they are: `facts`, `intended`, `macs`, `evidence`, `verified`, `source`, an entry's `identity`, and fields that schema v0 does not know (a workspace with those opens read-only anyway).
- **Ids:** a new space, location or resource gets a version 4 UUID from `/dev/urandom`. A new access entry gets its protocol as its id, or `ssh-2`, `ssh-3` and so on, because the schema makes it a slug unique within the resource. An existing id never changes. `SavedObject` returns the object's id and the entries' ids in the form's order.

### Before the write

1. **The file must be editable.** It was read at the version that the change names, or the result is a `Changed` conflict. It passed the checks of a single file (`NotEditable::NotChecked`) and has no `source` (`NotEditable::Generated`): a generated resource belongs to its inventory ([data model](../../docs/data-model.md#rules)).
2. **Secrets.** Every text field of the new object goes through the check for notes ([Secrets](writing-notes.md#secrets)), also a field that the form does not show, such as one in `facts`: a secret in the file is a problem whichever field holds it. A field that looks like a secret refuses the write with `SuspectedSecretFields`: each field as a JSON Pointer, such as `/access/0/label`, with the line in that field, the kind and whether the form shows it (`in_form`), never the text. One that the form does not show can only be fixed by hand in the file. `SecretCheck::Accepted` saves anyway, after a person's choice. A login holds only references, because the form's types have no field for a value.
3. **The new text is checked** as reading does: the checks of a single file, then the whole workspace with the new file in place. Any error in that file refuses the write with `Invalid` and the diagnostics, such as a web entry without a URL or a route that no object has. Errors in other files do not count, except a loop of `parent`, `extends` or routes that this file is part of: the check reports a loop at one of its files, so a save of another file of the loop would otherwise close it unseen. A new file is checked before any folder is made, and a changed one after the edit below, from the text on disk.

### The minimal edit

An existing file changes only where its values change. The edit works on the
text on disk, after the version check, so it never starts from another
version. A byte order mark and CR LF breaks are taken off first and put back
as for notes. In a file with both kinds of breaks, added lines take the break
that most lines have.

- A changed value replaces only its own text. Quoting is kept where it still fits: a plain value stays plain if it reads back as the same text, as a block value, a list item and a flow value. It is double quoted otherwise, and also where a YAML 1.1 reader such as PyYAML or Ansible would read it as a boolean, null or number: `yes`, `off`, `y`, `null` or `~` in any case, `1_000`, `12:30`. A single or double quoted value keeps its quotes.
- An added field goes on the line after the last field of its mapping, at the same indentation. An added list item goes before the next item that stays, above the comments on lines of their own just above that item, or after the last one, with the `-` where the list has it. A new list under a key uses the indentation of the file's first block list (two spaces if there is none).
- A removed field or item takes its lines: a comment at the end of one of them, and a comment on a line of its own between them, go with it. A comment on a line of its own outside those lines stays, also one just above the removed field or item.
- A flow collection on one line is written again on that line, in flow style. An empty one (`[]`, `{}`) that gets items becomes a block collection under its key, and a comment after it stays on the key's line.
- The edited text is parsed again, and must give exactly the intended object, or the write is refused with `NotEditable::Unverified`.

**Refused** (`NotEditable`, with the field as a JSON Pointer): a flow
collection over several lines (`FlowOverLines`), a block scalar with `|` or
`>` (`BlockText`), a new order of a list's items (`Reorder`), removing the
first field of a list item, which is on the line of its `-` (`FirstField`),
and a value written in a form the edit does not handle, such as an item on
the line after its `-` (`Shape`). The person makes such a change by hand.

**A new file** has block style, two spaces of indentation, and this order of
fields: `schema`, `kind`, `id`, `name`, `type`, `category`, `platform`,
`version`, `model`, `serial`, `status`, `description`, `colour`, `location`, `parent`,
`address`, `tags`, `defaults`, `access`, `links`. A link: `relation`,
`space`, `resource`. An access entry: `id`, `label`,
`protocol`, `host`, `port`, `url`, `route`, `connector`, `emergency`,
`login`. Defaults: `ssh`, `rdp`, `winbox`, `web`, `sftp`, `telnet`, `vnc`.
A login: `account`, `user`, `slot`, `method`, `secret`, `key`. A reference:
`provider` first. The same order places several fields added at once.

### What remains

The race between the last check and the replace, other computers, and what a
rename does not keep are the same as for notes
([What remains](writing-notes.md#what-remains)). In a git working tree, a
write is refused during a merge, rebase, cherry-pick or revert, and when the
file has conflict markers.

## Making, renaming and creating a workspace file

[ADR 0030](../../docs/adr/0030-creating-workspaces.md) sections 1 and 5, in `src/write/new_workspace.rs`.

- **`create_workspace`** writes `leyline.yml` with `kind: workspace`, a new id and the name, in a folder or a new folder inside it. A file that is there is never overwritten. A git workspace then gets `git init` and its first commit ([git](git.md#making-a-repository-and-cloning)).
- **`create_file_workspace`** writes a new `.leyline` file: an archive with that one entry. The archive is read back with every check of a `.leyline` file before it is written, and it is written only if no file has the name (`O_EXCL`). A name must end in `.leyline` and be one a new file may have. Encryption waits for ADR 0024.
- **`Workspace::rename_workspace`** and **`SingleFile::workspace_rename_change`** change `name` in `leyline.yml` as a minimal edit, checked as reading does, against the version that was read. Comments and the order of other keys stay. The folder or file keeps its name on disk. In a git workspace the shell commits the rename as a save.

Tests: `tests/new_workspace.rs` (a rename keeps the rest of the file, an old version is a conflict, an empty name is refused. A new `.leyline` file holds only its workspace file, opens writable, and is never overwritten. Bad names) and `tests/single_file_writing.rs` (a rename in a file).

## Writing procedures

A procedure is Markdown with YAML front matter (issue #98). A person changes
its front matter in a form and its text in the note editor. The write goes
as a note's does: the same workspaces, version check, conflicts, git checks
and replace in one step ([Writing notes](writing-notes.md#writing-notes)).

```rust
let Some(document) = workspace.document("spaces/lab/procedures/backup.md") else { return Ok(()) };
let Some(Object::Procedure(procedure)) = document.object() else { return Ok(()) };
let mut form = ProcedureForm::of(procedure);
form.effect = Effect::Change;
let saved = workspace.save_procedure(
    &folder,
    &ProcedureChange {
        path: &document.path,
        form: Some(&form),
        text: None, // or Some(new text after the front matter)
        base: Base::Read(document.version),
        secrets: SecretCheck::Look,
    },
    &limits,
)?;
```

- **Where:** `spaces/<space>/procedures/<name>.md`, or `procedures/<name>.md` for a shared procedure, by the layout rules of reading (`NotAnObject` otherwise). A space's procedure needs a space that was read. Its `procedures` folder, or the top-level one, is made for a new file. A new name follows the rules for a new note's name. `suggest_procedure_path(space, title)` gives a free one, `None` for the shared folder.
- **The form** (`ProcedureForm`) holds `title`, `effect`, `owner`, and `applies_to.platforms` and `applies_to.resources`. Every other field stays as it is: `extends`, `checked`, `sources`, `tags`, and `versions` and `tags` of `applies_to`. An empty list leaves its field out, and an `applies_to` left empty goes. A field the form did not change is not touched. The front matter changes by the minimal edit above, and its text between the `---` lines is the YAML file.
- **The text** after the front matter, from the line after its closing `---`, is replaced as a whole, as a note's text is. `None` keeps it. A change may hold the form, the text, or both.
- **A new procedure** needs its form, and gets a new UUID. Without a text it gets `new_procedure_text(title)`: an empty line, the title as a level-1 heading, then the five sections that the check expects as level-2 headings in English (`When to use`, `Steps`, `Expected result`, `Verification`, `Rollback`), so it has no `procedure-missing-section` from the start. A new file's front matter has the fixed order `schema`, `kind`, `id`, `title`, `effect`, `owner`, `applies_to`.
- **Secrets:** every text field of the front matter, when the form is given, as for objects (`SuspectedSecretFields`), then the text, as a note's (`SuspectedSecrets`, with lines counted in the text after the front matter). `SecretCheck::Accepted` skips both.
- **The check of the result** is the one for objects: any error in the file refuses the save with `Invalid`, such as a procedure in a space that names a resource of another space. A missing section is a warning and never refuses it.
- **Renaming or moving** (`move_procedure(from, to, version)`) moves the file with one rename that never replaces a file, as a note's move does, to another name, another space or the shared procedures. The procedure keeps its id, so `extends` still finds it. It must pass the checks at its new place, or the move is refused with `Invalid`: one that names resources of its own space cannot move to another space. A link in a note to its old path is then out of date, and is fixed as other such links are ([Links in notes](note-links.md#links-in-notes)). Only in a folder, as for notes.
- **In a `.leyline` file** `SingleFile::procedure_change` makes the same change, and the whole file is saved.

## Deleting spaces, locations and resources

A person deletes a location, a resource or a procedure, or a space with
everything in it (issues #92 and #93, decided on 2026-12-14, with procedures in
issue #98, and [ADR 0023](../../docs/adr/0023-editing-workspace-objects.md),
proposed). References to it are cleared, not refused, and the whole change
is shown in one confirmation and written as one change.

### The plan

`Workspace::plan_deletion(folder, target)` and `SingleFile::plan_deletion(target)`
change nothing. They give a `DeletionPlan`: the files that go (`removed`,
each with `because`), the references in other files that are cleared
(`cleared`, each with its file, object, `ClearedField` and the id it named),
and for a space in a folder, the files in its folder that Leyline does not
read (`other_files`), which go with the folder.

The plan checks the whole workspace without the files that go. Each new
`missing-reference` is fixed, and the plan is made again until nothing more
has to go:

| Field that names an object that goes | What happens |
|---|---|
| a resource's `parent` | removed: the resource moves to the top level |
| the `location` of a resource or a network | removed |
| a link (`links`) | the link is removed; an empty list goes |
| an evidence item's `resource` | removed |
| an item of a procedure's `applies_to.resources` | removed; an empty list, then an empty `applies_to`, go |
| the `route` of an access entry, a network or a default | removed; an empty default goes |
| an option of an `any` route | removed; fewer than two options is an error, so the deletion is refused |
| an event's `resource` | the event goes too (`EventOfResource`) |
| an `undo` event's `undoes` | the event goes too (`UndoOfEvent`) |
| a jump route's `jump` | the route goes too (`JumpRoute`), and what names it is cleared |
| a procedure's `extends` | removed: the procedure stands on its own (`Extends`) |

A jump route may go through a resource in another space (`jump.space`).
Deleting that space removes the route from its own space too, and clears
what names the route there.

A missing reference that the workspace had before is left alone. Note text
is never changed: a link in a note to an object that went is a link to fix
([Links in notes](note-links.md#links-in-notes)).

Every change is a minimal edit of its file, as above. A procedure's front
matter is edited in place and its Markdown stays. The result is checked as
a whole, and the deletion is refused with `Invalid` if it would have an
error that the workspace did not have.

**Refused:** a generated resource (`NotEditable::Generated`). A file that
names the object and cannot be changed here, such as a generated resource or
a flow list over several lines (`NotCleared`, with the file and the reason).
A target that is not a space, location, resource or procedure that was
read (`NotAnObject`). And everything that refuses a write. Only a shared
procedure can be named by `extends`, so deleting a space's procedure clears
nothing. A shared one has an empty `space` in the plan.

A deletion is also refused with `Invalid` when the workspace was not read
whole, because a file that was not read may name the object. That is when
the walk stopped at a limit (`too-many-files`, `workspace-too-large`), or
when an object file that does not go was skipped, such as a link, or could
not be parsed. The problems of those files come with the error. A file
outside the layout, a conflict copy and anything in `notes` do not count,
since a deletion never changes them. A `.leyline` file with any such file
already opens read-only.

### In a folder

1. `start_deletion(folder, plan)` checks every file that goes and every file that changes against the version planned (a `Conflict` otherwise), holds each item that goes open, and then writes the cleared references. If one write fails, those written before it are put back. Its `DeletionCheck` lists the items (`items`), each with where it is on this computer now (`location`): for a space, its whole folder, then each file that goes from another space. Otherwise it lists each file that goes. `DeletionPlan::leaves` gives the same list from the plan. A space's folder must hold exactly the files that go and its `other_files`, or it is a `Conflict`: a file added since the plan would go to the Trash unlisted. What the walk skips silently (`.DS_Store`, a `._name` next to `name`) and empty folders do not count. A folder in `other_files` counts as one entry, and what is in it is not bound to the plan.
2. The shell moves each item to the system Trash, as for a note ([Moving a note to the Trash](writing-notes.md#moving-a-note-to-the-trash)).
3. `finish_deletion(folder, check)` looks at the items it held open, never at the Trash: each must have left the workspace and still hold the versions checked, and a space's folder the same entries. An item still at its path is an `Io` error, and so is one deleted outright instead of kept in the Trash. One renamed inside the workspace is `NotTrashed`. One that changed in between is `LeftInTrash`: it stays there, and the person is told.

The references are written before anything moves, so a quit or a crash
between `start_deletion` and the moves leaves them cleared and the objects in
place, with no record to undo it. Moving first would be worse: a crash
would then leave references to objects that are gone.

If a move fails, the shell puts back what it moved and calls
`restore_references(folder, plan)`, which writes the old text of each changed
file that still has the text the deletion wrote. Undo does the same, after the
shell moved the items back from the Trash. A file changed since is a
`Conflict` and keeps its change.

### In a `.leyline` file

`deletion_change(plan)` gives the removals and changes as `FileChange`s,
saved together in one save. A file has no Trash, so the files that go are
gone for good. The plan keeps their bytes, and `restore_change(plan)` puts
them back for Undo while the app runs. For a space, every file of its folder
in the archive goes, with the files that go from other spaces. If the
opened archive holds other files in the space's folder than the plan saw,
`deletion_change` refuses with a `Conflict`.
