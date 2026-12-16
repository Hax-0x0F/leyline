# Glossary: main window

Part of [Glossary](../glossary.md).

## Main window

### Sidebar

- **PL:** Pasek boczny (in use)
- **Is:** the tree at the window's leading edge: favourites, then each workspace as a section header with its spaces, locations and resources, and a filter.
- **Is not:** the right panel, and not a place for details of the selection.
- **ADR:** [0020](../adr/0020-main-window.md#layout)

### Tab group

- **PL:** Grupa kart (decided). It matches the EN term. *Panel* was not chosen, because it is also the word for the right panel and a web panel.
- **Is:** one part of the session area, with its own tab bar. Dragging a tab to the edge of a group splits the area into another group. The mock-up's EN label is "pane".
- **Is not:** a window or the right panel.
- **ADR:** [0020](../adr/0020-main-window.md#layout)

### Right panel

- **PL:** Prawy panel (in use). Its two views are *Informacje* (Info) and *Claude*.
- **Is:** the narrow panel at the window's trailing edge, hidden by default, which switches between Info, about the selected resource, and Claude, with its threads.
- **Is not:** the sidebar, a tab group or a session.
- **ADR:** [0020](../adr/0020-main-window.md#layout)

### Preview tab

- **PL:** undecided. Candidates: *Karta podglądu*, *Karta tymczasowa*. Until it is decided, the PL interface uses the EN term.
- **Is:** the one tab that moving through the sidebar reuses. It shows a resource's details, an overview or a document, and is replaced by the next selection. A double click on it, or typing in its document, keeps it as an ordinary tab.
- **Is not:** a session's tab, or a tab that stays. A session never opens in it.
- **ADR:** [0033](../adr/0033-main-window-layout-and-look.md#2-tabs-one-preview-tab-and-tabs-that-stay-for-sessions-and-documents) (proposed)

### Command palette

- **PL:** Szybkie otwieranie (in use). The macOS shell's EN label is "Open Quickly". Each shell may use its platform's name.
- **Is:** the field that finds resources, procedures, notes and overviews by name and opens them.
- **Is not:** a command line. It never runs a command or inserts text into a session.
- **ADR:** [0020](../adr/0020-main-window.md#layout)

### Reading layout

- **PL:** Układ do czytania (in use)
- **Is:** the layout, turned on and off by one command, that hides the sidebar and the right panel, so that a procedure, note or documentation tab fills the window.
- **Is not:** a separate window or mode with its own data.
- **ADR:** [0020](../adr/0020-main-window.md#reading)

### Leyline help

- **PL:** Pomoc Leyline (decided)
- **Is:** the app's own documentation for the installed version, opened from the Help menu without Claude or a network. Claude answers questions about Leyline from it.
- **Is not:** a note, a procedure or a wiki. It holds no workspace data.
- **ADR:** [0006](../adr/0006-gateway-and-plans.md#help-with-leyline-itself)
