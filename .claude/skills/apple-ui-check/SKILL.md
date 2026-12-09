---
name: apple-ui-check
description: Use at the end of an interface milestone on an Apple platform, or when a screen jumps, flickers or misbehaves while typing or scrolling. Covers the layout stability test, motion strips from a recording, the screenshot matrix and design review, finding the cause in SwiftUI code, and a regression test. Cheapest checks first.
---

# Checking an Apple interface

Run the checks in this order and stop at the first that explains the problem. The loops run in test code,
not in the model: the model reads only the short reports.

| Check | Finds | Cost to the model |
|---|---|---|
| 1. Layout stability test | jumps that stay: a menu that moves after typing, a cell that leaves its place | a few hundred tokens |
| 2. Motion strip | jumps during an animation, flicker, keyboard glitches | one image, about 2,000 to 3,000 tokens |
| 3. Hitch count | stutter while scrolling | one line, if summarized by a script |
| 4. Design review | how the screens look | 15,000 to 25,000 tokens, once per milestone |

## 1. Layout stability test

1. Copy [LayoutRecorder.swift](LayoutRecorder.swift) into the UI test target once.
2. For each screen with a text field or a long list, a UI test opens the screen directly (a debug launch
   argument), then calls `typeSlowly` on each field with a realistic value (the longest translation, a
   number with decimals) and `scrollInSteps` on each list.
3. Run only those tests, with output to a file, then:
   `python3 -I .baseline/layout_diff.py <test log>`
4. Each line names the screen, the step and what moved, appeared, vanished or lost the typed text. The
   tolerance is 2 pt; pass `--tolerance` for screens that animate on purpose.

Keep the tests: they are the regression check for the fixes.

## 2. Motion strip

When the test passes but the user still sees something, or the problem is in the motion itself:

```sh
python3 -I .baseline/sim.py record start <task>-<step>
# drive the interaction: the UI test, or the device tools of the xcode plugin
python3 -I .baseline/sim.py record stop <task>-<step>
python3 -I .baseline/sim.py strip work/screens/<task>-<step>.mp4 --frames 9
```

Read the strip once. A short interaction (one keystroke, one swipe) needs 9 frames; a longer one 12.

## 3. Hitch count

For stutter while scrolling, record the Animation Hitches template with `xctrace` (the `xctrace` skill of
the `xcode` plugin) on a real device. Export only the hitches table and let a script print the count and the
longest hitch. Never read the raw export: it is large. Not yet verified in this baseline.

## 4. Design review

Shots of every screen in light and dark appearance, with the longest strings and the largest text size
(`sim.py shot <name> --px 1600`; on tvOS each focus state). Then the `design-review` agent.

## Finding the cause

Read the matching reference of the `swiftui-specialist` skill (`xcode` plugin) before changing code:

| Symptom | Usual cause | Reference |
|---|---|---|
| Rows jump, swap or flicker while scrolling or typing | unstable row identity: `id: \.self`, indices, filtering or sorting inside `ForEach` | `foreach.md` |
| The screen jumps or the field loses text while typing | the whole view rebuilds on each keystroke; side effects in `.onChange` | `dataflow.md` |
| A section moves when unrelated data changes | a view reads more of the model than it shows | `dataflow.md` |

The device tools of the `xcode` plugin report only settled states and treat keyboard and animation changes
as transient, so they do not find these bugs on their own.
