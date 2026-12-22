#!/bin/sh
# Drives the Debug app through editing notes, on a copy of the example
# workspace in .build/ui/notes-test, and checks the files on disk:
#
#   1. edit and save a note;
#   2. a change on disk while editing is a conflict, and the person's text
#      is saved as a copy, without overwriting the other change;
#   3. text that looks like a secret waits for a choice, and is not saved;
#   4. a new note is saved at once and opens for editing;
#   5. closing a tab with unsaved changes asks, and Don't Save drops them;
#   6. Move to Trash asks, then moves the note to the system Trash; Undo
#      after a note that was edited and saved goes to the Trash does not
#      crash, and has nothing to run (6b);
#   7. a note that changed on disk since it was read is not moved;
#   8. unsaved text is kept as a draft outside the workspace, survives the
#      app being killed, opens again in the editor, and is saved only by
#      Save, which removes the draft;
#   9. closing the window with unsaved changes asks; Cancel keeps the app
#      running, and Don't Save quits;
#  12. (run last) while changes wait to be combined, the note says so in
#      English and Polish with Combine…, which opens the merge sheet, and More
#      › Info has Sync Details, which shows the latest commit;
#  11. (run before 9) Markdown styled as it is typed: a note with headings, a
#      checklist and links opens unchanged (not dirty) in English and Polish,
#      in light and dark mode, snapshots are taken, and a save writes exactly
#      what was typed;
#  10. (run first, before 9) links in notes: a click on an object link opens
#      its tab; out-of-date and broken links are listed and fixed only after a
#      confirmation; renaming a note fixes the links to it; Insert Link writes
#      a standard Markdown link, with a space after a word.
#
# Needs a logged-in session (scripts/check-ui-env.sh) and the Debug app
# (run.sh --debug --build-only). It never opens a real workspace.
set -eu
here="$(cd "$(dirname "$0")/.." && pwd -P)"
ui="$here/scripts/ui.sh"
log="$here/.build/ui/bridge.log"
ws="$here/.build/ui/notes-test/workspace"
drafts="$here/.build/ui/notes-test/drafts"
# A path to no file: logins use an empty store in memory, never the
# person's keychain (DebugBridge, --logins-state).
no_logins="$here/.build/ui/notes-test/no-logins-state.json"
note="spaces/lab/notes/backups.md"

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

# Waits until the app's log has a line that matches, after the line count
# given, for up to 10 s.
wait_log() {
  from="$1"
  pattern="$2"
  i=0
  while [ $i -lt 100 ]; do
    if tail -n +"$((from + 1))" "$log" | grep -q -- "$pattern"; then return 0; fi
    sleep 0.1
    i=$((i + 1))
  done
  fail "no log line matching '$pattern'"
}

lines() { wc -l <"$log" | tr -d ' '; }

contains() { grep -qF -- "$2" "$ws/$1" || fail "$1 does not contain '$2'"; }
lacks() { if grep -qF -- "$2" "$ws/$1"; then fail "$1 contains '$2'"; fi; }

# Stops this checkout's Debug app, found by its exact bundle path, with the
# signal given (TERM by default, KILL to stand in for a crash).
stop_app() {
  tool="$here/.build/ui/uitool"
  if [ -x "$tool" ] && pid="$("$tool" pid "$here/.build/Leyline Debug.app")"; then
    kill "-${1:-TERM}" "$pid"
    sleep 1
  fi
}

# An interface string in the language of the run, by its English key
# (scripts/xc_text.py, from the string catalogs): T <en|pl> <key>.
T() { python3 -I "$here/scripts/xc_text.py" "$1" "$2" || exit 1; }

# A Debug app left from an earlier run may be waiting for an answer about
# unsaved changes, so Quit alone may not end it.
"$ui" quit >/dev/null 2>&1 || true
sleep 1
stop_app
rm -rf "$here/.build/ui/notes-test"
mkdir -p "$ws"
cp -R "$here/fixtures/example-workspace/." "$ws/"
# Drafts go to a folder of the test, next to the workspace, never into it.
"$ui" launch -AppleLanguages "(en)" --drafts "$drafts" --logins-state "$no_logins" --open "$ws" --document "$note"

echo "== 1. edit and save"
"$ui" edit
"$ui" editor-append "
Checked by the UI test.
"
n=$(lines)
"$ui" save
wait_log "$n" "note saved path=\"$note\""
contains "$note" "Checked by the UI test."
"$ui" snapshot notes-saved >/dev/null

