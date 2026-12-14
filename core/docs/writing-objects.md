# Core: writing spaces and resources

Part of [Leyline core](../README.md).

## Writing spaces and resources

A person adds or changes a space, or a resource with its access entries, in
a form ([ADR 0023](../../docs/adr/0023-editing-workspace-objects.md), proposed).
The write goes the same way as a note's
([Writing notes](writing-notes.md#writing-notes)): the same refusal of a
read-only workspace, the same version check, private temporary file, flush
and replace in one step, and the same conflicts. A save never commits,
stages, pulls or pushes; only a person's click does that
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

- **Only** `spaces/<space>/space.yml` and `spaces/<space>/resources/<name>.yml`, decided by the layout rules of reading. Anything else is `NotAnObject::OutsideLayout`, and a form of the other kind is `WrongKind`.
- A resource needs a space that was read (`NoSuchSpace`). A new space makes its folder, and `spaces/` if it is missing; a folder that is on disk already, even without a readable `space.yml`, is an `Exists` conflict that names it, so its files never join the new space. A new resource makes `resources/`. Folders made for a write that fails are removed again.
- A new space folder or resource file name follows the rules for a new note's name (`BadName`), and one that differs from another in its folder only in case or Unicode form is a `SimilarName` conflict.
- `suggest_space_path(name)` and `suggest_resource_path(space, name)` give a free path from a name, as `suggest_note_path` does: `Switch 01` becomes `spaces/lab/resources/Switch 01.yml`, then `Switch 01 2.yml`.

### Forms

`SpaceForm` and `ResourceForm`, with `AccessForm` for each access entry, hold
the fields a person changes. `SpaceForm::of` and `ResourceForm::of` make one
from an object that was read.

- **Text fields:** `None` or an empty text leaves the field out. Tags and lists: an empty list leaves the field out. `defaults` that set nothing are left out.
- **A field the form did not change** stays as it was read, even where the form cannot tell it from a missing field, such as `tags: []`, `access: []` or `defaults: {}`. Only a field whose value differs from the one read is written.
- **Status:** `active` is the default, so it is written only when the file already has `status`, or the status is another one.
- **Access entries** are in the form's order. An entry with an `id` keeps the rest of its fields, such as `identity`. An entry that is not in the form is removed. An entry without an `id` is new; one with an id that the file does not have is refused (`NoSuchAccess`).
- **Links** (issue #97) are in the form's order. An empty list leaves the field out. A changed link is edited in place, a new one goes at the end, and a removed one takes its lines; a new order is refused, as for access entries.
- **Fields the form does not hold** stay as they are: `facts`, `intended`, `macs`, `evidence`, `verified`, `source`, an entry's `identity`, and fields that schema v0 does not know (a workspace with those opens read-only anyway).
- **Ids:** a new space or resource gets a version 4 UUID from `/dev/urandom`. A new access entry gets its protocol as its id, or `ssh-2`, `ssh-3` and so on, because the schema makes it a slug unique within the resource. An existing id never changes. `SavedObject` returns the object's id and the entries' ids in the form's order.

### Before the write

1. **The file must be editable.** It was read at the version that the change names, or the result is a `Changed` conflict. It passed the checks of a single file (`NotEditable::NotChecked`) and has no `source` (`NotEditable::Generated`): a generated resource belongs to its inventory ([data model](../../docs/data-model.md#rules)).
2. **Secrets.** Every text field of the new object goes through the check for notes ([Secrets](writing-notes.md#secrets)), also a field that the form does not show, such as one in `facts`: a secret in the file is a problem whichever field holds it. A field that looks like a secret refuses the write with `SuspectedSecretFields`: each field as a JSON Pointer, such as `/access/0/label`, with the line in that field, the kind and whether the form shows it (`in_form`), never the text. One that the form does not show can only be fixed by hand in the file. `SecretCheck::Accepted` saves anyway, after a person's choice. A login holds only references, because the form's types have no field for a value.
3. **The new text is checked** as reading does: the checks of a single file, then the whole workspace with the new file in place. Any error in that file refuses the write with `Invalid` and the diagnostics, such as a web entry without a URL or a route that no object has. Errors in other files do not count, except a loop of `parent`, `extends` or routes that this file is part of: the check reports a loop at one of its files, so a save of another file of the loop would otherwise close it unseen. A new file is checked before any folder is made; a changed one after the edit below, from the text on disk.

### The minimal edit

An existing file changes only where its values change. The edit works on the
text on disk, after the version check, so it never starts from another
version. A byte order mark and CR LF breaks are taken off first and put back
as for notes. In a file with both kinds of breaks, added lines take the break
that most lines have.

- A changed value replaces only its own text. Quoting is kept where it still fits: a plain value stays plain if it reads back as the same text, as a block value, a list item and a flow value. It is double quoted otherwise, and also where a YAML 1.1 reader such as PyYAML or Ansible would read it as a boolean, null or number: `yes`, `off`, `y`, `null` or `~` in any case, `1_000`, `12:30`. A single or double quoted value keeps its quotes.
- An added field goes on the line after the last field of its mapping, at the same indentation. An added list item goes before the next item that stays, above the comments on lines of their own just above that item, or after the last one, with the `-` where the list has it. A new list under a key uses the indentation of the file's first block list (two spaces if there is none).
- A removed field or item takes its lines: a comment at the end of one of them, and a comment on a line of its own between them, go with it. A comment on a line of its own outside those lines stays, also one just above the removed field or item.
- A flow collection on one line is written again on that line, in flow style. An empty one (`[]`, `{}`) that gets items becomes a block collection under its key; a comment after it stays on the key's line.
- The edited text is parsed again, and must give exactly the intended object, or the write is refused with `NotEditable::Unverified`.

**Refused** (`NotEditable`, with the field as a JSON Pointer): a flow
collection over several lines (`FlowOverLines`), a block scalar with `|` or
`>` (`BlockText`), a new order of a list's items (`Reorder`), removing the
first field of a list item, which is on the line of its `-` (`FirstField`),
and a value written in a form the edit does not handle, such as an item on
the line after its `-` (`Shape`). The person makes such a change by hand.

**A new file** has block style, two spaces of indentation, and this order of
fields: `schema`, `kind`, `id`, `name`, `type`, `category`, `platform`,
`version`, `model`, `serial`, `status`, `description`, `location`, `parent`,
`address`, `tags`, `defaults`, `access`, `links`. A link: `relation`,
`space`, `resource`. An access entry: `id`, `label`,
`protocol`, `host`, `port`, `url`, `route`, `connector`, `emergency`,
`login`. Defaults: `ssh`, `rdp`, `winbox`, `web`, `sftp`, `telnet`, `vnc`.
A login: `account`, `user`, `slot`, `method`, `secret`, `key`; a reference:
`provider` first. The same order places several fields added at once.

### What remains

The race between the last check and the replace, other computers, and what a
rename does not keep are the same as for notes
([What remains](writing-notes.md#what-remains)). In a git working tree, a
write is refused during a merge, rebase, cherry-pick or revert, and when the
file has conflict markers.
