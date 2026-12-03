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
- **Edit, Save, Cancel:** **Edit** (or File › Edit Note) shows the text in a
  monospaced editor in the same reading column, with undo and find, and
  without smart quotes, dashes or text replacement, so Markdown stays as
  typed. **Save** (⌘S) saves; **Cancel** (or Esc) stops editing, and asks
  before it discards changes. While there are unsaved changes, the tab's
  symbol is a filled pencil, the window's close button has a dot, and the
  subtitle says "Edited".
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
  moved, and that another file may be in the Trash. Nothing is ever
  deleted for good. The move is by path; what that leaves open, and File
  Provider folders, are in the core's README.
- **Conflict copies:** a note with a sync tool's conflict copy (Syncthing,
  Dropbox) has a warning under its bar that names the copy. The copy is not
  listed as a note; the check report lists it. Nothing is merged or deleted.
- **Git operations:** while a merge, rebase, cherry-pick or revert is in
  progress in the workspace's repository, the bar warns, and Save, New Note
  and Move to Trash are refused with a message that names the operation. A
  note with conflict markers, on disk or in the text, is not saved either.
  Reading works as usual.
