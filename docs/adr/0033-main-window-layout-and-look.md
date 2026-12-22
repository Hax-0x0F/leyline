# 0033: The main window separates selecting, connecting and editing, and hides git words

- Status: accepted
- Date: 2026-12-17
- Amends: [0020](0020-main-window.md) (tabs and the tree, opening a resource, space overview), [0025](0025-git-workspaces-in-the-app.md) sections 3, 5 and 6 (words and the merge conflict flow), [0029](0029-automatic-commit-and-pull.md) section 4, [0030](0030-creating-workspaces.md) sections 1 and 2
- Related: [0015](0015-single-file-workspace.md#conflicts), [0016](0016-current-state-and-history.md#status-strip), [0023](0023-editing-workspace-objects.md), [0032](0032-note-editor-in-place.md)

## Context

After v0.5.0 the user found the macOS app hard to use without help. A visual review of the build on 2026-12-16 found that the window mirrors the data model: one object is one file, one tab and one page of sections. In detail:

- **Connect is the weakest control on a resource's page.** The page leads with sections for every field, many of them empty.
- **The name shows four times:** in the window title, a breadcrumb, the tab and the page's heading.
- **Storage words reach the person.** Views and alerts show file paths and git words such as commit, push and remote.
- **The sidebar has no colour and no state.** Most resources share one symbol, because few categories have their own.
- **The terminal is plain white** with the default font, and has no setting for its look.
- **The toolbar has neither Connect nor New.** Its space goes to a status that is there even when nothing is wrong.
- **Nothing on the page says what a resource is for.** A space and a location have a description, but a resource has none, so "backups and media, a VM on the host" lives in a note further down, if anywhere.

Issues #87 (clear forms), #91 (welcome screen and empty states), #107 (layout of the object views) and #111 (a large workspace) fix details of the current layout and keep it. This ADR changes the layout, so they are folded into its slices ([Order of work](#order-of-work)).

The user made the decisions below on 2026-12-16 and 2026-12-17, answered the open questions and accepted this ADR on 2026-12-17. The UI rules name the guideline they rest on, from the local copy of the Apple HIG ([agent kit](../agent-kit.md#optional-apple-hig-copy): release 2026-09-27, made from Apple's pages of 2026-09-12). Terms follow the [glossary](../glossary.md). Both promises in [AGENTS.md](../../AGENTS.md#two-promises) apply unchanged.

## Decision

### 1. Selecting, connecting and editing are separate acts

- **A click in the sidebar selects** and shows the resource's details in the [preview tab](../glossary/main-window.md#preview-tab). Details are compact: the name, the address, the state ([reachability](../glossary/working-on-connections.md#reachability) and any open session), and a Connect button for each [access entry](../glossary/data.md#access-entry). Notes and procedures follow only when the resource has some. An empty section is not shown. One "+" menu adds a note, a procedure or an access entry. HIG, *Layout*: "Use progressive disclosure to reduce initial choices". *Writing*: "Provide clear next steps on any blank screens".
- **A short description sits under the name** (added by the user on 2026-12-17). A resource gets an optional `description`, the same plain text field that a space and a location have, written in the form. Without one, the line is built from fields the resource already has: type, category, platform and version, and the parent, for example "Service · fileserver · truenas · on Woland". Neither the description nor the line comes from Claude. HIG, *Writing*: "Put the most important information first".
- **One Connect is prominent:** the one for the entry that Return opens, which is the entry last opened for this resource on this computer, otherwise the first ([ADR 0020](0020-main-window.md#opening-a-resource)). The others are standard buttons of the same size. HIG, *Buttons*: "Keep to one or two prominent buttons per view" and "Distinguish the preferred choice by style, not size".
- **Return connects** that entry. A single click and the arrow keys still never connect, and a double click on a resource still connects, as ADR 0020 says.
- **Edit… or Command-I opens the form in a sheet** over the window, with Cancel and Save. HIG, *Sheets*: a sheet "presents a scoped, context-related task people complete before returning to the parent view". *Keyboards* lists Command-I as "Display Info window". Command-I opens Edit… only while no text editor has focus. A form that outgrows a sheet moves to its own window, as *Sheets* advises for "complex or prolonged flows".
- **A resource with an open session** still goes to its session tab when selected ([ADR 0020](0020-main-window.md#tabs-and-the-tree)). Its details are in Info in the right panel.

### 2. Tabs: one preview tab, and tabs that stay for sessions and documents

- **Only sessions and open documents (notes, procedures) get tabs that stay.** A session has one tab for each access entry. Opening the entry again goes to that tab and reuses it.
- **Moving through the tree swaps one preview tab:** a resource's details, a space's or location's [overview](../glossary/working-on-connections.md#overview), or a document. ADR 0020 already says that one overview tab is reused, but the build drifted from it. A double click on a note or procedure, a double click on the preview tab, or typing in its document keeps it as an ordinary tab. A resource's details and an overview never stay. HIG, *Design principles*, Familiarity: "Build on what people know".
- **A single click on a space or location shows its overview** in the preview tab. This answers [open question 1 of ADR 0020](0020-main-window.md#open-questions): showing a view connects nothing.
- **A session tab that is not connected** (restored at launch, after a failure, or after the connection ended) shows the name, the address, the error as text, a prominent Connect or Reconnect, Close, and the resource's notes below. A session that ended with text in its terminal keeps the text, with its state and Reconnect in the line above, because the last output often says why it ended (2026-12-21). At launch Leyline restores the tabs and connects none of them. HIG, *Launching*: "Restore as much granular prior state as possible". *Writing*: "say how to fix it".
- **While connecting,** the tab shows a spinner, the current step in words (for example "Checking the host key") and Cancel. HIG, *Progress indicators*: "add an accurate, succinct description" and "include Cancel if interrupting is harmless".

### 3. A session status line replaces repeated headings

- The [session status line](../glossary/working-on-connections.md#session-status-line) is one line at the top of a session: a state mark with its word, the time connected, the address, the route ("Direct", "Through jump host gw-1") and the encryption in words ("Encrypted (SSH)", "Not encrypted (Telnet)"). "Not encrypted" is a warning, always shown as text ([ADR 0020](0020-main-window.md#show-less)).
- **The resource's name appears once, in the tab.** The breadcrumb and the session's heading go. The window title shows the space and location, as ADR 0020 says. HIG, *Toolbars*, on the window title: "you can omit it when content supplies context".
- The line is at the top because HIG, *Windows*, says: "Avoid putting critical information or actions in a bottom bar". The [status strip](../glossary/working-on-connections.md#status-strip) of ADR 0016 is not changed here.

### 4. The sidebar shows kind, colour and reachability

- **Symbols by kind and protocol.** A resource's symbol comes from its `category`, as today, with more categories: at least access point, camera, recorder, phone and UPS. `category` stays free text, so this needs no schema change. The exact symbols are checked in the SF Symbols app against macOS 26. HIG, *Sidebars*: "Consider using familiar SF Symbols".
- **An optional [colour](../glossary/data.md#colour)** on a space, location or resource tints its symbol in the tree and draws a thin bar on its tabs. There is no separate colour dot, so the only round mark in a row is the reachability mark. A resource without a colour takes its location's, then its space's. The value is one of seven names (`red`, `orange`, `yellow`, `green`, `blue`, `purple`, `grey`), which each shell maps to its system colours. A hex value is refused, because the system colours already have light, dark and increased contrast variants. HIG, *Color*: "Make sure all colors work in light, dark and increased contrast contexts".
- **Colour never carries meaning alone.** Leyline gives no colour a meaning. A team that uses red for production says so in a name or tag too. HIG, *Color*: "Avoid relying solely on color".
- **Reachability marks:** a filled green circle when something answered, a filled red circle with a cross when nothing did, a hollow circle when it is unknown. The cross is added to the user's design so that red and green differ in shape, as HIG, *Accessibility*, asks: "Convey state and function with shapes or icons in addition to color". The reason is the mark's VoiceOver label and is shown as text in the details and the overview table, for example "Port 22 refused" or "Not checked: behind a jump host". The PL interface names reachability `Osiągalność`, and its states `Osiągalny`, `Nieosiągalny` and `Nie sprawdzono`.

### 5. How reachability is checked

The core checks, never the shell. For each access entry with a `direct` route or none, it opens a TCP connection to the entry's address and port (the URL's port for web), and closes it when the handshake ends. It sends no data and never logs in. Other routes are unknown with the reason, because a check that skips the route can reach another device with the same address. An `mcp` entry is never checked.

- **When:** when a workspace opens, when a resource is selected, and every 2 minutes for resources shown in the sidebar or an overview. At most 8 checks run at a time, each with a 3 second limit and no retry.
- **Off:** Settings turns the checks off for each workspace on this computer. Off shows every mark as hollow with "Checks off".
- **Not monitoring:** results stay in memory. They are never written to the workspace, an event or history, and nothing notifies anyone.
- **Limits.** "Reachable" means that something answered on that port, not that it is the right device. Identity is checked only at Connect ([ADR 0008](0008-sessions-and-routes.md#first-connection)). A device logs each check as a connection, and an intrusion detection system may count it (a hypothesis, not tested). The first check must not bring up the system's Local Network permission dialog before the person's first Connect. HIG, *Onboarding*: present a permission request "when the person first accesses the dependent feature". How the shell knows that the permission exists is not checked yet.

### 6. The toolbar holds Connect, New and Search

- **Connect** acts on the selection and is disabled without one. **New (+)** is a menu: resource, note, procedure, location, space. **Search** filters the tree. HIG, *Toolbars*: "Prioritize commands supporting main tasks" and "generally use no more than three groups".
- **The check status shows only when there are problems.** HIG, *Feedback*: status is "usually passive and available in context".
- **File paths, the workspace's kind and git words move to More › Info**, a menu in the header of the details and the overview. People who use git still find the commit, branch and remote there.
- **Alerts get shorter:** a title and at most one sentence of effect. HIG, *Alerts*: "Include informative text only if it adds value".

### 7. The terminal has a look and settings

- A light and a dark palette, each with 16 ANSI colours, background, foreground, cursor and selection, following the system appearance. Their contrast is tested in both, and with Increase Contrast. HIG, *Color*: "For custom colors, make sure to supply light and dark variants, each with a significantly more differentiated increased contrast option".
- SF Mono at 13 pt by default, with a fixed margin around the text. HIG, *Typography*: 13 pt is the macOS default size.
- Settings (Command-Comma) changes the theme, the font (monospaced fonts only) and the size. These are local settings on this computer and never workspace data, so a shared workspace cannot change anyone's terminal. HIG, *Settings*: "Put general, infrequently changed options in custom settings".

### 8. The overview of a space or location leads with a table

A table of its resources comes first: Name, Address, Login, Reachability, Last Connected and a Connect button. Login shows the user name or slot, never a secret. Last Connected is local state of this computer. Notes, procedures, history and threads follow, as ADR 0020 lists them, and a resource's warning shows as text in its row. HIG, *Lists and tables*: "Use descriptive column headings", let people sort by a column and resize columns.

### 9. The first launch starts from a device

- The welcome window offers **Add Your First Device**, **Join a Team** (a remote's URL) and **Recent**. HIG, *Onboarding*: "Postpone nonessential setup/customization and provide reasonable defaults".
- **Add Your First Device** makes the workspace by itself: a git repository without a remote ([ADR 0030](0030-creating-workspaces.md#2-a-new-git-repository)), with a first space, in a new folder under `~/Leyline`. The person names the device only, and the workspace and the space get default names that can be renamed. `~/Documents` is not used: with iCloud's Desktop and Documents turned on it is a [synced folder](../glossary/data.md#synced-folder).
- **More Options** in New Workspace… keeps the other kinds: a `.leyline` file and a folder in another place. This changes [ADR 0030 section 1](0030-creating-workspaces.md#1-new-workspace-offers-two-kinds), where all three kinds were equal choices.

### 10. Storage stays git, the interface stops saying git

- **The menu-bar menu that is called Git today becomes Sync** (PL `Synchronizacja`). It holds Send…, Get Changes and the other commands of the Git menu.
- **Words.** The interface says **Send…** for a push and **Get Changes** for a pull, "3 changes not sent" instead of commits, and "Changes from others are waiting · Get Changes" instead of "Merge…". This changes the words of [ADR 0025 section 5](0025-git-workspaces-in-the-app.md#5-push-who-may-get-a-change-before-it-leaves) and [ADR 0029 section 4](0029-automatic-commit-and-pull.md#4-where-it-shows). What the push sheet shows and what a person approves stay the same. HIG, *Writing*: "avoid jargon".
- **A team remote over HTTPS** gets a guided step next to SSH keys: what kind of token to make on the git server, with read and write access to repositories, and a field for it in the native UI. It is kept in the keychain and bound to that host, as [ADR 0025 section 3](0025-git-workspaces-in-the-app.md#3-credentials) says. Leyline calls no hosting service's API.
- **A merge conflict is merged by object and field.** Leyline reads the base, this computer's and the remote's version from git's index and compares them with the comparison of [ADR 0015](0015-single-file-workspace.md#conflicts): objects by id and field, notes by section. Changes that do not touch each other are combined. The person sees the result and confirms it with one click on Finish. Only a field or section changed on both sides needs a choice. Leyline's checks still run before Finish. This replaces the side-by-side file view of [ADR 0025 section 6](0025-git-workspaces-in-the-app.md#6-pull-and-conflicts) for Leyline's own files. Other files keep it.
- **The system git stays** as ADR 0025 describes it, with every hardening rule.

## Order of work

The core comes first, so that each shell slice uses a finished core function:

1. **Core:** the reachability check and its local setting, and the colour field (schema, a valid example, an invalid example for an unknown name and for a hex value, `docs/data-model.md`, and writing it in forms per [ADR 0023](0023-editing-workspace-objects.md)). Also a resource's `description` in the same way, the merge of a merge conflict by object and field, and local terminal settings.
2. **Shell, main window:** the preview tab and tabs that stay, compact details with the line built from the resource's fields under the name, the edit sheet and Command-I, the toolbar, and the session tab's states. Folds in #87 and #107.
3. **Shell, look:** the resource's description under the name and in the form, symbols, colour, reachability marks, the terminal's palettes and settings, the session status line, and the overview table. Folds in #111.
4. **Shell, first launch and words:** the welcome window, the workspace made by itself, Join a Team with the HTTPS step, git words and shorter alerts. Folds in #91.

Each shell slice ends with the `apple-ui-check` skill, as AGENTS.md requires for an interface milestone.

## Journeys touched

From the [user journeys](../journeys.md):

- 1, first workspace: the welcome window and the workspace made by itself.
- 2, describe a site: forms in a sheet, colour.
- 3, notes and procedures: the preview tab.
- 4, connect: the details, Return, the toolbar and the session tab's states.
- 6, a second workspace: Join a Team and the words.
- The error paths, which the session tab now shows.

`docs/journeys.md` changes with the slice that changes each journey.

## Consequences

- Connecting needs one click on a visible button or Return, and browsing opens no stack of tabs.
- The person sees fewer storage words. Help and support texts must use the same words, or people will search for "push" and find nothing.
- Reachability adds network traffic that some networks notice. It can be turned off, and its default may need to change if people find it noisy.
- The schema gets its first field that is only for looks.
- Revisit if a team needs a meaning for colours, or if the merge by field leaves too many choices.

## Rejected alternatives

- **A synced-folder workspace** (iCloud Drive and similar sync tools): it sends every save to everyone, which [ADR 0029](0029-automatic-commit-and-pull.md#rejected-alternatives) rejected as automatic push, and it keeps no history that Leyline can rely on. A synced folder for one person's own computers may come in a later release.
- **A CRDT (conflict-free replicated data type) store:** it merges by itself, but the workspace would become a change log that no person reads in a diff, instead of reviewable YAML. The Rust library that syncs Automerge documents, samod, was at 0.16.0 (2026-10-23, crates.io) and Automerge at 0.12.0 (2026-09-16), both before 1.0.
- **Keeping the layout and fixing issues #87, #91, #107 and #111 one by one:** each fix is sound, but the window would still mirror the data model.
