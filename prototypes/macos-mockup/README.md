# macOS mock-up of the main window

A clickable, native mock-up of Leyline's main window, so that the design can be
checked in a real Mac app. It is a **throwaway prototype**: not the macOS shell,
not core code, and nothing here is meant to be reused as it is.

Everything in it is fake. There is no network, SSH, web engine, remote desktop
or Claude Code session. Terminals show fixed text, web and remote desktop
panels are placeholders, and the sheets have no logic behind them. All names,
addresses and ids are synthetic: they use `example.com`, the documentation
address ranges and ids from `schema/v0/examples/valid/`.

## Build and run

```sh
prototypes/macos-mockup/run.sh        # system language
prototypes/macos-mockup/run.sh pl     # Polish
prototypes/macos-mockup/run.sh en     # English
```

`run.sh` builds a release with Swift Package Manager, wraps it in
`.build/Leyline Mock-up.app` with an ad hoc signature, and opens it. `swift run`
in this folder also works, without a proper app bundle. The language follows the
system; `-AppleLanguages '(pl)'` or `'(en)'` chooses one.

Checked with Xcode 27.2 (27B52), Swift 6.4.2 and macOS 27.2.1, on
2026-12-02. The package needs macOS 14 or later.

### Checks for development

Both modes start the app, act inside it and quit. Neither captures the screen.

- `--selftest` runs menu commands and checks the result: tab selection, split,
  moving tabs and panels between the edge, a tab and a window, the reading
  layout, the plan sheet and Open Quickly. It also checks that every menu
  command has a target, and prints the focus order.
- `--snapshot <folder>` draws the app's own windows into PNG files in light,
  dark and both Increase Contrast appearances, with both panels, both sheets, a
  reading tab, the reading layout, a narrow window and Open Quickly. It also
  lists AppKit text that is cut off. The files show no Liquid Glass, because
  that effect is drawn by the window server, not by the views.

```sh
swift build && .build/debug/LeylineMockup -AppleLanguages '(pl)' --selftest
```

## What it shows

| Part | What to try |
|---|---|
| Sidebar | One outline: favourites, then workspace, space, location and resource. Filter field (⌥⌘F), status symbols with labels and tooltips, remembered expansion, a context menu with connect actions, Return or a double click to open |
| Session area | Tabs in panes, with no limit. Drag a tab to a pane's edge to split it, between panes, or out of the window. ⇧⌘] and ⇧⌘[ switch tabs, ⌘1 to ⌘9 select one, ⌃⌘T splits right, ⌃⌘→ moves focus to the other side |
| Right panel | Hidden at start. ⌥⌘I shows it, ⌥⌘1 Info, ⌥⌘2 Claude. Claude has a work picker, a state, Stop, a suggested command with Insert, and a plan to review |
| Panel placement | Each panel can be at the edge, a tab (Open as Tab) or a window (Open in New Window, or drag its handle out), and back (Move Back Here, Move to Right Panel) |
| Reading | Procedures, notes and this mock-up's help open as tabs, with a line length limit, an outline of sections, related resources that open beside it, and Insert next to commands. ⌃⌘R hides the sidebar and right panel |
| Status strip | Under SSH and RouterOS sessions: CPU or load, memory, disk, uptime and the reading time. A warning has a symbol and text; an old value is grey, with its time |
| Open Quickly | ⌘K finds resources, procedures and notes. ⌥↩ opens beside, ⌘↩ in a new window |
| Sheets | Session › Ask Claude for Help (⇧⌘H) and Session › Review Plan |

Every command is in the menu bar. Tooltips carry details that the window does
not repeat, such as the route and identity of a session.

## How it is built

Swift 6 with AppKit for windows, the split layout, detaching panels into
windows, the sidebar outline, session tabs and splits, the views inside
sessions, the reading tabs, Open Quickly, menus, focus and keyboard handling.

SwiftUI, hosted with `NSHostingView` or `NSHostingController`, draws the
content of forms and panels: the Info and Claude panels, the status strip, the
Insert confirmation, both sheets and Settings.

All text comes from `Sources/LeylineMockup/Resources/Localizable.xcstrings`,
in English and Polish, with plural forms where Polish needs them. Workspace
data, device output and commands are data, so they are not translated.

## What it does not do

- Connect to anything, read any file outside the app, or start any program.
- Decide anything: approvals, grants, routes, plans and secrets have no logic.
- Remember tabs between launches. It remembers the window frame, the split
  widths, the sidebar's expanded items and favourites.
- Edit notes, rename or add resources, or change settings that do anything.
