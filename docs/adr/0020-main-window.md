# 0020: Main window and interface behaviour

- Status: accepted
- Date: 2026-12-02
- Accepted: 2026-12-02
- Related: [0001](0001-rust-core-native-ui.md), [0006](0006-gateway-and-plans.md), [0010](0010-qt-shell-for-kde.md), [0012](0012-shared-views.md), [0016](0016-current-state-and-history.md), [0018](0018-notes.md)
- Note: [ADR 0033](0033-main-window-layout-and-look.md) (proposed) would change tabs and the tree, opening a resource and the space overview: one reused preview tab, compact details with Connect, editing in a sheet, and a resource table first in an overview.

## Context

Leyline has three shells, which share behaviour and not a look
([ADR 0010](0010-qt-shell-for-kde.md)). A native macOS
[mock-up](../../prototypes/macos-mockup/README.md) of the main window was
checked, and its direction was kept. The mock-up is a throwaway prototype and
an illustration, **not a specification**. This ADR records the behaviour that
every shell's main window must have, and how each platform maps it. Terms
follow the [glossary](../glossary.md).

## Decision

### Show less

- By default, only the [sidebar](../glossary/main-window.md#sidebar) and one [session](../glossary/working-on-connections.md#session) are visible. Everything else appears on demand.
- Lists are short, with **Show all**. Sections have no boxes around them.
- **Warnings and refusals that matter for safety are always visible as text,** never only as colour, an icon or a tooltip. Hiding a panel never hides one of them.
- Warnings use plain words, for example "Disk / 91% full". The threshold is in the details.
- The time of a reading is relative, for example "read 3 min ago". The exact time is in the details.

### Layout

- **Sidebar:** the full tree. Favourites come first. Each [workspace](../glossary/data.md#workspace) is a section header, with its [spaces](../glossary/data.md#space), [locations](../glossary/data.md#location) and [resources](../glossary/data.md#resource) under it. A filter narrows the tree.
- **Session area:** [tabs](../glossary/working-on-connections.md#tab) in [tab groups](../glossary/main-window.md#tab-group), like editor groups in Xcode. Dragging a tab to the edge of a group splits the area. Each group has its own tab bar.
- **[Right panel](../glossary/main-window.md#right-panel):** narrow and hidden by default. It switches between **Info**, about the selected resource, and **Claude**, with its [threads](../glossary/claude.md#thread).
- **[Command palette](../glossary/main-window.md#command-palette):** Cmd+K on macOS, or the platform's equivalent. It finds resources, procedures, notes and overviews, and opens them. It never runs a command or inserts text into a session ([ADR 0006](0006-gateway-and-plans.md#inserting-a-suggested-command)).

### Panels at the edge, in a tab or in a window

- Every panel has three places: at the window's edge, as a tab in the session area, or in its own window. It can always go back.
- Everything is resizable, and full screen works.

### Tabs and the tree

- **The tree follows the active tab.** It highlights the resource of the active tab.
- Selecting a resource in the tree goes to its open tab, if it has one. Otherwise it only shows its details ([Opening a resource](#opening-a-resource)).

### Opening a resource

Decided by the user on 2026-12-02. This applies in the tree and wherever a
resource is listed.

- **A single click only selects a resource and shows its details.** Opening an [access entry](../glossary/data.md#access-entry) starts a connection, so a single click never does it.
- **Double-click or Return** on a resource with one access entry opens it.
- With **several access entries**, for example a hypervisor with a web panel and SSH, a double click or Return opens the one that the user opened last for this resource on this computer, and the first one the first time. The resource's row shows one small button per access entry, with the protocol's icon, while the pointer is over the row or the row is selected; a click on a button opens that entry. Changed by the user on 2026-12-11 (issue #99): before, a small menu listed the entries. **"Last used" is local state on this computer, never workspace data.**
- The context menu (Connect With) and the command palette (for example "pve ssh") always offer each access entry directly.
- **The resource's details show a Connect button next to each access entry.** Decided by the user on 2026-12-10, after a first-run review in which a new user found no way to connect from the details. Pressing a button is a deliberate act, so a single click in the tree still never connects.
- A team's default access entry in shared data is not part of this. It may be added later, and would then skip the menu.
- **Check in each shell:** a single click, and selection with the arrow keys, never start a connection; Return in the menu opens the preselected entry; the menu works with the keyboard and the screen reader; and "last used" is never written to the workspace.
- Only the tab group with focus shows the accent colour. Selected tabs in other groups are neutral.
- Tab selection is subtle, as the platform draws it, never a loud fill.
- Tab titles are short: the resource name and a protocol icon. The context (space › location) is in the window title and the tree.

### Reading

- [Procedures](../glossary/working-on-connections.md#procedure), [notes](../glossary/working-on-connections.md#note) and documentation open as reading tabs in the session area.
- A reading tab has a comfortable line length, an outline of its sections, related resources as links that open a session next to it, and [Insert](../glossary/working-on-connections.md#insert) next to commands. Insert follows [ADR 0006](0006-gateway-and-plans.md#inserting-a-suggested-command): it never presses Return.
- The [reading layout](../glossary/main-window.md#reading-layout) hides the sidebar and the right panel with one command, and the same command brings them back.

### Space overview

- Selecting a space in the tree opens its [overview](../glossary/working-on-connections.md#overview) tab. It shows the [front page](../glossary/working-on-connections.md#front-page) (`notes/README.md`), then notes, procedures, [warnings](../glossary/working-on-connections.md#warning), recent history and running threads with Claude ([ADR 0018](0018-notes.md#clarifications-2026-12-02)).
- Selecting a location narrows the same overview to that location.
- **One overview tab is reused** while the user moves through the tree.
- It is a view of existing data, not a wiki and not a dashboard of tasks ([ADR 0018](0018-notes.md)).

### Status strip

Under an SSH or RouterOS session, the [status strip](../glossary/working-on-connections.md#status-strip)
([ADR 0016](0016-current-state-and-history.md#status-strip)) is one short line:

- a shield for the route and the device's identity;
- a warning when there is one, as text;
- otherwise two values, such as CPU or load and disk;
- the age of the reading.

Every reading, the thresholds and exact times are in the details, on hover or
click. Hover is never the only way to see them.

### Threads with Claude

- Threads are picked in the Claude view of the right panel, like a list of conversations.
- [Ask Claude for help](../glossary/claude.md#ask-claude-for-help) adds to a thread or starts a new one ([ADR 0006](0006-gateway-and-plans.md#asking-for-help-and-taking-over)). It never shares a terminal by itself.

## Platforms

Each shell maps the behaviour above to its own platform's guidelines. Where a
guideline is silent or differs, this is stated, and the choice is an open
question.

### macOS

The source is the pinned local copy of the Apple HIG
([agent kit](../agent-kit.md#optional-apple-hig-copy)): release 2026-09-27,
made from Apple's pages captured on 2026-09-12.

- **Toolkits** ([ADR 0001](0001-rust-core-native-ui.md#clarifications-2026-12-02)): AppKit for windows, splits, the tree, tabs, session views, menus, focus and the keyboard. SwiftUI, hosted in AppKit, for forms and panels.
- **Deployment target:** macOS 26 or later.
- **Glass** comes from system elements: the toolbar, the sidebar and the inspector of the split view. A custom glass view is used only where the system has none. HIG, *Materials*: "Use Liquid Glass effects sparingly on custom controls; system components provide the appearance and behavior automatically." The mock-up's only custom glass is behind its command palette.
- **Sidebar:** HIG, *Sidebars*: "do not hide it by default" and, on macOS, offer "a show/hide button or View-menu commands". The sidebar honours the accent colour that the person chose.
- **Right panel:** the trailing inspector of the split view. HIG, *Panels*: consider "a split view pane" for an inspector, "which updates automatically to show the selected item's details".
- **Tab groups:** split panes with draggable dividers (HIG, *Split views*: "draggable dividers resize them"), each with its own tab bar.
- **Full screen:** the system's full-screen experience (HIG, *Going full screen*), with Control-Command-F (HIG, *Keyboards*).
- **Menus:** every command is in the menu bar, with a standard shortcut where one exists (HIG, *The menu bar*). The command palette is Command-K. Close Tab closes a tab; Close Window closes the window.
- **Colour:** system colours, which work in light, dark and Increase Contrast (HIG, *Color*).

### GNOME

Sources: the [GNOME HIG](https://developer.gnome.org/hig), pages read on
2026-12-02.

| Behaviour | GNOME HIG | Mapping |
|---|---|---|
| Sidebar | [Sidebars](https://developer.gnome.org/hig/patterns/nav/sidebars.html): "a vertical panel which contains a list of different locations" (`AdwNavigationSplitView`). [Search](https://developer.gnome.org/hig/patterns/nav/search.html): search filters content, with Ctrl+F and type to search | Direct. The filter is a search bar over the tree |
| Tabs | [Tabs](https://developer.gnome.org/hig/patterns/nav/tabs.html): short labels with "the most useful part of the label" first; a context menu with "Move to New Window" and Close last (`AdwTabView`, `AdwTabBar`) | Direct for one tab bar. **No pattern for several tab groups in one window:** open question |
| Right panel | [Utility panes](https://developer.gnome.org/hig/patterns/containers/utility-panes.html): "If it is subordinate to the main view, place it on the right"; can be transient; "assign the F9 key" to toggle it (`AdwOverlaySplitView`) | Direct |
| Panel in a tab or window | The HIG is silent on moving a utility pane into a tab or a window | **No equivalent:** open question |
| Command palette | The HIG is silent on a command palette. Ctrl+F is search ([keyboard reference](https://developer.gnome.org/hig/reference/keyboard.html)) | **No equivalent:** open question, including the shortcut |
| Safety text | [UI styling](https://developer.gnome.org/hig/guidelines/ui-styling.html): avoid "using color as the only means to distinguish items of information". [Tooltips](https://developer.gnome.org/hig/patterns/feedback/tooltips.html): "Don't rely on tooltips to communicate essential information". [Banners](https://developer.gnome.org/hig/patterns/feedback/banners.html) for persistent states (`AdwBanner`) | Direct |
| Reading line length | The HIG is silent | Open question |
| Closing the window | [Windows](https://developer.gnome.org/hig/patterns/containers/windows.html) and the keyboard reference: Ctrl+W closes a tab or window, Ctrl+Q quits | Whether closing keeps Leyline running: open question |

### KDE

Sources: the [KDE HIG](https://develop.kde.org/hig), pages read on
2026-12-02 (last changed between 2026-09-07 and 2026-11-08).

| Behaviour | KDE HIG | Mapping |
|---|---|---|
| Sidebar | [Layout and navigation](https://develop.kde.org/hig/layout_and_nav/): a sidebar "Leading the content area"; in Qt Widgets, "Sidebars can be implemented using QDockWidget" | Direct |
| Tabs | [Displaying content](https://develop.kde.org/hig/displaying_content/): mutable tabs are re-orderable with visible close buttons; tab bars hide "when there's only one tab"; tab views "scale poorly beyond 4 or 5 tabs" | Partial. Hiding a single tab's bar and the advice on many tabs differ from this ADR: open question. **No pattern for several tab groups:** open question |
| Right panel | Layout and navigation: a "Contextual preview/tool view" goes "Trailing the content area" | Direct |
| Panel in a tab or window | The HIG is silent. `QDockWidget` can float, but that is the toolkit, not a guideline | Open question |
| Command palette | The HIG is silent | **No equivalent in the HIG:** open question |
| Safety text | [Status changes](https://develop.kde.org/hig/status_changes/): "Don't rely on color alone to convey meaning"; `Kirigami.InlineMessage` for messages that need attention. Displaying content: "Don't put any important text in a tooltip" | Direct |
| Reading line length | [Text and labels](https://develop.kde.org/hig/text_and_labels/): "limit line length to 85 characters or less" | Direct |
| Shortcuts | Layout and navigation: "never just a function key". [Powerful when needed](https://develop.kde.org/hig/powerful_when_needed/): use `KStandardShortcut` | Shortcuts are chosen for KDE separately |
| Closing the window | [Simple by default](https://develop.kde.org/hig/simple_by_default/): "Don't keep running in the background as a System Tray icon when closed". Status changes: users "generally expect apps to quit when their windows are closed" | **Differs from hiding on close:** open question |

## Open questions

These are not decided here.

1. Does a single click on a space open its overview, or Return or a double click? For a resource, this is decided in [Opening a resource](#opening-a-resource).
2. Which two values does the status strip show when there is no warning?
3. Is the access entries section ("Accesses" in the mock-up) expanded by default in Info?
4. Does the command palette use its own glass on macOS, or a plain panel window?
5. Splitting the session area top and bottom: later.
6. Closing the main window hides it and does not quit: confirm for each platform. The KDE HIG advises against it.
7. **GNOME and KDE:** how to provide several tab groups, panels as tabs or windows, and the command palette and its shortcut, where the HIG has no pattern.
8. **KDE:** whether the tab bar stays visible with one tab, as here, or hides as the KDE HIG says.
9. **macOS:** the HIG advises against "critical information or actions in a bottom bar", because a window can be moved so that it is hidden (*Windows*). The status strip is under the session, so a safety warning in it may also need to be shown elsewhere.
10. How a tab shows that Claude can see it ([ADR 0012](0012-shared-views.md#when-claude-looks)), now that tab titles are short and safety states must be text.
11. ~~The PL term for a [tab group](../glossary/main-window.md#tab-group).~~ Answered on 2026-12-02: *Grupa kart*, in the [glossary](../glossary/main-window.md#tab-group).

## Consequences

- The shells share one description of the main window, and each maps it to its platform. A difference is recorded here, not decided in one shell.
- Safety warnings stay visible as text even when most of the window is hidden.
- **macOS 26 is the minimum macOS version**, since this ADR was accepted on 2026-12-02. The roadmap no longer lists it as open.
- The mock-up can be deleted without losing a decision.

## What acceptance waits for

Accepted on 2026-12-02. This makes macOS 26 the minimum macOS version and
accepts the description of the main window that the shells share. What stays
open or off:

- **Prototypes that gate acceptance:** none. The macOS mock-up is a throwaway illustration, not a specification.
- **Parts that stay off until their own tests pass:** none. The checks that each shell must pass for opening a resource are made when the shells are built.
- **Still open:** the [open questions](#open-questions) 1 to 4 and 6 to 10, with the options named there. They are not decided here, and accepting the ADR does not answer them. Question 5 is for later, and question 11 is answered.
- **Other ADRs:** it describes behaviour that [ADR 0006](0006-gateway-and-plans.md) (Insert, **Ask Claude for help**) and [ADR 0012](0012-shared-views.md) (the mark for a tab that Claude can see) define, and the shells of [ADR 0010](0010-qt-shell-for-kde.md). All three are proposed.
