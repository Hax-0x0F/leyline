# Core: git

Part of [Leyline core](../README.md).

## Committing, pulling and pushing

A person commits, pulls and pushes a git workspace from the app with the
`git` program they chose ([ADR 0025](../../docs/adr/0025-git-workspaces-in-the-app.md)).
The core does it in `src/git_ops.rs`, behind the cargo feature `git`, which
the app turns on. The `leyline` command depends on the core without it
and has no command that commits, pulls or pushes, so Claude, which can run
that command, cannot do any of them. A release of the command is built
alone (`cargo build -p leyline-cli`), as for the `vault` feature, so the
module is not even in it.
Shells never run git themselves.

```rust
let settings = GitSettings { git, ssh, known_hosts };
let git = GitWorkspace::open(&settings, &workspace, &folder)?;
let status = git.status()?;
git.commit(&GitCommitRequest { paths: &checked, message }, &local.git)?;
let info = git.push_info(&local.git)?;          // the push sheet
git.push(&approval_from(info), &local.git)?;    // after the person's click
local.git.record_push(&info.url);               // the caller saves local state
```

Each call runs git, so a shell calls it off its main thread, one at a time
for a workspace, but `fetch_by_itself` may run next to the others. Two things run without a click ([ADR 0029](../../docs/adr/0029-automatic-commit-and-pull.md)):
the commit of each save and a fetch with a fast-forward. Push, merge and
the commit sheet each follow a person's click in the native UI.

### The runner

Only `src/git_ops/runner.rs` starts git. Every call gets:

