# Glossary

One word for each idea, in the docs and in the interface. Use these terms, and
add a new one here before you use it in docs or interface text
([AGENTS.md](../AGENTS.md#glossary-specifics)). [glossary.yml](glossary.yml) holds the
same terms in a form that scripts read, with the words that interface text must
not use. `scripts/check_glossary.py` checks the interface strings against it.

Each entry gives the EN term, the PL interface term and its status:

- **decided:** the user chose it.
- **in use:** the mock-up or the docs already use it consistently. It stays until someone decides otherwise.
- **undecided:** nothing is chosen yet, or the docs use several words for one idea. The candidates and reasons are given, and a maintainer chooses.
- **not shown:** a term of the docs and the core that the interface does not name.

## Leyline is not a task manager

**Leyline knows what happened in connections. A task tracker knows why the
work was done and who is responsible** ([scope test](../AGENTS.md#scope-test)).
A conversation with Claude is a [thread](#thread), never a task, ticket, job or
"work". The only tasks are those in a [task tracker](#task-tracker).

## Data

### Workspace

- **PL:** Obszar roboczy (in use)
- **Is:** one shared set of data, kept as a git repository, a folder or a `.leyline` file. Access to the data follows access to the workspace.
- **Is not:** a space, an account or a project. Leyline itself is not a workspace, and this repo never holds one.
- **ADR:** [0003](adr/0003-workspace-data.md), [0015](adr/0015-single-file-workspace.md), [0017](adr/0017-adding-and-exploring-spaces.md#workspace-space-or-location)

### Space

- **PL:** Przestrzeń (in use)
- **Is:** a separate environment in a workspace, such as a lab, a site or an organisation, which one plan never mixes with another.
- **Is not:** a permission boundary (access follows the workspace) or a customer type.
- **ADR:** [0002](adr/0002-product-scope.md), [0017](adr/0017-adding-and-exploring-spaces.md#workspace-space-or-location)

### Location

- **PL:** Lokalizacja (in use)
- **Is:** another place in the same environment, inside a space. Optional.
- **Is not:** a space, and not proof of where the computer is.
- **ADR:** [0017](adr/0017-adding-and-exploring-spaces.md#workspace-space-or-location)

### Network

- **PL:** Sieć (decided)
- **Is:** an address range recorded in a space. The same range can exist in several spaces.
- **Is not:** a saved local network, which is local state, or a VPN.
- **ADR:** [data model](data-model.md)

### Saved local network

- **PL:** Zapisana sieć lokalna (decided)
- **Is:** a local network that the user named and confirmed once. Leyline recognises it by several features together. It stays on the computer.
- **Is not:** proof of which network or device it is. All of its features can be forged.
- **ADR:** [0008](adr/0008-sessions-and-routes.md#network-context)

### Route

- **PL:** Trasa (in use)
- **Is:** how targets are reached: `direct`, `jump`, `external` or `any`. Leyline checks it before every connection.
- **Is not:** proof of which device answers. A route describes a path and cannot start one.
- **ADR:** [0008](adr/0008-sessions-and-routes.md#route-checks)

### Peer

- **PL:** Peer (in use)
- **Is:** the VPN peer that carries traffic to a target, identified by its public key. A route can require an expected peer.
- **Is not:** the target device, or a peer's display name.
- **ADR:** [0008](adr/0008-sessions-and-routes.md#route-checks)

### Jump host

- **PL:** Jump host (decided)
- **Is:** a fallback route through another SSH host, chosen and confirmed by a person for each connection.
- **Is not:** the normal route, an emergency account, or access to the jump host itself.
- **ADR:** [0008](adr/0008-sessions-and-routes.md#jump-hosts)

### Resource

- **PL:** Zasób (in use)
- **Is:** a device or a service, identified by its id and reached through its access entries.
- **Is not:** an address. The same address can belong to different resources.
- **ADR:** [0008](adr/0008-sessions-and-routes.md#sessions), [data model](data-model.md)

### Access entry

- **PL:** Dostęp (decided), plural *Dostępy*
- **Is:** one way to reach a resource: `web`, `ssh`, `sftp`, `rdp`, `winbox`, `telnet`, `vnc` or `mcp`, with its port, route, login and expected identity.
- **Is not:** a login or a session. The mock-up's EN label "Accesses" differs from the docs' "access entries".
- **ADR:** [0004](adr/0004-secrets.md), [data model](data-model.md#rules)

### Login

- **PL:** Logowanie (decided)
- **Is:** one account and one method of logging in: a password, an SSH key, an SSH certificate or a Kerberos ticket. It is used as a whole.
- **Is not:** an account, a user name or a secret. Parts of two logins are never combined.
- **ADR:** [0004](adr/0004-secrets.md#accounts-and-logins)

### Account

- **PL:** Konto (in use)
- **Is:** a user on a target, personal or shared.
- **Is not:** a login, which adds the method, or the Claude account a session uses.
- **ADR:** [0004](adr/0004-secrets.md#accounts-and-logins)

### Picker

- **PL:** Wybierz logowanie… (decided), as the command that opens it
- **Is:** the native search of vaults, keys, certificates and tickets in which a person chooses a login. **Log in as…** opens it.
- **Is not:** something Claude can see or use.
- **ADR:** [0004](adr/0004-secrets.md#choosing-a-login-auto-picker-manual)

### Slot

- **PL:** Miejsce logowania (decided)
- **Is:** a name in shared data for a personal login or key, such as `admin`. Each person maps it locally to their own user name and methods, or to a key or certificate in the agent.
- **Is not:** a secret, a vault item or an account. Shared data never says what a slot points to.
- **ADR:** [0004](adr/0004-secrets.md#references)

### Separate login

- **PL:** Logowanie odrębne (decided)
- **Is:** a person's own login for one slot on one resource, which replaces the whole slot there: its user name, methods and preferred method. It is local, like the slot.
- **Is not:** a remembered choice for one access entry, a default for a resource, or a preferred method for a resource. Parts of it and of the slot are never combined.
- **ADR:** [0004](adr/0004-secrets.md#accounts-and-logins) ("it can differ for one resource")

### Auto

- **PL:** Automatycznie (decided)
- **Is:** choosing a login without asking: the remembered choice, else the suggestion in shared data, else for SSH the person's local default. It uses the first that exists, and stops if that one cannot be used.
- **Is not:** trying another login, method or account after a failure, or emergency access.
- **ADR:** [0004](adr/0004-secrets.md#choosing-a-login-auto-picker-manual)

### Manual entry

- **PL:** Wpisz ręcznie (decided)
- **Is:** a person typing a user name, then a password or choosing a key, certificate or ticket, for one connection. A typed password stays in memory only and is never saved.
- **Is not:** a vault item, or a remembered choice.
- **ADR:** [0004](adr/0004-secrets.md#choosing-a-login-auto-picker-manual)

### Remembered choice

- **PL:** Zapamiętany wybór (decided)
- **Is:** a login a person chose in the picker and asked to remember for one access entry, kept on this computer. Auto uses it first while its binding is unchanged.
- **Is not:** shared data, a suggestion for other entries, or emergency access, which is never remembered.
- **ADR:** [0004](adr/0004-secrets.md#choosing-a-login-auto-picker-manual)

### Stopped entry

- **PL:** Wstrzymany dostęp (decided)
- **Is:** an access entry after the target rejected a login. Nothing tries it again by itself, also after a restart, until a person connects or tries again.
- **Is not:** a disabled or deleted entry, or a locked account on the target.
- **ADR:** [0004](adr/0004-secrets.md#decided-on-2026-12-02-not-built-yet)

### Binding

- **PL:** Powiązanie (decided). Related resources are *Związane zasoby* in the interface, so that they do not mix with *Powiązanie*.
- **Is:** the local record that ties a secret, key, certificate or ticket to its exact use: workspace, resource, access, address, route, peer, account, identity and purpose. Any change asks again.
- **Is not:** shared data, a grant, or trust in an identity.
- **ADR:** [0004](adr/0004-secrets.md#binding)

### Emergency access

- **PL:** Dostęp awaryjny (in use)
- **Is:** an access entry marked `emergency`. It is never used automatically, and a person confirms each new connection.
- **Is not:** a jump host or a fallback route. A grant or a delegation never selects it.
- **ADR:** [0004](adr/0004-secrets.md#emergency-access)

### Vault

- **PL:** Sejf (in use)
- **Is:** KeePassXC, Vaultwarden or the system keychain, where secrets live. Shared data holds only references to them.
- **Is not:** the workspace. Leyline never keeps a copy of vault contents.
- **ADR:** [0004](adr/0004-secrets.md), [0009](adr/0009-assisted-entries.md)

### Secret reference

- **PL:** Odwołanie do sekretu (decided)
- **Is:** the id of a vault item or entry, a local slot or a key fingerprint, never the value.
- **Is not:** a secret. A missing secret is a missing reference, never a placeholder value.
- **ADR:** [0004](adr/0004-secrets.md#references)

### Vault alias

- **PL:** Nazwa sejfu (decided)
- **Is:** a short name in shared data for a KeePassXC database or a Vaultwarden vault. Each person maps it locally to a file, or to a server and an account.
- **Is not:** a path, a server address or a secret. Shared data never holds those.
- **ADR:** [0004](adr/0004-secrets.md#decided-on-2026-12-02-not-built-yet)

### Automatic lock

- **PL:** Automatyczna blokada (decided)
- **Is:** Leyline locking its vaults by itself: after a time without a vault read, when the screen locks or the person logs out, and when the computer sleeps. Open sessions continue.
- **Is not:** closing sessions, or locking the vault's own application.
- **ADR:** [0004](adr/0004-secrets.md#decided-on-2026-12-02-not-built-yet)

### Quick unlock

- **PL:** Szybkie odblokowanie (decided)
- **Is:** unlocking a Leyline vault with Touch ID on macOS, with the vault's password kept in the Keychain behind biometrics, while the app runs and for 24 hours after it was last typed. Off by default, for each vault. A fingerprint on Linux is a direction that is not designed yet.
- **Is not:** a way to skip a vault's password the first time after the app starts, or a way for Claude to unlock anything.
- **ADR:** [0004](adr/0004-secrets.md#decided-on-2026-12-03-quick-unlock-on-macos)

### Connector

- **PL:** Konektor (in use)
- **Is:** a separate program, run by Leyline, that gives Claude and the app tools for one kind of device or service. Shared data only names it.
- **Is not:** a claude.ai connector, which Leyline does not use, or code in a workspace.
- **ADR:** [0011](adr/0011-connector-hub.md)

## Main window

### Sidebar

- **PL:** Pasek boczny (in use)
- **Is:** the tree at the window's leading edge: favourites, then each workspace as a section header with its spaces, locations and resources, and a filter.
- **Is not:** the right panel, and not a place for details of the selection.
- **ADR:** [0020](adr/0020-main-window.md#layout)

### Tab group

- **PL:** Grupa kart (decided). It matches the EN term. *Panel* was not chosen, because it is also the word for the right panel and a web panel.
- **Is:** one part of the session area, with its own tab bar. Dragging a tab to the edge of a group splits the area into another group. The mock-up's EN label is "pane".
- **Is not:** a window or the right panel.
- **ADR:** [0020](adr/0020-main-window.md#layout)

### Right panel

- **PL:** Prawy panel (in use). Its two views are *Informacje* (Info) and *Claude*.
- **Is:** the narrow panel at the window's trailing edge, hidden by default, which switches between Info, about the selected resource, and Claude, with its threads.
- **Is not:** the sidebar, a tab group or a session.
- **ADR:** [0020](adr/0020-main-window.md#layout)

### Command palette

- **PL:** Szybkie otwieranie (in use). The macOS shell's EN label is "Open Quickly". Each shell may use its platform's name.
- **Is:** the field that finds resources, procedures, notes and overviews by name and opens them.
- **Is not:** a command line. It never runs a command or inserts text into a session.
- **ADR:** [0020](adr/0020-main-window.md#layout)

### Reading layout

- **PL:** Układ do czytania (in use)
- **Is:** the layout, turned on and off by one command, that hides the sidebar and the right panel, so that a procedure, note or documentation tab fills the window.
- **Is not:** a separate window or mode with its own data.
- **ADR:** [0020](adr/0020-main-window.md#reading)

### Leyline help

- **PL:** Pomoc Leyline (decided)
- **Is:** the app's own documentation for the installed version, opened from the Help menu without Claude or a network. Claude answers questions about Leyline from it.
- **Is not:** a note, a procedure or a wiki. It holds no workspace data.
- **ADR:** [0006](adr/0006-gateway-and-plans.md#help-with-leyline-itself)

## Working on connections

### Session

- **PL:** Sesja (in use)
- **Is:** an open connection to a resource: web, SSH, RDP, a console or WinBox.
- **Is not:** a thread, and not a Claude Code session. Where both could be meant, say "Claude Code session".
- **ADR:** [0008](adr/0008-sessions-and-routes.md#sessions)

### Tab

- **PL:** Karta (in use)
- **Is:** where a session, a note, a procedure or an overview is shown in the main window.
- **Is not:** a session. A session can be closed while others stay open in tabs.
- **ADR:** [0001](adr/0001-rust-core-native-ui.md#clarifications-2026-12-02), [0020](adr/0020-main-window.md#layout)

### Host key

- **PL:** Klucz hosta (decided). It is the usual translation in SSH documentation, chosen on 2026-12-02. *Klucz serwera* was not chosen.
- **Is:** the public key with which an SSH server identifies itself. Before any login is sent, Leyline compares it with the key that a person confirmed and, on every connection, with the keys that the workspace expects.
- **Is not:** the key that a person logs in with, or a secret.
- **ADR:** [0008](adr/0008-sessions-and-routes.md) (proposed); the SSH tab's provisional rules are in the [macOS shell's README](../platform/macos/docs/ssh-tab.md#ssh-tab)

### Fingerprint

- **PL:** Odcisk klucza (decided). It names what it is taken from, chosen on 2026-12-02. *Skrót klucza* was not chosen, and *Odcisk palca* is the biometric of [Quick unlock](#quick-unlock).
- **Is:** the short form of a public key that a person compares, such as `SHA256:` followed by 43 characters. Leyline shows it when it asks to trust a host key and records it for a key used to log in.
- **Is not:** the key, a password, or a finger.
- **ADR:** [0004](adr/0004-secrets.md), [0008](adr/0008-sessions-and-routes.md) (proposed)

### Redirection

- **PL:** Przekierowanie (decided)
- **Is:** what an RDP session shares between this computer and the remote one: the clipboard, drives, printers, smart cards, audio and other devices. It is off before Claude controls the session.
- **Is not:** a route, or the server redirecting a connection to another host.
- **ADR:** [0012](adr/0012-shared-views.md#using-a-web-panel-or-console); facts in [RDP clients](rdp-clients.md#4-claudes-viewing-and-control)

### Space web store

- **PL:** Wspólne dane witryn przestrzeni (decided). It says what is stored, and does not mix with *Logowanie*, the term for a login.
- **Is:** one persistent web store for the resources of one space that use it, so that a sign-in such as Google's is made once for that space. Optional for each resource, and confirmed locally.
- **Is not:** shared between spaces, a vault, or a login. A resource keeps its own store by default.
- **ADR:** [0008](adr/0008-sessions-and-routes.md#sessions), [0021](adr/0021-google-sign-in-and-workspace.md#a-sign-in-is-shared-within-one-space-never-across-spaces)

### Sign out of space

- **PL:** Wyloguj z przestrzeni (decided). *Wyloguj przestrzeń* was not chosen, because the person signs out of the space's sign-ins, and the space is not signed out of anything.
- **Is:** the one command that closes a space's web tabs that use its space web store, and clears that store.
- **Is not:** signing out on Google's or a service's servers, where the sessions stay valid until they expire. It does not touch resources with their own store or a system browser.
- **ADR:** [0021](adr/0021-google-sign-in-and-workspace.md#signing-out-of-a-space)

### System browser

- **PL:** Domyślna przeglądarka (decided). It is the browser that the person chose as their default. *Przeglądarka systemowa* was not chosen, because it could be read as a browser built into the system.
- **Is:** the user's default web browser, outside Leyline, in which some resources open, for example when Google blocks its sign-in in an embedded view.
- **Is not:** a web tab in Leyline. Leyline checks the route only before opening, and Claude cannot see it.
- **ADR:** [0021](adr/0021-google-sign-in-and-workspace.md#candidate-approaches-decided-by-prototype-4)

### Status strip

- **PL:** Pasek stanu (in use)
- **Is:** one line under an SSH or RouterOS session with load or CPU, memory, disk, uptime and the time of the last reading. It needs no Claude.
- **Is not:** monitoring. It reads only while the session is open.
- **ADR:** [0016](adr/0016-current-state-and-history.md#status-strip)

### Reviewed read

- **PL:** Sprawdzony odczyt (in use)
- **Is:** a typed tool that builds a fixed command from validated arguments, such as the state of a service. A reading is one result of it.
- **Is not:** SSH diagnosis, where Claude chooses the command.
- **ADR:** [0006](adr/0006-gateway-and-plans.md#reads), [0016](adr/0016-current-state-and-history.md)

### Fact and intended state

- **PL:** Fakty, Stan zamierzony (decided): *Fakty* for `facts`, *Stan zamierzony* for `intended`
- **Is:** `facts` say what a resource is, and `intended` says how it should be. A reading can lead to a proposed change to a fact, never to `intended`.
- **Is not:** the current reading itself, or full configuration.
- **ADR:** [0016](adr/0016-current-state-and-history.md#what-a-difference-means)

### Event and history

- **PL:** Zdarzenie, Historia (in use)
- **Is:** an event records one change, replacement or problem of a resource, in its own file. The history is a resource's events.
- **Is not:** an audit log, which is local and private, or a task.
- **ADR:** [0016](adr/0016-current-state-and-history.md#history)

### Warning

- **PL:** Ostrzeżenie (in use)
- **Is:** what Leyline shows for a problem, such as a full disk, with text and not only colour.
- **Is not:** a task. A person can draft a task from it for a tracker.
- **ADR:** [0016](adr/0016-current-state-and-history.md#problems-and-tasks)

### Note

- **PL:** Notatka (in use)
- **Is:** a plain Markdown file in a workspace, opened from a resource, location or space. It is saved straight away and is never private.
- **Is not:** a wiki page, a task list or a place for secrets.
- **ADR:** [0018](adr/0018-notes.md)

### Front page

- **PL:** Strona startowa (decided)
- **Is:** the note `notes/README.md` of a space, shown first in its overview.
- **Is not:** a field, a schema object or a wiki.
- **ADR:** [0018](adr/0018-notes.md#clarifications-2026-12-02)

### Conflict

- **PL:** Konflikt (in use)
- **Is:** a save that Leyline refuses because the file on disk is no longer the one that the change was based on: it changed, was removed, or a file appeared at the path. Nothing is overwritten, and the person's text is kept.
- **Is not:** a git merge conflict, which git reports and Leyline helps to resolve.
- **ADR:** [0003](adr/0003-workspace-data.md), [0015](adr/0015-single-file-workspace.md#conflicts)

### Conflict copy

- **PL:** Kopia konfliktu (decided)
- **Is:** a file that a sync tool makes when two computers changed the same file, recognised by a known name pattern. Leyline reports it as a conflict copy of the note, with a warning at the note, and does not show it as a separate note. It deletes and merges nothing: the person compares and decides.
- **Is not:** a [conflict](#conflict), which is a save that Leyline refuses, or a git merge conflict.
- **ADR:** [0003](adr/0003-workspace-data.md#decided-on-2026-12-02)

### Draft

- **PL:** Szkic (decided)
- **Is:** unsaved text of a note, kept at short intervals on this computer only, outside the workspace, so that it can be recovered after a crash or quit. It is never written to the workspace without the person's Save.
- **Is not:** a private note, a saved file or a [task draft](#task-draft).
- **ADR:** [0018](adr/0018-notes.md#decided-on-2026-12-02)

### Check for secrets

- **PL:** Sprawdzenie sekretów (in use)
- **Is:** the look for text that seems to be a password, key or token before a note is saved. Nothing is saved until the person removes it or chooses to save anyway.
- **Is not:** a guarantee. It is best effort, and a saved secret must still be changed.
- **ADR:** [0018](adr/0018-notes.md#a-simple-notepad)

### Overview

- **PL:** Przegląd (in use)
- **Is:** the tab that opens from a space in the tree: the front page, notes, procedures, warnings, recent history and running threads with Claude. A location's overview is narrowed to it.
- **Is not:** a dashboard of tasks, or monitoring.
- **ADR:** [0018](adr/0018-notes.md#clarifications-2026-12-02), [0020](adr/0020-main-window.md#space-overview)

### Procedure

- **PL:** Procedura (in use)
- **Is:** how to do something, in Markdown with sections for when to use it, steps, expected result, verification and rollback.
- **Is not:** a script, and never a grant: `effect` only describes it.
- **ADR:** [data model](data-model.md#rules)

### Insert

- **PL:** Wstaw (in use)
- **Is:** the button that puts exactly the text of a command, suggested by Claude or in a procedure, into a terminal that the user chose, without pressing Return. The user presses it.
- **Is not:** running the command, an approved plan, or Claude typing in the terminal.
- **ADR:** [0006](adr/0006-gateway-and-plans.md#inserting-a-suggested-command)

### Insert account password

- **PL:** Wstaw hasło konta (decided)
- **Is:** the shortcut that sends the password of this session's account to the active session, without Enter.
- **Is not:** something Claude or text on the screen can start.
- **ADR:** [0004](adr/0004-secrets.md#sudo)

### Manual work

- **PL:** Praca ręczna (decided). The check allows this phrase.
- **Is:** everything a person does in Leyline without Claude. It comes first and needs no task and no Claude.
- **Is not:** a thread.
- **ADR:** [0006](adr/0006-gateway-and-plans.md#threads), [roadmap](roadmap.md)

## Claude

### Thread

- **PL:** Wątek (decided). For example: "New thread" / "Nowy wątek", "Add to thread" / "Dodaj do wątku", "1 thread with Claude" / "1 wątek z Claude'em".
- **Is:** a conversation with Claude about one matter, with its goal, scope and grants. It can start from a resource, a request or a task in a tracker. Several can run at once, and only one at a time can change a given resource.
- **Is not:** a task, ticket, job or "work" (PL: *zadanie*, *zgłoszenie*, *zlecenie*, *praca*). It has no assignee, due date or board. Do not confuse it with a [task in a task tracker](#task-in-a-task-tracker) that it may start from, or with a [session](#session).
- **ADR:** [0006](adr/0006-gateway-and-plans.md#threads)

### Scope

- **PL:** Zakres (in use)
- **Is:** the resource, space or workspace that a Claude Code session is for, and what Claude can see in it.
- **Is not:** a grant. A scope says where Claude works, and grants say what it may do there.
- **ADR:** [0005](adr/0005-claude-code-sessions.md#start)

### Grant

- **PL:** Zgoda na dostęp (decided). *Zgoda* alone is not used for an approval.
- **Is:** what the user gives Claude in a thread: a **read grant** names resources and tools, and can include SSH diagnosis. It ends with the thread, after 8 hours at most.
- **Is not:** approval of a change, a delegation, or permissions on the target.
- **ADR:** [0006](adr/0006-gateway-and-plans.md#reads)

### Ask Claude for help

- **PL:** Poproś Claude'a o pomoc (in use)
- **Is:** the button in every open session that starts a thread for that resource, with its tabs, saved data, notes, reads and SSH diagnosis. It offers the terminal only after a question.
- **Is not:** approval of a change, and the click alone never shares a terminal.
- **ADR:** [0006](adr/0006-gateway-and-plans.md#asking-for-help-and-taking-over)

### Stages of SSH help

- **PL:** Etapy pomocy przy SSH (decided)
- **Is:** how much Claude helps with SSH in a thread, chosen by the user: 1. view on request, 2. diagnosis, 3. approved plan, 4. delegated work. The user can start at any stage, go back or stop.
- **Is not:** work modes or a queue. Claude never moves to a higher stage by itself.
- **ADR:** [0006](adr/0006-gateway-and-plans.md#how-much-claude-helps-with-ssh)

### View on request

- **PL:** Podgląd na żądanie (decided)
- **Is:** stage 1. After the user confirms that nothing confidential is visible, Claude sees the one terminal that the user chose.
- **Is not:** control of the terminal. Claude never types in it.
- **ADR:** [0006](adr/0006-gateway-and-plans.md#how-much-claude-helps-with-ssh), [0012](adr/0012-shared-views.md#when-claude-looks)

### SSH diagnosis

- **PL:** Diagnoza SSH (in use)
- **Is:** stage 2. Under a read grant, Claude runs commands that it chooses over its own SSH connection.
- **Is not:** read-only by design. Leyline cannot tell whether a command only reads.
- **ADR:** [0006](adr/0006-gateway-and-plans.md#ssh-diagnosis)

### Plan

- **PL:** Plan (in use)
- **Is:** stage 3. Steps that Claude proposes and the gateway stores. A person approves the plan on a native screen, and the executor runs exactly those steps.
- **Is not:** a task list, a procedure, or a delegation.
- **ADR:** [0006](adr/0006-gateway-and-plans.md#plans)

### Approval

- **PL:** Zatwierdzenie (decided), one word everywhere. *Zgoda* is kept for *Zgoda na dostęp*.
- **Is:** a person's decision in the native UI, on a screen built by the core from stored data: a plan, a delegation, a change set or content to publish.
- **Is not:** an answer in the conversation, a confirm token, or no answer.
- **ADR:** [0006](adr/0006-gateway-and-plans.md)

### Take over and fix

- **PL:** Przejmij i napraw (decided), and its button **Approve and take over** is *Zatwierdź i przejmij*
- **Is:** what Claude proposes to change something: one screen with the plan and its draft history event.
- **Is not:** an approval by itself. The user approves it.
- **ADR:** [0006](adr/0006-gateway-and-plans.md#asking-for-help-and-taking-over)

### Delegation and delegated work

- **PL:** Delegowanie (decided), for both. Never *delegacja*, which in Polish means a business trip, and never *praca delegowana*.
- **Is:** stage 4. The user approves limits once (resources, accounts, kinds of access, time), and Claude solves a problem on its own within them.
- **Is not:** approval of each write, and never covers vault or workspace changes, publishing, secrets or emergency access.
- **ADR:** [0006](adr/0006-gateway-and-plans.md#delegated-work)

### Keep working without me

- **PL:** Pracuj beze mnie (decided)
- **Is:** a choice in any thread that lets Claude go on while the user is away, for 2 hours by default and 8 at most, within existing grants and approvals.
- **Is not:** a mode, an approval or a delegation. It never extends a grant.
- **ADR:** [0006](adr/0006-gateway-and-plans.md#working-without-the-user)

### Suggested command

- **PL:** Proponowane polecenie (decided)
- **Is:** a command that Claude proposes with `suggest_command`, shown in the native UI with **Insert**.
- **Is not:** a command read from the conversation's display, or a step of a plan.
- **ADR:** [0006](adr/0006-gateway-and-plans.md#inserting-a-suggested-command)

### Change set

- **PL:** Zestaw zmian (decided)
- **Is:** Claude's proposed changes to one space and its vault, shown on one review screen and saved only after a person's approval.
- **Is not:** a commit, a plan for a device, or something a delegation covers.
- **ADR:** [0009](adr/0009-assisted-entries.md#change-sets)

### Watch

- **PL:** Obserwacja (decided)
- **Is:** a time- and count-limited wait on a tab in scope that can resume Claude's thread when something changes.
- **Is not:** monitoring, and never an extension of a grant.
- **ADR:** [0012](adr/0012-shared-views.md#watching-and-waking-up)

## Outside Leyline

### Task tracker

- **PL:** Tracker zadań (decided)
- **Is:** an external service, such as ClickUp, Gitea or GitLab, that knows why work is done and who is responsible. Leyline connects to one only through an optional connector.
- **Is not:** part of Leyline. Leyline has no task list, board or queue of its own.
- **ADR:** [0011](adr/0011-connector-hub.md), [0019](adr/0019-work-summaries.md)

### Task (in a task tracker)

- **PL:** Zadanie w trackerze (decided). *Zadanie* appears only together with the tracker.
- **Is:** an item in a task tracker. A thread can start from one, and Leyline keeps only a link to it. Comments and status changes are published only after approval.
- **Is not:** a thread. Interface text says "task" only together with the tracker, and the check enforces this.
- **ADR:** [0011](adr/0011-connector-hub.md), [0006](adr/0006-gateway-and-plans.md#publishing)

### Task draft

- **PL:** Szkic dla trackera (decided)
- **Is:** text that Leyline or Claude prepares for a tracker, for example for a problem. A person edits and approves it before it is sent.
- **Is not:** a task in Leyline. It exists only until it is sent or copied.
- **ADR:** [0016](adr/0016-current-state-and-history.md#problems-and-tasks)

### Report a problem with Leyline

- **PL:** Zgłoś problem z Leyline (decided)
- **Is:** the command that prepares a task draft about a problem in Leyline itself, for the tracker that the user set locally. Claude can draft it, and a person can write it alone. It never contains workspace data.
- **Is not:** a crash report or telemetry. Nothing is sent without a person's approval.
- **ADR:** [0006](adr/0006-gateway-and-plans.md#help-with-leyline-itself), [0011](adr/0011-connector-hub.md)

### Publishing

- **PL:** Publikowanie (decided)
- **Is:** sending comments, status changes or reports about Leyline to a task tracker, after a person approves their exact content.
- **Is not:** something a delegation or a device plan covers by itself.
- **ADR:** [0006](adr/0006-gateway-and-plans.md#publishing)

### Work summary

- **PL:** Podsumowanie pracy (decided). The check allows this phrase.
- **Is:** an optional, local summary of which resources were used and for how long, to copy into a tracker.
- **Is not:** a timesheet, a report about people, or a thread.
- **ADR:** [0019](adr/0019-work-summaries.md)

## Terms the interface does not name

### Gateway

- **PL:** not shown
- **Is:** Leyline's MCP server for its Claude Code sessions. It gives Claude reads, views and ways to propose, never to approve.
- **Is not:** a network gateway.
- **ADR:** [0006](adr/0006-gateway-and-plans.md#channel), [0011](adr/0011-connector-hub.md)

### Navigation tool

- **PL:** not shown
- **Is:** a gateway tool that only shows things to the user: an overview, a resource, a procedure, a note or a page of Leyline help. Opening a session is only offered with **Open**.
- **Is not:** a way to start a connection, approve, sign in, choose an account, insert text or write.
- **ADR:** [0006](adr/0006-gateway-and-plans.md#help-with-leyline-itself), [0012](adr/0012-shared-views.md#when-claude-looks)

### Executor

- **PL:** not shown
- **Is:** the part of the core that runs approved typed steps after rechecking them.
- **Is not:** Claude.
- **ADR:** [0006](adr/0006-gateway-and-plans.md#plans)

### File version

- **PL:** not shown
- **Is:** the SHA-256 of a file's bytes as Leyline read them. A save names the version it was based on, so that a file that changed since then is a conflict.
- **Is not:** a git commit, or a version of the schema.
- **ADR:** [0003](adr/0003-workspace-data.md), [core](../core/docs/writing-notes.md#writing-notes)

## Words the interface does not use

Interface text never uses these words, in EN or PL, in any inflected form.
[glossary.yml](glossary.yml) lists the exact patterns, the narrow exceptions
and the term to use instead.

| Word | Use instead | Allowed |
|---|---|---|
| task, *zadanie* | thread, *wątek* | together with the tracker: "task tracker", "a task from your tracker", *zadanie w trackerze* |
| ticket, *zgłoszenie*, *ticket* | thread, *wątek* | a Kerberos ticket (PL *bilet*), or together with the tracker |
| job, *zlecenie* | thread, *wątek* | none |
| work as the name of a thread: "Work", "new work", "this work", "work item", "work with Claude"; PL *praca* in any form | thread, *wątek* | the verb: "Keep working without me", *Pracuj beze mnie*, *Pracuje*; PL *podsumowanie pracy*, *czas pracy*, *praca ręczna* |

An exception for one string goes in `exceptions` in
[glossary.yml](glossary.yml), with its file, key and reason.
