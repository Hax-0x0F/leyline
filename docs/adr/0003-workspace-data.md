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
- **Folder workspace:** the same layout on a local or shared folder. It has no history. Writes are atomic and check that the file has not changed since it was read; sync conflict copies are reported. This cannot prevent every race between computers.
- **Single file:** an export format, not a place for shared editing.
- **Data cannot act.** It has no commands, executable paths, environment variables, connector definitions or approvals. A connector is named only, and each user maps that name to an approved executable.
- Git runs with workspace hooks, filters and external diff tools disabled. Submodules are not fetched, and symlinks that leave the workspace are refused.
- Local state stays outside the workspace: secret bindings, trusted identities, connector approvals, sessions, audit, favourites and recent items.

## Clarifications (2026-12-02)

- **Every symbolic link is refused,** not only one that leaves the workspace. A link that points inside can be changed to point outside, and workspace files never need links. Hard links to a file are refused too ([data model](../data-model.md#files-outside-the-layout)).

## Consequences

Access follows the repository or folder permissions, so there are no
per-object permissions. Removing a person does not remove their clones.
