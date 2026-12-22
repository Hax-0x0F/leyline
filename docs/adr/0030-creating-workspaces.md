# 0030: A new workspace is a git repository or a single file

- Status: accepted
- Date: 2026-12-14
- Amends: [0025](0025-git-workspaces-in-the-app.md) section 9
- Note: [ADR 0033](0033-main-window-layout-and-look.md) (accepted) changes sections 1 and 2: the first launch makes a git workspace in `~/Leyline` by itself, and the other kinds move under More Options.

## Context

New Workspace in v0.4.0 asks for a folder name and writes `leyline.yml` ([data model](../data-model.md#rules), "Making a workspace"). Issue #96, from the first real use on 2026-12-11, found three gaps:

- The app cannot start a git workspace. The Git menu works only after the person runs `git init` and adds a remote in a terminal.
- A team member cannot open the team's workspace from a git server. [ADR 0025](0025-git-workspaces-in-the-app.md#9-scope) leaves cloning and adding remotes out, and a branch without an upstream gets no git operations.
- A workspace can be closed, but not renamed or removed.

A clone brings a tree that other people wrote onto this computer. Everything in [ADR 0025](0025-git-workspaces-in-the-app.md#2-what-repository-content-can-reach-and-how-it-is-turned-off) applies to it, and the tree must be checked before any file is written to the working tree.

## Decision

### 1. New Workspace offers two kinds

On 2026-12-14 the user decided that a workspace folder is a git repository. A plain folder gives one person nothing that a repository without a remote does not, and a third kind would be one more decision at the start. One sheet offers:

| Choice | For whom | What Leyline does |
|---|---|---|
| A git repository: new on this computer | One person or a team; the remote can come later | Section 2 |
| A git repository: from a git server | A person who joins a team's workspace with a URL | Section 3 |
| A single `.leyline` file | A file to move or send, encrypted or not | [ADR 0015](0015-single-file-workspace.md), [ADR 0024](0024-encrypted-leyline-files.md) |

New Workspace no longer makes a plain folder. A folder workspace made before this decision still opens, and section 4 turns it into a repository.

### 2. A new git repository

- `git init` at the workspace's top, through the runner of [ADR 0025](0025-git-workspaces-in-the-app.md#2-what-repository-content-can-reach-and-how-it-is-turned-off), with the branch named `main` on the command line.
- `leyline.yml` is written and committed as the first commit ([ADR 0029](0029-automatic-commit-and-pull.md), or the commit sheet if that ADR is rejected).
- **A remote is optional.** The person types its URL. Leyline shows it, without any user name or token, with its host in large type, and asks for confirmation. Leyline then writes `remote.origin.url` and the branch's upstream with `git config`, through the runner. This is the one remote of the workspace, and editing remotes later stays out of scope.
- The first push goes through the push sheet of [ADR 0025](0025-git-workspaces-in-the-app.md#5-push-who-may-get-a-change-before-it-leaves), with its second confirmation for a new host.

### 3. A clone is fetched, checked, then checked out

Leyline does not run `git clone`. It makes the same result in steps, so nothing reaches the working tree before the checks:

1. A new empty folder, `git init`, and the URL confirmed as in section 2.
2. `git ls-remote --symref -- <url> HEAD` names the default branch. `git fetch -- <url> +refs/heads/<branch>:refs/remotes/origin/<branch>` fetches it, with the credentials and host key rules of [ADR 0025](0025-git-workspaces-in-the-app.md#3-credentials).
3. **The tree is checked from git's objects**, with `git ls-tree -r -z` and `git cat-file`:
   - no entry with mode `120000` (a symbolic link) or `160000` (a submodule), and no `.gitmodules`.
   - a `leyline.yml` with `kind: workspace` at the top.
   - every object file passes the checks of a single file, with the usual size limits. Files outside the layout are warnings, as in any folder workspace.
4. Only then `git merge --ff-only` moves the unborn branch to the checked commit and checks its tree out, with `core.symlinks=false`. A tracked file that then differs from the commit refuses the clone. Otherwise the upstream is set to `origin/<branch>`. Leyline does not run `checkout` ([ADR 0025](0025-git-workspaces-in-the-app.md#7-what-leyline-never-does)).

A refusal names what was found and where, for example "`docs/link` is a symbolic link". The folder that Leyline made goes to the Trash. A fresh repository has no config from the server, so the config checks of [ADR 0025](0025-git-workspaces-in-the-app.md#2-what-repository-content-can-reach-and-how-it-is-turned-off) pass by construction, but they still run before every later operation.

### 4. Open Workspace on a folder without git

Leyline offers "Make it a git repository". It runs section 2, and the first commit names only Leyline's own files. Other files stay uncommitted and are listed, as in the commit sheet.

### 5. Rename and remove

- **Rename** changes `name` in `leyline.yml`, as a write like any other. The folder or file name on disk stays.
- **Remove** offers two actions after a confirmation that names what goes: **Forget on this computer**, which removes only local state, and **Move to Trash**, which moves the folder or file. For a git workspace, the confirmation says that the copy on the server stays. A `.leyline` file has no Trash inside it, but the file itself goes to the system Trash.

### 6. Tests

An integration test with synthetic data in a temporary folder: a new repository with a first commit, and a clone of a local bare remote (the `file` protocol allowed only in this test, as in [ADR 0025](0025-git-workspaces-in-the-app.md#8-the-two-person-conflict-test)). It also covers refused clones for a symbolic link, a `.gitmodules` file, a submodule entry and a missing `leyline.yml`. In each refused case the working tree stays empty.

## Consequences

- A team member joins with a URL, and a person starts a git workspace without a terminal.
- Leyline writes git config for the first time, limited to one remote and one upstream.
- The checks before checkout reject some real repositories, such as ones with symbolic links. The message must say what to remove.
- Revisit if teams need several remotes or branches, or if `git clone` gains a way to stop before checkout with the same guarantees.

## Rejected alternatives

- **A plain folder as a separate choice** (the first draft of this ADR): a repository without a remote serves one person just as well and adds history. The extra choice only makes the start harder.

- **`git clone --no-checkout`, then the checks:** close to section 3, but `clone` also writes the server's default branch and remote config in one step that Leyline does not control. The steps above are as long and use only calls the runner already makes.
- **Leave clone and init to another tool** (ADR 0025 as it was): a new team member cannot start from the app, which fails the shared reference scenario ([features](../features.md#reference-scenarios)).
