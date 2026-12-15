# 0032: A note opens in its editor, with markers hidden away from the cursor

- Status: accepted
- Date: 2026-12-15
- Amends: [0018](0018-notes.md) (how a note is shown and edited)

## Context

Since issue #95 (decided on 2026-12-11) a note has two views in the macOS shell. It opens in a reading tab that draws the Markdown. **Edit** then shows the text in an editor in the same column, where headings, emphasis and links are styled as they are typed and the markers (`#`, `**`, link brackets) stay in the text, dimmed ([macOS: editing notes](../../platform/macos/docs/editing-notes.md#editing-notes)).

On 2026-12-15 the user opened v0.5.0 on a workspace with many notes written by a script, and called the note view bad. Two faults were in the reading view: a long table cell wraps under the other columns, and an HTML comment is shown as text (issue #111). In the editor a table stays plain source (issue #104). The user asked for one place to read and write a note.

Obsidian's pages were read on 2026-12-15 for comparison; the application itself was not tried.

- [Views and editing mode](https://obsidian.md/help/edit-and-read): a Reading view and an Editing view, and two editing modes, Live Preview and Source mode. Live Preview is the default. It "shows formatted text inline while hiding most Markdown syntax. When your cursor enters formatted content, the underlying syntax becomes visible for editing."
- Changelog, [desktop 1.5.4](https://obsidian.md/changelog/2024-02-06-desktop-v1.5.4/) (2024-02-06): "Tables are now automatically formatted as you type." The table editor came in desktop 1.5.0 (2023-11-20), read from the changelog's list of versions.

Whether that formatting changes a table the person did not edit was not checked. Leyline's own rule since #95 is that showing a note never rewrites it.

## Decision

Decided by the user on 2026-12-15. It replaces the decision of 2026-12-11 in #95.

1. **A note opens straight in the editor.** Notes have no separate reading view, and a note has no Edit command.
2. **Markdown markers are hidden.** They show only on the line where the cursor is.
3. **A table is drawn as a grid.** Leyline does not rewrite a table's source unless the person changed a cell. A file that nobody edited stays byte for byte as it was.

What stays from [ADR 0018](0018-notes.md) and #95:

- Saving is explicit. The check for secrets, the line that says where the note is saved, drafts and conflicts work as before. Opening a note does not mark it as changed and writes nothing.
- Syntax that only Obsidian understands (`==highlight==`, `%% comment %%`, `[[wikilinks]]`, `^block` ids) stays plain and as typed.
- A link runs nothing by itself.

Not decided yet:

- **Procedures.** Their text is edited in the same editor, below a form for the front matter. Whether a procedure also opens in the editor waits for the user.
- **How far a cell edit reaches.** The decision allows a rewrite when a cell changed. Whether it touches only that cell, or also the padding that aligns its column in the source, is open. The first keeps the change in git to one line.

## Consequences

- One view of a note is built, tested and checked for accessibility (issue #80). The table and HTML comment points of #111 and the table point of #104 are answered here.
- A line changes its width when the cursor enters or leaves it, because its markers appear and go. The layout stability test of `apple-ui-check` has to cover moving the cursor between lines.
- A grid inside a text view needs its own layout code, and cells that wrap inside their column.
- A workspace that cannot be written has no reading view to fall back on, so the editor shows its notes and takes no edits.
- The promise in point 3 needs a test: opening and closing a note with a table leaves the file unchanged.
- Move to Trash works today only while a note is not being edited. With no such state, its rule has to be set again in the issue that builds this.

Revisit if hiding markers cannot be made stable while typing, or if a cell edit cannot be kept from rewriting the rest of its table.

## Rejected alternatives

Offered to the user on 2026-12-15 with the one chosen.

- **Keep both views and fix the reading view:** a note keeps two renderings to maintain, and a table still shows as source while it is edited.
- **Open a note straight in the editor of #95:** the markers stay visible on every line, and a table stays source.
- **An editor that shows no Markdown at all:** it would write the file from its own model of the text, so a save could change lines the person did not touch.
