# macOS: making workspaces

Part of the [macOS shell](../README.md).

## Making a workspace

Issue #70, amended by [ADR 0030](../../../docs/adr/0030-creating-workspaces.md) (#96). The core writes the workspace file `leyline.yml` and never
replaces one ([data model](../../../docs/data-model.md#rules)). Code:
`WorkspaceCreation.swift`, `WorkspaceFlows.swift`, `WorkspaceRemoval.swift`;
text in `Resources/Workspaces.xcstrings`.

- **File › New Workspace…**, or **New Workspace…** on the window with no
  workspace, opens a sheet with three choices, each with one sentence on who
  it suits: a git repository on this computer, a git repository from a
  remote, and a single `.leyline` file. No plain folder is offered. The git
  choices first need the git program from Settings › Git; without it an
  alert offers Open Settings (HIG, *Sheets*: a sheet asks for what the task
  needs, with Cancel next to Continue). **Open Settings** shows the Git pane
  and waits: when the person closes Settings with a git program chosen, the
  step goes on from where it was left (`GitSettingsWait`). Leyline chooses
  no program for them, and the pane's warning about a git without the
  security fix stays on screen until they close it.
- **A git repository on this computer:** a save panel names the new folder,
  which is also the workspace's name, and refuses a taken name. The core
  makes the folder and `leyline.yml`, runs `git init` with the branch `main`,
  and the workspace opens. Its file is the first commit, as a save's: the
  author is asked the first time. Then an alert asks for a remote's address,
  with **Not Now**. An address the core cannot use (HTTPS for now, one with a
  password, or one git would read another way) is explained and asked
  again. The next alert shows the address without any
  user name or token and the host in large type; Cancel is the default, as
  for a host key (HIG, *Alerts*). After **Use This Remote**, the core writes
  the remote and the upstream, the key is chosen, and the push sheet opens.
- **A git repository from a remote:** the address, its confirmation, the
  public key file the remote knows, and a save panel for the new folder,
  named after the address. A sheet with a spinner and Cancel shows while
  the core fetches and checks; an unknown host key asks as for a pull. A
  refusal says what was found and where, for example that `docs/link` is a
  symbolic link, and the folder goes to the Trash (HIG, *File management*).
  The key is bound to the address before the clone opens, so the first
  fetch by itself finds it.
- **A single `.leyline` file:** a save panel for the file; the core writes an
  archive with only `leyline.yml`, which opens. Encryption waits for ADR
  0024.
- Opening a folder without `leyline.yml`, with Open Workspace…, Open Recent or
  a drop on the window, asks whether to make it a workspace. The name field
  starts with the folder's name. **Create Workspace** adds only
  `leyline.yml`, and Cancel writes nothing. A folder restored at launch that
  has lost its `leyline.yml` does not open and does not ask.
- **Make It a Git Repository:** opening a folder workspace without git, with
  Open Workspace… or Open Recent, offers it once per open; File › Make It a
  Git Repository… does the same. A folder inside another repository is not
  offered. The first commit takes only Leyline's own files; an alert lists
  the others, which stay uncommitted. Then the remote step follows. A
  restore at launch or a launch argument does not ask.
- **File › Rename Workspace…** changes `name` in `leyline.yml`; the folder or
  file keeps its name, which the alert says. In a git workspace the rename
  is committed as a save.
- **File › Remove Workspace…** shows one alert that names what goes:
  Forget on This Computer closes the workspace and removes its local state
  in the Keychain, its drafts and its Open Recent entry; Move to Trash also
  moves the folder or file to the Trash. The path is shortened in the
  middle when it is long (`~`, the first folder, an ellipsis and the last two
  names); the folder's own name stays. For a git workspace it says that the
  remote keeps its copy only when the git model saw a remote (an upstream);
  with none it says that the folder holds the only copy, and when Leyline
  could not tell, it says so and names both cases. It also gives how many
  commits were not pushed. Cancel is the default and Move to Trash is
  marked destructive (HIG, *Alerts*).
- **File › Add Remote…** runs the remote step for a git workspace. It goes
  straight to the address, with Cancel, and without the sentence about
  skipping that the offer after a new repository carries. An empty address
  asks again and says why. One that has a remote already is refused with the
  key that holds it.
- **Two open workspaces with one name** (a clone beside its original share
  the `leyline.yml` id) show the name of their folder after the name in the
  sidebar, and every workspace header's help tag gives the folder's name and
  its path. Every row command acts on the row's own workspace; local state
  is kept by location, so removing one copy leaves the other's.
- **The workspace row's context menu** has Rename Workspace…, Close Workspace
  and, after a separator, Remove Workspace…, for the row's own workspace
  (`sidebar.renameWorkspace`, `sidebar.closeWorkspace` and
  `sidebar.removeWorkspace`). Rename is left out for a folder that cannot be
  written, as New Space… is (HIG, *Context menus*).

The workspace without spaces that a new one shows, and the example's copy,
are in [editing objects](editing-objects.md#a-workspace-without-spaces).

### Debug and tests

`WorkspaceCreationTests.swift` checks that every string of these flows has
Polish text, the words of each refusal of a clone, the folder name from an
address, a new `.leyline` file, a rename committed as a save, the removal
alert, and Forget's removal of one keychain item. The core's tests cover git
init, the remote, the clone and its refusals
([core: git](../../../core/docs/git.md#making-a-repository-and-cloning)).
`scripts/ui-workspace.sh` drives the flows; its cases for ADR 0030 are listed
at its top.
