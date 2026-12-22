# Core: links in notes

Part of [Leyline core](../README.md).

## Links in notes

Notes link to objects and to other notes with ordinary relative Markdown
links, so a workspace stays readable in another editor and in a Git server's
file view ([ADR 0018](../../docs/adr/0018-notes.md#decided-on-2026-12-04-links)).
The core finds these links, resolves them, writes new ones, and proposes
fixes. A shell shows each proposal, and only the person's confirmation saves
it.

```rust
let links = workspace.links("spaces/lab/notes/backups.md").unwrap_or_default();
for link in links.iter().filter(|l| l.needs_fix()) {
    println!("line {}: {:?}", link.link.line, link.state);
}
let edit = workspace.propose_stale_fixes("spaces/lab/notes/backups.md");
// After the person confirms:
// workspace.save_link_edits(&folder, &[edit], SecretCheck::Look, &limits)?;
```

### Finding links

`note_links(text)` reads the links of a note's text, in the order they
start, with the byte range of the whole link and of its destination, and
the line. It reads:

- inline links such as `[text](https://example.com/ "title")`, with a destination in `<>` or with balanced parentheses, and images (`!` before the link), which are never loaded.
- reference links `[text][label]`, `[label][]` and `[label]`, and their definitions `[label]: destination` on one line. A use shares its destination's range with the definition, so a fix changes the definition once.
- autolinks `<https://…>` and `<name@example.com>`.

Links in code spans, fenced code and indented code are left out. A link
in a list item's indented paragraph is read. The same text after a blank
line outside a list is indented code. Backslash escapes count. A note with
more than `MAX_LINKS` (10 000) links has the rest left out.

This is a small reader of CommonMark's link forms, not a full Markdown
parser. It does not read inline HTML, HTML blocks, entity references such
as `&amp;` in a destination, definitions over several lines, or code
fences inside block quotes, where links are still found. Bare addresses
without `<>` are not links here. A destination or title longer than
2 048 bytes, or a label longer than 999, is not a link, so a hostile note
is read in about linear time.

### What a link names

The destination is read without opening anything (`LinkTarget`):

- **An object:** a relative path whose fragment is `id=<uuid>`, or `id=<uuid>&access=<access id>` in either order. The id is a lowercase UUID, and the access id is the access entry's `id`, which the schema makes a slug such as `ssh`. Any other key, or a key twice, makes it no object link.
- **A note:** a relative path ending in `.md`, with no id. A fragment, such as a heading, is kept as written and never checked, because links to headings are not promised.
- **Web and mail:** `http`, `https` and `mailto:` links, and e-mail autolinks.
- **Other:** another scheme (`file:`, `ssh:` and so on), `//host` links, a link within the note (`#…`), a path with a query, a file that is not `.md`, and text whose `%XX` escapes are not UTF-8 or hold a NUL.

The path is `%XX`-decoded, so `Backups%20old.md` names `Backups old.md`.

### Resolving

`Workspace::links(note)` and `Workspace::resolve_links(note, text)`, for
unsaved text, resolve each link against **the workspace in memory**
(`LinkState`). Nothing on disk is read, so a link cannot reach a file
that reading the workspace did not read: a path through a symbolic link
leads nowhere, because reading never follows links.

- **An object** is found by its id, wherever its file is now. If the link's path does not lead to that file, `stale` holds the fixed destination. An access id that the resource no longer has sets `access_missing`, and the resource opens instead. No object with the id, or several, is broken (`NoObject`, `SeveralObjects`).
- **A note** is found by its path: a note or procedure file that was read there. Otherwise it is broken (`NoFile`), with suggestions: notes with the same file name, also in another case or Unicode form, the note's own space first, at most `MAX_SUGGESTIONS` (20). In a git workspace, `note_suggestions(note, missing, Some(&git))` first offers the rename of the missing file, as git recorded it ([Git: rename suggestions](git.md#rename-suggestions)). It runs git, so a shell calls it off its main thread, while `LinkState` keeps reading only memory.
- **A path that leaves the workspace** is broken (`OutsideWorkspace`): an absolute path, or `..` above the workspace folder. `..` up to the workspace's own top folder is inside it.
- Web, mail and other links are `NotResolved`. Leyline opens no link by itself: a shell opens an object's details or a note, and shows a web address before it goes to the browser.

`Workspace::links_to_fix()` lists, for every note, the links that are
broken or whose path is out of date (`ResolvedLink::needs_fix`).

### Writing a link

`note_link(from, to)` and `object_link(from, object_path, id, access)` give
a destination relative to the note at `from`. `Workspace::link_to_object`
finds the object's file by its id and refuses an access id that the
resource does not have. `markdown_link(text, destination)` makes the whole
inline link, escaping `\`, `[` and `]` in the text.

A space is written `%20`. So are characters that would end the destination
or change how it is read: `%`, `#`, `?`, `(`, `)`, `<`, `>`, `[`, `]`, `\`,
`` ` ``, `"`, `'`, `:`, `&`, other white space and control characters.
Other characters, Polish letters among them, stay as they are. A written
link reads back as the same target.

### Proposals and saving

A proposal (`LinkEdit`) is the whole new text of one note, the version it
was made from, and each destination that changes, with its line, before and
after. Making one writes nothing.

- `propose_stale_fixes(note)` fixes every out-of-date path to an object in a note.
- `propose_link_fix(note, destination_start, to)` points the note link whose destination starts at that byte to the note at `to`, such as a suggestion. The fragment is kept.
- `save_link_edits(folder, edits, secrets, limits)` saves the edits that the person confirmed.

Each note is saved as an ordinary save ([Writing notes](writing-notes.md#how-a-note-is-written)):
its version is checked, and a note changed since the proposal is a
conflict, while the others are saved (`EditsSaved::failed`). Before any
write, the whole set is refused if the workspace cannot be written, a git
operation is in progress, or, with `SecretCheck::Look`, a text looks like it
holds a secret (`LinkSaveError::SuspectedSecrets`, by note, line and kind).
Conflict markers are refused as for any save. Only a person's choice sends
the set again with `SecretCheck::Accepted`.

### Renaming or moving a note

`propose_note_move(from, to, limits)` checks both paths (`to` follows the
rules for a new note's name) and returns a `NoteMove`:

- `edits`: every other note with a link to the note, with those links pointed at `to`. Their fragments are kept, and links in code stay as they are.
- `own`: the note's own text with its relative note and object links fixed for its new folder, and its links to itself. In the same folder, only links to itself change.
- `unfixed`: procedures that link to the note. Leyline does not write procedures, so their links will break, and the shell says so.

`move_note(folder, plan, secrets, limits)` runs after the person confirms:
the checks of `save_link_edits` for the whole plan, then the move, then
`own` saved at `to`, then each edit. A shell that moves without fixing
links leaves `own` and `edits` out.

The move is one rename that never replaces a file (`RENAME_EXCL` on macOS,
`RENAME_NOREPLACE` on Linux, and elsewhere the new path is checked just before
a plain rename). Before it, the note must still be the version that was
read, have no conflict markers in a git working tree, and not be read-only
or locked, as for a delete. Missing folders at `to` are made, and removed
if the move fails. After it, the moved file is read: if another program
changed it in the meantime, it is moved back and the move is a `Changed`
conflict.

### Limits

- **Renames outside Leyline:** outside git, or without a chosen git, a broken link gets suggestions only from notes with the same file name. A rename that was never committed, or that git does not detect as one (a file changed too much), is not found.
- **Saving is not one step.** The move and each note are written one after another. If a later save fails, the earlier ones stay, and the links left behind are listed again by `links_to_fix`.
- **A rename that changes only case** (`backups.md` to `Backups.md`) is refused as a similar name, as for a new note.
- **Links to other files** (`Other`), such as pictures, are neither resolved nor moved with a note.
- **Drafts** of a moved note stay under its old path, and the shell moves or removes them.
- **Procedures** are read for links when a note moves, but never written.
