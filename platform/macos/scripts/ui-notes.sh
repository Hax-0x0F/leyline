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
#   6. closing the window with unsaved changes asks; Cancel keeps the app
#      running, and Don't Save quits.
#
# Needs a logged-in session (scripts/check-ui-env.sh) and the Debug app
# (run.sh --debug --build-only). It never opens a real workspace.
set -eu
here="$(cd "$(dirname "$0")/.." && pwd -P)"
ui="$here/scripts/ui.sh"
log="$here/.build/ui/bridge.log"
ws="$here/.build/ui/notes-test/workspace"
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

# A Debug app left from an earlier run may be waiting for an answer about
# unsaved changes, so Quit alone may not end it. Only this checkout's app is
# stopped: it is found by its exact bundle path.
"$ui" quit >/dev/null 2>&1 || true
sleep 1
tool="$here/.build/ui/uitool"
if [ -x "$tool" ] && pid="$("$tool" pid "$here/.build/Leyline Debug.app")"; then
  kill "$pid"
  sleep 1
fi
rm -rf "$here/.build/ui/notes-test"
mkdir -p "$ws"
cp -R "$here/fixtures/example-workspace/." "$ws/"
"$ui" launch -AppleLanguages "(en)" --open "$ws" --document "$note"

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

echo "== 6. closing the window with unsaved changes"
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

echo "PASS: editing notes"
