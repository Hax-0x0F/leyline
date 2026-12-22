# Changelog

Notable changes per release, in the format of [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).
`scripts/release.sh` drafts each section from the commits and a person edits it.

## [0.6.0] - 2026-12-22

Layout and look.

### Added

- First launch starts from a device: a name, an address and how to connect. Leyline makes the workspace around it.
- Resources show their kind, a colour and a short description. A location or a space can give its colour to what is in it.
- Leyline checks whether resources are reachable and shows it in the sidebar, the details and the overview, with the reason when it did not check. It can be turned off in Settings.
- A space's overview leads with a table of its resources, with Connect in each row.
- The terminal follows the light and dark appearance and has variants for Increase Contrast. Its theme, font and size are in Settings.
- Sync with a server over HTTPS with a token, also when joining a team. When the server refuses the token, Leyline offers to replace it.
- When two people changed the same thing, a sheet shows what differs and asks for each choice. Changes to different fields of one file combine by themselves.

### Changed

- Selecting, connecting and editing are separate. One click shows an object in a preview tab, Return or a double click connects, and forms open in a sheet.
- Tabs restored at launch are not connected until you ask. A tab that is not connected has a mark and a dashed colour bar.
- A status line over the session replaces the session bar.
- Git words left the interface: Git is now Sync.
- Deletions, author questions and the login picker say in fewer words what happens. A new procedure needs its effect chosen before it can be created.
- **Update a team together:** version 0.5.0 refuses a resource that has a description or a colour.

### Fixed

- After its window changed size, an RDP desktop could keep the old picture until the server drew again.
- A merge keeps comments and the order of a file, and refuses to finish when another program changed a merged file.
- A conflict that waits for a choice is no longer counted as an error of the workspace.
- Sending lists every file that leaves this computer.

### Known limits

- The RDP tab has no right click, dragging or scroll wheel yet.

## [0.5.0] - 2026-12-15

Daily use.

### Added

- Create, edit and delete every object in the app: spaces, locations, resources, access entries, notes and procedures. A deletion says what goes with it and what else changes, and Undo brings it back.
- Resources form a tree under their parents. Move a resource by drag or in its form. A parent loop is refused.
- Connect from the sidebar: a button on the resource's row, a double click for the access entry used last, or Connect With in the context menu.
- Procedures can be created, edited, moved and deleted in the app.
- The note editor styles Markdown as you type.
- A space's view has New Note, New Resource and the space's defaults.
- A new workspace can be a folder, a git repository made on this computer, a clone of a remote repository or a single `.leyline` file. A workspace can be renamed, and removed with Forget on This Computer or Move to Trash.
- In a git workspace every save is a commit and Leyline fetches by itself. A line in the sidebar shows the state and the next step.

### Changed

- Local state now records the access entry used last (`last_access`). Versions before 0.5.0 cannot read local state that 0.5.0 wrote.

### Fixed

- An SSH login says why it cannot work. A closed port is told apart from a host that does not answer.
- The first git workspace uses the git found on this Mac without asking for a program first.
- Opening a second copy of an open workspace is refused, and the alert names the folder of the open one.
- A remote address with a password in it, or one whose host git would read another way, is refused. A clone is checked before it opens: git's path protections, its objects, and names that APFS would fold together.
- A `.leyline` save gives up its locks before it closes its files. A save right after another no longer fails as locked now and then, and cleaning up lists a leftover file that it cannot open instead of skipping it.
- Undo and Redo of deletions: Redo asks again when the deletion would now take more, and Undo stays available when a deletion fails halfway.
- Layout and wording of the object views, the access grids, the deletion texts and the git texts.

## [0.4.0] - 2026-12-10

First run and editing.

### Added

- Create a workspace from the app, or open a copy of the example workspace to look around.
- Connect straight from a resource's view.
- The space and resource forms explain their fields.
- Web and RDP accesses use login slots, like SSH. A first use of a login names its protocol and web address.

### Fixed

