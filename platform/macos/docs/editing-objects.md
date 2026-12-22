# macOS: editing spaces, locations and resources

Part of [Leyline for macOS](../README.md).

## Editing spaces, locations and resources

A person adds and changes a space, a location, or a resource with its access
entries, in a form in the object's own tab, and deletes any of them. The core writes the file as a minimal edit and
decides what is allowed
([ADR 0023](../../../docs/adr/0023-editing-workspace-objects.md),
[core: Writing spaces and resources](../../../core/docs/writing-objects.md#writing-spaces-and-resources)).
Entering and leaving the form works as for notes
([Editing notes](editing-notes.md#editing-notes)).

- **Where it is saved:** the bar above a resource's details, or a space's or
  location's overview, holds **Edit…** and **More**, and it says nothing else
  unless nothing can be edited ([ADR 0033](../../../docs/adr/0033-main-window-layout-and-look.md),
  sections 1 and 6). **More › Info** has the file's path (`File:
  spaces/lab/space.yml`, cut in the middle when it is long), the workspace's
  kind and who gets a change, in a popover with **Sync Details**. While changes wait to be combined, a line under the
  bar says that nothing is saved until then, with **Combine…** for the
  [merge sheet](git-workspaces.md). A rebase, cherry-pick or revert started
  elsewhere is finished with git. In a `.leyline`
  file the path names the file too, and saving works as in
  [Editing `.leyline` files](editing-leyline-files.md). In a workspace that
  cannot be written, such as one with a newer schema, the bar says why in one
  line and has no **Edit…**. The menu items are dimmed, and their tooltip
  gives the same reason. The window's title is the space and location, and its
  subtitle is the workspace, when more than one is open.
- **Edit…, Save, Cancel:** **Edit…** in the bar, File › Edit… (⌘I, only while
  no text editor has focus), or the sidebar's context menu show the form in a
  **sheet** headed New or Edit and the kind, with **Cancel** (Esc) and
  **Save** (⌘S). Cancel asks before it discards changes. While the form has
  changes, the tab's and window's close buttons have a dot, and closing the
  tab, workspace or window, or quitting, asks first.
- **New Space…, New Location… and New Resource…** (File menu, the toolbar's
  New menu and the sidebar's context menu, and New Location… is also under
  **More** in a space's bar and the last item of the resource form's Location
  pop-up) open the form in a sheet at once, with the cursor in **Name** and
  no alert first (issue #110). The form says which workspace the object goes
  to. The space is a field of a new resource's and location's form, preset
  from where the person is, and a resource's parent choices follow it. An
  empty name is refused at Save, at the field. Unlike New Note, nothing is
  written yet: the file (and a new space's folder) is made
  at the first Save, at a path the core suggests from the name in the form at
  that moment. The form has no tab. Once saved, the new object shows in the
  preview tab. Cancel and Don't Save leave nothing on disk. A new resource
  starts as a device without access entries. New Space… works without spaces
  too.
- **A location's form** has a space's fields: name, description, tags and
  the defaults for access entries of the resources at that location. Its
  file is `spaces/<space>/locations/<name>.yml`. **New Location…** in a
  resource form's Location pop-up asks only for a name and saves the
  location at once, because it is a file of its own, then chooses it in the
  form. The person's other changes to the form stay, and the resource's own
  file is not touched until Save.
- **The form** holds the fields of the core's form. A resource: name (and a
  new one's space), type, status, address. Each access entry: protocol, label,
  URL (`web`) or connector (`mcp`), host, port, route, login, emergency mark.
  Under **Details**: description, colour, category, platform, version, model,
  serial number, location, parent (pop-ups of the space's), comma-separated
  tags. It also has links to other spaces. **Add Access Entry** adds one at the end and
  **Remove Access Entry** removes it, and the core refuses reordering. A space:
  name, description, tags, and the defaults of each protocol: port, route and
  login for `ssh`, `rdp` and `winbox`, and the route only for the others.
  Defaults with nothing set say when they are saved. The core keeps every
  other field of the file as it is. Outer spaces of typed text are dropped, but a value written
  by hand with outer spaces is neither a change nor rewritten until the
  person changes it.
- **Fields explain themselves.** The form says what a resource and an access
  entry are where it first names them, and what a device and a service are. A
  service shows model and serial number only if it has them. Category and
  platform are combo boxes with the values that resources of the workspace
  have. A web entry says that its URL is what opens, and shows host and port
  only if it has them.
- **Empty fields say what they will use,** in their placeholder: the
  resource's address as the host. A port or route shows the level it comes
  from, such as "22, from the space", or the protocol's default. An
  empty login shows the one it inherits under it. For a saved entry this is the core's
  resolution. For a new entry, or after a change of protocol or location, it
  comes from the space's defaults, and with a location it names neither
  level ([Limits](#limits)). **Route** is a pop-up of the space's routes by name, and its first item says what
  no route means there, such as "Local network, from the space".
- **Logins are references.** A login is none (worded for where it is: an
  entry that inherits, one that does not, or a space's defaults), a personal
  account with a slot and an optional method, or a shared account with a user
  name, a secret and a key. The slot is one combo box: the workspace's slots,
  or a typed name. A secret is a vault entry
  found in the unlocked vaults, as in Settings, or a slot on this computer.
  A locked vault has an **Unlock…** button. A key is one in the SSH agent,
  by fingerprint, or a key slot. There is no field for a secret value, and a
  reference that the person cannot choose now, such as one in a locked vault,
  stays as it is.
- **Problems:** the core checks the result before it writes. Each error is
  shown at its field, by the JSON Pointer that the core gives. An error of an
  access entry as a whole, such as a web entry without a URL, is shown at the
  top of its section, and an error that no field shows is listed at the top
  of the form. A port that is not a number from 1 to 65535 is refused before
  anything is sent.
- **Secrets:** a field that looks like a secret stops the save. One alert per
  save names each field and line and what it looks like, never the text.
  An access entry is named there by its place, protocol and id, never by
  its label, which may be the field in question. The check covers fields
  that the form does not show too, such as one in `facts`. Such a field is
  named by its keys in the file and marked as not in the form, and the
  alert says to fix it by hand in the file.
  **Keep Editing** is the default, and **Save Anyway** saves again only after
  that choice. The fields are marked in the form.
- **Refusals:** a generated resource, or a file that does not pass its
  checks, shows no form. An alert says why in plain words, that the file can
  be edited by hand, and offers **Show in Finder**. A change that the core
  cannot write as a minimal edit, such as a value in a block of text or in
  brackets over several lines, is refused at save with the field named, and
  the changes stay in the form.
- **Conflicts:** a save names the version that editing started from. If the
  file changed on disk, nothing is overwritten, and the alert offers **Reload
  and Reapply My Changes** (the default), **Keep Editing** (Escape), or
  **Reload and Discard My Changes**. Reapply reads the file again and puts
  back only the fields the person changed, with access entries matched by
  their id. The form stays open and says so, and the person checks it and saves.
  A changed entry that is gone on disk is named, and its changes are not put
  back. If the file was removed, the alert offers **Keep Editing** or
  **Discard My Changes**. If a file with a new object's name appears on disk
  during its first save, nothing is created, and the alert asks for another
  name. The same happens when a new space's folder is already in the
  spaces folder, even if Leyline cannot read a space in it.
- **After a save** the workspace read again replaces the open one: the
  sidebar, the resource's details and the overview show the change at once.
  Saves of notes, spaces and resources run one at a time, off the main
  thread, in one queue, so the workspaces that come back replace each other
  in order.
- Strings are in their own catalogue,
  [Objects.xcstrings](../Sources/Leyline/Resources/Objects.xcstrings).

### Parents and links

Issue #97. A resource's `parent` names a resource of its own space, such as
the hypervisor of a virtual machine, and `links` name resources in other spaces
([data model](../../../docs/data-model.md#rules)).

- **The sidebar nests** a resource under its parent, wherever the parent is:
  at a location or not. A parent id that no resource of the space has, or
  that several have, and parents that form a loop, leave the resource where it
  would be without a parent, so no row disappears, and the check reports them.
  While the filter is in use, a resource is nested only under a parent that
  the filter keeps. Rows that the person collapsed stay collapsed on this
  computer, in the app's preferences (HIG, Outline views: retain expansion
  state). `LeylineKit/ResourceTree.swift` builds the tree.
- **The parent's page** lists its child resources, each opening its page, and
  offers **New Resource Under “name”…**.
- **A drag** of a resource's row onto another resource of its space makes that
  one its parent. Onto a location, it moves the resource there without a
  parent. Onto the space, it clears the parent and keeps the location. Rows
  keep their order by name, so a drop between rows is a drop on the row that
  holds them. A drop that would make a loop, onto itself, onto a resource
  without a unique id, or into another space or workspace is refused before
  anything is saved: no row takes it, and if the drag ends there an alert
  says why. A workspace that cannot be written offers no drag.
- **The same moves without a mouse:** the resource's context menu has
  **Move Under…** (a pop-up of the resources it can be under, with those under it
  left out) and, when it has a parent, **Move to Top Level** (HIG, Drag
  and drop: offer alternatives).
- **A move is a save** of the resource's form with only `parent`, and for a
  location `location`, changed: the same checks, minimal edit, conflicts and
  `.leyline` saving as the form ([ADR 0023](../../../docs/adr/0023-editing-workspace-objects.md)).
  After it, the resource is selected under its new parent and its page opens,
  and VoiceOver hears where it went. **Edit › Undo Move “name”** (⌘Z) puts
  the parent and location back with another save, and Redo makes the move
  again (HIG, Undo and redo). A move or Undo that fails says why and clears
  the moves from Undo. A resource whose form is open is not moved: its form
  would meet a conflict on Save.
- **New Resource…** has a **Parent** pop-up: None, or a resource of the
  chosen space with an id. It follows the space pop-up, and is preset to the
  resource of the active tab or the row's resource.
- **Links to other spaces** are a section of the resource's form: each link
  has a relation (Runs on, Depends on, Related to) and a resource, chosen from
  the other spaces' resources, grouped by space, with **Add Link** and a
  remove button. A link without a resource is not saved, and its row says so.
  The core refuses a link to the resource's own space and a repeated link.

### Driving parents and links

The Debug bridge ([driving the Debug app](debug-driving.md)) has
`object-add-link`, `object-remove-link <n>`, and `object-set
/links/<n>/relation runs-on` or `/links/<n>/resource <space id>/<resource
id>`. `sidebar-tree` prints the sidebar's rows, indented by level, with `>`
or `v` on a row that can open. `sidebar-drop <file> <object id>` drops a
resource's row on a row, with the checks and the save of a drag that ends
there. The pointer and the drop highlight are not driven. `undo` and `redo`
run Edit › Undo and Redo in the main window. Identifiers: `object.field./parent`,
`moveUnder.parent`, `object.links`, `object.links.add`,
`object.links.<n>.relation`, `object.links.<n>.resource`,
`object.links.<n>.remove`, `resource.children`, `resource.child.<file>`,
`resource.newChild`, `sidebar.newResourceUnder`, `sidebar.moveUnder` and
`sidebar.moveToTop`. The loop `scripts/ui-tree.sh [en|pl]` uses them.

### Deleting

**Delete…** removes a space, a location or a resource
([ADR 0023](../../../docs/adr/0023-editing-workspace-objects.md#deleting),
[core: Deleting](../../../core/docs/writing-objects.md#deleting-spaces-locations-and-resources)).
It is in the sidebar's context menu (**Delete Space…**, **Delete Location…**,
**Delete Resource…**), in the Edit menu (its title follows the tab), and under
**More** in the bar of the object's page, a pull-down that keeps the bar
narrow. **Copy Identifier** is in the same pull-down: the page shows no
identifier of its own. It has no shortcut, because ⌘⌫ is Move to Trash for a note.

- **One confirmation** (HIG, *Alerts*). The core plans the deletion first.
  The alert says what goes with the object ("Also deleted:", or "It goes with
  everything in it:" for a space) and what changes elsewhere ("What
  changes:"), one bulleted line each, then one sentence about Undo. What goes
  is counted, one label and count per line, so that Polish needs no plural
  forms: for a space its locations, resources, access entries, notes,
  procedures and other files, and for a resource its access entries, events
  and jump routes. A jump route of another space that goes through a deleted
  space goes with it, and one more line names it and its space instead of
  counting it with the space's routes. What changes is named, up to five and
  a count of the rest: the resources that move to the top level or lose their
  location, the objects whose links, evidence, procedure targets or routes
  are cleared, and the notes that link to what goes. The deletion does not
  change note text, so those links will need fixing. They are found by the
  ids that object links carry. Other files that change are counted, and a
  file that a line names is not counted again. For a location, or when a
  route or a default loses its route, one more line says that resources which
  inherit defaults from it use their own settings or the space's afterwards.
  The core's plan does not count those resources, so the line gives no
  number. **Cancel** answers Escape. **Delete** is destructive and not the
  default.
- **In a folder** the files go to the Trash, the space's whole folder for a
  space, and the cleared references are written first. **In a `.leyline`
  file** the alert says that the file has no Trash, so only Undo brings them back,
  and only while the app runs.
- **Undo and Redo** work as for a move. Undo moves the files back from the
  Trash and puts the references back. It stops, and changes nothing, if a
  file is no longer in the Trash or the place is taken. A reference that
  changed since is kept as it is and named. Redo plans the deletion again
  from the workspace as it is. It runs without a second question only when
  the new plan removes and clears the same things as the one the person
  confirmed. If a pull or another person added objects or references since,
  it shows the confirmation again. If a file changed in the Trash after the
  move, the deletion reports it and keeps the files in the Trash. The
  references stay cleared, so Undo is still registered and puts both back.
- **Refused:** a generated resource. Also a file that names the object in a way
  Leyline does not rewrite. Also an `any` route that would be left with one
  option (the message names the file to fix first). Also, while a form or a
  note editor holds one of the files that go or change, until it is saved
  or cancelled.
- **Tabs:** the page tabs of a deleted object close when the workspace is
  read again. A session tab (SSH, RDP, web) of a deleted resource keeps
  running until the person closes it, and the alert says how many are open.
- Bindings and login choices in the keychain that name a deleted resource
  are not removed.
- A note's text is not changed. Its link to a deleted object becomes a link
  to fix, and **Show Links to Fix…** lists it.

### Driving locations and deletion

The Debug bridge has `object-new-location` (File › New Location…: the form
opens at once, and `object-set /name` types its name), `object-new-location-in-form` (New
Location… in the open resource form's Location pop-up), `object-delete`
(Edit › Delete… for the selected tab, where the alert's Delete is button 1), and
`object-menu` and `object-menu-run <object id> <n or title>`, which now
also serve a location's row. `object-validate` takes `new-location`,
`edit-location` and `delete`. A deletion logs `object deleted name=… kind=…
landed=[…]`, with the places in the Trash; Undo logs `object deletion
undone`, and a refusal `delete refused`. Identifiers: `sidebar.newLocation`,
`sidebar.editLocation`, `sidebar.deleteSpace`, `sidebar.deleteLocation`,
`sidebar.deleteResource`, `object.more`, `object.newLocation` and `object.delete`.

`scripts/ui-delete.sh [en|pl]` works in `.build/ui/delete-test-<language>`.
It makes, edits and renames a location, adds one from a resource form's
pop-up, deletes a location, a resource and a space from the sidebar's menu
and the Edit menu, checks the files, Links to Fix and the Trash, and
undoes and redoes a deletion. It also deletes a resource whose SSH tab is
open (the session ends at a closed port of 127.0.0.1): the alert counts the
session, the tab stays, and Reconnect and closing it later do not crash the
app. Then it repeats a space's deletion in a `.leyline` file. Last, it
deletes a space that a jump route of another space goes through, in a folder
and in a `.leyline` file: the route's file goes, the other space's resource
loses its route, `leyline check` finds no error, and Undo puts all of it
back. The files go to the real Trash of the session, and they are synthetic. The loops read the alert texts from the string catalogs by
their English keys (`scripts/xc_text.py`), so the same steps run in both
languages. It prints `PASS: locations and deletion`.

`scripts/ui-delete-session.sh` (English only, needs Docker as
`ui-terminal.sh` does) deletes a resource while its SFTP session to a
disposable server is connected. The alert counts the session, the tab stays,
the session still runs a command, and Reconnect on the deleted resource and
closing the tab do not crash the app. It prints `PASS: deleting a resource
with a connected session`.

## Categories and symbols

`category` is free text. These values, in any letter case, give a resource a
symbol of its own in the sidebar, on its tab and in lists. Any other value,
or none, gives the symbol of the protocol of the first access entry, and
without one, the symbol of its type.

| Category | SF Symbol |
|---|---|
| `router` | `arrow.triangle.branch` |
| `switch` | `rectangle.connected.to.line.below` |
| `firewall` | `shield.lefthalf.filled` |
| `access-point`, `access point`, `accesspoint`, `ap` | `wifi` |
| `server` | `server.rack` |
| `vm` | `cube.transparent` |
| `nas`, `storage` | `externaldrive` |
| `camera` | `web.camera` |
| `recorder`, `nvr`, `dvr` | `video.badge.waveform` |
| `phone`, `voip` | `phone` |
| `ups` | `bolt.batteryblock` |
| `printer` | `printer` |
| `website`, `web` | `globe` |

## Limits

- **Routes are listed through search.** The core has no list of a space's
  routes, so the form's **Route** pop-up finds them with a workspace search for
  a hyphen, which every id holds. A route without a name or id is not listed.
- **A location's defaults are not readable.** The core gives them only as
  resolved values of saved entries, so for a new entry of a resource with a
  location the form says that the location or the space may set a value.
- **No drafts for forms.** Unlike notes, a form's changes are not kept as a
  draft, so changes that are not saved are lost after a crash or a forced
  quit.

### Guidelines applied

From the local copy of the HIG (release 2026-09-27, Apple's pages of
2026-09-12):

- *Context menus:* every command is also in the menu bar, and an item that
  cannot be used is hidden rather than dimmed.
- *Menus:* menu items that cannot be used are dimmed, and New Space…, New
  Location…, New Resource… and Delete… end in an ellipsis because they ask
  for more.
- *Alerts:* Cancel and Keep Editing answer Escape, and a destructive
  button (Save Anyway, Delete) is never the default. The deletion's button
  says what it does (**Delete**), not OK.
- *Entering data:* a port is checked as it is typed, and each field shows
  its own problem.
- *Combo boxes:* category, platform and slot offer likely values and keep
  custom entry.
- *Text fields:* a placeholder says what an empty field will use.

### Debug and tests

The Debug bridge drives the form ([Driving the Debug app](debug-driving.md)).
`scripts/ui-objects.sh [en|pl]` is the GUI loop test, and
`scripts/ui-delete.sh [en|pl]` the one for locations and deletion. The tests in
`Tests/LeylineTests/ObjectEditingTests.swift`, `LocationFormTests.swift`,
`ObjectDeletingTests.swift` (the Trash is a folder of the test) and
`Tests/LeylineKitTests/ObjectFormsTests.swift` cover saving, invalid values,
secrets, refusals, conflicts and closing with changes, on copies of the
example workspace. `ObjectInheritedTextTests.swift` and
`InheritedValuesTests.swift` cover what an empty field says.

## Making a workspace

New Workspace, a clone, Make It a Git Repository, Rename and Remove are in
[making workspaces](making-workspaces.md). What a new workspace without spaces
shows, and the example's copy, follow.

### A workspace without spaces

Issue #86. The window shows **New Space…** in place of the tabs when a
workspace without spaces is opened or made, when its last tab closes, when
closing another workspace leaves nothing on screen, and when its row in the
sidebar is selected (HIG, *Writing*: a blank screen gives a next step). The
row of a workspace with spaces cannot be selected. Under the header of a
writable workspace without spaces the sidebar has a **New Space…** row
(`sidebar.newSpaceRow`, issue #91), since the header does not look like
something to click. A long name in the sidebar is cut in the middle and shown
whole when the pointer rests on it (HIG, *Outline views*: a centred ellipsis
keeps the start and the end).

Other workspaces' tabs stay open, with none selected. Choosing a tab, or a
space or resource in the sidebar, shows them again. Commands act on the
workspace on screen, and the new space's form names it (`object.workspace`). The check report opens with the workspace
only if the check found problems. When closing a workspace leaves nothing on
screen and the next one has spaces, its first space opens.

`scripts/ui-next-step.sh [en|pl]` is the GUI loop test, and
`EmptyStateTests.swift` covers the same cases. The loop works in
`.build/ui/next-step-test`: it makes a workspace while the example has a tab
open, closes the example from the sidebar and from the File menu, and
discards the first space's form.

### The example's copy

Issue #72. Leyline only reads and copies the example inside the app. The
first **Open Example Workspace** copies it to "Leyline Example" in Documents
and opens the copy. The copy is made under a hidden name and then renamed in
one step that replaces nothing. Later uses open the copy, which Leyline finds
by its workspace id. A folder of that name with another id or no
`leyline.yml` is left alone, and the copy goes to "Leyline Example 2", then
"Leyline Example 3", up to 20. A recent item or launch argument that names
the example inside the app opens the copy too. GUI loops put the copy in
`.build/ui/documents`, or in the folder that `--example-folder` names, never
in the person's Documents.
