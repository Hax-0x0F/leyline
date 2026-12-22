# macOS: making workspaces

Part of the [macOS shell](../README.md).

## Making a workspace

Issue #70, amended by [ADR 0030](../../../docs/adr/0030-creating-workspaces.md) (#96). The core writes the workspace file `leyline.yml` and never
replaces one ([data model](../../../docs/data-model.md#rules)). Code:
`WorkspaceCreation.swift`, `WorkspaceFlows.swift`, `WorkspaceRemoval.swift`.
Text in `Resources/Workspaces.xcstrings`.

- **The window with no workspace** ([ADR 0033, section 9](../../../docs/adr/0033-main-window-layout-and-look.md#9-the-first-launch-starts-from-a-device))
  offers **Add Your First Device** (prominent), **Join a Team…**, the five
  most recent workspaces, and as links Open Workspace… and the example
  (`EmptyStates.swift`). It scrolls in a low window.
- **Add Your First Device** (`FirstDevice.swift`) asks for the device only:
  its name, an optional address and how to connect (SSH, a web page, RDP or
  nothing yet), and says that the device goes in the space "Main" and what a
  space is. Leyline makes a git workspace without a remote in a new
  folder of `~/Leyline` named "My Devices" (with a number if taken), a space
  "Main" and the device, then opens the device's details. These are one
  commit, which needs an author: it is not asked for now. The sidebar's line
  says so, and the person's next save asks
  (`GitAutoWorkspace.saved(askLater:)`). A device whose save the core
  refuses opens the standard form with what was typed.
- **File › New Workspace…** asks for a name, which the folder in
  `~/Leyline` gets. A taken name is said in the sheet, and nothing is made.
  **More Options** offers a folder in another place and a single `.leyline`
  file. No plain folder is offered.
- **The git program:** the first step that needs git uses the one chosen in
  Settings › Git. When none was chosen, the first one that Settings lists
  under "Found on this Mac" is used and kept as the choice, as if the person
  had clicked Use there (`WorkspaceCreation.gitPaths`, the user's decision of
  2026-12-15, issue #90): a first workspace on a fresh profile stops for
  nothing. This is the same for a clone and for Keep History. The
  warning about a git without the security fix (Apple's 2.54.0) stays in
  Settings and in the sidebar's git line, and a clone keeps its own warning
  before it fetches, and New Workspace adds none. When this Mac offers no git, or
  the one offered cannot run (no developer tools yet, or older than 2.45.0,
  and such a git is not kept as the choice), an alert offers Open Settings (HIG,
  *Alerts*, *Sheets*: say what is needed, with Cancel next to the action).
  **Open Settings** shows the Git pane and waits: when the person closes
  Settings with a git program chosen, the step goes on from where it was
  left (`GitSettingsWait`).
- **A git repository on this computer:** the core makes the folder and
  `leyline.yml`, runs `git init` with the branch `main`, and the workspace
  opens. Its file is the first commit, as a save's: the author is asked the
  first time. Then an alert asks for a server's address, with **Not Now**.
  An address the core cannot use (one with a password, or one git would read
  another way) is explained and asked again. The next alert shows the
  address without any user name or token and the host in large type. Cancel
  is the default, as for a host key (HIG, *Alerts*). After **Use This
  Server**, the core writes the remote and the upstream, the key is chosen,
  and the push sheet opens.
- **Join a Team…** (the welcome window and the File menu): the address, its
  confirmation, and the public key file the remote knows or, for HTTPS, the
  [token step](git-workspaces.md#git-workspaces). The clone goes into
  a new folder of `~/Leyline` named after the address. A sheet with a spinner
  and Cancel shows while the core fetches and checks. An unknown host key
  asks as for a pull. A refusal says what was found and where, for example
  that `docs/link` is a symbolic link, and the folder goes to the Trash (HIG,
  *File management*). The key is bound to the address before the clone opens,
  so the first fetch by itself finds it.
- **A single `.leyline` file:** a save panel for the file, and the core writes an
  archive with only `leyline.yml`, which opens. Encryption waits for ADR
  0024.
- Opening a folder without `leyline.yml`, with Open Workspace…, Open Recent or
  a drop on the window, asks whether to make it a workspace. The name field
  starts with the folder's name. **Create Workspace** adds only
  `leyline.yml`, and Cancel writes nothing. A folder restored at launch that
  has lost its `leyline.yml` does not open and does not ask.
- **Keep History:** opening a folder workspace without git, with
  Open Workspace… or Open Recent, offers it once per open. File › Keep
  History… does the same. A folder inside another repository is not
  offered. The first commit takes only Leyline's own files. An alert lists
  the others, which stay uncommitted. Then the remote step follows. A
  restore at launch or a launch argument does not ask.
- **File › Rename Workspace…** changes `name` in `leyline.yml`, and the folder or
  file keeps its name, which the alert says. In a git workspace the rename
  is committed as a save.
- **File › Remove Workspace…** shows one alert that names what goes:
  Forget on This Computer closes the workspace and removes its local state
  in the Keychain, its drafts and its Open Recent entry. Move to Trash also
  moves the folder or file to the Trash. The path is shortened in the
  middle when it is long (`~`, the first folder, an ellipsis and the last two
  names), and the folder's own name stays. For a git workspace it says that the
  remote keeps its copy only when the git model saw a remote (an upstream).
  With none it says that the folder holds the only copy, and when Leyline
  could not tell, it says so and names both cases. It also gives how many
  commits were not pushed. Cancel is the default and Move to Trash is
  marked destructive (HIG, *Alerts*).
- **File › Add Server…** runs the remote step for a git workspace. It goes
  straight to the address, with Cancel, and without the sentence about
  skipping that the offer after a new repository carries. An empty address
  asks again and says why. One that has a remote already is refused with the
  key that holds it.
- **Two open workspaces with one name** (two different workspaces, two
  `leyline.yml` ids) show the name of their folder after the name in the
  sidebar, and every workspace header's help tag gives the folder's name and
  its path. Every row command acts on the row's own workspace. Local state
  is kept by location, so removing one workspace leaves the other's.
- **A second copy of an open workspace is refused** (issue #90, the user's
  decision of 2026-12-15). A folder, an Open Recent entry or a finished
  clone whose `leyline.yml` has the id of a workspace that is open now from
  another place does not open beside it (`WorkspaceStore.open(_:refusingSecondCopy:)`,
  asked for by `AppDelegate.open` and the restore at launch). An alert says
  that the workspace is already open, from which folder, and where the copy
  that was asked for stays. **Show** selects the open one, **Cancel** does
  nothing (HIG, *Alerts*: the title says what happened, the buttons name
  their actions). Nothing is deleted or moved: a clone that was just made
  stays on disk. Opening the same place twice is not a second copy. It
  selects the open one as before. There is no exception: a copy of a
  `.leyline` file saved by Save a Copy has the file's id too, so its alert
  only says where the copy is (the user's decision of 2026-12-15, Open the
  Copy was removed). The store's default is to allow a second
  copy, only because many tests open copies of one fixture.
- **The workspace row's context menu** has Rename Workspace…, Close Workspace
  and, after a separator, Remove Workspace…, for the row's own workspace
  (`sidebar.renameWorkspace`, `sidebar.closeWorkspace` and
  `sidebar.removeWorkspace`). Rename is left out for a folder that cannot be
  written, as New Space… is (HIG, *Context menus*).

The workspace without spaces that a new one shows, and the example's copy,
are in [editing objects](editing-objects.md#a-workspace-without-spaces).

### Driving making workspaces (Debug builds only)

`ui.sh new-workspace` opens the sheet: `alert-field <name>` types the name
and `ax press newWorkspace.continue` confirms it. For another place or a
`.leyline` file, `ax press newWorkspace.more` and `newWorkspace.kind.place`
or `.file` come first, and `new-workspace-choose <folder> <name>` answers the
save panel that follows, with the panel's own check for a taken name (AppKit
refuses the panel's `ok(_:)` from code). `new-workspace-cancel` closes it.
Add Your First Device is `ax press welcome.addDevice`, then the bridge
actions `first-device-set` (`value=` name, `value2=` address) and
`first-device-connect` (`ssh`, `web`, `rdp` or `none`), sent with `uitool
post`, then `ax press firstDevice.add`. `workspace-command` with
`value=rename`, `remove`, `make-git`, `add-remote` or `join` runs that File
command, and `git-key-next` stands in for a clone's key panel.

With `--ui-test` the example's copy goes to `.build/ui/documents` or to the
`--example-folder`, and the Leyline folder is next to the `--logins-state`
file. Identifiers: `welcome.addDevice`, `.join`, `.recent.<n>`, `.open` and
`.example`, `firstDevice.name`, `.address`, `.connect`, `.add` and
`.cancel`, `newWorkspace.title`, `.more`, `.taken`, `.kind.*`, `.continue`
and `.cancel`, `newWorkspace.name` (a folder without `leyline.yml`),
`workspace.newSpace`, `workspace.openQuickly`, `remote.url`, `remote.host`,
`clone.cancel`, `gitToken.field`, `.status`, `.replace` and `.remove` (the
token is typed with `alert-field`, which the bridge never logs),
`renameWorkspace.name`, `sidebar.renameWorkspace` and
`sidebar.removeWorkspace`.

### Debug and tests

`WorkspaceCreationTests.swift` checks that every string of these flows has
Polish text, the words of each refusal of a clone, the folder name from an
address, a new `.leyline` file, a rename committed as a save, the removal
alert, and Forget's removal of one keychain item. `GitFirstRunTests.swift`
covers the git program of a fresh profile (used without asking, never
replacing a chosen one, the stop when none can run), and
`SecondCopyTests.swift` the refusal of a second copy. The core's tests cover git
init, the remote, the clone and its refusals
([core: git](../../../core/docs/git.md#making-a-repository-and-cloning)).
`scripts/ui-workspace.sh [en|pl] [light|dark]` drives the flows, and its cases
are listed at its top. A Debug launch keeps the Leyline folder next to its
`--logins-state` file, so a loop never writes in `~/Leyline`.
