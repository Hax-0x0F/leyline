---
name: app-feedback
description: Use when adding in-app problem reporting to an Apple app, or when the user reports a bug they hit while testing ("I reported it", "check the feedback", "something jumped on the screen"). Covers the FeedbackReporter template, how reports reach the repo, and how to work a report from reproduction to a fixed commit.
---

# Problem reports from the app

The tester shakes the device (iOS), picks Report a Problem (macOS) or uses the trigger the app gives
(tvOS), and writes one sentence. The app adds what reproducing the problem needs, so the user never has to
describe a bug twice.

| In a report | Why |
|---|---|
| note, screen, the last 30 steps | what happened and how to get there |
| short app state chosen by the app | the data shape, never personal values |
| language, text size, appearance, orientation | most layout bugs depend on them |
| screenshot of the app's window | what the tester saw |
| the last 15 seconds of video (iOS) | jumps and flicker that a screenshot misses |
| app log of the last 5 minutes | errors around the moment; private values stay redacted outside Debug |
| crashes and hangs since the last report (MetricKit) | failures the tester did not see |
| version, build, commit, device, system, thermal state | which code and which hardware |

## Adding it to an app

1. Copy [FeedbackReporter.swift](FeedbackReporter.swift) into the app target. It compiles only in Debug and
   in configurations that set the `FEEDBACK` compilation condition (builds for testers).
2. At launch call `Feedback.shared.start()`. Set `Feedback.shared.screen` in each screen's `onAppear`, call
   `Feedback.shared.step("tap Add")` at user actions (no typed values), and set `state` to a closure that
   returns counts and flags.
3. Trigger:
   - iOS: `.feedbackOnShake()` on the root view.
     In a simulator, shake with `python3 -I .baseline/sim.py shake`: the signal Device Hub's Shake sends.
   - macOS: a menu command that awaits `Feedback.shared.capture()` and shows `FeedbackView` in a window.
     For builds that others run, set `issueURL` to the tracker's new-issue page: the app reveals the zip
     and opens the page with the note filled in. No token is ever built into the app.
   - tvOS: a debug-only button or long press that does the same.
4. Write the commit into Info.plist as `GitCommit`, from a build setting the build script fills with
   `git rev-parse --short HEAD`.
5. In the repo: set `"bundle_id"` in the config section of `.baseline.json`, and make sure `/work/` is in
   `.gitignore`. Reports hold screenshots and app data and never enter Git or the tracker.

## Working a report

```sh
python3 -I .baseline/feedback.py pull       # simulators, connected devices, this Mac, work/feedback/inbox/*.zip
python3 -I .baseline/feedback.py show <id>
```

1. Read `show` first. Open the screenshot only if the note is about how something looks. For a clip, look
   at `sim.py strip` of it, not the video.
2. Reproduce from the steps and settings: same language, text size and appearance. A jump while typing or
   scrolling goes to the `apple-ui-check` skill, whose layout test then guards the fix.
3. Fix it with a test that fails before and passes after.
4. `feedback.py done <id> <commit>`. In the tracker, describe the problem in your own words; never attach the
   report, its screenshot or its log.

Reports from testers arrive as zips (mail, AirDrop, an issue attachment): the user puts them in
`work/feedback/inbox/`, and `pull` imports them.
