# 0003: Workspaces are plain files

- Status: accepted
- Date: 2026-12-01
- Note: [ADR 0013](0013-repository-boundaries.md) sets the limits between the application, workspaces and connectors. [ADR 0008](0008-sessions-and-routes.md) (proposed) adds expected fingerprints and peers to workspace data. They never grant trust. [ADR 0015](0015-single-file-workspace.md) (accepted) makes a single file a working format, not just an export.

## Context

A team must share data without a server, and a shared change must not be able
to run code or gain access.

## Decision

- A workspace is a directory of YAML and Markdown files, **one object per file**, with stable UUIDs and a schema version ([data model](../data-model.md)). A user can open several workspaces, for example a personal and a shared one. They share no secret bindings, sessions or approvals.
- **Git workspace:** Leyline fetches and fast-forwards, shows a readable diff and helps resolve conflicts. It commits and pushes only on command. Merge requests from the app come after the MVP.
- **Folder workspace:** the same layout on a local or shared folder. It has no history. Writes are atomic and check that the file has not changed since it was read, and sync conflict copies are reported. This cannot prevent every race between computers.
- **Single file:** an export format, not a place for shared editing.
- **Data cannot act.** It has no commands, executable paths, environment variables, connector definitions or approvals. A connector is named only, and each user maps that name to an approved executable.
- Git runs with workspace hooks, filters and external diff tools disabled. Submodules are not fetched, and symlinks that leave the workspace are refused.
- Local state stays outside the workspace: secret bindings, trusted identities, connector approvals, sessions, audit, favourites and recent items.

## Clarifications (2026-12-02)

- **Every symbolic link is refused,** not only one that leaves the workspace. A link that points inside can be changed to point outside, and workspace files never need links. Hard links to a file are refused too ([data model](../data-model.md#files-outside-the-layout)).

## Decided on 2026-12-02

Built on 2026-12-02 in the core and the macOS shell ([core: Conflict copies](../../core/docs/writing-notes.md#conflict-copies), [Git operations and conflict markers](../../core/docs/writing-notes.md#git-operations-and-conflict-markers)). The GNOME and KDE shells do not exist yet.

- **Conflict copies of sync tools.** In a folder or git workspace, Leyline recognises a conflict copy by a known name pattern. It reports it in the check report as a conflict copy of note X, with a warning at note X, and does not show it as a separate note. **Nothing is deleted or merged automatically:** the person compares the files and decides. The patterns confirmed from the vendors' current documentation on 2026-12-02 are:
  - **Syncthing:** `<filename>.sync-conflict-<date>-<time>-<modifiedBy>.<ext>` ([Syncing, "Conflicting Changes"](https://docs.syncthing.net/users/syncing.html)). Syncthing treats these as normal files and propagates them to other devices.
  - **Dropbox:** the editor's username, "conflicted copy" and the save date are added to the file name ([What's a conflicted copy?](https://help.dropbox.com/organize/conflicted-copy), updated 2025-05-15). The page gives no exact layout, so Leyline matches the words "conflicted copy" in the name.

  **The list is incomplete.** Other clients, such as OneDrive, Nextcloud and Google Drive, name their copies in ways that were not confirmed. A copy with an unknown pattern is read as an ordinary file.
- **Writing during a git operation.** In a git working tree, writing a note is refused while a merge, rebase, cherry-pick or revert is in progress. Leyline detects it by reading files in the git directory, without starting git. A note with conflict markers is refused as well. Reading works as usual. The message says to finish the git operation first.

## Consequences

Access follows the repository or folder permissions, so there are no
per-object permissions. Removing a person does not remove their clones.
