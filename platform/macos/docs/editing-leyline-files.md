# macOS: editing `.leyline` files

Part of [Leyline for macOS](../README.md).

## Editing `.leyline` files

A `.leyline` file is a whole workspace in one file
([ADR 0015](../../../docs/adr/0015-single-file-workspace.md)). The app opens
it and edits its notes, spaces and resources with the same flows as a
folder ([Editing notes](editing-notes.md#editing-notes),
[Editing spaces, locations and resources](editing-objects.md#editing-spaces-locations-and-resources)).
The core reads, checks and saves the file
([core: saving `.leyline` files](../../../core/docs/single-file.md)), and the
shell asks and reports.

- **Opening:** File › Open Workspace… takes a folder or a `.leyline` file.
  A file also opens from Open Recent, which shows it with a document symbol
  (by its `.leyline` extension, so that a share that cannot be reached
  never blocks the menu), by a drop on the window, and from the Finder or the Dock icon. The app's
  Info.plist exports the type under the bundle id (`run.sh`). The core
  checks the whole file before anything is shown.
- **Refused files:** a file encrypted with age is refused with
  [ADR 0024](../../../docs/adr/0024-encrypted-leyline-files.md)'s words: "This
  file uses encryption that this version of Leyline cannot read. Update
  Leyline." Any other refused file names the core's problem.
- **Read-only:** a file with a newer schema, or with files that this
  version does not read, opens read-only. An alert says why when it opens.
  The bars and the dimmed commands say it again. Saving would rewrite the
  whole file and lose what was not read, so nothing is offered.
- **A backup opened from the store** opens read-only too: a change saved
  there would be removed when older backups are pruned, and the core
  refuses it. The alert says so and offers **Save a Copy…**, which saves
  the backup as it is in a new file, outside the store, to open and
  change.
- **Volume:** a file on a network share or in a synced folder is named once
  for each path, as untested there, with the risk of a conflict. On a volume
  that cannot replace a file in one step (HFS+, exFAT, FAT), the same alert
  says that only a copy can be saved. The bars say it too.
- **A file that cannot be written:** when it opens, the core checks
  whether a save could replace it. A read-only volume or folder, a
  read-only or locked file, a link or a file with more than one hard link
  is named in the bars, with "only a copy can be saved". The file still
  opens for editing, and its Save offers **Save a Copy…**.
- **Where a change goes:** the bar of a note, space or resource names the
  file and the path in it. Anyone with a copy of the file, or access to its
  folder, gets the change after a save.
- **Saving:** Save checks the change as in a folder (secrets, versions,
  forms), then saves the whole file through the core. Saves run one at a
  time, off the main thread, in the queue that folders use. After a save,
  every tab shows the file as saved.
- **Save a Copy:** when the volume cannot replace the file, or the file is
  read-only, locked, a link or on a read-only volume or folder, the save
  says so and offers **Save a Copy…**, with **Keep Editing** for Escape.
  A file over the size limit after the change is refused with its size:
  Leyline stores the files in it without compression. A save
  panel opens next to the file. The copy never replaces a file that is
  there: Leyline asks for another name. After the copy, an alert says where
  it is, with **OK**, and the opened file does not change. The copy has the
  workspace's id, so it cannot be opened while the file is open (a second
  copy of an open workspace is refused,
  [making workspaces](making-workspaces.md)): close the file first.
- **Conflicts:** when the file changed on disk since it was opened, nothing
  is overwritten. The alert lists what differs, by object and field and by
  note section, and which side changed each one, in words. It offers
  **Reapply My Changes**, **Save a Copy…**, **Reload and Discard My
  Changes** and **Keep Editing** (Escape). Reapply is the default only
  when nothing needs a choice. When a field or section changed differently
  on both sides, no button is the default, so Return does not choose.
  Reapply opens the file again as it is on disk and keeps the change in
  the editor or form. A note keeps its text and the version it was based
  on, so a note also changed on disk is still a conflict at the next Save,
  and its bar names the sections that changed on both sides. A form puts
  back only the fields the person changed, and its notice names each field
  that changed on both sides with the value on disk, and the form shows the
  person's value. Either way, only Save writes it.
- **Removed on disk:** when the note, space or resource being edited was
  removed from the file on disk, there is nothing to reapply the change to.
  The alert says so and that the change is still in the form or editor, as
  in a folder. It offers **Save a Copy…**, **Reload and Discard My
  Changes** and **Keep Editing**.
- **An older version put back:** when the file on disk is a version that
  this open file started from or replaced, in this run of the app
  ([core](../../../core/docs/single-file.md#conflicts)), the alert says that a sync tool or a person
  probably put it back. Reloading or reapplying would undo saved changes,
  so it offers only **Save a Copy…** and **Keep Editing**. A file that is
  gone gets the same two choices.
- **Deleting a note** is final: a file has no Trash. In a file, File › Move
  to Trash reads **Delete Note…**, and the bar's button says so. The
  confirmation names the backups that keep the note on this computer.
  **Delete** has no default, and Cancel is the Escape button. If the file
  changed on disk, nothing is deleted: the alert offers **Reload**, to see
  the note as it is now and delete it again, and **Cancel**. An older
  version put back or a file that is gone gets only OK.
- **Not in a file yet:** Rename or Move… and fixing links are dimmed, and
  their tooltips say why. The core has no such calls for a file.
- **After a crash:** the core removes files that a stopped save left only
  when their bytes are kept elsewhere. Any other one holds a version found
  nowhere else, and an alert names it with **Show in Finder**. Its name
  starts with a dot, so the alert says how to show hidden files in the
  Finder (Command-Shift-Period). Leyline never
  deletes it.
- **Backups and bases** are kept in
  `~/Library/Application Support/<bundle id>/Files`, on this computer only.
  Settings › Files sets how many backups of each file are kept (five by
  default, 1 to 50). A new number applies to files opened after the
  change. File › **Show Backups in Finder** selects the open file's
  backups, which keep a deleted note until newer saves replace them. A
  backup opens read-only, with Save a Copy (above). A Debug build takes
  `--file-store <folder>`.
- Drafts of notes work as in a folder, outside the file's folder.
- Strings are in their own catalogue,
  [SingleFile.xcstrings](../Sources/Leyline/Resources/SingleFile.xcstrings).

### Guidelines applied

From the local copy of the HIG (release 2026-09-27, Apple's pages of
2026-09-12):

- *Alerts:* a destructive button is never the default. Delete has no
  default, so Return does not delete. Keep Editing is the Escape button.
  When a difference needs the person's choice, no button is the default
  ("to make people read rather than press Return, avoid any default").
  The conflict alert has four buttons, one more than the three the page
  advises. The flow needs reapplying, a copy and reloading, and the
  destructive Reload needs a cancel next to it.
- *Menus:* "Show when an item is unavailable, often dimmed". Rename or
  Move… is dimmed in a file, with the reason in its tooltip. Move to Trash
  takes the title of what it does in a file. Show Backups in Finder is
  dimmed unless the current workspace is a file.
- *Settings:* backups of `.leyline` files get a pane of their own, Files,
  next to Vaults and Logins, as the setting belongs to neither.
- *File management* (macOS): Open is in the File menu, with Open Recent
  and the system's open panel. The save panel of a copy lets the person
  choose its name and place ("Save must allow name, format, and
  location"). Saving stays explicit, not autosave, for the reasons in
  [Editing notes](editing-notes.md#editing-notes).
- *Drag and drop:* "Show whether a destination accepts the content". The
  window takes a drop of a folder or a `.leyline` file only, and refuses
  anything else. The tab bars keep their own drops.

### Debug and tests

`Tests/LeylineTests/SingleFileTests.swift` builds `.leyline` files from the
example workspace when it runs. It covers opening, an age file, a read-only
file, a synced folder, saving notes and resources, conflicts with Reapply,
Reload and a copy, an older version put back, and deleting a note. It also
covers a field changed on both sides (no default, the value on disk named),
a conflict on Delete Note…, a file that cannot be written, a backup opened
from the store, and Show Backups in Finder without backups.
`Review57Tests.swift` holds the review's proofs of concept: a resource
removed on disk keeps its form, and a read-only file offers Save a Copy.

`scripts/ui-leyline.sh` is the GUI loop test. It packs the example
workspace into `.build/ui/leyline-test/file/lab.leyline` and launches the
Debug app with `--file-store`, `--drafts` and `--file-copy-to <path>`,
which stands in for the save panel. It checks the file with `unzip` while
it saves a note, reapplies after a change made elsewhere, saves a copy,
refuses an older version put back, deletes a note and saves a resource.
It also opens an age file, a read-only file and a file in a synced
folder, and saves only a copy on an exFAT disk image made with `hdiutil`.
It prints `PASS: editing .leyline files`. A person checks the rest: a drop
on the window and the Dock icon, a double-click in the Finder, Open Recent,
the save panel and a network share.
