# macOS: editing notes

Part of [Leyline for macOS](../README.md).

## Editing notes

A note (and a space's front page) can be edited as plain Markdown text in its
reading tab. The core does the writing and decides what is allowed
([core: Writing notes](../../../core/docs/writing-notes.md#writing-notes)).

- **Where it is saved:** a bar above the note says where it is saved and who
  gets it: in a git working tree, others after a commit and push; in a plain
  folder, anyone with access may see it at once (ADR 0018). When the
  repository's `.git` is in a folder above the workspace, git may ignore
  the folder, so the bar says both. In a workspace
  that cannot be written, such as one with a newer schema, the bar says why,
  and there is no Edit. Procedures have no bar: only notes are edited.
- **Edit, Save, Cancel:** **Edit** (or File › Edit Note) shows the text in an
  editor in the same reading column, with undo and find, and
  without smart quotes, dashes or text replacement, so Markdown stays as
  typed. **Save** (⌘S) saves; **Cancel** (or Esc) stops editing, and asks
  before it discards changes. While there are unsaved changes, the tab's
  close button and the window's close button have a dot, and the subtitle
  says "Edited". The tab keeps its kind's symbol.
- **Styled as you type** (issue #95): the editor shows the Markdown as text,
  styled, not as a preview. Body text is in the system font. Headings are
  larger and bold. Emphasis, strikethrough, inline code, code blocks, quotes
  and links are styled. The markers (`#`, `**`, `` ` ``, `[ ]`, the brackets and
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
    ranges and roles; `NoteStyler` paints them on a text storage. A view that
    shows another Markdown document, such as a procedure, can use both.
- **New Note…** (⌘N) asks for a space, preset from the active tab, and a
  title. The note is saved at once, named after the title, with the title as
  its heading, and opens for editing.
- **Secrets:** before each save the core looks for text that looks like a
  secret. An alert lists the lines and what each looks like, never the text.
  **Keep Editing** is the default; **Save Anyway** saves only after that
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
- **Protected notes:** a note which is read-only or locked is not saved; the
  alert says which, and where to change it in the Finder.
- **Unsaved changes:** closing a tab asks **Save**, **Cancel** or **Don't
  Save**. Closing a workspace, closing the window and quitting ask too; with
  several notes, **Review Changes…** asks about each.
- Saves run one at a time, off the main thread. The editor takes no typing
  while its save runs; if its text differs from what was saved anyway, it
  stays in edit mode, based on the version that was written. Closing a tab,
  the window or the app waits for a running save before it asks. After a save, every tab of
  the workspace, the sidebar and the check show the workspace read again; a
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
  not saved and a line that says when it was kept; Save writes it (based on
  the version it was kept from, so a note which changed since is a conflict),
  Cancel discards it. A draft that has no version to start from (it was
  kept after its note was removed) is saved as a new note, so a note which
  is at its path again gives the usual conflict, and the line says so. A
  draft of a note which is gone asks: **Save as New Note**, **Keep for
  Later** (Escape) or **Discard**; if the text looks like it holds a secret,
  the alert lists the lines and kinds, and Cancel keeps the draft. After
  either choice, drafts of a note at that path are kept as usual. Drafts
  of notes that cannot be edited now (a workspace that opens read-only, a
  protected note) stay on disk, and one alert names them. If drafts cannot
  be kept at all (the drafts folder cannot be opened), the editor says so
  under its bar. Drafts of a workspace whose folder was moved or renamed
  are not found ([core: Drafts](../../../core/docs/writing-notes.md#drafts)). A Debug
  build takes `--drafts <folder>` instead.
- **Move to Trash** (File menu, ⌘⌫, or the trash button in the bar) asks
  first, then moves the note to the macOS Trash, from where the Finder can
  put it back. It works while the note is not being edited, so ⌘⌫ never
  leaves the editor. The core checks the note before the move and the same
  file after it ([core: Moving a note to the Trash](../../../core/docs/writing-notes.md#moving-a-note-to-the-trash)):
  a note which changed since it was read, or while the confirmation was
  open, is not moved, and the alert says that nothing was moved; one that
  changed during the move has its text put back, and the alert says so; if
  another file was moved, the alert says to look in the Trash. If another
  program renamed the note in the workspace at the same moment (a sync
  tool's conflict copy), the alert names its new name, says it was not
  moved, and that another file may be in the Trash. In a folder nothing
  is deleted for good. In a `.leyline` file the command is Delete Note…
  and it is final, as a file has no Trash; the note then stays only in the
  file's backups on this computer
  ([Editing `.leyline` files](editing-leyline-files.md#editing-leyline-files)). The move is by path; what that leaves open, and File
  Provider folders, are in the core's README.
- **Conflict copies:** a note with a sync tool's conflict copy (Syncthing,
  Dropbox) has a warning under its bar that names the copy. The copy is not
  listed as a note; the check report lists it. Nothing is merged or deleted.
- **Git operations:** while a merge, rebase, cherry-pick or revert is in
  progress in the workspace's repository, the bar warns, and Save, New Note
  and Move to Trash are refused with a message that names the operation. A
  note with conflict markers, on disk or in the text, is not saved either.
  Reading works as usual.

## Links in notes

Links follow [ADR 0018](../../../docs/adr/0018-notes.md#decided-on-2026-12-04-links)
and [core: Links in notes](../../../core/docs/note-links.md#links-in-notes).
In the file they are ordinary relative Markdown links, so the note reads and
links well in another editor. The core finds and resolves them; the shell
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
  suggestions (notes with the same file name); a choice shows the change.
- **Every fix** shows each change (note, line, destination before and after)
  and is saved only after **Fix Links**. Cancel is the Escape button. Suspected
  secrets are listed per note, with Cancel as the default; **Save Anyway**
  resends the set only on that choice. A note which could not be saved (changed
  on disk) is named afterwards and stays in the list of links to fix. A fix is
  saved through the same one-at-a-time writer as a note, and the workspace read
  again replaces the open one.
- **Insert Link…** (Edit menu and the editor's context menu, only while
  editing) opens Open Quickly for this workspace: a resource, one of its
  access entries, or a note. It writes the core's `markdown_link` at the
  selection; a one-line selection becomes the link text, and a selection over
  several lines is kept, with the link after it. When the character before
  the link is not whitespace, a space goes before it, so a link after
  "first." does not run into the word; at the start of the text or after a
  space or line break nothing is added. Undo takes it back. It has no
  shortcut, because ⌘K is Open Quickly.
- **Rename or Move…** (File menu, or the folder button in a note's bar; not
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
