# macOS: git workspaces

Part of [Leyline for macOS](../README.md).

## Git workspaces

A person commits, pulls and pushes a workspace whose folder has `.git` at
its top, with the `git` program they chose
([ADR 0025](../../../docs/adr/0025-git-workspaces-in-the-app.md)). The core
runs git, with its hardening, and decides what is allowed
([core: git](../../../core/docs/git.md)). The shell never runs git: it
asks, shows and calls the core off the main thread, in the queue that
saves use, so the workspaces that come back replace each other in order.

- **Choosing git:** Settings › Git shows the chosen program's path and what
  `git --version` said, and offers the places where git is often installed
  that exist on this Mac. The choice is a local preference, never workspace
  data. Until git is chosen, the git window says so and links to Settings.
  The same pane chooses the `ssh` program, `/usr/bin/ssh` by default.
- **A git without the fix for GHSA-vp2w-7xxj-jvxr:** Settings and the git
  window say as text that a hostile server can run code on this computer
  during a pull or checkout, and which versions are fixed, with Homebrew as
  one way to install one. Before each commit, fetch, pull, push, finish or
  abort an alert says it again. **Continue Anyway** goes on; Cancel answers
  Escape, and no button is the default.
- **The git window** (Git › Show Git Window, or the Git item in the
  toolbar, which shows the last status that window read and is not there for
  a workspace without git) shows the program,
  the remote with its URL without credentials, the bound key's fingerprint
  and file, the person's description of who reads the remote, the author,
  the branch and its upstream, the changed files (files that are not
  Leyline's are marked), and the commits not pushed and not pulled, the
  latter as of the last fetch. **Fetch**, **Pull**, **Commit…** and
  **Push…** are at its foot and in the Git menu. Every command opens the
  window, so its questions have one place.
- **What runs by itself:** nothing while the git window is closed. While
  it is open, the status, which is local and changes nothing, is read when
  it opens, after each save and after each operation. Nothing reaches the
  remote without a click.
- **No git operations:** the window and the alert of any command name the
  reason: a `.leyline` file, a repository above the workspace, submodules,
  no branch or no upstream, another user's repository, a `.git` folder
  that keeps its data in another folder, or a key of `.git/config` that is
  outside the allow list, given twice, or has a value Leyline does not pass
  to git, named with the file. Leyline never edits that file.
- **The remote's key:** Choose Key… binds a public key file (`.pub`) to the
  remote's URL, in local state. An operation that finds no binding asks for
  it first. Remove takes the binding away. An HTTPS remote shows the core's
  reason: it waits for Leyline's own credential helper.
- **Host keys:** an unknown host key stops the operation and shows its
  type and fingerprint; **Trust and Continue** keeps it in Leyline's own
  known hosts file for git and runs the operation again, and Cancel is the
  default. A changed key is a hard stop, as in the SSH tab: a critical
  alert with the new and the earlier fingerprints, the explanation that
  another server may answer and nothing was sent, and only OK. The new key
  is never kept (decided on 2026-12-08).
- **Commit…** lists every change. Leyline's files are checked; other files
  are unchecked and marked as not checked for secrets, and checking one
  shows a warning. The message starts with a line that names the changed
  objects, which the person can change. The first commit asks for the
  author's name and e-mail address, kept for the workspace on this
  computer; Change… in the window changes them. A commit is never part of a
  push.
- **Push…** shows a sheet with the host in large type, the remote, its URL
  without credentials, the branch on the remote, the bound key, the commits
  and files that leave, the sentence that everyone who can read the
  repository there may get them, and the person's own description of who
  reads it. Push is not the default, so Return never pushes. A URL that
  this workspace never pushed to asks once more, naming the host, with
  Cancel as the default. When the branch changed meanwhile, the sheet
  shows again. A refused push offers only **Pull**.
- **Pull** is refused while tracked files have changes, with **Commit…** as
  the offer; Leyline never puts changes aside. While a fetch, pull or push
  runs, the window shows what it does and **Cancel**, which stops git and
  its `ssh`. A merge that started is never stopped.
- **Merge conflicts:** a pull that stops at a conflict opens the merge
  window. It lists each unmerged file with the base, this computer's and
  the remote's version, and the resolution, which starts as the file with
  git's markers. **Keep This Computer's**, **Keep the Remote's** and
  **Keep Both** replace one part; the text can also be edited. **Save
  Resolution** is refused while a marker remains. **Remove File…** resolves
  a file that one side removed. **Finish Merge** commits the merge when no
  file is unmerged and the merged objects pass Leyline's check; the core's
  problems are listed otherwise. **Abort Merge…** asks first: resolved text
  is lost and no commit is. Abort is destructive and never the default.
- **Broken links** (issue #54): in a git workspace with git chosen, a broken
  link to a note first offers the new name that git recorded for the
  missing note, as "(renamed, as git recorded)". Links to Fix says it
  too. The mark is shown only when it is certain: when git's note is also
  the first note with the same file name, the two lists are the same and
  nothing is marked.
- Strings are in their own catalogue,
  [Git.xcstrings](../Sources/Leyline/Resources/Git.xcstrings). Fetch and
  Merge are undecided terms, so the Polish text uses the English words.

### Limits

- **No readable difference per file** on the commit sheet, which ADR 0025,
  section 4 asks for: the core's API has no call that gives it, so the sheet
  lists each file with its kind of change only.
- **No suggested author:** ADR 0025, section 4 allows suggesting the name
  and e-mail address of the person's global git config. The shell never
  reads that file and the core's API has no call for it, so the person
  types them the first time.
- **No way to accept a changed host key** in this version; see Host keys.
  The core refuses it too (`HostKeyChanged`), so this does not rest on the
  shell alone.
- **A save waits** while a fetch, pull or push runs, because git calls go
  through the queue of saves to keep the workspaces in order. Cancel ends
  the operation. A broken link's menu does not wait: it offers the notes
  with the same file name then.

### Guidelines applied

From the local copy of the HIG (release 2026-09-27, Apple's pages of
2026-09-12):

- *Sheets:* commit and push are sheets of the git window with Cancel,
  which answers Escape. The merge has a window of its own, because it can
  take long and its files are compared side by side.
- *Alerts:* a button that cancels is titled Cancel. Push, Abort Merge and
  Continue Anyway are never the default; Abort Merge has the destructive
  style. An unknown host key and the second push confirmation make Cancel
  the default; a changed host key offers only OK.
- *Progress indicators:* fetch, pull and push show what they do, and
  Cancel stops them when that is harmless; a merge that started is not
  stopped.
- *The menu bar:* every git command is in the Git menu; an item that cannot
  be used is dimmed, with the reason in its tooltip.
- *Accessibility:* every control has a label; a part's buttons name the
  part and the side; warnings are text, never only colour.

### Debug and tests

`Tests/LeylineTests/GitTests.swift` runs the window's model through the
core on a synthetic repository with a bare remote, reached over the SSH
transport through a stand-in `ssh` script, as in the core's two-person
test. It covers the status, the allow list, a commit of only the checked
file with the author asked once, the key and host key asked at the first
fetch, a first push asked twice and a second one not, a pull refused with
uncommitted changes, a conflict resolved and finished, and the rename git
recorded. `Tests/LeylineKitTests/GitRulesTests.swift` covers conflict
markers, shown URLs, the first line and the mark for git's rename.

Debug launch flags: `--git-program`, `--git-ssh-program` and
`--git-state-dir`. Bridge actions, posted with `uitool post` as `ui.sh` does
(`action=`, `value=`, `value2=`): `git-window`, `git-state`, `git-refresh`,
`git-fetch`, `git-pull`, `git-commit`, `git-push`, `git-cancel`,
`git-commit-state`, `git-commit-check <path> on|off`, `git-commit-message`,
`git-commit-author <name> <email>`, `git-commit-confirm`, `git-commit-cancel`,
`git-push-state`, `git-push-confirm`, `git-push-cancel`, `git-key-next
<file>` (stands in for the open panel), `git-key-bind <file>`,
`git-key-remove`, `git-audience <text>`, `git-author <name> <email>`,
`git-merge-open`, `git-merge-state`, `git-merge-side base|ours|theirs`,
`git-merge-select <path>`, `git-merge-choose <n> ours|theirs|both`,
`git-merge-save`, `git-merge-delete`, `git-merge-finish`, `git-merge-abort`
and `git-renames <link>`. The log names paths, counts and hosts, never a
commit message; `git-merge-side` writes a version's text. Identifiers:
`toolbar.git`, `git.window`, `git.program`, `git.securityWarning`,
`git.refusal`, `git.remote.url`, `git.remote.refusal`, `git.key.choose`,
`git.key.remove`, `git.audience.field`, `git.author.change`, `git.branch`,
`git.merging`, `git.merge.open`, `git.changes`, `git.notPushed`,
`git.notPulled`, `git.progress`, `git.cancel`, `git.notice`, `git.fetch`,
`git.pull`, `git.commit`, `git.push`, `git.commit.*`, `git.push.*`,
`git.merge.window`, `git.merge.*` and `settings.git.*`.

`scripts/ui-git.sh` is the GUI loop test. It builds the repository in
`.build/ui/git-test`, with host keys and a key made by `ssh-keygen` for the
run, a stand-in `ssh` and a git wrapper that reports 2.54.0, and launches
the app with logins in memory. Its header lists the fourteen steps. It
prints `PASS: git workspaces`. A person checks the rest: the open panel of
Choose Key… and Settings, keyboard use of the sheets, and VoiceOver.
