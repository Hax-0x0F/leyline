#!/bin/sh
# Drives the Debug app through the next step after creating or closing a
# workspace (issue #86), in .build/ui/next-step-test:
#
#   1. a workspace made while the example has tabs open (a .leyline file,
#      chosen on the kind sheet of ADR 0030; a repository would ask for an
#      author and a remote first) is shown with New
#      Space… and selected, and the example's tab stays open;
#   2. File › New Space… asks with that workspace's name in the sheet;
#   3. a tab shows the example again, and the new workspace's row leads back;
#   4. closing the example from the sidebar's menu leaves the empty
#      workspace with New Space…;
#   5. so does File › Close Workspace;
#   6. discarding the first space's form brings New Space… back.
#
#   ui-next-step.sh [en|pl]   the interface language, en by default
#
# Needs a logged-in session and the Debug app (run.sh --debug --build-only).
# It never opens a real workspace and never writes in the person's Documents.
# It prints the paths of its screenshots.
set -eu
here="$(cd "$(dirname "$0")/.." && pwd -P)"
ui="$here/scripts/ui.sh"
log="$here/.build/ui/bridge.log"
test_dir="$here/.build/ui/next-step-test"
docs="$test_dir/documents"
example="$docs/Leyline Example"
no_logins="$test_dir/no-logins-state.json"
lang="${1:-en}"

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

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

# The id of a folder workspace or of a .leyline file.
object_id() {
  if [ -f "$1" ]; then unzip -p "$1" leyline.yml | sed -n 's/^id: //p'; else sed -n 's/^id: //p' "$1/leyline.yml"; fi
}

T() { python3 -I "$here/scripts/xc_text.py" "$lang" "$@" || exit 1; }

# The empty state of the new workspace, with its button, and no tab selected.
expect_next_step() {
  sleep 0.5
  tree="$("$ui" ax tree 30)"
  echo "$tree" | grep -q "workspace.newSpace" || fail "$1: no New Space… button"
  echo "$tree" | grep -q "Home network" || fail "$1: the view does not name the workspace"
  "$ui" state | grep -q "selected=- " || fail "$1: a tab is selected under the empty state"
}

shot() { "$ui" snapshot "next-step-$lang-$1" --window | tail -n 2; }

# File › New Space…: the sheet names the workspace; Cancel.
expect_sheet_names_workspace() {
  n=$(lines)
  "$ui" object-new-space >/dev/null
  wait_log "$n" 'object editing path=".*" new=true'
  sleep 0.5
  "$ui" ax tree 40 | grep -q "Home network" || fail "$1: the form does not name the workspace"
  # Cancel: a new form that nothing was typed in still asks to discard.
  n=$(lines)
  "$ui" object-cancel >/dev/null
  wait_log "$n" "alert shown title="
  "$ui" alert-press 1 >/dev/null
  wait_log "$n" "object editing cancelled"
}

stop_app() {
  tool="$here/.build/ui/uitool"
  if [ -x "$tool" ] && pid="$("$tool" pid "$here/.build/Leyline Debug.app")"; then
    kill "-${1:-TERM}" "$pid"
    sleep 1
  fi
}

"$ui" quit >/dev/null 2>&1 || true
sleep 1
stop_app
rm -rf "$test_dir"
mkdir -p "$docs" "$test_dir/created"
[ -d "$here/.build/Leyline Debug.app" ] || "$here/run.sh" --debug --build-only

"$ui" launch -AppleLanguages "($lang)" --logins-state "$no_logins" --open-example --example-folder "$docs"
wait_log 0 "workspace opened"
sleep 1

echo "== 1. a new workspace is shown while the example has a tab open"
n=$(lines)
"$ui" new-workspace >/dev/null
wait_log "$n" "new workspace sheet shown"
"$ui" ax press newWorkspace.more >/dev/null
"$ui" ax press newWorkspace.kind.file >/dev/null
"$ui" alert-field "Home network" >/dev/null
"$ui" ax press newWorkspace.continue >/dev/null
wait_log "$n" "new workspace panel shown"
"$ui" new-workspace-choose "$test_dir/created" "Home network.leyline" >/dev/null
wait_log "$n" 'workspace has no spaces name="Home network"'
wait_log "$n" 'workspace opened name="Home network"'
expect_next_step "new workspace"
"$ui" groups | grep -q "overview:" || fail "the example's tab was closed"
shot new-workspace
new_id="$(object_id "$test_dir/created/Home network.leyline")"
example_id="$(object_id "$example")"

echo "== 2. File › New Space… names the workspace on screen"
expect_sheet_names_workspace "new workspace"
"$ui" alert
shot sheet
"$ui" alert-press 1
sleep 0.5
expect_next_step "cancelled sheet"

echo "== 3. the tab shows the example again; the workspace's row leads back"
"$ui" group-select 1 1 >/dev/null
sleep 0.5
if "$ui" ax tree 30 | grep -q "workspace.newSpace"; then fail "the empty state stayed over the selected tab"; fi
"$ui" state | grep -q "selected=- " && fail "no tab is selected after choosing one"
"$ui" select "$new_id" >/dev/null
expect_next_step "sidebar row"
shot sidebar-row

echo "== 4. Close Workspace in the example's sidebar menu"
"$ui" group-select 1 1 >/dev/null
sleep 0.5
n=$(lines)
"$ui" object-menu-run "$example_id" "$(T 'Close Workspace')" >/dev/null
wait_log "$n" "object menu ran"
expect_next_step "closed from the sidebar"
shot closed-sidebar

echo "== 5. File › Close Workspace"
n=$(lines)
"$ui" open-example >/dev/null
wait_log "$n" "workspace opened"
sleep 1
"$ui" close-workspace >/dev/null
expect_next_step "closed from the menu bar"
shot closed-menu-bar
expect_sheet_names_workspace "after closing"

echo "== 6. discarding the first space's form brings the next step back"
n=$(lines)
"$ui" object-new-space >/dev/null
wait_log "$n" 'object editing path=".*" new=true'
"$ui" object-set /name "lab" >/dev/null
n=$(lines)
"$ui" object-cancel >/dev/null
wait_log "$n" "alert shown title="
sleep 0.5
"$ui" alert-press 1
wait_log "$n" "object editing cancelled"
expect_next_step "discarded form"
shot discarded-form
unzip -l "$test_dir/created/Home network.leyline" | grep -q "spaces/" && fail "the discarded space left files"

"$ui" quit >/dev/null 2>&1 || stop_app
echo "PASS: ui-next-step ($lang)"
