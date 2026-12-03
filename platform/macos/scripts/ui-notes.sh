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
#   6. Move to Trash asks, then moves the note to the system Trash;
#   7. a note that changed on disk since it was read is not moved;
#   8. unsaved text is kept as a draft outside the workspace, survives the
#      app being killed, opens again in the editor, and is saved only by
#      Save, which removes the draft;
#   9. closing the window with unsaved changes asks; Cancel keeps the app
#      running, and Don't Save quits.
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

echo "PASS: editing notes"