echo "== 2. a change on disk is a conflict"
"$ui" edit
"$ui" editor-append "My line."
printf '\nTheir line.\n' >>"$ws/$note"
n=$(lines)
"$ui" save
wait_log "$n" "alert shown title=.*changed on disk"
"$ui" snapshot notes-conflict >/dev/null
"$ui" alert-press 0
wait_log "$n" "note copy saved"
contains "$note" "Their line."
lacks "$note" "My line."
copy="$(find "$ws/spaces/lab/notes" -name '*(my copy).md' | head -n 1)"
[ -n "$copy" ] || fail "no copy was saved"
grep -qF "My line." "$copy" || fail "the copy does not hold the person's text"

echo "== 3. a suspected secret waits for a choice"
"$ui" open document "$note"
"$ui" edit
"$ui" editor-append "admin password: Tr0ub4dor-3"
n=$(lines)
"$ui" save
wait_log "$n" "alert shown title=\"This note may contain a secret\""
"$ui" snapshot notes-secret >/dev/null
"$ui" alert-press 0
"$ui" editor | grep -q "editing=true dirty=true" || fail "the text is not kept in the editor"
lacks "$note" "Tr0ub4dor-3"
n=$(lines)
"$ui" cancel-edit
wait_log "$n" "alert shown title=.*Discard"
"$ui" alert-press 1
wait_log "$n" "note editing cancelled"
lacks "$note" "Tr0ub4dor-3"

echo "== 4. a new note"
n=$(lines)
"$ui" new-note
wait_log "$n" "alert shown title=\"New Note\""
"$ui" snapshot notes-new >/dev/null
"$ui" alert-field "UI test note"
"$ui" alert-press 0
wait_log "$n" "note created path=\"spaces/lab/notes/UI test note.md\""
contains "spaces/lab/notes/UI test note.md" "# UI test note"
"$ui" editor | grep -q "editing=true" || fail "the new note is not open for editing"

echo "== 5. closing a tab with unsaved changes"
"$ui" editor-append "Unsaved line."
n=$(lines)
"$ui" close-tab
wait_log "$n" "alert shown title=.*save the changes"
"$ui" alert-press 2
sleep 0.5
"$ui" state | grep -q "UI test note" && fail "the tab did not close"
lacks "spaces/lab/notes/UI test note.md" "Unsaved line."

echo "== 6. move a note to the Trash"
new="spaces/lab/notes/UI test note.md"
"$ui" open document "$new"
# What crashed the v0.5.0 walk: a note edited and saved in this session, then
# moved to the Trash, left its typing on the window's undo stack. Typing
# goes on the editor's own stack now, so Undo after the move has nothing to
# run (step 6b).
"$ui" edit
"$ui" editor-append "Typed before the trash."
n=$(lines)
"$ui" save
wait_log "$n" "note saved path=\"$new\""
contains "$new" "Typed before the trash."
n=$(lines)
"$ui" trash
wait_log "$n" "alert shown title=.Move .UI test note. to the Trash?"
"$ui" snapshot notes-trash >/dev/null
"$ui" alert-press 0
wait_log "$n" "note trashed path=\"$new\""
[ ! -e "$ws/$new" ] || fail "the note is still in the workspace"
trashed="$(tail -n +"$((n + 1))" "$log" | sed -n 's/.*note trashed .* to="\(.*\)"$/\1/p' | tail -n 1)"
case "$trashed" in
"$HOME/.Trash/UI test note"*.md) ;;
*) fail "the note went somewhere other than the Trash: $trashed" ;;
esac
# macOS protects the Trash, so its content may not be readable here; where
# it is, check the file and remove this test's own note.
if [ -r "$trashed" ]; then
  grep -qF "# UI test note" "$trashed" || fail "the Trash holds another file"
  rm -f "$trashed"
else
  echo "(the test's note stays in the Trash: $trashed)"
fi
sleep 0.5
"$ui" state | grep -q "UI test note" && fail "the tab of the trashed note is still open"

echo "== 6b. Undo after the note went to the Trash does not crash the app"
n=$(lines)
"$ui" undo
wait_log "$n" "undo ran="
tail -n +"$((n + 1))" "$log" | grep -q "undo ran=false" || fail "Undo ran something after a note was moved to the Trash"
"$ui" state >/dev/null || fail "the app is gone after Undo"

