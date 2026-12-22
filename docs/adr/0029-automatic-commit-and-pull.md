# 0029: A git workspace commits each save and pulls by itself, push stays a click

- Status: accepted
- Date: 2026-12-14
- Amends: [0003](0003-workspace-data.md), [0025](0025-git-workspaces-in-the-app.md) sections 4, 6 and 9
- Note: [ADR 0033](0033-main-window-layout-and-look.md) (accepted) changes the words of section 4: "changes not sent" and Get Changes instead of commits and Merge…, and the Git menu becomes Sync.

## Context

[ADR 0003](0003-workspace-data.md) says that Leyline commits and pushes only on command, and [ADR 0025](0025-git-workspaces-in-the-app.md) builds a commit sheet and a pull sheet on that. In use after v0.4.0, the user found the Git button in the toolbar to be extra work: every saved note or resource waits for a separate commit, and changes from others arrive only when the person remembers to pull. On 2026-12-14 the user chose automatic commit and pull, with push kept as one click by a person.

Both promises in [AGENTS.md](../../AGENTS.md#two-promises) still apply. A commit is local. A push sends workspace data to other people, so it stays a person's decision ([ADR 0025](0025-git-workspaces-in-the-app.md#5-push-who-may-get-a-change-before-it-leaves)).

## Decision

### 1. Each save is a commit

In a git workspace, every write that Leyline makes and that succeeds is committed right after it: a note, a resource, a space, a location, an event, a move, a rename and a deletion. A change set that a person approved ([ADR 0009](0009-assisted-entries.md#change-sets)) is one commit.

- **Paths.** The commit names only the paths that the write changed, explicitly. Other changes in the working tree are never part of it.
- **Message.** Leyline writes one line that names the action and the objects, in the interface language, for example "Change resource vm-media" or "Add note Backups". There is no body. Claude never writes it.
- **Author.** As in [ADR 0025](0025-git-workspaces-in-the-app.md#4-commit-what-the-person-sees-and-approves): the name and email for the workspace are local state, asked for at the first save. Until the person gives them, saves work and commits wait, and the status says so.
- **Checks.** Only content that passed the checks of the write is committed: the check for secrets on notes and text fields, and the workspace checks. This is best effort, as before: a secret that the check missed is now in a local commit as well as in the file. The push sheet still lists every commit before anything leaves.
- **Undo** writes the previous content and commits that. Leyline never amends, resets or rewrites a commit ([ADR 0025](0025-git-workspaces-in-the-app.md#7-what-leyline-never-does)).
- **Without an upstream.** A commit needs a branch, not an upstream, so a repository without a remote, such as a new one, gets its commits. Fetch, pull and push wait until the branch has an upstream. This changes [ADR 0025 section 9](0025-git-workspaces-in-the-app.md#9-scope), which gave such a workspace no git operations.
- **During a merge** writes are refused, as today, so nothing is committed by itself.
- **Files that are not Leyline's** are never committed by themselves. The commit sheet stays in the Sync menu for them, with the person's own message.

### 2. Pull runs by itself when it cannot surprise anyone

Leyline fetches when the workspace opens, every 5 minutes while it is open, and before the push sheet opens.

| Option | For | Against |
|---|---|---|
| **Fast-forward by itself; a diverged branch waits for the person** (recommended) | Nothing is merged without a person; a conflict never starts by itself, so writes are never blocked without warning | Two people who both commit need one click to merge |
| Also merge by itself when git reports no conflict | Fewer clicks | A merge commit appears without a person; a merge that passes git can still fail Leyline's checks |

- **Fast-forward** runs only when the tracked files have no uncommitted change. With section 1 that is the normal state.
- **A diverged branch** shows "Changes from the server are waiting" with **Merge…**, which opens the pull sheet of [ADR 0025](0025-git-workspaces-in-the-app.md#6-pull-and-conflicts).
- **Credentials.** A background fetch never shows a dialog. The SSH call already runs with `BatchMode=yes`. If the key needs a passphrase, a touch or a confirmation in the agent, or a host key is unknown or changed, the fetch stops and the status says what to do. The person then pulls by hand.
- **An old git.** With a git that lacks the fix named in [ADR 0025](0025-git-workspaces-in-the-app.md#1-the-system-git-program-does-every-git-operation), automatic pull is off, and the status says why. The person can still pull by hand after the warning.
- **Offline.** A failed fetch is silent apart from the status, which shows when the last fetch worked.
- **Open editors.** Unsaved text stays where it is. If a pull changed that note, the next Save is a conflict, as today.

### 3. Push stays a person's click

[ADR 0025](0025-git-workspaces-in-the-app.md#5-push-who-may-get-a-change-before-it-leaves) is unchanged: a push is never automatic, never in a plan or a delegation, and never available to Claude. Only the place changes.

### 4. Where it shows

- No Git button in the toolbar. Each git workspace shows one status line at its place in the sidebar, for example "3 commits not sent · Send…", "Up to date, fetched 2 min ago" or "Changes from the server are waiting · Merge…". **Send…** opens the push sheet.
- Every command stays in the Sync menu of the menu bar (HIG, *The menu bar*).
- Folder and `.leyline` workspaces are unchanged.

## Consequences

- Saved work is in the history at once, and changes from others arrive without a click when nobody else committed.
- The history has many small commits with Leyline's messages. A team that wants fewer commits has no switch in this version.
- A remote that needs an interactive unlock pulls by hand. The status must say so plainly, or people will think they are up to date.
- Revisit if people ask to group commits, if automatic fast-forward ever loses unsaved work, or if teams want automatic merges.

## Rejected alternatives

- **Automatic push** after the remote and its audience were approved once: a wrong change, or a secret the check missed, would leave without a person looking (rejected by the user on 2026-12-14).
- **Commit and push only on command** (ADR 0003 as it was): every save needs a second step, which people forget.