- After you close a workspace or create a new one, the window shows the next step, New Space…, instead of a blank pane. A new workspace is selected, and the New Space sheet says which workspace the space goes to.
- First-run layout and wording: the welcome screen, the sidebar header, tab close buttons, same-named tabs, one bar for content tabs and a margin for the terminal.
- Check and git merge problems are shown in the interface language. The check report's sections are readable.
- Logins open again only when you ask. A password typed before a reload is not sent.
- Entries with a direct route open.
- RDP: the password goes to the helper only through an anonymous pipe, a large clipboard reply no longer stalls the helper, and a stuck helper is ended once.
- Web: a site's certificate key is checked with the system, and you are asked again when its trust is lost.

## [0.3.1] - 2026-12-10

### Fixed

- With no workspace open, the main window no longer grows to the bottom of the screen on the first launch or when it is moved. A window that 0.3.0 already stretched keeps its saved size until you resize it once.
- The release notes give `xattr` as the step to open this unnotarized build. macOS may call it damaged and offer no Open Anyway.

## [0.3.0] - 2026-12-10

RDP. An `rdp` access entry opens in a tab, like an SSH entry.

### Added

- RDP sessions in a tab, from FreeRDP in a separate sandboxed helper.
- The server's identity comes first. The first connection shows the key's fingerprint and asks, and a changed key is a hard stop. The password goes to the server only after its identity matched, and a vault is read only then.
- Logins from vaults or typed in Leyline. A typed password carries over to the session's reconnections and is cleared on Disconnect, locking or the end of the session.
- Share the clipboard or one folder with the server, off by default and for one connection. Stop Sharing ends both for the rest of the session.
- Reconnection after a lost link. A link lost in the first 10 seconds comes back without a question. Later the tab asks first.
- The desktop follows the tab's size.

### Fixed

- The clipboard offers no item that password managers mark as concealed or transient, and no files.
- A redirection to another server stops the session with its reason and sends no password.

### Known limits

- No RD Gateway, Kerberos, smart cards, audio or several monitors in the tab.
- The tab sends mouse moves and left clicks only: no right click, dragging or scroll wheel. No dead keys or input methods.
- arm64 only. Quick unlock with Touch ID is still off in this build.

## [0.2.0] - 2026-12-08

Editing in the app. A new user can now build a workspace without another tool.

### Added

- Add and edit spaces, resources and access entries in their tabs. A save changes only the fields that were edited and keeps the file's comments and layout.
- Open and save a `.leyline` file: notes, spaces and resources in one file, with its backups. An older backup opens only as a copy.
- Git workspaces: commit, pull and push from the workspace's git window, with the git program you choose. Each push is approved on a sheet that shows where it goes and what leaves. Conflicts are resolved in the app.
- A broken note link offers the rename that git recorded.
- The SSH session details show the negotiated key exchange.

### Fixed

- Git operations stop when a repository's config could send data to a place the push sheet does not show, and at a changed host key of a remote.
- Typing into a terminal no longer blocks the window while the connection is slow.
- The SSH password prompt names the host instead of the key alias.
- Edits and saves that a change on disk could lose or duplicate.

### Known limits

- Quick unlock with Touch ID is off in this build.
- A `.leyline` file encrypted with age is refused. Optional encryption comes later.
- RDP comes in a later release.

## [0.1.0] - 2026-12-08

The first release, for macOS 26 and later. It is not notarized: the release notes say how to check the download and open it.

### Added

- Workspaces in a folder, which may be a git repository, browsed by space, resource and access entry.
- SSH, Telnet, SFTP and VNC in tabs, with host key checks that show the key's type and size.
- Web panels in tabs, with certificate checks and logins filled only into the form they belong to.
- Logins from KeePassXC and Bitwarden or Vaultwarden. A secret goes only to the target it was approved for, and each login is approved once per resource. Emergency access asks every time.
- Notes in Markdown: editing, drafts kept across restarts, conflict detection, links to resources and other notes, and fixing broken or out-of-date links.
- English and Polish.

### Known limits

- Quick unlock with Touch ID is off in this build.
- RDP, and editing resources and access entries in the app, come in later releases.