echo "== 7. a note changed on disk is not moved to the Trash"
"$ui" open document "$note"
printf '\nChanged before the move.\n' >>"$ws/$note"
n=$(lines)
"$ui" trash
wait_log "$n" "alert shown title=\"Move"
"$ui" alert-press 0
# The core refused before the move, so the alert says that nothing was
# moved, not that the note was put back.
wait_log "$n" "note not trashed path=\"$note\" moved=false"
wait_log "$n" "alert shown title=.*changed on disk"
"$ui" alert-press 0
contains "$note" "Changed before the move."

echo "== 8. a draft survives a crash, and only Save writes it"
"$ui" open document "$note"
"$ui" edit
"$ui" editor-append "Draft line."
n=$(lines)
wait_log "$n" "draft kept path=\"$note\""
lacks "$note" "Draft line."
grep -rqF "Draft line." "$ws" && fail "a draft is in the workspace"
grep -rqF "Draft line." "$drafts" || fail "no draft in the drafts folder"
stop_app KILL
"$ui" launch -AppleLanguages "(en)" --drafts "$drafts" --logins-state "$no_logins" --open "$ws"
wait_log 0 "draft recovered path=\"$note\""
"$ui" editor | grep -q "editing=true dirty=true recovered=true" || fail "the draft is not in the editor"
"$ui" snapshot notes-draft >/dev/null
lacks "$note" "Draft line."
n=$(lines)
"$ui" save
wait_log "$n" "note saved path=\"$note\""
wait_log "$n" "draft discarded path=\"$note\""
contains "$note" "Draft line."
if grep -rqF "Draft line." "$drafts"; then fail "the draft was not removed after Save"; fi

echo "== 10. links in notes"
front="spaces/lab/notes/README.md"
"$ui" open document "$front"
"$ui" links | grep -q "count=" || fail "the front page has no links"
"$ui" links | grep -q "mark=plain" || fail "the links are not resolved"
"$ui" links | grep -q "mark=outOfDate\|mark=broken" && fail "a link of the example needs a fix"
# A click opens the object's tab, and never connects.
"$ui" link-click 0 | grep -q "link followed 0" || fail "the click did nothing"
"$ui" state | grep -q "resource:nas01" || fail "the link did not open nas01"
"$ui" snapshot notes-link-opened >/dev/null

# Rename a resource's file and a note on disk, then read the workspace again:
# one path is out of date, one link is broken.
stop_app
mv "$ws/spaces/lab/resources/nas01.yml" "$ws/spaces/lab/resources/nas01-renamed.yml"
mv "$ws/spaces/lab/notes/wifi/guest-network.md" "$ws/spaces/lab/notes/wifi/guest.md"
"$ui" launch -AppleLanguages "(en)" --drafts "$drafts" --logins-state "$no_logins" --open "$ws" --document "$front"
"$ui" links | grep -q "mark=outOfDate" || fail "no out-of-date path is shown"
"$ui" links | grep -q "mark=broken" || fail "no broken link is shown"
"$ui" snapshot notes-links-marked >/dev/null
"$ui" links-window | grep -q "count=[2-9]" || fail "the list of links to fix is short"
"$ui" snapshot notes-links-list >/dev/null
n=$(lines)
"$ui" fix-paths
wait_log "$n" "alert shown title=\"Fix these links?\""
"$ui" snapshot notes-links-confirm >/dev/null
# Cancel: nothing is written.
"$ui" alert-press 1
sleep 0.5
lacks "$front" "nas01-renamed.yml"
n=$(lines)
"$ui" fix-paths
wait_log "$n" "alert shown title=\"Fix these links?\""
"$ui" alert-press 0
wait_log "$n" "links fixed notes="
contains "$front" "nas01-renamed.yml#id=eeeeeeee-0000-4000-8000-000000000024"

# Rename a note: the links to it are fixed in the same save.
"$ui" open document "$note"
n=$(lines)
"$ui" move-note
wait_log "$n" "alert shown title=.*Rename or move"
"$ui" alert-field "backups-old"
"$ui" alert-press 0
wait_log "$n" "alert shown title=.*Move .*Backups.* to .*backups-old"
"$ui" snapshot notes-move >/dev/null
"$ui" alert-press 0
wait_log "$n" "note moved from="
[ -e "$ws/spaces/lab/notes/backups-old.md" ] || fail "the note was not moved"
[ ! -e "$ws/$note" ] || fail "the note is still at its old path"
contains "$front" "(backups-old.md)"
lacks "$front" "(backups.md)"
"$ui" state | grep -q "document:Backups" || fail "the tab of the moved note closed"
note="spaces/lab/notes/backups-old.md"

