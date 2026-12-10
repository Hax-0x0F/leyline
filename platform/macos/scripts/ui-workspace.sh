#!/bin/sh
# Drives the Debug app through making workspaces (issue #70) and the
# example's copy (issue #72), in .build/ui/workspace-test, and checks the
# files on disk:
#
#   1. the first Open Example copies the example to “Leyline Example” in the
#      test's Documents and opens the copy; the example in the app bundle
#      does not change in the whole run;
#   2. with no workspace open, the window offers New Workspace…;
#   3. New Workspace… makes a folder with leyline.yml (a new id, the name),
#      opens it, and a space and a resource can be added to it;
#   4. a name that is taken is refused before the panel closes;
#   5. a folder without leyline.yml, opened, offers to become a workspace;
#      Create adds only leyline.yml, and Cancel writes nothing;
#   6. the second Open Example opens the same copy; a folder of that name
#      that is not the copy is left alone.
#
#   ui-workspace.sh [en|pl]   the interface language, en by default
#
# Needs a logged-in session and the Debug app (run.sh --debug --build-only).
# It never opens a real workspace and never writes in the person's Documents.
set -eu
here="$(cd "$(dirname "$0")/.." && pwd -P)"
ui="$here/scripts/ui.sh"
log="$here/.build/ui/bridge.log"
test_dir="$here/.build/ui/workspace-test"
docs="$test_dir/documents"
app="$here/.build/Leyline Debug.app"
# The example inside the app, only read: its digest before and after the run
# shows that nothing wrote into the bundle. The app starts only through
# "$ui" launch.
example="$app/Contents/Resources/Example Workspace"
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

# A digest of every file name and its bytes below a folder.
digest() { (cd "$1" && find . -type f -print0 | LC_ALL=C sort -z | xargs -0 shasum -a 256 | shasum -a 256 | cut -c1-16); }