- **A cleared environment** and a fixed list: `PATH=/usr/bin:/bin`, `LC_ALL=C`, `GIT_CONFIG_NOSYSTEM=1`, `GIT_CONFIG_GLOBAL` and `GIT_CONFIG_SYSTEM` set to `/dev/null`, `GIT_TERMINAL_PROMPT=0`, `GIT_EDITOR=true`, `GIT_PAGER=cat` and `GIT_ALLOW_PROTOCOL=ssh`. Also `GIT_NO_LAZY_FETCH=1` (a partial clone would fetch while the core only reads), `GIT_NO_REPLACE_OBJECTS=1`, `GIT_OPTIONAL_LOCKS=0` and `GIT_LITERAL_PATHSPECS=1` (a path is never a pattern). `GIT_SSH_COMMAND` is `false` for every call that does not reach a remote. `HOME` is not set, except `/dev/null` for a call with [a token](#a-token-for-an-https-remote). The only value taken from the app's environment is `SSH_AUTH_SOCK`, for a call that reaches a remote.
- **`--git-dir` and `--work-tree`** of the workspace folder, whose path comes from the folder's open handle and is checked to name the same folder.
- **The same `-c` switches:** `core.hooksPath=/dev/null`, `core.fsmonitor=false`, `core.attributesFile=/dev/null`, `core.askPass=`, `core.symlinks=false`, `core.protectHFS=true`, `core.protectNTFS=true`, `core.pager=cat`, `ssh.variant=ssh`, `submodule.recurse=false`, `fetch.recurseSubmodules=false`, `push.recurseSubmodules=no`, `credential.helper=`, `http.followRedirects=false`, `merge.conflictStyle=merge`, `commit.gpgSign=false`, `tag.gpgSign=false`, `gc.auto=0`, `maintenance.auto=false`, `color.ui=false` and `user.useConfigOnly=true`. `diff`, `log` and `diff-tree` also get `--no-ext-diff --no-textconv`.
- **A check of its arguments** before git starts (`refused_argument`): only the subcommands the core uses, and never an argument of ADR 0025, section 7. Refused: a force push in any form (`--force`, `-f`, `--force-with-lease`, `--force-if-includes`, a `+` refspec), `--delete`, `-d` and a refspec with an empty source, `--mirror`, `--prune`, `--hard`, `--amend`, a merge strategy (`-s`, `--strategy`, `-X`, `--strategy-option`), `--autostash` and `--rebase`. Also refused: the subcommands `reset`, `checkout`, `restore`, `clean`, `stash`, `rebase`, `cherry-pick`, `revert`, `branch`, `tag`, `pull`, `clone` and others. `init`, `ls-remote` and `ls-tree` are allowed for a new repository and a clone ([Making a repository and cloning](#making-a-repository-and-cloning)). Before `--`, an argument that starts with `-` must be on a fixed list of the options the core passes to that subcommand (`OPTIONS` in `runner.rs`), plus `--max-count=<digits>` for `log` and `--source=<commit id>` for `check-attr`. Anything else is refused, so a name read from the repository can never become an option such as `--upload-pack=…` or `--update-head-ok`. Paths after `--` are data and are not looked at. The repository and refspec of `fetch` and `push` also come after `--`, and they are still checked: a push refspec never starts with `+` or `:`, a fetch refspec writes only under `refs/remotes/`, and the repository of `fetch`, `push` and `ls-remote` never starts with `-`. A refused call returns `Forbidden` and never reaches git. In a debug build it also panics, because only a bug in the core can build one.
- **Its log:** `GitWorkspace::calls` gives the arguments of every call, which the two-person test checks.
- **Bounded output:** at most 64 MiB from standard output, after which the call is stopped, and the first 64 KiB of error output, which the core reads to the end so git never waits.
- **Its own process group,** so stopping a call reaches git and every program it started, such as `ssh` ([Cancelling and time limits](#cancelling-and-time-limits)).
- **The signal mask of the calling thread.** Rust's `std::process` passes it on to the child, and the core's lints forbid the `unsafe` call that would clear it. A thread that blocks signals, as the worker threads of Swift concurrency do, makes git and the `ssh` or `upload-pack` it starts deaf to `SIGTERM`. Git sends `SIGTERM` to its children when it stops after an error and then waits for them, so a fetch from an empty remote hung until the time limit (found in the macOS GUI loop `ui-workspace.sh`). A shell clears the mask around every call that can start git, and the macOS shell does it in `withSignalsUnblocked`.

### Cancelling and time limits

`fetch`, `pull` and `push` take a `GitCancel`, a flag that the shell sets
from any thread. Every git call also has a time limit,
`DEFAULT_GIT_TIMEOUT` (ten minutes) unless `GitWorkspace::set_timeout`
sets another. When the flag is set or the limit passes, the core sends
`SIGTERM` to the call's process group, and `SIGKILL` two seconds later if it
is still running. Git removes its lock files on `SIGTERM`. The operation
fails with `Cancelled` or `TimedOut`. A flag set before a call starts
refuses the call before git runs.

What an interruption leaves:

- **Fetch:** the branch, index and working tree are as they were, since a fetch never moves them. Remote-tracking refs are either as they were or updated, since git updates each ref in one step.
- **Pull:** the fetch is the only part that is ended. A cancel after it stops the pull before the merge starts. The merge (a fast-forward or a merge commit) is local, and neither a cancel nor the time limit ends it. So a pull leaves the repository either not merged at all, done, or as a merge in progress with its conflicts, which the merge sheet handles.
- **Push:** the remote updates its branch in one step, so it either got the commit or did not, and the next fetch shows which. Locally only the remote-tracking ref can change.

`tests/git_interrupt.rs` cancels a fetch and a pull while a stand-in `ssh`
hangs, and lets a fetch run over a short limit. Each time the refs, index
and status are unchanged, no merge started, no lock file is left, the `ssh`
process is gone, and the next pull works.

### Which git

`GitSettings` holds the paths of `git` and `ssh` and Leyline's known hosts
file. They are local state that the shell keeps for the person, never
shared data. `GitVersion::of` runs `git --version` with the cleared
environment, and every operation runs it again first.

- **Oldest git:** 2.45.0 (`GIT_MINIMUM`), the first with `GIT_NO_LAZY_FETCH`. An older one is refused (`TooOld`).
- **GHSA-vp2w-7xxj-jvxr:** `GitVersion::lacks_security_fix` is set for any number older than 2.50.2, 2.51.3, 2.52.1, 2.53.1, 2.54.1, 2.55.1 or 2.56.1 in its line, and for every release before 2.50. The shell warns before each operation, but the core does not refuse (decided by the user on 2026-12-08). A vendor's build, such as `2.54.0 (Apple Git-157)`, is judged by its number, because the core cannot tell whether the vendor backported the fix.

### Before each operation

`GitWorkspace::open` and every operation check, in this order:

1. The git version.
2. **The repository is at the workspace's top:** the workspace was read with `GitRepository::AtTop`, and `.git` is a folder, not a link or a `.git` file. A repository above the workspace, a linked worktree and a bare repository get no git operations (`NotAtTop`). So does a `.git` folder that keeps config, refs or objects in another folder: one with `commondir`, `gitdir` or `objects/info/alternates`. A `.git` copied by a sync tool can name any path there. A file in `.git/remotes` or `.git/branches` defines a remote in git's old layout, which git reads for a repository named without a `/`. It gives `ConfigKey` with that file.
3. **No `.gitmodules`** in the workspace (`Submodules`).
4. **The repository's config** (`git config --local --list --no-includes -z`), against the allow list accepted on 2026-12-08: `core.repositoryformatversion`, `filemode`, `bare`, `logallrefupdates`, `ignorecase`, `precomposeunicode`, `symlinks`, `autocrlf`, `eol`, `safecrlf`, `quotepath`, `checkstat`, `trustctime` and `untrackedcache`. Also `extensions.objectformat` and `refstorage`, `remote.<name>.url` and `.fetch`, and `branch.<name>.remote` and `.merge`. And `user.name` and `user.email`, added by the user on 2026-12-08 (they start no program, and the author of a commit comes from local state through `-c` anyway). Any other key, such as `include.path`, `filter.*`, `hook.*`, `credential.*`, `url.*`, `user.signingKey` or `remote.<name>.pushurl`, gives `ConfigKey` with the key and `.git/config`. `extensions.worktreeConfig` is not allowed, so git never reads `config.worktree`. Leyline never edits the file. The person removes the key with another tool.

   Each key is read as one value, so a key given twice gives `ConfigRepeated`. Git would otherwise use a value that Leyline does not show: with two `remote.<name>.url` lines, git pushes to both and fetches from the first, while the sheet shows the last. Only `remote.<name>.fetch` may repeat. Values that reach git must be plain, or they give `ConfigValue`: a remote or branch name in a key or in `branch.<name>.remote` has only letters, digits, `.`, `_`, `/` and `-`, starts with a letter or digit, and has no `..`. `branch.<name>.merge` is `refs/heads/` and such a name. A fetch refspec is `+refs/heads/*:refs/remotes/<name>/*` or `+refs/heads/<branch>:refs/remotes/<name>/<branch>`. Another refspec could force-update local branches or make another remote branch look like the upstream. The core passes its own refspec anyway (below), so it never uses these.
5. **A branch with an upstream:** `HEAD` names a branch (`Detached` otherwise), and the branch has `branch.<name>.remote` (a remote, not `.`) and `.merge` (`NoUpstream`). The upstream is `refs/remotes/<remote>/<branch>`, the ref that the core's fetch writes, whatever the remote's fetch refspecs say. Git's own `safe.directory` check stays on: a repository of another user gives `NotSafe`.

### Status

`status` reads `git status --porcelain=v2 -z --untracked-files=all
--no-renames`, and the commits in `HEAD..<upstream>` (not pulled, as of the
last fetch) and `<upstream>..HEAD` (not pushed), newest first, at most 200
of each with the total count, each with its author, e-mail address, date
and first line. `GitChange::leyline` says whether a path is a file of the
workspace layout, and `tracked` whether git tracks it. `merging` says that a
merge waits for its conflicts.

### Commit

`commit` takes the paths the person checked and the message they wrote. Each
path must be relative, outside `.git`, and a change in the working tree
now, not an unmerged one (`NotChanged`, `BadPath`). The core runs `git add
--all -- <paths>`, then `git commit --no-verify --no-gpg-sign
--cleanup=strip --file=- --only -- <paths>`, with the message on standard
input. `--only` commits exactly those paths, so changes that another tool
staged stay staged and uncommitted. The author is the one in local state
(`GitLocal::author`), passed as `-c user.name` and `-c user.email` with
`user.useConfigOnly=true`. Without it there is no commit (`NoAuthor`).
Commits are not signed. A commit during a merge is refused (`Merging`):
Finish commits the merge.

### The commit of each save

Every write says what it changed: `SavedChange` (`src/write/change.rs`)
holds the action, the kind and names of the objects, and every path the
write wrote, created or removed. A deletion's paths are each removed file,
the space's folder for a space, and each file whose references were
cleared. Its Undo has each removed file Leyline read and each file whose
references it put back, never the folder: files in it that Leyline does not
read come back from the Trash, but Leyline never wrote them. After a move
to the Trash that failed, nothing was deleted and no change is kept, so
nothing is committed. The FFI keeps the change with the
workspace that the write returns, and the shell takes it once, when it puts
that workspace in place, so every write path reaches one commit.

`commit_save` takes those paths and a one-line message that the shell wrote
in its interface language. It commits the files among the paths that
differ from the last commit, a folder standing for the tracked files below
it that changed or are gone, never for an untracked one, with the same
`add` and `commit --only` as the commit sheet, and
nothing else in the working tree. It needs a branch, not an upstream, so a
repository without a remote, such as a new one, gets its commits.
Paths are compared with git's in NFC, because git on macOS lists names in
NFC (`core.precomposeunicode`) while a file on disk can be NFD, so the commit
uses git's form. `NothingChanged` when no path differs and git tracks each
named file that is there. A named file that git does not see, because the
repository's `.gitignore` leaves it out or its name differs from git's only
in case, gives `Unseen` (found with `ls-files`), so the shell shows it
instead of nothing. A message with a line break or a
control character is refused (`BadMessage`), as is a save without an author
(`NoAuthor`): the save stays written and waits. Undo is a save of its own
and a commit of its own. Nothing is amended.

### A fetch by itself

`sync` runs two steps, which a shell that writes files runs apart.
`fetch_by_itself` fetches the upstream branch with the bound key, as
`fetch` does. It writes only objects and `refs/remotes/...`, never the
index, the branch or a file, so it may run while a save is written or
committed. `fast_forward_if_clean` then moves forward only when the branch
has no commit the remote lacks and no tracked file has a change
(`FastForward`). It never reaches the remote, and runs where the shell's
writes run, so no save lands between its check of the files and the merge.
Otherwise it changes nothing:
`Diverged` waits for a person's merge, `Waiting` names the changed files.
It never asks the person anything:

- with a git that may lack the security fix, nothing runs (`AutoPullOff`).
- a security key (`sk-…`) needs a touch, so `ssh` is not started (`NeedsTouch`).
- `ssh` runs with `BatchMode=yes` and `SSH_ASKPASS_REQUIRE=never`, in the
  cleared environment, so a key that needs a passphrase fails
  (`KeyRefused`), as does an agent that refuses.
- an unknown or changed host key is a `HostKey` question for a fetch by hand.
- an unreachable remote is `Unreachable`.
- `GitCancel::with_limit` ends each call sooner than the runner's limit, so
  an agent that waits for a confirmation ends the fetch (`TimedOut`).

**What `BatchMode` cannot stop:** an agent that asks for a confirmation
(`ssh-add -c`, or an agent of a password manager) shows its own dialog,
outside `ssh`. Leyline cannot tell such a key beforehand. The time limit
ends the wait, and the shell fetches by itself no more until the person
fetches by hand.

### Push

`push_info` gives what the sheet shows: the remote's name, its URL as
`.git/config` has it and without credentials, host, port and remote branch,
the commit to push, the commits in `<upstream>..HEAD` (all before the first
push), every file that any of them adds, changes or removes (`sent.rs`, also
past the 200 listed commits), the bound key's fingerprint, the person's own
audience note, and whether this computer pushed there before (`pushed_before`).

`push` takes a `PushApproval` that repeats the URL, the branch and the commit
from the sheet. If any changed, it is refused (`SheetOutOfDate`), so the
person approves exactly what leaves. A first push to a URL needs
`new_remote_confirmed`, the second confirmation that names the host
(`NewRemoteNotConfirmed`). The core runs `git push --porcelain --no-verify
--recurse-submodules=no --no-follow-tags -- <url> <commit>:refs/heads/<branch>`:
the commit by its id, never forced, no tags. `<url>` is the URL the sheet
showed and the key is bound to, never the remote's name: git pushes to every
URL of a remote and reads its other keys. A push to a URL updates no
remote-tracking ref, so after a push succeeds the core fetches the branch.
The push counts as done whatever that fetch does. A rejected push returns
`PushRejected` with git's reason, such as `fetch first`, and the only offer is a
pull. After a push succeeds, the caller records it with
`GitLocal::record_push` and saves local state.

### Pull and conflicts

`pull` is a fetch, then a merge. The fetch is `git fetch --no-tags
--no-recurse-submodules --no-write-fetch-head --quiet --refmap= -- <url>
+refs/heads/<branch>:refs/remotes/<remote>/<branch>`: the bound URL, as for a
push, and only the upstream branch, into its remote-tracking ref. Then:

- nothing when `HEAD` already has the remote's commit (`NothingNew`).
- `git merge --ff-only` when it can move forward (`FastForward`).
- otherwise `git merge --no-edit --no-ff --no-verify --no-autostash` (`Merged`, or `Conflicts` with the unmerged files). Never a rebase.

Before it, tracked files must have no uncommitted changes (`Uncommitted`
with the files): Leyline never stashes. Untracked files stay, and git refuses a
merge that would overwrite one. Drafts live outside the workspace and are not
touched. An author is needed for a merge commit.

**Attributes that resolve by themselves.** A `.gitattributes` file can name a
merge driver. Drivers from config cannot run (driver keys are refused), but
the built-in `union` driver keeps both sides of a conflict without asking.
Before a merge the core reads the `merge` and `conflict-marker-size`
attributes of every file changed on both sides, from the working tree and
from the remote's commit (`git check-attr --source`). A `merge` value other
than unset, set, `text` or `binary`, or a marker size other than 7, refuses
the pull (`MergeAttribute`) before anything changes.

**During a merge** git leaves `MERGE_HEAD`, and every ordinary write of the
core is refused ([Git operations and conflict markers](writing-notes.md#git-operations-and-conflict-markers)).

- `conflicts` lists each unmerged file with the base, this computer's and the remote's version, read from the index stages (`git ls-files -u`, `git cat-file blob`), and the file in the working tree with its version. A side that is not UTF-8 or is over the file size limit has no text.
- `save_resolution` is the only write allowed then. It takes the text, or `Resolution::Delete`, for a path that is unmerged or that the merge staged, and the version of the working file that the person resolved. A text with conflict markers is refused (`MarkersRemain`), and so is a file that changed since (`Changed`). The text is written as notes are, through the folder's handle without following a link, to a temporary file that is then put in place, with the version checked again. Then `git add` (or `git rm`) marks it resolved. The check for secrets is not run, since the text comes from commits. The person can edit it.
- `finish_merge` commits the merge only when no file is unmerged (`Unresolved`), no merged file has markers, the working tree matches what is staged, and the workspace, read again, has no error in any merged file (`CheckFailed` with each problem).
- `abort_merge` runs `git merge --abort`. The shell confirms first: resolved text is lost, no commit is.

#### Merging by object and field

For Leyline's own files the person does not compare three texts. The core
merges by object and field ([ADR 0033, section 10](../../docs/adr/0033-main-window-layout-and-look.md#10-storage-stays-git-the-interface-stops-saying-git)),
with the comparison of [ADR 0015](../../docs/adr/0015-single-file-workspace.md#conflicts)
that `.leyline` files use (`compare_sources` in `single_file/compare.rs`, and there
is no second one). Three calls, all in `src/git_ops/plan.rs`:

```rust
let plan = git.merge_plan(&limits)?;                       // reads only
let preview = git.merge_preview(&plan.token, &picks, &limits)?;   // reads only
let head = git.finish_merge_plan(&plan.token, &picks, &local.git, &limits)?; // Finish
```

- **The plan** reads the base, this computer's and the remote's version of each unmerged file from the index. A file is split into blocks: the text before the first field, each field of an object or of a procedure's front matter with the comments above it, a procedure's closing fence, and each section of a procedure's text or of a note. A field or section that only one side changed, or both in the same way, is **combined** (`PlanFile::changes`). One that both sides changed differently, or that one side deleted and the other changed, is a **choice** (`PlanFile::choices`, with the base's, this computer's and the remote's text, `None` for a deletion). A file that one side added or deleted, or both added, is one choice for the whole file. The core never picks a side.
- **Changed means the value or the text as written.** A YAML comment, another quoting or spaces at the end of a section's last line change no value, and count all the same. So a value that one side changed, next to a comment that the other changed in the same field, is a choice. Blank lines at the end of a block are the exception: a block takes them or loses them when another is added after it, so where both sides differ from the base only the rest of the block is compared. **Order:** when one side moved fields or sections and the other added none, the result has the moved order. It is one choice for the whole file when both sides moved them in different ways, both added the same ones in different places, or one moved some and the other added some. So is a file with sections under one heading line, which are told apart by their place only, when both sides changed them in different ways, and a file where both changed the text before the first field or the closing fence. A file that is not Leyline's, or has a side that is not UTF-8 or over the size limit, is `PlanFile::manual`: the three versions as before, resolved with `save_resolution`.
- **A combined text is checked, not trusted.** It is built from the blocks as written, so comments and quoting stay. It is read again with the comparison's own reader and must hold exactly the chosen values. The plan checks the all-mine and the all-theirs choices. If one fails, or the file is not a plain block mapping (a repeated key, a flow mapping at the top, a second document), or is not one note or one object with the same id in all three versions, the file is one choice for the whole file. The chosen mix is checked too, since a mix can fail where all of one side holds: a section that opens a code block and never closes it swallows the sections that another choice puts after it. Such a file is named in `MergePreview::unfit`, has no text, and Finish refuses it with `ChoicesDoNotFit` before anything is written. The person chooses differently, such as one side for every place in the file, or aborts.
- **The preview** returns the text of each resolved file for the choices made so far, the choices still missing, and the errors of Leyline's check on the merged result (the working tree with these files replaced, with the same errors that block `finish_merge`). `MergePreview::can_finish` is true only when no choice is missing, none is unfit and no error is left.
- **Finish** (`finish_merge_plan`) is the person's click. It refuses before it writes anything: a plan whose `token` is not the index now (`PlanChanged`), a missing choice (`ChoicesMissing`), choices that do not fit together (`ChoicesDoNotFit`), a file left to resolve by hand (`Unresolved`), a file that another program changed (`EditedElsewhere`), and a check that fails (`CheckFailed`). Then it writes each file through `save_resolution` and commits through `finish_merge`. A failure while writing leaves the merge going with the files written so far resolved, and the person can look again or abort. Nothing is written or committed by the plan or the preview. The token is a SHA-256 of the unmerged entries and the two commits, so a plan made before a resolution is refused after it. **A file changed by another program** while the merge waits, without `git add`, is not written over. A conflicted file is compared with git's `AUTO_MERGE` tree, which holds the files as `git merge` left them, so a change made before the plan was read counts too. A file that the merge staged is compared with the index. `MergePreview::edited` names them. A conflicted file that already holds what Finish would write passes. Without `AUTO_MERGE`, as after `git merge -s resolve` by hand, every conflicted file is refused. `git merge --abort` drops such a change too, so a shell says that before it stops a merge. A change between this check and the write is not seen.

### Counts in words

`sync_counts` (`src/git_ops/counts.rs`) gives the two numbers that the
interface says in words (ADR 0033, section 10): `not_sent`, how many changes
are here that the remote lacks ("3 changes not sent"), and `changes_waiting`,
whether the remote has changes that are not here ("Changes from others are
waiting"). Each save is a commit ([ADR 0029](../../docs/adr/0029-automatic-commit-and-pull.md)),
so a change is a commit. Before the first push, every change counts. The
numbers are as of the last fetch, which the app makes by itself. The call reaches
no remote. `status` and the push sheet keep the commits themselves for
More › Info. A workspace with no remote gives `NoUpstream`: the shell shows
no counts.

### Credentials

SSH remotes are reached with a key: `ssh://`, `git+ssh://` and
`user@host:path`. An **HTTPS remote** is reached with a token, when the shell
made the workspace with `with_https` ([below](#a-token-for-an-https-remote)).
Without it `https://` gives `HttpsNotYet`. A plain `http://` URL and other
URLs, including local paths and `file://`, give `UnsupportedRemote`.

- **The key:** each remote URL is bound in local state to one public key file (`GitLocal::bind_key`). The core reads that file only to check that it is one OpenSSH public key line and to show its fingerprint. It never reads a private key. A remote without a binding, or whose URL changed since, gets nothing (`NotBound`).
- **`GIT_SSH_COMMAND`** is the chosen `ssh` with `IdentitiesOnly=yes`, `IdentityFile` set to the public key file (the agent signs, and a private key next to it is read by `ssh` only), `BatchMode=yes`, `StrictHostKeyChecking=yes`, `UserKnownHostsFile` set to Leyline's known hosts file, `GlobalKnownHostsFile /dev/null`, `KnownHostsCommand none` and `UpdateHostKeys=no`. It also has no forwarding, `PermitLocalCommand=no`, `ControlMaster=no` and `ControlPath=none` (a connection master from `~/.ssh/config` would leave git's process group and outlive a cancel), and time limits. Paths are quoted for `sh` and for `ssh`, which expands `%`.
- **Host keys:** when `ssh` refuses the host key, the core runs `ssh` once more against the host with an empty temporary known hosts file, `StrictHostKeyChecking=accept-new` and every way to log in turned off, so `ssh` records the key the host shows and then fails to log in. It returns `HostKey` with the host, port, key type, fingerprint and the fingerprints Leyline knew for that host before (none for a new host). The words "Host key verification failed" can also come from the server after login. So when the probed key is one Leyline already knows, the core reports git's failure as it is, not as a host key problem. After the person confirms a key for a new host, `confirm_host_key` writes exactly that line to Leyline's known hosts file, through a temporary file readable only by this user. A changed key is never kept: the core reads the file again and returns `HostKeyChanged` when it has another key for those names, or when the question was about a changed key.
- The person's `~/.ssh/config` still applies, as ADR 0025 says.

#### A token for an HTTPS remote

[ADR 0025, section 3](../../docs/adr/0025-git-workspaces-in-the-app.md#3-credentials)
and [ADR 0033, section 10](../../docs/adr/0033-main-window-layout-and-look.md#10-storage-stays-git-the-interface-stops-saying-git).
The person makes a token on the git server and enters it in the native UI. The
shell keeps it in the keychain and gives the core a `TokenKeeper`. Code is in
`src/git_ops/https.rs` and needs both features `git` and `vault`.

```rust
let access = HttpsAccess::new(askpass, socket_folder, keeper)?;
let git = GitWorkspace::open(&settings, &workspace, &folder)?.with_https(access);
let made = NewRepository::init_in_new_folder(&settings, &parent, "Team")?.with_https(access);
```

- **Bound to the host.** The keeper is asked for the token of `TokenHost` only: the lower-case host and the port of the URL that git is given, 443 by default. It answers for exactly that origin, so a token for `example.com` is never offered for `example.com:8443`, `git.example.com` or `example.org`. A remote with no token gets `NotBound` before git runs.
- **Through the askpass program.** The token is sealed (`leyline_sealed`) and handed once, over a private socket, to `leyline-askpass`, as the SSH password is. Git runs with `GIT_ASKPASS` naming it, `LEYLINE_ASKPASS_GIT_HOST` naming the one `host[:port]`, `LEYLINE_ASKPASS_GIT_USER` (the user name of the URL, or `git`), `GIT_ALLOW_PROTOCOL=https`, an empty credential helper list, `GIT_TERMINAL_PROMPT=0` and `http.followRedirects=false`. The program answers `Username for 'https://host':` and `Password for 'https://host':` only when the prompt names exactly that host over HTTPS. A prompt for another host, such as one a redirect would lead to, gets nothing and leaves the socket unused.
- **Nowhere else.** The token is never an argument, an environment value, a file, part of a URL or of `.git/config`, and the core has no accessor for it. Git keeps nothing, since no credential helper is listed. An error carries git's own words, which hold no credential.
- **No `~/.netrc`.** Git lets libcurl use it, and libcurl finds the home folder without `HOME`, so an entry for the host would be sent in place of the token. `HOME` of the call is `/dev/null`: libcurl takes a `HOME` that is not empty as it is, and no file is below it. Checked on 2026-12-21 with git 2.54.0 (Apple Git-157) against a local server with a temporary home: the entry went first without the override, the token with it. The sources are `http.c` of git 2.54.0 (`CURL_NETRC_OPTIONAL`) and `lib/netrc.c` of curl 8.7.1.
- **The URL** is `https://[user@]host[:port]/path`, read the one way git reads it. A password after the user name is `PasswordInUrl`. A query, a fragment, a space or a backslash is `UnsupportedRemote`. The push sheet shows the host and the URL without the user name, and no key fingerprint.
- **No hosting API.** Leyline cannot tell whether a token is valid, has the right scope or has expired. Git's refusal is what the person sees.
- **Not handled:** a proxy (the environment is cleared, so `HTTPS_PROXY` is not read), a client certificate, and a server that needs a different user name than the one in the URL.

### For the shell

`leyline-ffi`'s `git` module gives the same operations shaped for sheets.
Every call runs git, so the shell calls it off its main thread, one at a
time for a workspace.

- `git_program_version(path)` for the settings: the version line, `lacks_security_fix` for the warning, `too_old`.
- `OpenWorkspace::open_git(GitPaths)` returns a `GitRepo`, or the reason it cannot (`GitFailure`, with the config key and file, `NotAtTop`, `NoUpstream` and so on).
- `GitRepo`: `status`, `commit(paths, message, logins)`, `commit_save(paths, message, logins)`, `fetch_by_itself(logins, seconds)` and `fast_forward_if_clean()` (ADR 0029), `fetch`, `push_info` (the `PushSheet`), `push(PushApprovalValue, logins)`, `pull`, `conflicts`, `save_resolution(path, working_version, text or none to delete)`, `finish_merge`, `abort_merge`, `note_suggestions(note, missing)`, `cancel()` (stops the fetch, pull or push that runs now, from any thread) and `set_timeout_seconds`. A commit, pull, finish or abort returns the workspace read again.
- **Host keys:** a call that meets an unknown or changed host key fails with `GitFailure::HostKey` and a `HostKeyPrompt` (host, port, key type, fingerprint, earlier fingerprints, token). After the person confirms an unknown key, `confirm_host_key(token)` keeps it, and the shell runs the call again. Each token works once. A token for a changed key gives `HostKeyChanged`, so no shell has to enforce that rule on its own.
- **Merge by object and field** (ADR 0033, section 10): `merge_plan` returns a `MergePlanInfo` with a token and, for each file, the changes that were combined, the choices (`MergeChoiceInfo` with the base's, this computer's and the remote's text) and, for a file that is not Leyline's, `by_hand` with the three versions. `merge_preview(token, picks)` returns the text of each file for the choices made so far, the choices missing, the problems of the check and `can_finish`. `finish_merge_plan(token, picks, logins)` is Finish. A stale token is `SheetOutOfDate`. Choices that do not fit together are in the preview's `unfit`, and files changed by another program in its `edited`. Finish gives `ChoicesMissing` or `ChoicesDoNotFit` with the files, `Unresolved` for a file left to resolve by hand, `EditedElsewhere` with the files, and `CheckFailed` for a failing check. `save_resolution` and `finish_merge` stay for files that are not Leyline's. The code is in `leyline-ffi`'s `merge_plan` module.
- **Counts:** `sync_counts()` returns `not_sent` and `changes_waiting`. `status()` is unchanged and keeps the commit lists for More › Info.
- **A token for an HTTPS remote:** `OpenWorkspace::open_git_https(paths, askpass, socket_folder, keychain)` opens the repository as `open_git` does and lets it reach HTTPS remotes. In the `git_token` module, `git_token_set(keychain, url, token)` keeps a token under `https://host:port`, `git_token_kept(keychain, url)` says whether there is one and `git_token_clear(keychain, url)` empties the item (the keychain trait has no delete). **No call returns a token.** A token must be visible characters without spaces, at most 4096 bytes. An address with a password, `http://` or an SSH address is refused with the address as git would read it, never with a credential. `NotBound` for an HTTPS remote means that no token is kept for its host.
- **Joining over HTTPS:** `git_clone_start_https(paths, parent, name, askpass, socket_folder, keychain)` is `git_clone_start` with the same access as `open_git_https`, and `GitClone::run(url, None, limits)` then needs no key. A host without a kept token is `NotBound` before git runs.
- **Local state** goes through `Logins`, which holds the workspace's local state: `git_settings`, `set_git_author`, `bind_git_key(url, key_file)` (the path must end in `.pub`, and the file must be a public key), `unbind_git_key`, `set_git_audience`. Each change is saved in the keychain at once. A successful push records itself there.

`tests/git.rs` in `leyline-ffi` binds a key, refuses a file that is not a
public key, commits, shows the push sheet, answers a host key prompt once,
pushes, finds the push recorded in the keychain, and pulls with nothing new.
It also saves and renames a procedure and commits each change the FFI
kept: one commit of its file, then one of the old and the new file.

### Rename suggestions

For a broken link to a missing note (issue #54, ADR 0025, section 10),
`GitWorkspace::renamed(path)` finds where git recorded the note went, with
the same runner and checks. `git log --follow` follows a file back from a
path that exists. From a path that is gone it shows only the commit that
deleted it (`D`), not the rename, as a test with git 2.56.1 on 2026-12-08
showed. So the core asks `git log --follow -M --name-status -z
--max-count=1 -- <path>` for that commit, then `git diff-tree -r -M
--name-status -z <commit>^ <commit>` for its renames, and takes the one from
the missing path. A chain of renames is followed up to eight steps, to a
path that the working tree has. A root commit, a plain delete or a path
that git never had gives `None`.

`Workspace::note_suggestions(note, missing, git)` offers that note first when
the workspace has it, then the notes with the same file name
([Links in notes](note-links.md#links-in-notes)). A git error leaves only
the second source. Without a chosen git, only the same file name is offered,
as ADR 0018 says.

### Local state

The git part of local state (`LocalState::git`, a `GitLocal`) holds the
author, and for each remote URL the bound public key file, the person's
description of who reads it, and whether this computer pushed to it
([Local state](local-state.md#local-state)). It is kept with the rest of a
workspace's local state, so "pushed before" is counted for each workspace,
not for the computer: a second workspace with the same remote asks the
second confirmation again. A state carried to a new place keeps the author,
descriptions and pushes, and drops every key binding.

### Making a repository and cloning

[ADR 0030](../../docs/adr/0030-creating-workspaces.md) makes every new
workspace folder a repository, and lets a person join a team's workspace
with a URL. `src/git_ops/create.rs` does it with the same runner.

```rust
let made = NewRepository::init(&settings, &folder)?;   // git init, branch main
// read the workspace again, then the first commit is a save's:
git.commit_save(&SaveCommit { paths: &["leyline.yml".into()], message }, &local)?;
git.set_remote(&url)?;                                  // after the person confirmed it

let made = NewRepository::init_in_new_folder(&settings, &parent, "Team")?;
let cloned = made.clone_from(&url, &local, &cancel, &limits)?;
```

- **`NewRepository::init`** runs `git init -q --template= --initial-branch=main`. No template means no sample hooks and no other files from the git installation. A folder with a `.git` is refused (`AlreadyRepository`). The config that `init` writes is checked against the allow list at once. Making a folder workspace a repository ([ADR 0030, section 4](../../docs/adr/0030-creating-workspaces.md#4-open-workspace-on-a-folder-without-git)) is the same call, and the shell then commits Leyline's own files through `commit_save` and lists the others.
- **`GitWorkspace::set_remote`** writes `remote.origin.url`, the standard fetch refspec, and `branch.<branch>.remote` and `.merge` with `git config --local -- <key> <value>`. This and a clone are the only places where Leyline writes git config. A remote or upstream that is there with other values is never changed (`RemoteExists`). The same values again are skipped, so a call that stopped halfway can run again. Only SSH and HTTPS URLs pass (`remote_view`, which the sheet uses to show the URL without credentials and the host). The host shown must be the one git hands to `ssh`, so a URL that git reads another way is refused (`RemoteUrl::parse`). In the `host:path` form git connects to the part after an `@` inside brackets and takes a port from them, so brackets are refused there. An IPv6 address fits `ssh://[address]:port/path`. A `:` in a host outside brackets is refused, and so is a `%` in a host, which git decodes. A user name has only letters, digits, `.`, `_` and `-`. An `ssh://` URL with a password after the user name is `PasswordInUrl`: SSH never takes a password from a URL, and git would hand it to `ssh` as the user name, where an error shows it. It is refused before git, `.git/config` or local state gets the URL. A test compares the host and port with the arguments that git gives a stand-in `ssh`. Until the first push, the branch is not on the remote, and a fetch that finds no remote ref for a branch without a remote-tracking ref is not an error.
- **`NewRepository::clone_from`** makes what `git clone` would, without it. It works in a folder that `init_in_new_folder` made, with nothing but `.git` and no commit. `git ls-remote --symref -- <url> HEAD` names the default branch. No branch is `EmptyRemote`, and a name that is not plain is `NoDefaultBranch`. `symbolic-ref` points the unborn branch at it. `git fetch -- <url> +refs/heads/<b>:refs/remotes/origin/<b>` runs with the key bound to the URL, as every fetch, and with `transfer.fsckObjects=true`, so a malformed object or a tree with a repeated entry fails it. Then the tree of that commit is read with `git ls-tree -r -z -l --full-tree` and checked. It has no mode `120000` (a link), `160000` (a submodule) or other non-file entry, no `.gitmodules` and no part named `.git`. These two are compared as git's own path protections compare them: in any case, without the code points HFS+ ignores, without trailing dots and spaces, and with the short NTFS names `git~1` and `gitmod~1`. Git refuses such a path too, with `core.protectHFS` and `core.protectNTFS`, which every call pins, since only Apple's build turns the first on by default. Its names are ones a `.leyline` file may have (`archive::check_name`). No two differ only in case or Unicode form, compared with full Unicode case folding as APFS does (`ſ` and `s`, `ß` and `ss`, the Kelvin sign and `k`), and no path repeats or is both a file and a folder. The limit of a single file applies to the files the layout reads (`layout::is_workspace_file`), the only ones Leyline loads. Every file counts towards the total size and the number of files (`Limits`), so a team's larger PDF clones. `leyline.yml` at the top is read with `git cat-file blob` and must pass the checks of a workspace file. Only then the unborn branch is fast-forwarded to the checked commit with `git merge --ff-only`, which checks the tree out with `core.symlinks=false`. If `git status` then lists a tracked file that differs from the commit, two names were one file on this disk in a way the name check missed, and the clone is refused (`ChangedOnDisk`) with the files written. Otherwise the upstream is written. A refusal is `CloneRefused` with what was found and the path. The working tree is still empty, and the shell moves the folder to the Trash. A host key question stops the clone where it is. After the person confirms the key, `clone_from` runs again from there. Nothing bounds the size of what the fetch receives: the whole history of the branch arrives before the tree check. Only the time limit of each call and Cancel stop it, so a server that sends slowly can hold `ls-remote` and the fetch for the full limit each.
- **Why a merge and not `checkout`.** A fast-forward of an unborn branch with `merge --ff-only` updates the branch and checks the tree out in one call the runner already allows. `checkout` stays on the list of section 7, so the two-person test's check that no call names it still holds.

### What remains

- **A bug in git** can still be reached by repository content. Only a fixed git protects against known ones, and Leyline warns about an old one without refusing it.
- **A conflict in a binary file, or one over the size limit,** has no text to show. The person resolves it with another tool, or by `Resolution::Delete`.
- **An agent's own confirmation dialog** can appear during a fetch by itself, as above.
- **Prototypes:** the two-person test uses a stand-in `ssh`, so a real `sshd`, an agent and `~/.ssh/config` are not tested here. The HTTPS tests use a stand-in `git` for the network calls, so a real HTTPS server, TLS and the exact prompts of a git version are not tested here. The prompts follow `credential.c` and the real askpass program is used.
- **A token has the access the person gave it** on the server, until it is revoked. The host that gets it, and anyone who can read its traffic after TLS ends, can use it. Leyline cannot narrow it.
- **A merge by object and field is as good as its blocks.** A file that cannot be split or ordered safely is one choice for the whole file, never combined by guess. A comment above a key belongs to that key, so it moves, goes or is chosen with it, also when the person meant it for the key above. A comment moved from one field to another next to an edit of the first can end up twice. Blank lines at the end of a block follow the block that is taken.

### Tests

`src/git_ops/tests.rs` checks the parsing of versions, config, status, commits
and URLs, the allow list, repeated keys and plain values, the arguments of
section 7, options outside the core's list, refspecs after `--` and ordinary
calls, the SSH command's quoting, fingerprints, and that a changed host key
is never confirmed. `tests/git_two_people.rs` runs the
git on `PATH` and fails, never skips, without it. Both CI jobs run them: the Linux job through `scripts/check.sh`, the macOS job through `platform/macos/scripts/check-macos.sh`:

- **The two-person test** of ADR 0025, section 8, on copies of the synthetic `valid-workspace` fixture, with a bare remote that has `receive.denyNonFastForwards=true`, reached over the SSH transport through a stand-in `ssh` script that checks host keys and runs git's server programs locally. A pushes a line of a note and a field of a resource. B's push of the same line and another field is refused and the remote is unchanged. B pulls with a draft kept, the resource merges and the note conflicts, an ordinary save is refused. The three versions match. B resolves keeping both lines, finishes and pushes. A pulls by fast-forward. Both end on one commit with both lines and fields and all four commits, the remote only moved forward, and no call had an argument of section 7. Every fetch and push named the URL after `--` with one refspec, every `ssh` got `IdentitiesOnly`, `BatchMode` and `StrictHostKeyChecking`, and each person confirmed the host key once.
- `tests/git_review_poc.rs`, from the review of #56. A second `remote.<name>.url` is refused, as is a remote named `--update-head-ok` or `--upload-pack=…`. So is a `.git` folder with `commondir`, `gitdir`, `alternates` or files of the old remote layout, and a `.git` file. Fetch and push name the URL. A server's "Host key verification failed" with a known key is not shown as a changed key.
- `tests/git_auto.rs` (ADR 0029): a save is one commit of only its paths, as the author, with one line. Other changes and files stay, also a staged one. A folder takes only the tracked files below it. A name in NFD is committed, and an ignored file is `Unseen`. The same text again commits nothing. A message with a body and a save without an author are refused. Undo of a note and of a deletion are new commits on top, whose tree equals the one before. Undo of a space's deletion leaves the untracked files that came back with its folder out. The fast-forward's only merge is `--ff-only`. A fetch by itself changes no file, the index or the branch, and a save is committed while it waits for a remote that does not answer. It moves forward, waits for a changed tracked file, and leaves a diverged branch, its files and `HEAD` alone. It stops instead of asking: a refused key in batch mode, an agent that hangs (the time limit), an unknown host key (nothing kept), a security key and an old git (`ssh` not started). A repository without a remote gets its first commit.
- `tests/git_merge_plan.rs` (ADR 0033, section 10): throwaway repositories from the synthetic `valid-workspace` fixture, with the merge started by the system git. Edits to different fields of one object, to two objects, and to one field. A note changed in different sections and in the same section. Sections added on both sides. A procedure's front matter and body. A deletion against a change. A file added on both sides. A comment next to a field change. A comment or trailing spaces that show in no value, in the head, a field, a procedure and a note, by one side, both the same and both differently. A moved field or section. Repeated headings. Choices that do not fit together. A file that is not Leyline's. A failing check that blocks Finish. A plan that is out of date. The counts. Each checks that nothing is written before Finish and that a choice is never made by the core.
- `tests/git_https.rs` (token, both features): a stand-in `git` asks the real `leyline-askpass` as git does, for the host of the URL and for another host. The token reaches the first and not the second. The keychain is asked only for the URL's host. A host or port without a token never starts git. Plain `http://` and a password in the URL are refused before anything is asked. The token is in no argument, no file of the workspace or `.git`, no error text and no `Debug` output.
- An HTTPS remote without a token set up, keys outside the allow list, `.gitmodules`, a detached `HEAD`, no upstream and a repository above the workspace are refused.
- `tests/git_renames.rs`: a note renamed twice in two commits is found at its place now and suggested before a note with the same file name. A deleted note and a path git never had give nothing. A path outside the workspace is refused. Every `log` and `diff-tree` call has `--no-ext-diff --no-textconv`.
- `tests/git_workspace_creation.rs` (ADR 0030, section 6): a new repository gets its workspace file as the first commit, without hooks from a template. A second `init` is refused. An HTTPS remote is shown without its user name, one with a password and a plain HTTP one are refused, and so is an SSH one with a password. The remote is written once, again with the same values, and never with another URL. A fetch before the first push finds nothing. The first push sends the one commit. A folder workspace made a repository commits only Leyline's files, and a README stays untracked. A clone of a bare remote with the default branch `trunk` checks it out with its upstream, and nothing is left to pull or push. An empty remote and a taken folder name are refused. Clones with a symbolic link, a `.gitmodules` file, a submodule entry, no `leyline.yml` or a `leyline.yml` of another kind are refused with the path, the working tree keeps only `.git`, the branch stays unborn and no remote is written. No call names `checkout` or `clone`.
- A `pre-commit` hook in the repository and a filter named by `.gitattributes` never run. A commit without an author or of an unchanged path is refused, and only the named path is committed.