# Insert Link writes a standard Markdown link, at the end of the text.
"$ui" edit
first_line=$(head -n 1 "$ws/$note")
# Text typed first, so the end is not the start: the link must land after it,
# not at offset 0 (F-LINK2). The text ends in "line.", so the link gets a
# space before it and does not run into the word (GUI round 5b).
"$ui" editor-append "
Tail line."
n=$(lines)
"$ui" insert-link resource spaces/lab/resources/switch01.yml
wait_log "$n" "link inserted"
n=$(lines)
"$ui" save
wait_log "$n" "note saved path=\"$note\""
contains "$note" "](../resources/switch01.yml#id=eeeeeeee-0000-4000-8000-000000000021)"
[ "$(head -n 1 "$ws/$note")" = "$first_line" ] || fail "the link broke the first line of $note"
case "$(tail -n 1 "$ws/$note")" in "Tail line. ["*"](../resources/switch01.yml#id=eeeeeeee-0000-4000-8000-000000000021)") ;; *) fail "the link is not at the end of $note, after the typed text and one space" ;; esac

echo "== 11. styled Markdown in the editor (issue #95)"
# A note with headings, a checklist, links, code and Obsidian's syntax,
# opened for editing in English and Polish, in light and dark mode. Styling
# only paints: the editor holds exactly the file's bytes, so it is not dirty,
# and what is typed is the only difference when the note is saved.
styled="spaces/lab/notes/styled.md"
stop_app
# shellcheck disable=SC2016 # the backticks are Markdown, not command substitution
printf '%s\n' \
  '# Styled note' '' \
  'Body text in the system font, with **bold**, *italic*, `code` and ~~gone~~.' '' \
  '## Checklist' '' \
  '- [ ] open item' '- [x] done item' '' \
  '## Links' '' \
  'The [NAS](../resources/nas01-renamed.yml#id=eeeeeeee-0000-4000-8000-000000000024), the [router note](router01.md) and <https://example.com>.' '' \
  '```' '# code, not a heading' '```' '' \
  'Obsidian syntax stays plain: ==mark== %% comment %% [[Wiki Link]] ^block-id' >"$ws/$styled"
expected="$here/.build/ui/notes-test/styled.expected"
cp "$ws/$styled" "$expected"
for lang in en pl; do
  stop_app
  "$ui" launch -AppleLanguages "($lang)" --drafts "$drafts" --logins-state "$no_logins" --open "$ws" --document "$styled"
  "$ui" edit
  "$ui" editor | grep -q "editing=true dirty=false" || fail "the styled note is not as the file is ($lang)"
  # Tall enough for the whole note in the snapshots (ssh-resize sets the
  # window's content size, whatever the tab).
  "$ui" ssh-resize 760 640 >/dev/null
  "$ui" appearance light
  "$ui" snapshot --window "notes-styled-$lang-light" >/dev/null
  "$ui" appearance dark
  "$ui" snapshot --window "notes-styled-$lang-dark" >/dev/null
  "$ui" appearance system
  "$ui" cancel-edit
  cmp -s "$ws/$styled" "$expected" || fail "looking at the styled note changed the file ($lang)"
done
# Clicks, then typing. The boxes are ticked by the bridge's tick (what a click
# calls), and by a mouse-down event through the editor's own hit test
# (the Debug app's windows sit under other apps, so a click at screen
# coordinates would reach whatever is on top: see debug-driving.md). The file
# is the old text, the two changed boxes and the typed line, byte for byte.
work="$here/.build/ui/notes-test"
"$ui" edit
"$ui" editor-tick 0 | grep -q "ticked=true box=\"\[x\]\"" || fail "the first box was not ticked"
"$ui" editor-click box 1 | grep -q "editor click box 1" || fail "the click on the second box did nothing"
"$ui" editor | grep -q "dirty=true" || fail "the ticks did not change the text"
# A plain click on a link only places the caret: no bytes, no tab.
"$ui" editor-click link 0 | grep -q "selected=\"Styled note\"" || fail "a plain click on a link opened something"
"$ui" editor-append "Typed **here**, with a [link](router01.md).
"
n=$(lines)
"$ui" save
wait_log "$n" "note saved path=\"$styled\""
sed -e 's/^- \[ \] open item$/- [x] open item/' -e 's/^- \[x\] done item$/- [ ] done item/' "$expected" >"$work/styled.want"
printf 'Typed **here**, with a [link](router01.md).\n' >>"$work/styled.want"
cmp -s "$ws/$styled" "$work/styled.want" || fail "the saved styled note differs from the ticks and the typed text"
# A click that misses every box changes nothing: the ticks above came from
# the hit test, not from any click being taken for a box.
"$ui" editor | grep -q "editing=true" || "$ui" edit
"$ui" editor-click link 1 | grep -q "editor click link 1" || fail "the click on a link failed"
"$ui" editor | grep -q "dirty=false" || fail "a click on a link changed the text"
"$ui" snapshot --window notes-styled-ticked >/dev/null
# Command-click follows a link: the bridge's call, then a mouse-down with
# Command held. The NAS link resolves, since the file was renamed in step 10.
"$ui" editor-command-click 0 | grep -q "followed=true" || fail "Command-click did not follow the link"
"$ui" state | grep -q "resource:nas01" || fail "Command-click did not open nas01"
"$ui" close-tab
"$ui" state | grep -q "resource:nas01" && fail "the resource tab did not close"
"$ui" editor-click link 0 command | grep -q "editor click link 0" || fail "the Command-click event failed"
"$ui" state | grep -q "resource:nas01" || fail "a Command-click through the hit test did not open nas01"
"$ui" cancel-edit >/dev/null 2>&1 || true
stop_app
"$ui" launch -AppleLanguages "(en)" --drafts "$drafts" --logins-state "$no_logins" --open "$ws" --document "$note"

