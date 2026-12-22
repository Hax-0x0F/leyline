---
name: apple-ui-check
description: Use at the end of an interface milestone on an Apple platform, or when a screen jumps, flickers or misbehaves while typing or scrolling. Covers the layout stability test, motion strips from a recording, user journeys from zero, the screenshot matrix and design review, finding the cause in SwiftUI code, and a regression test. Cheapest checks first.
---

# Checking an Apple interface

Run the checks in this order. For a reported problem, stop at the first that explains it. At the end of a
milestone, run 4 and 5 as well. The loops run in test code,
not in the model: the model reads only the short reports.

| Check | Finds | Cost to the model |
|---|---|---|
| 1. Layout stability test | jumps that stay: a menu that moves after typing, a cell that leaves its place | a few hundred tokens |
| 2. Motion strip | jumps during an animation, flicker, keyboard glitches | one image, about 2,000 to 3,000 tokens |
| 3. Hitch count | stutter while scrolling | one line, if summarized by a script |
| 4. User journey from zero | dead ends and confusion a new user meets between screens | one shot per step, once per milestone |
| 5. Design review | how the screens and journeys look | 15,000 to 25,000 tokens, once per milestone |

For a Mac app, run `python3 -I .baseline/mac.py ready` first. If it fails, tell the user the reason and report the
checks as skipped. Start each scripted run with `mac.py lock <command>`, because all agents share one screen.

## 1. Layout stability test

1. Copy [LayoutRecorder.swift](LayoutRecorder.swift) into the UI test target once.
2. For each screen with a text field or a long list, a UI test opens the screen directly (a debug launch
   argument), then calls `typeSlowly` on each field with a realistic value (the longest translation, a
   number with decimals) and `scrollInSteps` on each list.
3. Run only those tests, with output to a file, then:
   `python3 -I .baseline/layout_diff.py <test log>`
4. Each line names the screen, the step and what moved, appeared, vanished or lost the typed text. The
   tolerance is 2 pt. Pass `--tolerance` for screens that animate on purpose.

Keep the tests: they are the regression check for the fixes.

On macOS, XCUITest brings the app to the front and types with the real keyboard, so whatever the user is
typing into gets it. Run those tests only when the user says the Mac is free. Until then, check typing
through `mac.py set` with growing prefixes of the value, and a `mac.py shot` after each.

## 2. Motion strip

When the test passes but the user still sees something, or the problem is in the motion itself:

```sh
python3 -I .baseline/sim.py record start <task>-<step>
# drive the interaction: the UI test, or the device tools of the xcode plugin
python3 -I .baseline/sim.py record stop <task>-<step>
python3 -I .baseline/sim.py strip work/screens/<task>-<step>.mp4 --frames 9
```

For a Mac app, record its window, even behind other windows (not minimized), and drive it with `mac.py`:

```sh
python3 -I .baseline/mac.py record start <pid> <task>-<step>
python3 -I .baseline/mac.py press <pid> <button>      # or set, for a text field
python3 -I .baseline/mac.py record stop <pid> <task>-<step>
python3 -I .baseline/sim.py strip work/screens/<task>-<step>.mov --frames 9
```

Read the strip once. A short interaction (one keystroke, one swipe) needs 9 frames, a longer one 12.

## 3. Hitch count

For stutter while scrolling, record the Animation Hitches template with `xctrace` (the `xctrace` skill of
the `xcode` plugin) on a real device. For a Mac app, attach to the process `mac.py launch` started
(`--attach <pid>`) so the app stays in the background. Export only the hitches table and let a script print
the count and the longest hitch. Never read the raw export: it is large. Not yet verified in this baseline.

## 4. User journey from zero

Screens that pass on their own can still fail a new user on the way between them. The project keeps its
journeys in `docs/journeys.md`: numbered steps from a fresh install with no saved state to the first useful
result, then the main error paths (wrong input, a missing file, no network). Write it at the first interface
milestone if it is missing.

1. Start from zero with synthetic data. Simulator: `sim.py install` removes the app and its data first. Mac:
   a debug launch argument points the app at an empty defaults suite and data folder
   (`mac.py launch <app> -defaultsSuite journey-<n>`). Never delete the user's own defaults.
2. Walk each journey only through what is on screen, as a person who has never seen the app. Take a shot
   at every step (`sim.py shot` or `mac.py shot`), named `<journey>-<step>`.
3. At each step answer three questions: does a new person know what they see, what to do next, and why
   each control or field is there?
4. Grade each finding: **blocks** (the journey cannot go on, or ends in a wrong state), **confuses** (it
   goes on only by guessing), **polish**. A milestone with an open blocks finding is not done.

Pass the shots in order, with the goal of each step, to the `design-review` agent with the matrix below.

## 5. Design review

Shots of every screen in light and dark appearance, with the longest strings and the largest text size
(`sim.py shot <name> --px 1600`, or `mac.py shot <pid> <name> --px 1600` for a Mac app, and on tvOS each focus
state). A single view can be shot without running the app: `RenderPreview` of the `xcode` plugin renders a
`#Preview`, also on "My Mac", in any locale the project has. Then the `design-review` agent.

## Finding the cause

Read the matching reference of the `swiftui-specialist` skill (`xcode` plugin) before changing code:

| Symptom | Usual cause | Reference |
|---|---|---|
| Rows jump, swap or flicker while scrolling or typing | unstable row identity: `id: \.self`, indices, filtering or sorting inside `ForEach` | `foreach.md` |
| The screen jumps or the field loses text while typing | the whole view rebuilds on each keystroke; side effects in `.onChange` | `dataflow.md` |
| A section moves when unrelated data changes | a view reads more of the model than it shows | `dataflow.md` |

The device tools of the `xcode` plugin report only settled states and treat keyboard and animation changes
as transient, so they do not find these bugs on their own.
