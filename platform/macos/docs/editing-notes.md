# macOS: editing notes

Part of [Leyline for macOS](../README.md).

## Editing notes

A note (and a space's front page) can be edited as plain Markdown text in its
reading tab. The core does the writing and decides what is allowed
([core: Writing notes](../../../core/docs/writing-notes.md#writing-notes)).

This page describes what is built. [ADR 0032](../../../docs/adr/0032-note-editor-in-place.md)
(2026-12-15) changes it: a note will open straight in the editor, with the
markers hidden away from the cursor and a table drawn as a grid.

- **Where it is saved:** a bar above the note says where the file is, in one
  line (`File: spaces/lab/notes/backups.md`). Who gets it is the line's help tag,
  and while the note is edited the bar says it in a second line: in a git
  working tree, others once the changes are sent, and in a plain folder, anyone with
  access may see it at once (ADR 0018). When the
  repository's `.git` is in a folder above the workspace, git may ignore
  the folder, so the bar says both. In a workspace
  that cannot be written, such as one with a newer schema, the bar says why,
  and there is no Edit. Procedures have no bar: only notes are edited.
- **Edit, Save, Cancel:** **Edit** (or File › Edit Note) shows the text in an
  editor in the same reading column, with undo and find, and
  without smart quotes, dashes or text replacement, so Markdown stays as
  typed. **Save** (⌘S) saves. **Cancel** (or Esc) stops editing, and asks
  before it discards changes. While there are unsaved changes, the tab's
  close button and the window's close button have a dot, and the subtitle
  says "Edited". The tab keeps its kind's symbol.
- **Styled as you type** (issue #95): the editor shows the Markdown as text,
  styled, not as a preview. Body text is in the system font. Headings are
  larger and bold. Emphasis, strikethrough, inline code, code blocks and
  links are styled. A quote is marked by its dimmed `>` and keeps the text
  colour, which is dark enough to read. A ticked box is in the text colour and
  an open one is dimmed, so the box does not look like a link. The markers (`#`, `**`, `` ` ``, `[ ]`, the brackets and
  destination of a link) stay in the text, dimmed. Fonts are the system's text
  styles and colours are semantic ones, so Dark Mode follows
  (HIG, *Typography* and *Dark Mode*).
  - **Nothing is rewritten.** Styling only sets attributes. The saved file is
    byte for byte what was typed, and opening a note for editing does not mark
    it as changed.
  - **Not closed yet means not styled yet.** `**bold` gets its style when the
    closing `**` is typed. A link that Leyline does not open (`file:`, `ssh:`,
    a path that is neither a note nor an object) and an image are plain text.
  - **Obsidian's own syntax stays plain:** `==highlight==`, `%% comment %%`,
    `[[wikilinks]]` and `^block` ids are not styled, because GitHub and Gitea
    show them as plain characters (issue #95, 2026-12-14).
  - **A checklist box is a click away.** A click on `[ ]` or `[x]` at the start
    of a list item ticks or unticks it. It changes one character and is one
    step of Undo. Any other click places the caret.
  - **Only the paragraph you edit is restyled** on each key press. Fenced
    code is the exception: the lines below a fence change with it, up to the
    point where their state is the same again. The first styling of a note
    reads every paragraph once. A line longer than 4,000 UTF-16 units gets
    block styling only.
  - **Where it lives:** `NoteStyle` in `LeylineKit` reads one line and gives
    ranges and roles, and `NoteStyler` paints them on a text storage. A view that
    shows another Markdown document, such as a procedure, can use both.
- **New Note…** (⌘N) asks for a space, preset from the active tab, and a
  title. The note is saved at once, named after the title, with the title as
  its heading, and opens for editing.
- **Secrets:** before each save the core looks for text that looks like a
  secret. An alert lists the lines and what each looks like, never the text.
  **Keep Editing** is the default, and **Save Anyway** saves only after that
  choice. This is best effort.
- **Conflicts:** a save names the version that editing started from. If the
  note changed on disk, the alert offers **Save My Text as a Copy** (the
  default: a new note next to it, which opens in its own tab, while this tab
  shows the note on disk), **Keep Editing**, or **Reload and Discard My
  Changes**. If the note was removed: **Save Again**, **Keep Editing** or
  **Discard My Changes**. If a file with the note's name, or a note with a
  similar name, appeared: **Save My Text as a Copy**, **Keep Editing** or
  **Discard My Changes**, with its own text for each. Escape chooses
  **Keep Editing**, here and when Cancel asks to discard changes, where
  no button is the default. A title that reads as a sync tool's conflict
  copy gets a `-` in its file name (`conflicted-copy`), so the note is
  read as a note. Nothing is
  overwritten, and the person's text is never dropped without a choice. In
  one rare race the text is saved after all and the other version is kept
  in a file: the alert says that the text was saved and names the file.
- **Protected notes:** a note which is read-only or locked is not saved, and the
  alert says which, and where to change it in the Finder.
- **Unsaved changes:** closing a tab asks **Save**, **Cancel** or **Don't
  Save**. Closing a workspace, closing the window and quitting ask too. With
  several notes, **Review Changes…** asks about each.
- Saves run one at a time, off the main thread. The editor takes no typing
  while its save runs. If its text differs from what was saved anyway, it
  stays in edit mode, based on the version that was written. Closing a tab,
  the window or the app waits for a running save before it asks. After a save, every tab of
  the workspace, the sidebar and the check show the workspace read again, and a
  note which is being edited in another tab keeps its text.
- Strings of the editor are in their own catalogue,
  [Notes.xcstrings](../Sources/Leyline/Resources/Notes.xcstrings), so other work
  can add strings to Localizable.xcstrings without touching them.
- Explicit saving is used, rather than the autosave that the HIG prefers,
  because a note must pass the check for secrets and reach others only after
  the person chooses (ADR 0018).
- **Drafts:** while a note is edited, its unsaved text is kept as a draft
  about two seconds after a change, off the main thread, in
  `~/Library/Application Support/<bundle id>/Drafts`: on this computer
  only, readable only by the user, left out of backups, and never in the
  workspace, which the core enforces
  ([core: Drafts](../../../core/docs/writing-notes.md#drafts)). Save, Cancel, Don't Save and
  Move to Trash remove it. After a crash or a forced quit, opening the
  workspace again opens each note with a draft in the editor, with the text
  not saved and a line that says when it was kept. Save writes it (based on
  the version it was kept from, so a note which changed since is a conflict),
  Cancel discards it. A draft that has no version to start from (it was
  kept after its note was removed) is saved as a new note, so a note which
  is at its path again gives the usual conflict, and the line says so. A
  draft of a note which is gone asks: **Save as New Note**, **Keep for
  Later** (Escape) or **Discard**. If the text looks like it holds a secret,
  the alert lists the lines and kinds, and Cancel keeps the draft. After
  either choice, drafts of a note at that path are kept as usual. Drafts
  of notes that cannot be edited now (a workspace that opens read-only, a
  protected note) stay on disk, and one alert names them. If drafts cannot
  be kept at all (the drafts folder cannot be opened), the editor says so
  under its bar. Drafts of a workspace whose folder was moved or renamed
  are not found ([core: Drafts](../../../core/docs/writing-notes.md#drafts)). A Debug
  build takes `--drafts <folder>` instead.
- **Undo while editing** is the editor's own: typing, a tick and an inserted
  link are undone on a stack that belongs to the editor view, never on the
  window's. Each editing session has a new one, and Save, Cancel, closing
  the tab and moving the note to the Trash drop it. On the window's stack
  they outlived the editor, and Undo of a delete or a move, run after a
  note was edited, sent a message to a text view that was gone (the crash
  of the v0.5.0 walk). A text view does not answer Edit › Undo and Redo
  itself, the window does, with its own stack, so the editor answers
  `undo:` and `redo:` while it has the focus. Edit › Undo then undoes typing,
  and the window's moves and deletions otherwise. After a note goes to the
  Trash, ⌘Z runs the window's previous action, named in the menu, if there
  is one, and it never puts the note back.
- **Move to Trash** (File menu, ⌘⌫, or the trash button in the bar) asks
  first, then moves the note to the macOS Trash, from where the Finder can
  put it back. The alert says that Undo does not bring it back, and its
  button is styled as destructive, as every delete is. It works while the note is not being edited, so ⌘⌫ never
  leaves the editor. The core checks the note before the move and the same
  file after it ([core: Moving a note to the Trash](../../../core/docs/writing-notes.md#moving-a-note-to-the-trash)):
  a note which changed since it was read, or while the confirmation was
  open, is not moved, and the alert says that nothing was moved. One that
  changed during the move has its text put back, and the alert says so. If
  another file was moved, the alert says to look in the Trash. If another
  program renamed the note in the workspace at the same moment (a sync
  tool's conflict copy), the alert names its new name, says it was not
  moved, and that another file may be in the Trash. In a folder nothing
  is deleted for good. In a `.leyline` file the command is Delete Note…
  and it is final, as a file has no Trash. The note then stays only in the
  file's backups on this computer
  ([Editing `.leyline` files](editing-leyline-files.md#editing-leyline-files)). The move is by path. What that leaves open, and File
  Provider folders, are in the core's README.
- **Changes waiting to be combined:** the note says that notes are not saved
  until then, with **Combine…**, which opens the merge sheet
  ([git workspaces](git-workspaces.md)). **More › Info** has **Sync Details**
  in a workspace that syncs.
- **Conflict copies:** a note with a sync tool's conflict copy (Syncthing,
  Dropbox) has a warning under its bar that names the copy. The copy is not
  listed as a note, but the check report lists it. Nothing is merged or deleted.
- **Git operations:** while a merge, rebase, cherry-pick or revert is in
  progress in the workspace's repository, the bar warns, and Save, New Note
  and Move to Trash are refused with a message that names the operation. A
  note with conflict markers, on disk or in the text, is not saved either.
  Reading works as usual.

## Links in notes

Links follow [ADR 0018](../../../docs/adr/0018-notes.md#decided-on-2026-12-04-links)
and [core: Links in notes](../../../core/docs/note-links.md#links-in-notes).
In the file they are ordinary relative Markdown links, so the note reads and
links well in another editor. The core finds and resolves them, and the shell
shows, asks and saves.

- **Reading:** an object link or a note link, in a note and in a front page,
  is clickable. A click opens a tab and never connects: a resource opens with
  the access entry selected (a gone entry opens the resource, and the notice
  says so), a procedure, space or location opens its own view, a note opens
  in its own tab. A route, network or event has no view yet: an alert says
  so. How a link is tied to the core's: before the text is parsed, the
  destination of each object and note link is replaced by a marker with a
  random scheme, so the rendered text and the core's links match one to one.
  A note cannot forge a marker. Reference-style links are not clickable.
- **In the editor:** a link to an object or a note, and a web or mail
  address, is styled as a link, but a plain click only places the caret.
  **Command-click** opens it. The core reads the links of the text as it is
  in the editor, including text that is not saved, so a link typed a moment
  ago works. It opens the same tab as in reading, or shows the address of a
  web link first, and never connects. The editor does not mark broken or
  out-of-date links as it is typed: Command-click shows the usual menu for a
  broken link, and the note's tab lists the links to fix once it is saved.
- **Out-of-date path** ([glossary](../../../docs/glossary/working-on-connections.md#out-of-date-path)):
  the link opens its object, the text is followed by "(path out of date)",
  the object's tab shows a notice with **Fix Path…**, and the note's tab has
  a line with **Fix Paths…**.
- **Broken link** ([glossary](../../../docs/glossary/working-on-connections.md#broken-link)):
  the text is struck through and followed by "(broken link)", so colour is not
  the only sign. A click opens a menu with the reason and the core's
  suggestions (notes with the same file name). A choice shows the change.
- **Every fix** shows each change (note, line, destination before and after)
  and is saved only after **Fix Links**. Cancel is the Escape button. Suspected
  secrets are listed per note, with Cancel as the default, and **Save Anyway**
  resends the set only on that choice. A note which could not be saved (changed
  on disk) is named afterwards and stays in the list of links to fix. A fix is
  saved through the same one-at-a-time writer as a note, and the workspace read
  again replaces the open one.
- **Insert Link…** (Edit menu and the editor's context menu, only while
  editing) opens Open Quickly for this workspace: a resource, one of its
  access entries, or a note. It writes the core's `markdown_link` at the
  selection. A one-line selection becomes the link text, and a selection over
  several lines is kept, with the link after it. When the character before
  the link is not whitespace, a space goes before it, so a link after
  "first." does not run into the word. At the start of the text or after a
  space or line break nothing is added. Undo takes it back. It has no
  shortcut, because ⌘K is Open Quickly.
- **Rename or Move…** (File menu, or the folder button in a note's bar, but not
  while the note is edited) asks for a file name and a folder, then shows the
  core's proposal: the note's own links that change for its new folder, the
  notes that link to it with each change, the procedures that link to it and
  cannot be fixed, and notes that are open with unsaved changes in another tab
  (saving them afterwards reports a conflict). **Move and Fix Links** is the
  default, **Move Only** leaves every link as it is (some break and are listed),
  Cancel is the Escape button. The tab follows the note, so it does not close,
  and a draft of the note moves with it.
- **Links to Fix** (View menu, the link in a note's bar and in a broken
  link's menu) is a window of its own, like the check report, and not a part
  of it: the core's check does not read note links, and the report is fixed
  while this list changes with every fix. It lists, by note, every broken
  link and out-of-date path with its line, and fixes them as above.

## Driving the editor in the Debug app

The Debug bridge ([driving the Debug app](debug-driving.md)) drives notes, in Debug builds only.

- **Clicks in the note editor:** `ui.sh editor-tick <n>` ticks or unticks
  checklist box `n` (from 0, in the order of the text) as a click on it does,
  and `editor-command-click <n>` follows link `n` (from 0, as the core reads
  the links of the text now) as Command-click does. Both answer with what
  they did: `ticked=` and the box as it is now, or `followed=` and the
  selected tab. `editor-click box|link <n> [command]` is a click itself: a
  mouse-down event at the middle of the box or the link's label, delivered
  to the editor's `mouseDown`, so the hit test (the character under the
  pointer, not the nearest insertion point) runs. **It is not a click from
  outside the app:** `uitool` never posts mouse events, and with `--ui-test`
  the app's windows lie under the windows of other apps, so a click at screen
  coordinates would reach whatever is on top. The editor needs `edit` first.
  A click that hits no box is a plain click: it places the caret and writes
  nothing. `ui.sh ssh-resize <width> <height>` sets the window's content
  size for any tab, so a snapshot shows the whole note.
- **Links in notes:** `ui.sh links` lists the selected note's links as the
  core resolved them (line, form, what a click does, mark), `link-click <n>`
  follows link `n` (not a broken one: its menu waits for the pointer),
  `insert-link resource|access|note <file or path> [access]` inserts a link
  at the end of the text being edited (also when the caret is there: the range
  is clamped, not intersected, so it never lands at offset 0. A space goes
  before it after a character that is not whitespace, as in the menu), `fix-paths` asks to fix the note's
  out-of-date paths, `links-window` opens the list of links to fix, and
  `move-note` starts Rename or Move…, whose file name field `alert-field`
  fills. The dialog says that only the file name and folder change, so a
  note keeps the title of its heading.
  Identifiers: `note.links`, `note.links.fix`, `note.links.list`,
  `note.move`, `links.notice`, `links.changes`, `links.list`, `links.window`,
  `moveNote.name` and `moveNote.folder`.
- **The notes loop test,** `scripts/ui-notes.sh`, copies the example
  workspace to `.build/ui/notes-test`, launches the app in English, and
  checks the files on disk while it edits and saves a note, makes a conflict
  and saves a copy, refuses a suspected secret, creates a note, closes a tab
  with unsaved changes, moves a note to the Trash, refuses to move a note
  that changed on disk, kills the app while a draft is kept and checks that
  it is recovered and written only by Save, and closes the window with
  unsaved changes. Its step 11 opens a styled note (headings, a checklist,
links, a code block, Obsidian syntax) for editing in English and Polish, in
light and dark mode, saves `snapshot --window` frames, checks that it is not
dirty and the file is unchanged, ticks a box and clicks one, clicks a link
without Command (nothing happens), types, saves and compares the file byte
for byte, then follows the note's link to a resource with Command-click, by
the bridge's call and by the event. Its step 10 also follows a link, shows an out-of-date path
  and a broken link, fixes them only after a confirmation, renames a note and
  checks that the links to it were fixed, and inserts a link. Its drafts go to `.build/ui/notes-test/drafts`. macOS
  protects the Trash, so the note which the test moves there may stay in it. It stops an earlier Debug app of
  this checkout first. It prints `PASS: editing notes` when every step
  passed.