echo "== 9. closing the window with unsaved changes"
"$ui" open document "$note"
"$ui" edit
"$ui" editor-append "Unsaved at quit."
n=$(lines)
"$ui" window-close
wait_log "$n" "alert shown title=.*save the changes"
"$ui" alert-press 1
sleep 0.5
"$ui" state >/dev/null || fail "the app quit after Cancel"
n=$(lines)
"$ui" window-close
wait_log "$n" "alert shown title=.*save the changes"
"$ui" alert-press 2 || true
sleep 2
if "$ui" state >/dev/null 2>&1; then fail "the app did not quit after Don't Save"; fi
lacks "$note" "Unsaved at quit."
if grep -rqF "Unsaved at quit." "$drafts"; then fail "Don't Save left a draft"; fi

echo "== 12. changes waiting to be combined"
conflict="$here/.build/ui/notes-test/conflict"
mkdir -p "$conflict"
cp -R "$here/fixtures/example-workspace/." "$conflict/"
"$here/scripts/merge-repo.sh" "$conflict"
# The chosen git says 2.54.0, which lacks the fix, and runs the real one; the
# ssh reaches nothing.
# shellcheck disable=SC2016 # the wrapper's own variables, not this script's
printf '#!/bin/sh\nif [ "$1" = --version ]; then echo "git version 2.54.0"; exit 0; fi\nexec /usr/bin/git "$@"\n' >"$here/.build/ui/notes-test/git"
printf '#!/bin/sh\nexit 255\n' >"$here/.build/ui/notes-test/no-ssh"
chmod +x "$here/.build/ui/notes-test/git" "$here/.build/ui/notes-test/no-ssh"
for lang in en pl; do
  "$ui" quit >/dev/null 2>&1 || true
  sleep 1
  stop_app
  "$ui" launch -AppleLanguages "($lang)" --drafts "$drafts" --logins-state "$no_logins" --git-program "$here/.build/ui/notes-test/git" --git-ssh-program "$here/.build/ui/notes-test/no-ssh" \
    --git-state-dir "$here/.build/ui/notes-test/git-state" --open "$conflict" --document spaces/lab/notes/backups.md
  "$ui" ax tree 60 >"$here/.build/ui/notes-test/banner.txt"
  grep -qF "$(T "$lang" 'Changes are waiting to be combined. Notes are not saved until then.')" \
    "$here/.build/ui/notes-test/banner.txt" || fail "the note has no banner ($lang)"
  "$ui" ssh-resize 900 640 >/dev/null
  "$ui" snapshot --window "notes-banner-$lang" | tail -n 1
  "$ui" note-info >/dev/null
  "$ui" snapshot "notes-info-$lang" | tail -n 3
  n=$(lines)
  "$ui" ax press note.info.sync >/dev/null
  wait_log "$n" "git window shown"
  wait_log "$n" "git status "
  "$ui" snapshot "notes-sync-details-$lang" | tail -n 3
  n=$(lines)
  "$ui" ax press note.warning.combine >/dev/null
  wait_log "$n" "git merge preview"
  "$ui" ax press git.merge.later >/dev/null
done
"$ui" quit >/dev/null 2>&1 || true

echo "PASS: editing notes"