is_new_workspace_file() {
  grep -qE '^id: [0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$' "$1" ||
    fail "$1 has no new version 4 id"
  grep -qx "kind: workspace" "$1" || fail "$1 is not a workspace file"
  grep -qx "name: $2" "$1" || fail "$1 is not named '$2'"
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
mkdir -p "$docs" "$test_dir/empty" "$test_dir/with-files/scripts" "$test_dir/cancelled" "$test_dir/created"
printf '# Notes\n' >"$test_dir/with-files/README.md"
printf '#!/bin/sh\n' >"$test_dir/with-files/scripts/run.sh"
[ -d "$example" ] || "$here/run.sh" --debug --build-only
bundle_before="$(digest "$example")"

"$ui" launch -AppleLanguages "($lang)" --logins-state "$no_logins" --open-example --example-folder "$docs"

echo "== 1. the first Open Example makes the copy"
wait_log 0 "example copied path=\"$docs/Leyline Example\""
wait_log 0 "workspace opened"
[ "$(digest "$docs/Leyline Example")" = "$(digest "$example")" ] || fail "the copy differs from the example"
"$ui" snapshot "workspace-$lang-example-copy" | tail -n 2

echo "== 2. the welcome view offers New Workspace…"
n=$(lines)
"$ui" close-workspace >/dev/null
sleep 1
"$ui" ax tree 30 | grep -q "welcome.new" || fail "the welcome view has no New Workspace… button"
"$ui" snapshot "workspace-$lang-welcome" | tail -n 2

echo "== 3. New Workspace… makes a folder and opens it"
n=$(lines)
"$ui" ax press welcome.new >/dev/null
wait_log "$n" "new workspace panel shown"
"$ui" snapshot "workspace-$lang-new-panel" --window | tail -n 2 || true
"$ui" new-workspace-choose "$test_dir/created" "Home lab" >/dev/null
wait_log "$n" "workspace created path=\"$test_dir/created/Home lab\""
wait_log "$n" 'workspace opened name="Home lab" problems="[^"]*" file=false writable=true'
is_new_workspace_file "$test_dir/created/Home lab/leyline.yml" "Home lab"
[ "$(find "$test_dir/created/Home lab" | wc -l | tr -d ' ')" = 2 ] || fail "New Workspace… wrote more than leyline.yml"

# The new workspace shows New Space… and no check report window.
"$ui" ax tree 30 | grep -q "workspace.newSpace" || fail "the empty workspace offers no New Space…"
"$ui" snapshot "workspace-$lang-new-empty" | grep -q "report.window" && fail "a check report window opened for a new workspace"
n=$(lines)
"$ui" ax press workspace.newSpace >/dev/null
wait_log "$n" "alert shown title="
"$ui" alert-field "lab"
"$ui" alert-press 0
wait_log "$n" 'object editing path="spaces/lab/space.yml" new=true'
"$ui" object-save >/dev/null
wait_log "$n" 'object created path="spaces/lab/space.yml"'
n=$(lines)
"$ui" object-new-resource
wait_log "$n" "alert shown title="
"$ui" alert-field "router01"
"$ui" alert-press 0
wait_log "$n" 'object editing path="spaces/lab/resources/router01.yml" new=true'
"$ui" object-set /address 192.0.2.1
"$ui" object-save >/dev/null
wait_log "$n" 'object created path="spaces/lab/resources/router01.yml"'
grep -q "address: 192.0.2.1" "$test_dir/created/Home lab/spaces/lab/resources/router01.yml" ||
  fail "the resource was not written"
"$ui" snapshot "workspace-$lang-new-with-resource" | tail -n 2

echo "== 4. a taken name is refused in the panel"
n=$(lines)
"$ui" new-workspace >/dev/null
wait_log "$n" "new workspace panel shown"
before="$(digest "$test_dir/created")"
"$ui" new-workspace-choose "$test_dir/created" "Home lab" >/dev/null
wait_log "$n" "new workspace name taken"
sleep 1
if tail -n +"$((n + 1))" "$log" | grep -q "workspace created"; then fail "a taken name made a workspace"; fi
# The panel is still open.
"$ui" new-workspace-cancel >/dev/null || fail "the panel closed after a taken name"
[ "$(digest "$test_dir/created")" = "$before" ] || fail "the refused name changed files"

echo "== 5. a folder without leyline.yml offers to become a workspace"
n=$(lines)
"$ui" open-folder "$test_dir/empty" >/dev/null
wait_log "$n" "workspace file missing path=\"$test_dir/empty\""
wait_log "$n" "alert shown title="
"$ui" alert
"$ui" snapshot "workspace-$lang-offer" --window | tail -n 2
"$ui" alert-press 0
wait_log "$n" "workspace created path=\"$test_dir/empty\""
wait_log "$n" 'workspace opened name="empty"'
is_new_workspace_file "$test_dir/empty/leyline.yml" "empty"

n=$(lines)
other_before="$(digest "$test_dir/with-files")"
"$ui" open-folder "$test_dir/with-files" >/dev/null
wait_log "$n" "alert shown title="
"$ui" alert-field "Docs"
"$ui" alert-press 0
wait_log "$n" 'workspace opened name="Docs"'
is_new_workspace_file "$test_dir/with-files/leyline.yml" "Docs"
mv "$test_dir/with-files/leyline.yml" "$test_dir/with-files.leyline.yml"
[ "$(digest "$test_dir/with-files")" = "$other_before" ] || fail "other files in the folder changed"
mv "$test_dir/with-files.leyline.yml" "$test_dir/with-files/leyline.yml"

n=$(lines)
"$ui" open-folder "$test_dir/cancelled" >/dev/null
wait_log "$n" "alert shown title="
"$ui" alert-press 1
sleep 1
[ -z "$(ls -A "$test_dir/cancelled")" ] || fail "Cancel wrote in the folder"

echo "== 6. the second Open Example opens the same copy"
n=$(lines)
"$ui" open-example >/dev/null
wait_log "$n" "example copy found path=\"$docs/Leyline Example\""
[ ! -e "$docs/Leyline Example 2" ] || fail "a second copy was made"
# A folder of that name that is not the copy is left alone.
mv "$docs/Leyline Example" "$docs/moved"
mkdir "$docs/Leyline Example"
printf 'mine\n' >"$docs/Leyline Example/notes.txt"
"$ui" close-workspace >/dev/null
n=$(lines)
"$ui" open-example >/dev/null
wait_log "$n" "example copied path=\"$docs/Leyline Example 2\""
[ "$(cat "$docs/Leyline Example/notes.txt")" = mine ] || fail "the other folder changed"
[ "$(ls -A "$docs/Leyline Example")" = notes.txt ] || fail "something was added to the other folder"

[ "$(digest "$example")" = "$bundle_before" ] || fail "the example in the app bundle changed"
echo "the example in the app bundle is unchanged ($bundle_before)"

"$ui" quit >/dev/null 2>&1 || stop_app
echo "PASS: ui-workspace ($lang)"
