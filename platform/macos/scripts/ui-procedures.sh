#!/bin/sh
# Drives the Debug app through procedures (issue #98), on a copy of the
# example workspace in .build/ui/procedures-test, and checks the files on
# disk. Run once in English and once in Polish (the first argument, en or
# pl):
#
#   1. New Procedure for “router01”… on the resource's page: the sheet
#      opens with the resource chosen; the file is saved at once with the
#      five sections and no problem, and its text opens in the editor;
#   2. its text is edited and saved; the front matter stays;
#   3. Edit Details… changes the effect by a minimal edit;
#   4. the space's context menu has New Procedure…, whose sheet cancels
#      without a file;
#   5. Rename or Move… renames the file, and the tab follows;
#   6. Delete moves it to the Trash after one confirmation, and Undo puts it
#      back.
#
# Snapshots of the sheet, the editor and the confirmation go to
# .build/ui/snapshots, named procedures-<step>-<language>.
#
# Needs a logged-in session (scripts/check-ui-env.sh) and the Debug app
# (run.sh --debug --build-only). It never opens a real workspace. Step 6
# moves a file of the test's own copy to the system Trash, as ui-notes.sh
# does, and removes it from there where macOS lets it.
set -eu
lang="${1:-en}"
case "$lang" in en | pl) ;; *) echo "usage: ui-procedures.sh [en|pl]" >&2; exit 2 ;; esac
here="$(cd "$(dirname "$0")/.." && pwd -P)"
ui="$here/scripts/ui.sh"
text="$here/scripts/xc_text.py"
log="$here/.build/ui/bridge.log"
ws="$here/.build/ui/procedures-test/workspace"
drafts="$here/.build/ui/procedures-test/drafts"
# A path to no file: logins use an empty store in memory, never the
# person's keychain (DebugBridge, --logins-state).
no_logins="$here/.build/ui/procedures-test/no-logins-state.json"
router="spaces/lab/resources/router01.yml"
router_id="eeeeeeee-0000-4000-8000-000000000020"
lab_id="eeeeeeee-0000-4000-8000-000000000010"
title="Reboot router01"
new="spaces/lab/procedures/$title.md"
renamed="spaces/lab/procedures/Reboot the router.md"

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
t() { python3 -I "$text" "$lang" "$@"; }

"$ui" quit >/dev/null 2>&1 || true
sleep 1
rm -rf "$here/.build/ui/procedures-test"
mkdir -p "$ws"
cp -R "$here/fixtures/example-workspace/." "$ws/"
"$ui" launch -AppleLanguages "($lang)" --drafts "$drafts" --logins-state "$no_logins" --open "$ws" --select "$router_id"

echo "== 1. a new procedure from a resource's page"
"$ui" open resource "$router"
"$ui" ax tree 12 | grep -q "resource.add" || fail "the resource's page has no menu to add a procedure"
n=$(lines)
"$ui" procedure-new-for "$router"
wait_log "$n" "procedure sheet shown path=nil"
"$ui" procedure-form | grep -q "resources=\[\"$router_id\"\]" || fail "the sheet does not apply to the resource"
"$ui" procedure-form | grep -q "can-save=false" || fail "the sheet can be saved without a title and owner"
"$ui" procedure-set title "$title"
"$ui" procedure-set owner "Lab"
# A new procedure has no effect until one is chosen, and the sheet says why.
"$ui" procedure-form | grep -q "effect=none .*can-save=false" || fail "the sheet can be saved without an effect"
"$ui" snapshot --window "procedures-1-no-effect-$lang" >/dev/null
"$ui" procedure-set effect change
"$ui" snapshot --window "procedures-1-sheet-$lang" >/dev/null
n=$(lines)
"$ui" procedure-save
wait_log "$n" "procedure created path=\"$new\""
contains "$new" "title: $title"
contains "$new" "  resources:"
contains "$new" "    - $router_id"
for section in "## When to use" "## Steps" "## Expected result" "## Verification" "## Rollback"; do
  contains "$new" "$section"
done
"$ui" editor | grep -q "editing=true" || fail "the new procedure is not open for editing"
"$ui" snapshot --window "procedures-1-editor-$lang" >/dev/null

echo "== 2. edit and save its text"
"$ui" editor-append "Reboot it from the console.
"
n=$(lines)
"$ui" save
wait_log "$n" "note saved path=\"$new\""
contains "$new" "Reboot it from the console."
contains "$new" "effect: change"

echo "== 3. Edit Details… changes the effect"
n=$(lines)
"$ui" procedure-details
wait_log "$n" "procedure sheet shown path=Optional(\"$new\")"
"$ui" procedure-set effect destructive
"$ui" snapshot --window "procedures-3-details-$lang" >/dev/null
n=$(lines)
"$ui" procedure-save
wait_log "$n" "procedure saved path=\"$new\""
contains "$new" "effect: destructive"
lacks "$new" "effect: change"
contains "$new" "Reboot it from the console."

echo "== 4. New Procedure… in the space's context menu"
"$ui" object-menu "$lab_id" | grep -qF "$(t "New Procedure…")" || fail "the space's context menu has no New Procedure…"
n=$(lines)
"$ui" object-menu-run "$lab_id" "$(t "New Procedure…")"
wait_log "$n" "procedure sheet shown path=nil"
"$ui" procedure-form | grep -q "space=Optional(\"lab\")" || fail "the sheet is not for the space"
"$ui" procedure-cancel
[ "$(find "$ws/spaces/lab/procedures" -name '*.md' | wc -l | tr -d ' ')" = 2 ] || fail "Cancel left a file"

echo "== 5. rename"
"$ui" open document "$new"
n=$(lines)
"$ui" procedure-move
wait_log "$n" "alert shown title="
"$ui" alert-field "Reboot the router"
"$ui" alert-press 0
wait_log "$n" "procedure moved from=\"$new\" to=\"$renamed\""
[ ! -e "$ws/$new" ] || fail "the old file is still there"
contains "$renamed" "title: $title"
"$ui" procedure-state | grep -qF "path=\"$renamed\"" || fail "the tab did not follow the file"

echo "== 6. delete, then Undo"
n=$(lines)
"$ui" procedure-delete
wait_log "$n" "alert shown title="
"$ui" snapshot --window "procedures-6-delete-$lang" >/dev/null
# The key holds typographic quotes, as the catalogue does.
"$ui" alert | grep -qF "$(t 'Delete the procedure “%@”?' "$title")" || fail "the confirmation does not name the procedure"
"$ui" alert-press 1
wait_log "$n" "object deleted name=\"$title\" kind=procedure"
[ ! -e "$ws/$renamed" ] || fail "the procedure is still in the workspace"
n=$(lines)
"$ui" undo
wait_log "$n" "object deletion undone"
contains "$renamed" "effect: destructive"

"$ui" quit >/dev/null 2>&1 || true
echo "PASS: procedures ($lang)"
