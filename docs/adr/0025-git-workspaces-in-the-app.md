# 0025: A git workspace is committed, pulled and pushed from the app with the system git

- Status: accepted
- Date: 2026-12-08
- Amends: [0003](0003-workspace-data.md)
- Note: [ADR 0033](0033-main-window-layout-and-look.md) (accepted) changes the words of sections 3 and 5 (Send…, Get Changes, a guided HTTPS token, the Sync menu) and merges a conflict in Leyline's own files by object and field in section 6.

## Context

[ADR 0003](0003-workspace-data.md) says that Leyline fetches, merges and helps resolve conflicts in a git workspace, and commits and pushes only on command. Phase 2 ends when "two people edit one git workspace and a conflict loses nothing" ([phases](../phases.md)). Issue #56 asks that a person commits, pulls and pushes from the app, and sees who may get a change before it leaves. Issue #54 (rename suggestions for broken note links) waits for the choice made here.

Today the core never starts git and never reads its settings. It reads names in the git directory to refuse writes during a merge, rebase, cherry-pick or revert, and refuses notes with conflict markers ([core: Git operations and conflict markers](../../core/docs/writing-notes.md#git-operations-and-conflict-markers)).

Both promises in [AGENTS.md](../../AGENTS.md#two-promises) apply. A push sends workspace data to other people, so it is a workspace change that only a person approves and that a delegation never covers ([ADR 0006](0006-gateway-and-plans.md#what-a-delegation-never-allows)). A git credential is a secret that goes only to the remote it was approved for.

Each numbered decision can be accepted or rejected on its own. Facts about git, gix and libgit2 come from the [sources](#sources), read on 2026-12-08.

## Decision

### 1. The system `git` program does every git operation

| Option | For | Against |
|---|---|---|
| **System `git`, chosen by the person** (recommended) | The reference implementation of merge, conflict markers and push; works with the person's OpenSSH, agent and `~/.ssh/config`; the core's existing operation checks read the same state; nothing to link | Runs a program on untrusted repository content, so every way it can start another program must be turned off ([section 2](#2-what-repository-content-can-reach-and-how-it-is-turned-off)); needs a git with current security fixes |
| `git2` with libgit2 | Push, merge, rebase and rename detection in process; libgit2 runs no hooks and no filter drivers from config, and starts no program except its optional exec SSH backend, which `git2` does not build | SSH through libssh2 instead of the person's OpenSSH and its configuration; global and system config are read unless the search path is changed; security releases 1.9.5 and 1.9.7 in 2026, one of their fixes critical (CVE-2026-5917) |
| `gix` (gitoxide) | Pure Rust; status, fetch, commit from a tree and in-memory merges; trust levels that turn off programs from untrusted config | **No push**, no reset or switch to update the working tree after a merge, no `MERGE_HEAD`; its SSH transport starts the `ssh` program anyway; pre-1.0 with a breaking release about every month; eight high advisories in 2026 |
| A mix: a library reads, `git` writes | Reads without a program, for example for [#54](#10-rename-suggestions-issue-54) | Two implementations of one repository, which can disagree; `git` still runs on the same content, so the hardening is still needed |

**Why the program.** Push decides it: gix has none, and libgit2's push goes through libssh2, which does not use the OpenSSH setup that people already have for their remotes. Running `git` means the hardening in section 2 must be complete, but git documents each switch, and one runner in the core applies it to every call.

**What changes in the core.** The core starts `git`, and reads the repository's own config through it ([section 2](#2-what-repository-content-can-reach-and-how-it-is-turned-off)). Only one module in the core runs git, with a fixed argument list built by the core. Shells never run git themselves. The `leyline` command, which Claude can run through Bash, gets no command that commits, pulls or pushes.

**Which git.** Git runs only with the executable chosen in Settings, which is local state. Shared data never names it. When none is chosen and the person makes or clones a git workspace, or makes a folder a git repository, Leyline takes the first git that Settings offers under "Found on this Mac" (`/opt/homebrew/bin/git`, `/usr/local/bin/git`, `/usr/bin/git`, in this order), checks it as Settings does, and keeps it as the choice. If it cannot run, nothing is kept and the step stops with a way to Settings. The person can change the choice in Settings at any time. Changed by the user on 2026-12-15: before, the person chose the executable in Settings before any git ran. Leyline shows its path and version, and runs `git --version` before work. An update of git needs no new approval, because security fixes must not wait. The version check runs each time.

**A git without the latest security fix.** GHSA-vp2w-7xxj-jvxr (CVE-2026-111760, "Cloning malicious repositories can lead to arbitrary code execution", published 2026-11-10) is fixed in 2.50.2, 2.51.3, 2.52.1, 2.53.1, 2.54.1, 2.55.1 and 2.56.1. On 2026-12-08 the git in Apple's Command Line Tools on a development Mac reported `2.54.0 (Apple Git-157)`, and Leyline cannot tell whether Apple backported the fix. Decided by the user on 2026-12-08: Leyline warns and does not refuse. Before each operation with such a git, the warning says that a hostile server can run code on this computer during a pull or checkout, and how to install a fixed git. The person can go on.

**Linux packaging.** Whether a Flatpak build reaches a git on the host or ships its own is not checked. ADR 0007's prototype for Silverblue and Bazzite decides it.

### 2. What repository content can reach, and how it is turned off

A workspace's working tree comes from other people. Its `.git/config` can too: a workspace copied from another computer or synced by a sync tool carries the other computer's config. Leyline treats both as untrusted.

Every call starts git with a cleared environment plus a fixed list, so `GIT_*` variables from the app's own environment never reach it:

| What | What it can start | How it is turned off | Source |
|---|---|---|---|
| System and global config | Anything below, including the person's own filters and helpers | `GIT_CONFIG_NOSYSTEM=1`, `GIT_CONFIG_GLOBAL=/dev/null`, `GIT_CONFIG_SYSTEM=/dev/null` ("can be set to /dev/null to skip reading configuration files") | git(1) |
| Hooks in `.git/hooks` or `core.hooksPath` | Hook programs on commit, merge, push and every ref update | `-c core.hooksPath=/dev/null` ("disable all hooks entirely"); tested with git 2.54.0 and 2.56.1 | git-config(1), githooks(5) |
| Config-defined hooks, `hook.<name>.command` | "An executable path or a shell oneliner" | Refused in repository config (below); the docs do not say whether `core.hooksPath=/dev/null` stops them | git-config(1), git-hook(1) |
| `.gitattributes` filter, diff and merge drivers, LFS | A driver's command | The attribute only names a driver, and "a missing filter driver definition in the config ... makes the filter a no-op". Global config is not read, and driver keys are refused in repository config. Tested: a `.gitattributes` naming a driver ran nothing | gitattributes(5) |
| `textconv` and external diff in `diff` and `log` | A conversion or diff program | `--no-ext-diff --no-textconv` on every `diff` and `log` | git-diff(1), git-log(1) |
| `core.fsmonitor` | "The pathname of the fsmonitor hook command" | `-c core.fsmonitor=false` | git-config(1) |
| `core.sshCommand`, `GIT_SSH`, `GIT_SSH_COMMAND` | The SSH program | `GIT_SSH_COMMAND` set by the core ([section 3](#3-credentials)), which takes precedence over the config key; `-c ssh.variant=ssh` so git does not probe the command | git(1), git-config(1) |
| `include.path`, `includeIf` | Other config files | Refused in repository config | git-config(1) |
| Submodules | Fetches from other URLs and checkouts | `--no-recurse-submodules`, `-c submodule.recurse=false`, `-c fetch.recurseSubmodules=false`; a workspace with `.gitmodules` gets no git operations | git-config(1), git-fetch(1) |
| Protocols, `ext::` | `ext::` runs a command | `GIT_ALLOW_PROTOCOL=https:ssh`; `file` only for a remote that is a local path the person chose | git(1), git-config(1) |
| Credential helpers, `core.askPass` | Helper programs, `!` shell snippets | `-c credential.helper=` ("resets the helper list to empty"), then only Leyline's own helper; `GIT_TERMINAL_PROMPT=0`; no `GIT_ASKPASS` | gitcredentials(7), git(1) |
| Editor, pager, signing | `core.editor`, `core.pager`, `gpg.program` | `GIT_EDITOR=true`, `GIT_PAGER=cat`, `--no-gpg-sign` | git(1), git-var(1), git-commit(1) |
| Symbolic links in pulled trees | Writes outside the workspace on checkout | `-c core.symlinks=false`, so a link is "checked out as small plain files that contain the link text", which the core then refuses as it refuses links today | git-config(1) |
| HTTP redirects | A credential sent to another host | `-c http.followRedirects=false` ("git will treat all redirects as errors") | git-config(1) |
| A repository owned by another user | Its config and hooks | git's own `safe.directory` check stays on; Leyline never sets it | git-config(1) |

**The repository's config is checked first.** Local config cannot be skipped, only overridden, and driver keys have names that no list of overrides can cover. Before each operation, the core reads `.git/config` (and `config.worktree`) with `git config --local --list --no-includes -z` and compares every key with an allow list: the repository format, `core` keys that start no program, `remote.<name>.url` and `.fetch`, and `branch.<name>.remote` and `.merge`. Any other key, such as `include.*`, `filter.*`, `diff.*`, `merge.*`, `hook.*`, `credential.*`, `url.*` or `lfs.*`, turns git operations off for that workspace. The shell names the key and the file. Leyline never edits `.git/config` itself. The allow list was accepted by the user on 2026-12-08. The list allows keys instead of forbidding them, because new git versions add keys that run programs (`hook.<name>.command` is recent).

**One value for each key, and plain values.** Added after the review of #56. A key that is given twice also turns git operations off, except `remote.<name>.fetch`. With two `remote.<name>.url` lines, git pushes to both and fetches from the first, while Leyline would show one. Remote and branch names, in keys and values, must be plain: letters, digits, `.`, `_`, `/` and `-`, starting with a letter or digit, without `..`. A name such as `--upload-pack=<command>` would otherwise reach git as an option. A fetch refspec must be the standard `+refs/heads/*:refs/remotes/<name>/*` or its single-branch form. The core's own git calls name every option from a fixed list for each subcommand, and the runner refuses any other.

**The shown URL, never the remote's name.** A fetch, pull or push passes git the one URL that the person saw and bound a key to, after `--`, with an explicit refspec: `git fetch -- <url> +refs/heads/<branch>:refs/remotes/<remote>/<branch>` and `git push -- <url> <commit>:refs/heads/<branch>`. Git then reads no other key of that remote.

**Only a repository at the workspace's top.** Git operations run only when `.git` is at the workspace folder (`AtTop` in [core: writing notes](../../core/docs/writing-notes.md#what-remains)), with `--git-dir` and `--work-tree` given. A repository above the workspace, such as a home folder's settings repository, gets none. Neither does a `.git` folder whose `commondir`, `gitdir` or `objects/info/alternates` puts its data in another folder.

**Limits.** These switches cover what git documents. A bug in git can still be reached by repository content, as GHSA-vp2w-7xxj-jvxr shows. Only a fixed git version protects against known bugs, and Leyline warns about an old one without enforcing it ([section 1](#1-the-system-git-program-does-every-git-operation)).

### 3. Credentials

Leyline's [core](../../core/README.md) never reads a private key or returns a token to any caller. Claude gets no tool that commits, pulls, pushes or returns a credential.

| Remote | Where the secret lives | Which process sees it | Recommended |
|---|---|---|---|
| SSH with a key in an agent | The agent (`ssh-agent`, KeePassXC, a hardware key) | The agent signs; `ssh` sees only the public key; git and Leyline see neither | **Yes.** The core sets `GIT_SSH_COMMAND` to the person's chosen `ssh` with `-o IdentitiesOnly=yes`, `-o IdentityFile=<public key file>` and `-o BatchMode=yes` |
| SSH with a key file on disk | The file | `ssh` reads it | Allowed: the binding names the public key file next to it; Leyline never reads the private key |
| HTTPS with a token | The person's vault, or the keychain | Leyline's credential helper, then git and the HTTPS connection | **Yes.** Through Leyline's helper only |
| The person's own credential helper (osxkeychain, Git Credential Manager, libsecret) | That helper's store | The helper and git | Rejected for now, decided by the user on 2026-12-08: it answers for any host git asks about, so Leyline cannot bind it to one remote |

**The binding.** As for logins ([ADR 0004](0004-secrets.md)), each remote is bound in local state to one key fingerprint or one token reference, for its scheme, host and port. Leyline's helper is an executable inside the app, named by its absolute path in `-c credential.helper=<path>`. It asks the core over a private channel and answers only when git's `protocol` and `host` match the binding, with `quit=true`, so no other helper is asked. A remote whose URL changed since the binding was made gets nothing, and the person binds it again. For SSH, `IdentitiesOnly` keeps the agent from offering other keys to the host.

**Host keys.** `ssh` checks the remote's host key with `StrictHostKeyChecking=yes` against a known hosts file. An unknown or changed key stops the pull or push. For an unknown key the shell shows the fingerprint and asks the person, as for an SSH connection ([ADR 0004](0004-secrets.md)). A confirmed key is written to a known hosts file that Leyline keeps in local state. A changed key is never replaced, and the core refuses it as well as the shell.

**What this does not cover.** The person's `~/.ssh/config` still applies, so a `Host` alias or `ProxyCommand` there acts as the person set it. Claude's Bash can reach the agent socket unless the Claude Code sandbox blocks it ([ADR 0005](0005-claude-code-sessions.md), prototype 1). The helper's channel to the core must be out of that sandbox's reach too. The helper and the code that reads the token belong to a crate that does not serve Claude (`scripts/check_boundaries.py`).

### 4. Commit: what the person sees and approves

A commit is local: nothing leaves the computer. It still needs a person's click in the native UI, and a delegation never covers it.

- **Files.** The sheet lists every change in the working tree. Leyline's own files are checked by default, with Leyline's readable difference for each. Other files are listed unchecked and marked as not Leyline's. Leyline commits only the checked paths, named explicitly. Notes already passed the check for secrets when saved ([ADR 0018](0018-notes.md)). Other files did not, and the sheet says so.
- **Message.** The person writes it. Leyline fills in a first line naming the changed objects, which the person can change. Claude does not write it.
- **Author.** Name and email for each workspace are local state, entered by the person the first time. Leyline may suggest the values of the person's global git config, which the person confirms. They are passed with `-c user.name`, `-c user.email` and `-c user.useConfigOnly=true`, so git never guesses an identity from the host name. Without them there is no commit.
- **Signing.** Commits are not signed. A remote that requires signatures rejects the push, and the message says why. Signing is a later decision.

### 5. Push: who may get a change before it leaves

A push sends the commits to everyone who can read the remote. It runs only after a person's click on a sheet that shows:

- the remote's name and URL, without any user name or token in it, and its host in large type. This URL is the only place the push goes ([section 2](#2-what-repository-content-can-reach-and-how-it-is-turned-off)).
- the branch on the remote, and the commits and files that will leave (`@{upstream}..HEAD`).
- the sentence: everyone who can read this repository on this host, now or later, may get these changes, and Leyline cannot see who that is.
- the person's own description of the audience, if they wrote one: an optional text for each remote, kept in local state and never read from shared data.

**What Leyline cannot know:** whether the repository is public, who its members are, its forks, mirrors, backups or the CI that reads it. It calls no hosting service's API to find out. A push to a remote URL that this computer never pushed to before asks for a second confirmation that names the host.

A push is never automatic, never part of a commit, never in a plan or a delegation, and never available to Claude.

### 6. Pull and conflicts

**Pull is `git fetch`, then a merge.**

| Option | For | Against |
|---|---|---|
| **Fast-forward when possible, otherwise a merge** (recommended) | Keeps both histories as they were; one conflict resolution for all local commits; `git merge --abort` returns to the state before | A merge commit in the history |
| Rebase | A straight history | Rewrites local commits, and a conflict can come back for each commit |
| Fast-forward only, a diverged branch goes to another tool | Simplest | Fails the phase 2 test: the common case of two people needs another tool |

- **Before a pull,** the workspace must have no uncommitted changes in tracked files. The sheet offers to commit them first. Leyline never stashes.
- **Unsaved text and drafts** stay where they are. Drafts live outside the workspace ([ADR 0018](0018-notes.md)). If a pull changed the note, the next Save is refused as a [conflict](../glossary/working-on-connections.md#conflict), as today, and the person's text is kept.
- **A merge conflict.** git leaves `MERGE_HEAD`, conflict markers and unmerged index entries. The core already refuses ordinary writes then. Leyline shows each unmerged file with three versions: the common base, this computer's and the remote's, read from the index. The person picks a side for each part or edits the text. Saving a resolution is the only write allowed during the merge, and it is refused while markers remain. When every file is resolved and Leyline's check passes for the merged objects, **Finish** commits the merge. An object that fails the check blocks Finish.
- **Abort** runs `git merge --abort` after a confirmation that says resolved text is lost and no commit is lost.

### 7. What Leyline never does

Force push in any form (`--force`, `--force-with-lease`, a `+` refspec), `push --delete` or `--mirror`, `reset --hard`, `checkout -- <path>` or `restore` over changes, `clean`, `stash`, a rebase, discarding or rewriting local commits, resolving a conflict by itself (`-X ours`, `-X theirs`, `-s ours`), and choosing a side without the person. After a rejected push, the only offer is a pull.

`checkout` is not run in any form. A clone ([ADR 0030](0030-creating-workspaces.md#3-a-clone-is-fetched-checked-then-checked-out)) writes its files with `merge --ff-only` of the unborn branch instead, a call that the pull already makes.

### 8. The two-person conflict test

An integration test of the crate that runs git, for example `tests/git_two_people.rs`, with synthetic data from `schema/*/examples/` or a `fixtures` directory, created in a temporary folder when the test runs:

1. A bare remote, with `receive.denyNonFastForwards=true`, and clones A and B, both through Leyline's runner. Only this test allows the `file` protocol.
2. A changes a line of a note and one field of a resource, commits and pushes.
3. B changes the same line and another field of the same resource, and commits. B's push is rejected as not a fast-forward, and the remote is unchanged.
4. B keeps an unsaved draft of another note, and pulls. The resource merges without a conflict, and the note conflicts. While the merge runs, the core refuses an ordinary save, and the draft is unchanged.
5. B's three versions of the note match A's text, B's text and the base. B resolves it keeping both lines, finishes and pushes. A pulls by fast-forward.

**Pass:** A and B end with the same commit. Both lines and both fields are in it. All four commits are in its history. The remote's branch only moved forward. No argument in the runner's log is on the list in section 7. The draft is the same. The test runs in both CI jobs, and fails there, rather than skipping, when git is missing.

### 9. Scope

Inside: the current branch and its upstream remote, commit, pull, push, conflict resolution, and a list of the commits that are not pulled or not pushed, with author, date and message.

Outside: switching or creating branches, editing remotes, tags, stash, rebase, cherry-pick, blame, a history browser, merge requests and code review. A detached workspace gets no git operations, and the person uses another tool. The line is the [scope test](../../AGENTS.md#scope-test): Leyline shows what it needs to get a workspace's changes to others and theirs back. Anything that helps work on history itself is a git client and fails question 2.

Changed since: [ADR 0030](0030-creating-workspaces.md) adds a new repository, a clone, and the one remote set when a workspace is made. Under [ADR 0029](0029-automatic-commit-and-pull.md#1-each-save-is-a-commit), a branch without an upstream still gets its saves committed, and pull and push wait until it has one.

### 10. Rename suggestions (issue #54)

With the system git, the core reads a rename with `git log --follow -M --name-status -z --no-ext-diff --no-textconv` on the one file, under the same hardening as every other call. That program is the chosen git ([section 1](#1-the-system-git-program-does-every-git-operation), "Which git"), so no other program runs. A test on 2026-12-08 with git 2.56.1 showed the rename as `R100` with the old and new paths. Without a chosen git, Leyline offers only the note with the same file name, as ADR 0018 already says.

## Consequences

- Teams use the remotes, keys and agents they already have, and the app can pass the phase 2 test.
- The core starts a program and reads git config for the first time. The allow list will refuse some existing repositories, for example ones with LFS or their own hooks, until a person removes the keys.
- The warning about an old git must follow git's security advisories. Whether to install a fixed git, on macOS often one other than Apple's, stays the person's choice.
- Revisit if gix gets push and working tree updates, or if the allow list refuses too many real workspaces.

## Rejected alternatives

- **Refusing a git without the fix for GHSA-vp2w-7xxj-jvxr:** most people on macOS would have to install another git before the first pull (rejected by the user on 2026-12-08).
- **The person's global git config as it is:** it brings filters, hooks, helpers and `url.*` rewrites that Leyline cannot bind to one remote.
- **Committing and pushing on every save:** it removes the person's approval of what leaves the computer.
- **Claude committing or pushing through a change set:** a delegation never covers workspace changes, and a change set ends at the save.

## Sources

All read on 2026-12-08.

- Git documentation, <https://git-scm.com/docs/>, tracking git 2.56.1: git(1) (environment variables `GIT_CONFIG_*`, `GIT_SSH_COMMAND`, `GIT_ALLOW_PROTOCOL`, `GIT_TERMINAL_PROMPT`, `GIT_PAGER`), git-config(1) (`core.hooksPath`, `core.fsmonitor`, `core.sshCommand`, `ssh.variant`, `core.symlinks`, `credential.helper`, `http.followRedirects`, `protocol.allow`, `safe.directory`, `submodule.recurse`, `fetch.recurseSubmodules`, `user.useConfigOnly`, `include`, `hook.<name>.command`, `--no-includes`), githooks(5), git-hook(1), gitattributes(5) (2.56.0), gitcredentials(7) (2.51.1), git-commit(1), git-push(1), git-pull(1), git-merge(1), git-fetch(1), git-diff(1), git-log(1), git-var(1). The same pages were checked in the man pages of git 2.56.1.
- Git security advisories: <https://github.com/git/git/security/advisories>, GHSA-vp2w-7xxj-jvxr (2026-11-10), CVE-2025-48384 and CVE-2025-48385 (2025-07-08), CVE-2024-32002, CVE-2024-32004 and CVE-2024-32465 (2024-05-14).
- Git LFS, `docs/man/git-lfs-install.adoc` and `git-lfs-config.adoc`: <https://github.com/git-lfs/git-lfs>, main branch. `git lfs install` writes the `lfs` filter to global config and a pre-push hook.
- OpenSSH `ssh_config(5)`, OpenSSH 10.5p1 man page: `IdentityFile` accepts a public key file for a key in the agent, `IdentitiesOnly`.
- gix 0.91.0 (2026-11-22, MIT OR Apache-2.0, Rust 1.95): <https://crates.io/crates/gix>, `crate-status.md`, `README.md` and `STABILITY.md` at commit 8b8bb8b of <https://github.com/GitoxideLabs/gitoxide>. Sources of gix-transport 0.63.0, gix-credentials 0.43.0, gix-filter 0.37.0, gix-sec 0.17.0 and gix-diff 0.71.0. Advisories at <https://github.com/GitoxideLabs/gitoxide/security/advisories>.
- git2 0.21.0 (2026-05-18, MIT OR Apache-2.0) and libgit2-sys 0.18.8+1.9.7: <https://crates.io/crates/git2>, its CHANGELOG (no transports by default, `ssh` uses libssh2). libgit2 1.9.7: <https://github.com/libgit2/libgit2/blob/v1.9.7/COPYING> (GPLv2 with a linking exception that gives "unlimited permission to link the compiled version of this library into combinations with other programs"), `README.md`, `include/git2/*.h`, releases and advisories. libssh2 is BSD-3-Clause.
- Licences against [ADR 0014](0014-licence.md): gix and git2 are MIT OR Apache-2.0, compatible with GPL-3.0-or-later. libgit2 may be linked unmodified under its exception. A modified libgit2 stays GPLv2-only, which is not compatible. The system git is a separate program and is not shipped.
- Local tests on 2026-12-08 with git 2.56.1 (Homebrew) and 2.54.0 (Apple Git-157), with isolated config: `core.hooksPath=/dev/null` stopped a pre-commit hook. A `.gitattributes` naming an undefined filter ran nothing, and the same filter ran once defined with `-c`. Two clones of a bare remote reproduced the rejected push and the conflict of section 8. `log --follow` reported the rename of section 10.
