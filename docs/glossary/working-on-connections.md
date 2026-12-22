# Glossary: working on connections

Part of [Glossary](../glossary.md).

## Working on connections

### Session

- **PL:** Sesja (in use)
- **Is:** an open connection to a resource: web, SSH, RDP, a console or WinBox.
- **Is not:** a thread, and not a Claude Code session. Where both could be meant, say "Claude Code session".
- **ADR:** [0008](../adr/0008-sessions-and-routes.md#sessions)

### Tab

- **PL:** Karta (in use)
- **Is:** where a session, a note, a procedure or an overview is shown in the main window.
- **Is not:** a session. A session can be closed while others stay open in tabs.
- **ADR:** [0001](../adr/0001-rust-core-native-ui.md#clarifications-2026-12-02), [0020](../adr/0020-main-window.md#layout)

### Host key

- **PL:** Klucz hosta (decided). It is the usual translation in SSH documentation, chosen on 2026-12-02. *Klucz serwera* was not chosen.
- **Is:** the public key with which an SSH server identifies itself. Before any login is sent, Leyline compares it with the key that a person confirmed and, on every connection, with the keys that the workspace expects.
- **Is not:** the key that a person logs in with, or a secret.
- **ADR:** [0008](../adr/0008-sessions-and-routes.md) (proposed). The SSH tab's provisional rules are in the [macOS shell's README](../../platform/macos/docs/ssh-tab.md#ssh-tab)

### Fingerprint

- **PL:** Odcisk klucza (decided). It names what it is taken from, chosen on 2026-12-02. *Skrót klucza* was not chosen, and *Odcisk palca* is the biometric of [Quick unlock](data.md#quick-unlock).
- **Is:** the short form of a public key that a person compares, such as `SHA256:` followed by 43 characters. Leyline shows it when it asks to trust a host key and records it for a key used to log in.
- **Is not:** the key, a password, or a finger.
- **ADR:** [0004](../adr/0004-secrets.md), [0008](../adr/0008-sessions-and-routes.md) (proposed)

### Key exchange

- **PL:** Wymiana kluczy (decided)
- **Is:** how the SSH client and server agree on the session's keys, named by its algorithm, such as `mlkem768x25519-sha256`. The SSH tab shows the one that OpenSSH negotiated.
- **Is not:** the host key or the key that a person logs in with.
- **ADR:** none. The SSH tab's behaviour is in the [macOS shell's docs](../../platform/macos/docs/ssh-tab.md#ssh-tab)

### Redirection

- **PL:** Przekierowanie (decided)
- **Is:** what an RDP session shares between this computer and the remote one: the clipboard, drives, printers, smart cards, audio and other devices. It is off before Claude controls the session.
- **Is not:** a route, or the server redirecting a connection to another host.

### Shared folder

- **PL:** Udostępniony folder (in use)
- **Is:** one folder of this Mac that an RDP session lets the server read and change, as a drive. The person turns it on for one connection. It is off by default, and the bar says what is shared.
- **Is not:** a file sync, a network share, or the clipboard.

### Reconnect prompt

- **PL:** Pytanie o ponowne połączenie (in use)
- **Is:** the question that an RDP tab asks after a lost link before it connects again. A link lost in the first seconds of a connection that a person just started is tried again without it.
- **Is not:** a reconnection that Leyline starts by itself later, which it never does.
- **ADR:** [0012](../adr/0012-shared-views.md#using-a-web-panel-or-console). Facts in [RDP clients](../rdp-clients.md#4-claudes-viewing-and-control)

### RD Gateway

- **PL:** Brama RD (decided).
- **Is:** a Remote Desktop Gateway: a server that carries an RDP session over HTTPS to a server behind it, with its own certificate, login and access policies. Leyline checks its identity separately from the server's.
- **Is not:** Leyline's [Gateway](outside-leyline.md#gateway), the MCP server for Claude, or a network's default gateway.
- **ADR:** [0008](../adr/0008-sessions-and-routes.md#first-connection). The prototype is in [prototype 6](../prototypes/6-to-11.md#6-rdp-and-helper-isolation)

### Space web store

- **PL:** Wspólne dane witryn przestrzeni (decided). It says what is stored, and does not mix with *Logowanie*, the term for a login.
- **Is:** one persistent web store for the resources of one space that use it, so that a sign-in such as Google's is made once for that space. Optional for each resource, and confirmed locally.
- **Is not:** shared between spaces, a vault, or a login. A resource keeps its own store by default.
- **ADR:** [0008](../adr/0008-sessions-and-routes.md#sessions), [0021](../adr/0021-google-sign-in-and-workspace.md#a-sign-in-is-shared-within-one-space-never-across-spaces)

### Sign out of space

- **PL:** Wyloguj z przestrzeni (decided). *Wyloguj przestrzeń* was not chosen, because the person signs out of the space's sign-ins, and the space is not signed out of anything.
- **Is:** the one command that closes a space's web tabs that use its space web store, and clears that store.
- **Is not:** signing out on Google's or a service's servers, where the sessions stay valid until they expire. It does not touch resources with their own store or a system browser.
- **ADR:** [0021](../adr/0021-google-sign-in-and-workspace.md#signing-out-of-a-space)

### System browser

- **PL:** Domyślna przeglądarka (decided). It is the browser that the person chose as their default. *Przeglądarka systemowa* was not chosen, because it could be read as a browser built into the system.
- **Is:** the user's default web browser, outside Leyline, in which some resources open, for example when Google blocks its sign-in in an embedded view.
- **Is not:** a web tab in Leyline. Leyline checks the route only before opening, and Claude cannot see it.
- **ADR:** [0021](../adr/0021-google-sign-in-and-workspace.md#candidate-approaches-decided-by-prototype-4)

### Status strip

- **PL:** Pasek stanu (in use)
- **Is:** one line under an SSH or RouterOS session with load or CPU, memory, disk, uptime and the time of the last reading. It needs no Claude.
- **Is not:** monitoring. It reads only while the session is open.
- **ADR:** [0016](../adr/0016-current-state-and-history.md#status-strip)

### Session status line

- **PL:** undecided. Candidates: *Pasek sesji*, *Wiersz stanu sesji*. Until it is decided, the PL interface uses the EN term.
- **Is:** one line at the top of a session with its state, the time connected, the address, the route and the encryption in words.
- **Is not:** the [status strip](#status-strip), which shows readings from the device, or a git workspace's status line in the sidebar.
- **ADR:** [0033](../adr/0033-main-window-layout-and-look.md#3-a-session-status-line-replaces-repeated-headings)

### Reachability

- **PL:** Osiągalność (decided), chosen on 2026-12-17. The states are *Osiągalny* (reachable), *Nieosiągalny* (unreachable) and *Nie sprawdzono* (unknown). Not *Dostępność*, which is the PL word for accessibility in macOS.
- **Is:** whether something answered a TCP connection to an access entry's address and port, checked by the core while the app is open: reachable, unreachable or unknown, with the reason.
- **Is not:** proof that the right device answered, a login, or monitoring. It is never written to the workspace or history.
- **ADR:** [0033](../adr/0033-main-window-layout-and-look.md#5-how-reachability-is-checked)

### Reviewed read

- **PL:** Sprawdzony odczyt (in use)
- **Is:** a typed tool that builds a fixed command from validated arguments, such as the state of a service. A reading is one result of it.
- **Is not:** SSH diagnosis, where Claude chooses the command.
- **ADR:** [0006](../adr/0006-gateway-and-plans.md#reads), [0016](../adr/0016-current-state-and-history.md)

### Fact and intended state

- **PL:** Fakty, Stan zamierzony (decided): *Fakty* for `facts`, *Stan zamierzony* for `intended`
- **Is:** `facts` say what a resource is, and `intended` says how it should be. A reading can lead to a proposed change to a fact, never to `intended`.
- **Is not:** the current reading itself, or full configuration.
- **ADR:** [0016](../adr/0016-current-state-and-history.md#what-a-difference-means)

### Evidence

- **PL:** Dowód (decided)
- **Is:** one piece of `evidence` of a found resource: when, where and what was found.
- **Is not:** a confirmation by a person, which sets `verified`.
- **ADR:** [0009](../adr/0009-assisted-entries.md)

### Event and history

- **PL:** Zdarzenie, Historia (in use)
- **Is:** an event records one change, replacement or problem of a resource, in its own file. The history is a resource's events.
- **Is not:** an audit log, which is local and private, or a task.
- **ADR:** [0016](../adr/0016-current-state-and-history.md#history)

### Warning

- **PL:** Ostrzeżenie (in use)
- **Is:** what Leyline shows for a problem, such as a full disk, with text and not only colour.
- **Is not:** a task. A person can draft a task from it for a tracker.
- **ADR:** [0016](../adr/0016-current-state-and-history.md#problems-and-tasks)

### Note

- **PL:** Notatka (in use)
- **Is:** a plain Markdown file in a workspace, opened from a resource, location or space. It is saved straight away and is never private.
- **Is not:** a wiki page, a task list or a place for secrets.
- **ADR:** [0018](../adr/0018-notes.md)

### Front page

- **PL:** Strona startowa (decided)
- **Is:** the note `notes/README.md` of a space, shown first in its overview.
- **Is not:** a field, a schema object or a wiki.
- **ADR:** [0018](../adr/0018-notes.md#clarifications-2026-12-02)

### Conflict

- **PL:** Konflikt (in use)
- **Is:** a save that Leyline refuses because the file on disk is no longer the one that the change was based on: it changed, was removed, or a file appeared at the path. Nothing is overwritten, and the person's text is kept.
- **Is not:** a [merge conflict](#merge-conflict), which git reports and Leyline helps to resolve.
- **ADR:** [0003](../adr/0003-workspace-data.md), [0015](../adr/0015-single-file-workspace.md#conflicts)

### Conflict copy

- **PL:** Kopia konfliktu (decided)
- **Is:** a file that a sync tool makes when two computers changed the same file, recognised by a known name pattern. Leyline reports it as a conflict copy of the note, with a warning at the note, and does not show it as a separate note. It deletes and merges nothing: the person compares and decides.
- **Is not:** a [conflict](#conflict), which is a save that Leyline refuses, or a [merge conflict](#merge-conflict).
- **ADR:** [0003](../adr/0003-workspace-data.md#decided-on-2026-12-02)

### Draft

- **PL:** Szkic (decided)
- **Is:** unsaved text of a note, kept at short intervals on this computer only, outside the workspace, so that it can be recovered after a crash or quit. It is never written to the workspace without the person's Save.
- **Is not:** a private note, a saved file or a [task draft](outside-leyline.md#task-draft).
- **ADR:** [0018](../adr/0018-notes.md#decided-on-2026-12-02)

### Commit

- **PL:** Commit (decided), chosen on 2026-12-08.
- **Is:** a git commit in a git workspace with the person's own name and email from local state. Leyline makes one for each save, with a one-line message and only the files that save wrote. Other files are committed by a person's click on Commit…. It stays on this computer until a push.
- **Is not:** a [change set](claude.md#change-set), a push, or anything Claude or a delegation can do.
- **ADR:** [0029](../adr/0029-automatic-commit-and-pull.md#1-each-save-is-a-commit), [0025](../adr/0025-git-workspaces-in-the-app.md#4-commit-what-the-person-sees-and-approves)

### Pull

- **PL:** Pull (decided), chosen on 2026-12-08.
- **Is:** fetching a git workspace's remote and merging its changes, by a fast-forward when possible and otherwise by a merge.
- **Is not:** a rebase, or anything that discards local commits or unsaved text.
- **ADR:** [0025](../adr/0025-git-workspaces-in-the-app.md#6-pull-and-conflicts)

### Push

- **PL:** Push (decided), chosen on 2026-12-08.
- **Is:** sending a git workspace's commits to its remote, after a person sees the remote's host and the commits that will leave. The button in the sidebar's status line says Send….
- **Is not:** a force push, [publishing](outside-leyline.md#publishing) to a task tracker, or anything a plan, a delegation or Claude can do.
- **ADR:** [0025](../adr/0025-git-workspaces-in-the-app.md#5-push-who-may-get-a-change-before-it-leaves)

### Fetch

- **PL:** undecided. Candidate: *Pobierz*. Until it is decided, the PL interface uses the EN term.
- **Is:** reading which commits wait on a git workspace's remote, on a person's click, and by itself when the workspace opens and every 5 minutes. By itself, Leyline also moves the branch forward when that cannot surprise anyone, but it never merges. The list of commits not pulled is up to date afterwards.
- **Is not:** a [pull](#pull), which also merges them, or something that shows a dialog when it runs by itself.
- **ADR:** [0029](../adr/0029-automatic-commit-and-pull.md#2-pull-runs-by-itself-when-it-cannot-surprise-anyone), [0025](../adr/0025-git-workspaces-in-the-app.md#6-pull-and-conflicts)

### Merge

- **PL:** Scalanie (decided), chosen on 2026-12-22. The interface says *Scal zmiany* for combining changes, and *połączenie* and *Połącz* are only for devices and servers.
- **Is:** the part of a [pull](#pull) that joins the remote's commits with this computer's when neither contains the other. It ends in a merge commit. When git cannot join a file, it waits as a [merge conflict](#merge-conflict) until the person finishes or aborts it.
- **Is not:** a rebase, or a [conflict](#conflict) that Leyline refuses at a save.
- **ADR:** [0025](../adr/0025-git-workspaces-in-the-app.md#6-pull-and-conflicts)

### Remote

- **PL:** Remote (decided), chosen on 2026-12-08.
- **Is:** the git repository that a git workspace pulls from and pushes to: the upstream of its current branch. Everyone who can read it may get what is pushed.
- **Is not:** a [resource](data.md#resource), or something Leyline can list the readers of.
- **ADR:** [0025](../adr/0025-git-workspaces-in-the-app.md#5-push-who-may-get-a-change-before-it-leaves)

### Clone

- **PL:** Klon (in use). The command is *Klonuj*.
- **Is:** a git workspace made on this computer from a [remote](#remote)'s default branch. Leyline fetches the branch, checks its files from git's objects, and writes them only if every check passes. The remote becomes the workspace's one remote.
- **Is not:** `git clone`, which Leyline never runs, or a copy of a folder or a `.leyline` file.
- **ADR:** [0030](../adr/0030-creating-workspaces.md#3-a-clone-is-fetched-checked-then-checked-out)

### Sync

- **PL:** Synchronizacja (decided), chosen on 2026-12-16 ([ADR 0033](../adr/0033-main-window-layout-and-look.md#10-storage-stays-git-the-interface-stops-saying-git)).
- **Is:** the menu, and the words around it, for sharing a git workspace. **Send…** is a [push](#push) and **Get Changes** a [pull](#pull). The interface counts *changes*, not commits ("3 changes not sent", "Changes from others are waiting"), and calls a [merge](#merge) *combining changes*.
- **Is not:** a [synced folder](data.md#synced-folder). The words commit, branch and remote appear only in the sync details, the push sheet's facts and messages that name what another tool must change.
- **ADR:** [0033](../adr/0033-main-window-layout-and-look.md#10-storage-stays-git-the-interface-stops-saying-git)

### Merge conflict

- **PL:** Konflikt git (decided), chosen on 2026-12-08.
- **Is:** a file that git could not merge during a pull, with conflict markers. Leyline combines its own files by object and field and asks only where both sides changed the same place, and the person resolves another file with the base, this computer's and the remote's versions side by side.
- **Is not:** a [conflict](#conflict), which is a save that Leyline refuses, or a [conflict copy](#conflict-copy).
- **ADR:** [0025](../adr/0025-git-workspaces-in-the-app.md#6-pull-and-conflicts)

### Note link

- **PL:** Odnośnik (decided). The usual word in Polish text, chosen on 2026-12-05. *Link w notatce* was not chosen.
- **Is:** a relative Markdown link in a [note](#note) to an object's file with its id (`#id=…`), or to another note by its path. A click opens a tab and never connects.
- **Is not:** a resource's `links` field, which records a relation to a resource in another space, or a web link.
- **ADR:** [0018](../adr/0018-notes.md#decided-on-2026-12-04-links)

### Out-of-date path

- **PL:** Nieaktualna ścieżka (decided), chosen on 2026-12-05. *Stara ścieżka* was not chosen.
- **Is:** the path of a [note link](#note-link) to an object whose file was renamed or moved. The link still opens the object by its id, and Leyline offers to fix the path.
- **Is not:** a [broken link](#broken-link).
- **ADR:** [0018](../adr/0018-notes.md#decided-on-2026-12-04-links)

### Broken link

- **PL:** Zerwany odnośnik (decided), chosen on 2026-12-05. *Niedziałający link* was not chosen.
- **Is:** a [note link](#note-link) that leads nowhere in the workspace: no object with its id, no note at its path, or a path outside the workspace. Leyline suggests notes with the same file name, and fixes it only after a confirmation.
- **Is not:** an [out-of-date path](#out-of-date-path), which still opens its object.
- **ADR:** [0018](../adr/0018-notes.md#decided-on-2026-12-04-links)

### Check for secrets

- **PL:** Sprawdzenie sekretów (in use)
- **Is:** the look for text that seems to be a password, key or token before a note is saved. Nothing is saved until the person removes it or chooses to save anyway.
- **Is not:** a guarantee. It is best effort, and a saved secret must still be changed.
- **ADR:** [0018](../adr/0018-notes.md#a-simple-notepad)

### Overview

- **PL:** Przegląd (in use)
- **Is:** the tab that opens from a space in the tree: the front page, notes, procedures, warnings, recent history and running threads with Claude. A location's overview is narrowed to it.
- **Is not:** a dashboard of tasks, or monitoring.
- **ADR:** [0018](../adr/0018-notes.md#clarifications-2026-12-02), [0020](../adr/0020-main-window.md#space-overview)

### Procedure

- **PL:** Procedura (in use)
- **Is:** how to do something, in Markdown with sections for when to use it, steps, expected result, verification and rollback.
- **Is not:** a script, and never a grant: `effect` only describes it.
- **ADR:** [data model](../data-model.md#rules)

### Front matter

- **PL:** Nagłówek YAML (front matter) (decided)
- **Is:** the YAML fields at the start of a procedure file, between two lines `---`.
- **Is not:** a Markdown heading of the procedure's text.
- **ADR:** [data model](../data-model.md#layout)

### Insert

- **PL:** Wstaw (in use)
- **Is:** the button that puts exactly the text of a command, suggested by Claude or in a procedure, into a terminal that the user chose, without pressing Return. The user presses it.
- **Is not:** running the command, an approved plan, or Claude typing in the terminal.
- **ADR:** [0006](../adr/0006-gateway-and-plans.md#inserting-a-suggested-command)

### Insert account password

- **PL:** Wstaw hasło konta (decided)
- **Is:** the shortcut that sends the password of this session's account to the active session, without Enter.
- **Is not:** something Claude or text on the screen can start.
- **ADR:** [0004](../adr/0004-secrets.md#sudo)

### Manual work

- **PL:** Praca ręczna (decided). The check allows this phrase.
- **Is:** everything a person does in Leyline without Claude. It comes first and needs no task and no Claude.
- **Is not:** a thread.
- **ADR:** [0006](../adr/0006-gateway-and-plans.md#threads), [roadmap](../roadmap.md)
