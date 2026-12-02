# Prototype 16: tests that need a person

These tests were **not done** by the task agent. Run them in the test app
(`./run.sh app`): libghostty-vt is on the left, SwiftTerm on the right. Each
pane runs [server/echo-keys.sh](server/echo-keys.sh), which echoes what it
gets. After each Return, it appends the bytes as hex to a key log in
`$TMPDIR/p16-app-<pid>/`. Use only synthetic text. Record the result for each
candidate with the date and the macOS version.

## Input methods

Type a test line in each pane, press Return, and compare the key log with the
expected UTF-8 bytes. No key may be lost or sent twice. Escape (`1b`) must
not appear before a letter.

1. **Polish Pro:** `zażółć gęślą jaźń` and `ZAŻÓŁĆ`. In SwiftTerm, try both values of `optionAsMetaKey`.
2. **US International or ABC Extended, dead keys:** `é`, `ñ`, `ü`, a dead key followed by a space, and a dead key followed by a letter that does not combine.
3. **Compose sequences,** if a layout or tool provides them.
4. **Japanese (Kana or Romaji):** type `nihongo`, open the candidate window, pick a candidate, and commit with Return. The candidate window must be at the cursor. Return must commit the text without sending `0d` too.
5. **Chinese (Pinyin – Simplified):** type `zhongwen`, pick a candidate with a number key, and check that the number does not reach the server.
6. **Shortcuts:** Control-C, Control-D, the arrows, and Option-arrow while text is being composed and after it.

## VoiceOver

Turn VoiceOver on with Command-F5, then in each pane:

1. Read the screen with VO-A. Each row must be read as text.
2. Run `printf 'line %s\n' 1 2 3` in a pane. Check whether the new output is announced.
3. Move by line and by character with VO and the arrows. Note the cursor position.
4. Select text with the mouse. Check that VoiceOver reads the selection.
5. Copy and paste using only the keyboard.

SwiftTerm is expected to fail: its view is not an accessibility element.

## Displays and appearance

1. Move the window between two displays with different scaling. Text must stay sharp and aligned.
2. Switch light and dark, and Increase Contrast, in System Settings. Note each pane's colours.
3. Resize the window quickly while `./run.sh app` shows output.

## File and network access with fs_usage

This needs an administrator. In one terminal:

```sh
sudo fs_usage -w -f filesys,network p16
```

In another, run the hooks: `./run.sh hooks`. Every file access by `p16`
should come from the test's own temporary files, the server scripts it starts,
and system libraries. There should be no network access. Note any access to a
`p16-kitty-*` file or a `/p16-*` shared memory object: such an access would
mean that a library read a Kitty image medium that it should have refused.
