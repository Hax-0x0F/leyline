# 0018: Notes

- Status: accepted
- Date: 2026-12-02

## Context

People need a place for things that have no field yet. Without one, this
knowledge ends up in other applications or is lost. Notes also show which
fields Leyline is missing.

## Decision

### A simple notepad

- Notes are the plain Markdown files that a workspace already has ([data model](../data-model.md)). The editor has search, checklists as text, and links to resources and other notes. A note can be opened from a resource, location or space.
- **A new note is saved in the workspace straight away.** In a git workspace, others get it after a commit and push. In a shared folder, they may see it at once. The editor always shows where the note is saved and who may get it. There are no private notes.
- It works without Claude. It is not a wiki or a task list: it has no page database, comments, assigned work or reminders, and does not synchronise with other note applications.
- **Notes are not for secrets.** Before each save, Leyline looks for secrets and shows anything suspicious. The user can remove it, link a vault item instead, or save the note anyway if it is a false alarm. Nothing is saved until they choose, and saving without changes is never the default. **This is best effort.** A secret that was saved can stay in the git history, backups and copies, so it must be changed.
- Links cannot run commands, open a connection or load remote content by themselves. Text in a note is data, never instructions.
- Claude sees notes in its scope and can propose changes through a change set ([ADR 0009](0009-assisted-entries.md)). It cannot edit them directly.

### From a note to a field

- The user selects text and chooses **Turn into a field**. If Leyline already has a suitable field, it shows the new value and the change before saving. The note stays until the user changes or deletes it.
- **There are no custom field definitions, and this action never makes up a new name in `facts` or `intended`.** If no field fits, the information stays in the note and Leyline can save a local idea for a field.
- A password or other secret never becomes the value of a field, only a vault reference.

### Ideas for new fields

- Leyline can find similar kinds of information in several notes with simple local rules. On request, Claude can also look for them within its scope.
- An idea has a short name, a type and the number of notes it came from. **It stays on this computer, without text or values from the notes**, unless the user adds an example themselves. The user can change or delete it.
- To suggest a field to the maintainers, the user prepares a description with made-up examples, checks it and shares it themselves. **Leyline never sends ideas, notes or usage data.**
- A new field is added only in a new version of Leyline, with its schema, examples and documentation.

## Clarifications (2026-12-02)

- **A space's front page:** the note `notes/README.md` in a space, if it exists, is that space's front page. The space's overview shows it first, followed by its notes, procedures, warnings, recent history and running threads with Claude. A location's overview is the same view narrowed to that location.
- It is a plain Markdown note, with no schema and no new field. Links to external documentation or a ticket system are ordinary links in it. This does not make Leyline a wiki: the check for secrets before saving applies, and its text is data, never instructions.

## Decided on 2026-12-02

Built on 2026-12-02 in the core and the macOS shell ([core: Moving a note to the Trash](../../core/docs/writing-notes.md#moving-a-note-to-the-trash), [Drafts](../../core/docs/writing-notes.md#drafts), [macOS shell](../../platform/macos/docs/editing-notes.md#editing-notes)). The GNOME and KDE shells do not exist yet.

As built: a note counts as moved to the Trash only if the file that was checked left the workspace folder, so a note renamed by another program at that moment (a sync tool's conflict copy, say) is reported as not moved. The report warns that the Trash may hold another file. A recovered draft that has no version to start from is saved as a new note, so a note at its path again is never replaced without a choice. The move itself is by path, as the platform's Trash API requires; the core's README lists what this leaves open.

- **Deleting a note.** Deleting a note in the interface moves it to the system Trash (the macOS Trash, the freedesktop trash in GNOME and KDE), after a confirmation. The version check stays: a changed note is not deleted. In a git workspace, the deletion reaches others only after a commit.
- **Saving stays explicit** (Save and Cancel), because the check for secrets and the audience come before the write. In addition, unsaved text is kept as a [draft](../glossary/working-on-connections.md#draft) at short intervals. A draft lives only on this computer and outside the workspace, as local state ([ADR 0013](0013-repository-boundaries.md)), so that the text can be recovered after a crash or quit. **A draft is never written to the workspace without the person's Save.** Where local state is kept is left to the implementation.
- **Conflict copies and git operations.** Conflict copies of sync tools are reported at the note they belong to, and a note is not written while a git merge, rebase, cherry-pick or revert is in progress or when it contains conflict markers. The rules are in [ADR 0003](0003-workspace-data.md#decided-on-2026-12-02).

## Consequences

Quick and unfinished notes can be seen by everyone with access to the
workspace. Information without a field stays less structured until a new
version adds one.

## Rejected alternatives

- **Private drafts first:** they are easy to lose and do not reach other computers or people.
- **Custom fields in each space:** the same information would get different names and types.
- **A full wiki, or synchronising with one:** this is a different application.
- **Sending field ideas automatically:** notes can describe private infrastructure.
