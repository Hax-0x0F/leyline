# macOS: git workspaces

Part of [Leyline for macOS](../README.md).

## Git workspaces

Leyline commits each save of a workspace whose folder has `.git` at its
top, fetches by itself, and leaves the push to a person, with the `git`
program they chose
([ADR 0025](../../../docs/adr/0025-git-workspaces-in-the-app.md),
[ADR 0029](../../../docs/adr/0029-automatic-commit-and-pull.md)). The core
runs git, with its hardening, and decides what is allowed
([core: git](../../../core/docs/git.md)). The shell never runs git: it
asks, shows and calls the core off the main thread, in the queue that
saves use, so the workspaces that come back replace each other in order.
The one call outside that queue is the fetch of the fetch by itself.

- **The status line** is the first row under a git workspace's header in
  the sidebar (`GitLine.swift`). It says where the workspace stands and
  offers the next step in a small button. There is no button in the
  toolbar, and every command stays in the Sync menu.
- **No git words** ([ADR 0033, section
  10](../../../docs/adr/0033-main-window-layout-and-look.md#10-storage-stays-git-the-interface-stops-saying-git)):
  the Sync menu (PL Synchronizacja) has Send… (push), Get Changes (pull),
  Check for Changes (fetch), Add to History… (commit) and Sync Details.
  The line counts changes with the core's `sync_counts`: "3 changes not
  sent", "Changes from others are waiting". The commits, branch and remote
  are in the sync details window. `GitWordsTests` checks every string
  catalogue and lists each string that keeps a git word, with the reason.
- **Commits by themselves** (`GitAuto.swift`): every write that succeeds is
  one commit with a one-line message in the interface language, such as
  "Change note Backups", "Rename procedure Reboot" or "Restore location
  Rack". It names only the files
  that write changed. `WorkspaceStore.replace` is the one place that takes
  what a write changed from the core and queues the commit, so no editor,
  form or deletion calls git. Undo of a deletion is a new commit. A save
  that the core refused is not committed.
- **The author:** the first save without an author asks once, in the
  window of the save. The alert is the commit sheet's, with a text that says
  the change is saved already and waits for the history, also after Cancel.
  Cancel keeps the save on disk and leaves the commit waiting, and later saves
  wait without asking again, and the line offers **Set Author…**. The commit of the
  workspace that Add Your First Device makes never asks: it waits, and the
  person's next save asks. A workspace without a server shows the waiting
  author too. An author given in any place commits what waited, in the order
  of the saves. A commit that fails
  for another reason drops the queue: the files stay written, and the line says "Saved, not in history" with **Details…**. **Add to
  History…** in the Sync menu still commits files by hand.
- **Saves that wait for a commit** (for an author, cut off by a quit, or
  because the repository did not open) are kept in the app's preferences by
  workspace folder and id (paths and messages, never a file's text): the next
  launch commits them, without asking for an author before the person's next
  save. Without this a new workspace could reach a server without its
  `leyline.yml`. A refused commit is not kept.
- **Saved files not committed:** whatever no commit took, such as a save
  whose commit failed, stays visible in a workspace with a server: when no
  commit is queued and the status lists changes in Leyline's files, the line
  says "2 files not in history" with
  **Add to History…**, which opens the commit sheet. It comes after the
  server's changes and before "changes not sent". Files that are not Leyline's do
  not count.
- **The fetch by itself** runs when the workspace opens and every 5
  minutes while it is open. It is not a setting. It never shows a dialog and
  never merges. It moves the branch forward only when no tracked file has
  an uncommitted change. Otherwise the line says that new commits wait for
  those files. In each case the line says "Changes from others are
  waiting" with **Get Changes**, which runs the pull, and nothing is merged
  before that click. Each git call of it ends after 60 seconds.
  The fetch runs outside the queue of saves, because it changes no file,
  the index or the branch, so a server that does not answer never holds a
  save. Only the check of the files and the fast-forward run in the queue.
  A fetch, pull or push by hand cancels a fetch by itself that runs and
  waits for it to end first.
- **When it stops:** an unknown host key, a key that needs a touch, a
  passphrase or a confirmation, no key chosen yet, or a wait that ran out
  stop it, and it stays stopped, with the reason ("Host key unknown", "No key
  chosen", …) and **Check…** in the line, until a fetch, pull or push by hand succeeds. An unreachable
  server is not a stop: the line says "Offline" and it tries again at the
  next time. With a git that lacks the security fix it does not run at all.
  The line says "Update git to get changes", and the tooltip and
  VoiceOver say that automatic pull is off and why. Pull by hand still works, with the
  warning.
- **Send…** fetches first. If the server has commits that this computer
  lacks, it offers **Get Changes** instead of a push that the server would
  refuse. Otherwise it opens the push sheet as before. A push is never
  automatic. The sheet lists a merge with the server's branch as "Combined
  with changes from the server", and the commit keeps git's message.

- **Choosing git:** Settings › Git shows the chosen program's path and what
  `git --version` said, and offers the places where git is often installed
  that exist on this Mac. The choice is a local preference, never workspace
  data. Until git is chosen, the git window says so and links to Settings.
  The same pane chooses the `ssh` program, `/usr/bin/ssh` by default.
- **A git without the fix for GHSA-vp2w-7xxj-jvxr:** Settings and the git
  window say as text that a hostile server can run code on this computer
  during a pull or checkout, and which versions are fixed, with Homebrew as
  one way to install one. Before each commit, fetch, pull, push, finish or
  abort an alert says it again. **Continue Anyway** goes on. Cancel answers
  Escape, and no button is the default.
- **The sync details window** (Sync › Sync Details) shows the program,
  the remote with its URL without credentials, the bound key's fingerprint
  and file, the person's description of who reads the remote, the author,
  the branch and its upstream, the latest commit, the changed files (files that are not
  Leyline's are marked), and the commits not pushed and not pulled, the
  latter as of the last fetch. **Check for Changes**, **Get Changes**,
  **Add to History…** and **Send…** are at its foot and in the Sync menu. **More › Info** of a
  note or object opens it with **Sync Details**. Every command opens the
  window, so its questions have one place.
- **What runs by itself:** the commit of each save and the fetch by itself,
  above. The status, which is local and changes nothing, is read when the
  workspace opens, after each commit and fetch by itself, every 5 minutes,
  and after each operation by hand. Only the fetch by itself reaches the
  remote without a click, and never a push.
- **No git operations:** the window and the alert of any command name the
  reason: a `.leyline` file, a repository above the workspace, submodules,
  no branch, another user's repository, a `.git` folder
  that keeps its data in another folder, or a key of `.git/config` that is
  outside the allow list, given twice, or has a value Leyline does not pass
  to git, named with the file. Leyline never edits that file.
- **The remote's key:** Choose Key… binds a public key file (`.pub`) to the
  remote's URL, in local state. An operation that finds no binding asks for
  it first. Remove takes the binding away.
- **An HTTPS remote takes a token** (`GitToken.swift`, [ADR 0033, section
  10](../../../docs/adr/0033-main-window-layout-and-look.md#10-storage-stays-git-the-interface-stops-saying-git)).
  Where an SSH remote would ask for a key (Join a Team, Add Server…, an
  operation without one, Choose Key… in the git window), a step says what
  token to make on the server and takes it in a secure field. The core keeps
  it in the keychain under the host and port and gives it to git for that
  host only. For a kept token the step says `Saved for <host>`, with
  **Replace** and **Remove**. A removed token leaves an empty keychain item.
  The token is never logged, shown again or written to a file.
- **A refused token** (git's 401 or 403 words, `GitHTTPS.refusedHost`):
  after a send, get or join that a person started, an alert says that the
  server did not accept the token for the host and offers **Replace Token…**,
  then runs the operation once more. The fetch by itself opens no window: it
  stops, and the line's details say the same.
- **Host keys:** an unknown host key stops the operation and shows its
  type and fingerprint. **Trust and Continue** keeps it in Leyline's own
  known hosts file for git and runs the operation again, and Cancel is the
  default. A changed key is a hard stop, as in the SSH tab: a critical
  alert with the new and the earlier fingerprints, the explanation that
  another server may answer and nothing was sent, and only OK. The new key
  is never kept (decided on 2026-12-08).
- **A branch without an upstream** is not refused: saves are committed
  (a new repository needs its first commit, issue #96), and the line says
  "No server yet", with no Send… button. Nothing is fetched or sent.
- **Commit…** lists every change. It is for files that are not Leyline's
  and for changes made outside the app. Leyline's files are checked. Other files
  are unchecked and marked as not checked for secrets, and checking one
  shows a warning. The message starts with a line that names the changed
  objects, which the person can change. The first commit asks for the
  author's name and e-mail address, kept for the workspace on this
  computer. Change… in the window changes them. A commit is never part of a
  push.
- **Send…** shows a sheet with the host in large type, the remote, its URL
  without credentials, the branch on the remote, the bound key, the commits
  and files that leave, the sentence that everyone who can read the
  repository there may get them, and the person's own description of who
  reads it. Send is not the default, so Return never sends. A URL that
  this workspace never pushed to asks once more, naming the host, with
  Cancel as the default. When the branch changed meanwhile, the sheet
  shows again. A refused push offers only **Get Changes**.
- **Get Changes** is refused while tracked files have changes, with **Add
  to History…** as the offer, and Leyline never puts changes aside. While a fetch, pull or push
  runs, the window shows what it does and **Cancel**, which stops git and
  its `ssh`. A merge that started is never stopped.
- **The merge sheet** (`MergeSheet.swift`, ADR 0033, section 10): a pull
  that stops at a conflict opens a sheet on the window it was started from.
  It shows, from the core's plan and preview, the places both sides changed
  (before, yours, from others, with **Keep yours** and **Keep from
  others**), what was combined in one line per object or note, the result of
  each file, the errors of Leyline's check and choices that do not fit
  together. No side is selected until the person selects one. **Finish** is
  enabled once every choice is made and the check passes, and commits the
  merge. **Not Now** closes the sheet and keeps the choices while the app
  runs. The line says "Changes to combine" with **Combine…**. When the plan
  is out of date, the sheet reads it again, says so, and keeps the choices
  whose places read as before. **Stop Combining…** asks first and runs
  `git merge --abort`.
- **What differs** in a choice is compared with Before, line by line
  (`LeylineKit/VersionDiff.swift`). In Yours and From others a removed line
  has "−" and an added one "+". In a line changed in place the words that
  differ are struck through or underlined. VoiceOver says "Added:" or
  "Removed:" and names the changed words. Long unchanged runs of lines and
  of words are folded, each box starts at its first change, and **Show All**
  unfolds all three. A removed side says "Removed". A text that differs only
  in its line endings says so.
- **While it waits,** a note and a resource's, space's or location's view say
  that nothing is saved until then, with **Combine…**. The conflict is not
  counted as an error in the toolbar, the sidebar or the check report, but
  anything else that is wrong still is ([core](../../../core/docs/writing-notes.md#git-operations-and-conflict-markers)).
- **Files that are not Leyline's** keep the side by side view, in the same
  sheet (**Choose by Hand…**): each with the three versions and the text,
  which starts with git's markers. **Keep Yours**, **Keep From Others** and
  **Keep Both** replace one part. **Save File** is refused while a marker
  remains. **Remove File…** resolves a file that one side removed.
- **Broken links** (issue #54): in a git workspace with git chosen, a broken
  link to a note first offers the new name that git recorded for the
  missing note, as "(renamed, as git recorded)". Links to Fix says it
  too. The mark is shown only when it is certain: when git's note is also
  the first note with the same file name, the two lists are the same and
  nothing is marked.
- Strings are in their own catalogue,
  [Git.xcstrings](../Sources/Leyline/Resources/Git.xcstrings).

### Limits

- **With no Before** (both sides added the place) the merge sheet has
  nothing to compare with: it marks nothing and folds nothing, so two long
  texts that differ far down need scrolling.
- **A large place** (the changed middles of the two texts have more than
  4 million pairs of lines) is shown as all removed and all added.
- **Text is selected one line at a time** in the three boxes of a choice.
- **No readable difference per file** on the commit sheet, which ADR 0025,
  section 4 asks for: the core's API has no call that gives it, so the sheet
  lists each file with its kind of change only.
- **No suggested author:** ADR 0025, section 4 allows suggesting the name
  and e-mail address of the person's global git config. The shell never
  reads that file and the core's API has no call for it, so the person
  types them the first time.
- **No way to accept a changed host key** in this version. See Host keys.
  The core refuses it too (`HostKeyChanged`), so this does not rest on the
  shell alone.
- **A save waits** while a fetch, pull or push runs, because git calls go
  through the queue of saves to keep the workspaces in order. Cancel ends
  the operation. A broken link's menu does not wait: it offers the notes
  with the same file name then. A fetch by itself does not hold saves.
- **An agent that confirms each use of a key** (`ssh-add -c`, some password
  managers) shows its own dialog during a fetch by itself. Leyline cannot
  see that beforehand. The 60-second limit ends the wait, and the fetch by
  itself then stays stopped until a fetch by hand succeeds. Leyline's own
  calls never ask for a password (`BatchMode`, no askpass program).
- **Apple's git** says 2.54.0 and cannot be told from a git without the
  fix, so with it nothing is fetched by itself. The line says why. Install
  a current git and choose it in Settings › Git. On a fresh profile New
  Workspace uses the first git that Settings offers, Apple's included,
  without asking ([making workspaces](making-workspaces.md)). The warning
  stays here, in Settings and in the sidebar's git line.
- **The line is one row of two lines of text:** the words, and the step's
  button under them. Without a step the words may take both. The tooltip and
  VoiceOver have the whole text, also where the row has fewer words
  ("Changes are waiting").
- **Secrets:** a commit by itself makes a secret that the check missed part
  of a local commit as well as of the file, but the push sheet still lists
  every commit before anything leaves (ADR 0029, section 1).

### Guidelines applied

From the local copy of the HIG (release 2026-09-27, Apple's pages of
2026-09-12):

- *Sheets:* commit and push are sheets of the sync details window with
  Cancel, which answers Escape. The merge is a sheet too, with Not Now,
  which answers Escape and changes nothing. A file chosen by hand takes the
  sheet's place instead of a second sheet.
- *Toggles, radio buttons:* each choice is a pair of radio buttons with none
  selected.
- *Alerts:* a button that cancels is titled Cancel. Send, Stop Combining
  and Continue Anyway are never the default. Stop Combining has the
  destructive style. An unknown host key and the second push confirmation make Cancel
  the default. A changed host key offers only OK.
- *Sidebars:* the git line is a row of the sidebar, under its workspace's
  header, away from the bottom. It is not selectable and has no tab. It
  never moves a row below it: it has one height for every state.
- *Toolbars:* there is no Git item, and the commands are in the Sync menu, and
  the line has the one next step.
- *Progress indicators:* fetch, pull and push show what they do, and
  Cancel stops them when that is harmless. A merge that started is not
  stopped.
- *The menu bar:* every git command is in the Sync menu, and an item that cannot
  be used is dimmed, with the reason in its tooltip.
- *Accessibility:* every control has a label. A part's buttons name the
  part and the side. Warnings are text, never only colour.
- *Color:* "Avoid relying solely on color": an added or removed line has a
  sign and a spoken word, and changed words are underlined or struck through.
- *Disclosure controls:* folded lines are behind one button per choice,
  labelled Show All or Show Less, next to what it unfolds.

### Debug and tests

`Tests/LeylineTests/GitTests.swift` runs the window's model through the
core on a synthetic repository with a bare remote, reached over the SSH
transport through a stand-in `ssh` script, as in the core's two-person
test. It covers the status, the allow list, a commit of only the checked
file with the author asked once, the key and host key asked at the first
fetch, a first push asked twice and a second one not, a pull refused with
uncommitted changes, a conflict resolved and finished, the rename git
recorded, and a save that is one commit of its file while a fetch by
itself fast-forwards, waits for an uncommitted file or leaves a diverged
branch alone, and a save committed while a fetch by itself waits for a
server that does not answer, which a fetch by hand then ends. `Tests/LeylineTests/GitAutoTests.swift` covers the queue of
saves (order, the author asked once, Cancel, a refused commit whose file
the line still shows), the
pauses of the fetch by itself with stand-ins for git, the order of the
line's states, the messages and the catalogue. `Tests/LeylineTests/MergeSheetTests.swift` covers the merge sheet's states
(nothing to choose, a choice, choices that do not fit, a failing check, an
out-of-date plan, a file that is not Leyline's) and
`Tests/LeylineKitTests/MergeSheetStateTests.swift` its model.
`Tests/LeylineKitTests/VersionDiffTests.swift` covers what a choice marks and
folds.
`Tests/LeylineKitTests/GitRulesTests.swift` covers conflict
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
`git-menu` (the Sync menu's words), `git-merge-open`, `git-merge-state`,
`git-merge-pick <id> mine|theirs`, `git-merge-finish`, `git-merge-later`,
`git-merge-abort`, and for files by hand `git-merge-by-hand`,
`git-merge-back`, `git-merge-side base|ours|theirs`, `git-merge-select
<path>`, `git-merge-choose <n> ours|theirs|both`, `git-merge-save`,
`git-merge-delete`,
`git-renames <link>`, `git-line` (the line's state, action and counts as
codes, never its text, which is in the row's accessibility label),
`git-line-click [action]` (the line's button, as a click), `git-sync` (a
fetch by itself now, and it obeys a pause) and `git-auto` (the queue and the
pause). The log names paths, counts and hosts, never a
commit message. `git-merge-side` writes a version's text. Identifiers:
`sidebar.gitline`, `sidebar.gitline.action`, `git.window`, `git.program`, `git.securityWarning`,
`git.refusal`, `git.remote.url`, `git.remote.refusal`, `git.key.choose`,
`git.key.remove`, `git.audience.field`, `git.author.change`, `git.branch`,
`git.merging`, `git.merge.open`, `git.changes`, `git.notPushed`,
`git.notPulled`, `git.progress`, `git.cancel`, `git.notice`, `git.fetch`,
`git.pull`, `git.commit`, `git.push`, `git.commit.*`, `git.push.*`,
`git.merge.window`, `git.merge.*` (`finish`, `abort`, `later`, `choice.<id>`,
`before.<id>`, `mine.<id>`, `theirs.<id>`, `showAll.<id>`,
`combined`, `result`, `problems`, `unfit`, `byHand`, `back`, `files`,
`text`, `save`) and `settings.git.*`.

`scripts/ui-git.sh` is the GUI loop test. It builds the repository in
`.build/ui/git-test`, with host keys and a key made by `ssh-keygen` for the
run, a stand-in `ssh` and a git wrapper that reports 2.54.0, and launches
the app with logins in memory. Its header lists the steps. The last ones
(14 to 21, with 19a and 19b) run on a second clone with a fresh local state,
first with the git that says 2.54.0 and then with one that says 2.57.0.
`ui-git.sh [en|pl]` runs steps 14 to 20 in that language (steps 1 to 13 are
English, and step 21 is always Polish). `LEYLINE_UI_GIT_APPEARANCE=light|dark`
(light by default) sets the appearance of steps 14 to 21, which save a
`snapshot --window` frame of every state of the git line as
`.build/ui/snapshots/git-line-<state>-<appearance>-window-<id>.png`, and
which check that no other sidebar row moves when the line changes state. The
logins live in memory, so a restart forgets the author and the bound key:
the loop binds them again. It prints `PASS: git workspaces`. A person checks the rest: the open panel of
Choose Key… and Settings, keyboard use of the sheets, and VoiceOver.
