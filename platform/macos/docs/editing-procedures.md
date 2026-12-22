# macOS: creating and editing procedures

Part of [Leyline for macOS](../README.md).

## Creating and editing procedures

A person creates a procedure, changes its front matter in a form and its
text in the note editor, renames or moves it, and deletes it (issue #98).
The core writes the file and decides what is allowed
([core: Writing procedures](../../../core/docs/writing-objects.md#writing-procedures)).

- **New Procedure…** is in the File menu, in a space's context menu in the
  sidebar, on a space's overview under Procedures, and as **New Procedure
  for “name”…** on a resource's page. A sheet asks for the space (or the
  shared procedures), the title, the effect, who looks after it, and the platforms
  and resources it applies to. From a resource's page the resource is
  chosen already. A resource without an id has its platform chosen instead.
  **Create** saves the file at once, as New Note does: the title as a
  level-1 heading and the five sections that the check expects, so the new
  procedure has no `procedure-missing-section`. Its text then opens in the
  editor, after the first section's heading.
- **The front matter is a form**, never YAML: **Edit Details…** in the
  procedure's bar, or File › Edit Procedure Details…, opens the same sheet.
  The effect is a pop-up of the schema's values. A new procedure has none
  until one is chosen: **Create** stays off and the sheet says why, so that no
  procedure claims to only read by default. Who looks after it is free text, and
  platforms and resources are chosen from the workspace. A procedure of a
  space lists only that space's resources, and a shared one lists every
  space's. Every other field of the front matter stays as it is, and the
  file changes by a minimal edit. Errors that the check finds in the result
  are listed in the sheet, which stays open.
- **The text** after the front matter is edited with **Edit** in the bar, or
  File › Edit Procedure, in the styled note editor
  ([Editing notes](editing-notes.md#editing-notes)): Save, Cancel, drafts,
  conflicts and the check for secrets work as for a note. While editing, a
  line above the text says that section headings keep their English words
  (`## Steps`), because the check reads them. The interface around them is
  in English or Polish.
- **Rename or Move…** (the folder button, or File › Rename or Move…) asks
  for a file name and a space, or the shared procedures. The procedure keeps
  its id. One that names resources of its space cannot move to another
  space, and the alert says why. Links in notes to the old file are listed
  among the links to fix. Not in a `.leyline` file, as for notes.
- **Delete** (the trash button, or File › Move to Trash) goes through the
  deletion of objects ([Deleting](editing-objects.md#editing-spaces-locations-and-resources)):
  one confirmation lists what names the procedure, here the procedures that
  extend a shared one, which are cleared in the same change. In a folder the
  file goes to the Trash. In a `.leyline` file it is gone for good, and the
  confirmation says so. Edit › Undo puts it back while the app runs.
- **A procedure that does not pass its checks** is shown for reading only,
  and its bar says to fix it in another editor first.

HIG guidelines applied (local copy, release 2026-09-27): Sheets (a short,
focused task with Cancel and a default button), Menus (every command in the
File menu, dimmed with a reason where it cannot run), Context menus (only
the items that can run), Alerts (Delete is destructive and never the
default) and Toggles (checkboxes for the platforms and resources).

## Driving procedures (Debug builds only)

`scripts/ui.sh` has `procedure-new`, `procedure-new-for <resource file>`,
`procedure-details`, `procedure-move`, `procedure-delete`,
`procedure-state`, and for the open sheet `procedure-form`,
`procedure-set title|owner|effect|space|platform|resource <value>`,
`procedure-save` and `procedure-cancel`. The log names fields and paths,
never field values. Identifiers: `procedure.details`, `procedure.sheet`,
`procedure.space`, `procedure.title`, `procedure.effect`,
`procedure.owner`, `procedure.platform.<name>`, `procedure.resource.<id>`,
`procedure.save`, `procedure.cancel`, `procedure.problems`,
`resource.newProcedure`, `overview.newProcedure` and
`sidebar.newProcedure`.

`scripts/ui-procedures.sh [en|pl]` is the GUI loop test: a new procedure
from a resource's page, its text edited and saved, Edit Details…, New
Procedure… in a space's context menu, a rename, and a deletion with Undo,
with snapshots of the sheet, the editor and the confirmation.
