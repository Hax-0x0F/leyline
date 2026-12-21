#!/bin/sh
# Drives the Debug app through resources under their parents (issue #97), on
# a copy of the example workspace in .build/ui/tree-test-<lang>, and checks
# the files on disk:
#
#   1. the sidebar nests vm01 under server01 and switch01 under router01;
#   2. a drop of switch01 on server01 changes one line, and the moved row is
#      selected under its new parent; Undo and Redo save again;
#   3. a drop that would make a loop, and one into another space, are
#      refused with an alert and change nothing;
#   4. Move to Top Level and Move Under… in the context menu do the same
#      without a mouse;
#   5. New Resource Under “server01”… presets the parent, and the new
#      resource appears nested and selected; server01's page lists it;
#   6. a link to another space is added in the form.
#
#   ui-tree.sh [en|pl]   the interface language, en by default
#
# The pointer and the drop highlight are not driven: `sidebar-drop` takes
# the checks and the save of a drag that ends on a row. Needs a logged-in
# session (scripts/check-ui-env.sh) and the Debug app (run.sh --debug
# --build-only). It never opens a real workspace. Run it under the shared
# lock: lockf -t 3600 /tmp/leyline-gui.lock platform/macos/scripts/ui-tree.sh
set -eu
lang="${1:-en}"
case "$lang" in en | pl) ;; *) echo "usage: ui-tree.sh [en|pl]" >&2; exit 2 ;; esac
here="$(cd "$(dirname "$0")/.." && pwd -P)"
ui="$here/scripts/ui.sh"
log="$here/.build/ui/bridge.log"
test_dir="$here/.build/ui/tree-test-$lang"
ws="$test_dir/workspace"
fixture="$here/fixtures/example-workspace"
# A path to no file: logins use an empty store in memory, never the
# person's keychain (DebugBridge, --logins-state).
no_logins="$test_dir/no-logins-state.json"
switch="spaces/lab/resources/switch01.yml"
server="spaces/lab/resources/server01.yml"
vm="spaces/lab/resources/vm01.yml"
web="spaces/office/resources/web01.yml"
lab_id="eeeeeeee-0000-4000-8000-000000000010"
router_id="eeeeeeee-0000-4000-8000-000000000020"
server_id="eeeeeeee-0000-4000-8000-000000000022"
vm_id="eeeeeeee-0000-4000-8000-000000000023"
web_id="eeeeeeee-0000-4000-8000-000000000048"

# An interface string in the language of the run, by its English key
# (scripts/xc_text.py).
T() { python3 -I "$here/scripts/xc_text.py" "$lang" "$@" || exit 1; }

# Child resources and links are behind the Details disclosure (ADR 0033,
# section 1). The page keeps it open or not as it was.
open_details() {
  "$ui" ax tree 80 | grep 'AXDisclosureTriangle id=resource.moreDetails' | grep -q 'value="1"' ||
    "$ui" ax press resource.moreDetails >/dev/null
}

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
same() { cmp -s "$fixture/$1" "$ws/$1" || fail "$1 differs from the fixture"; }
# The same lines in any order: Undo of a move to the top level puts `parent:`
# back as an added field, which goes after the file's last field (ADR 0023),
# so the file has the fixture's lines but not its order.
same_lines() {
  [ "$(sort "$fixture/$1")" = "$(sort "$ws/$1")" ] || fail "$1 has other lines than the fixture"
}
changed_lines() { diff "$fixture/$1" "$ws/$1" | grep -c '^>' || true; }

# The sidebar's rows, one a line, indented two spaces a level.
tree() { "$ui" sidebar-tree | sed -n 's/^sidebar tree rows=//p' | python3 -I -c 'import json,sys; print("\n".join(json.loads(sys.stdin.read())))'; }

# Whether the row of $2 comes right under the row of $1, one level deeper.
nested() {
  tree | python3 -I -c '
import sys
parent, child = sys.argv[1], sys.argv[2]
rows = [r.rstrip("\n") for r in sys.stdin]
def name(r): return r.replace(" *", "").split(" ")[-1]
def level(r): return (len(r) - len(r.lstrip(" "))) // 2
p = next(i for i, r in enumerate(rows) if name(r) == parent)
c = next(i for i, r in enumerate(rows) if name(r) == child)
inside = all(level(r) > level(rows[p]) for r in rows[p + 1:c + 1])
sys.exit(0 if c > p and level(rows[c]) == level(rows[p]) + 1 and inside else 1)
' "$1" "$2" || fail "$2 is not under $1 in the sidebar"
}

selected() { tree | grep -q " $1 \*$" || fail "$1 is not selected in the sidebar"; }

# Answers the one alert: checks that it is shown, saves a picture, presses
# its first button.
answer_alert() {
  n="$1"
  wait_log "$n" "alert shown"
  "$ui" alert >"$test_dir/alert.txt"
  [ -n "${2:-}" ] && "$ui" snapshot "$2" --window | tail -n 1
  "$ui" alert-press 0 >/dev/null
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
mkdir -p "$ws"
cp -R "$fixture/." "$ws/"
"$ui" launch -AppleLanguages "($lang)" --appearance light --logins-state "$no_logins" --open "$ws" --select "$lab_id"

echo "== 1. nested rows"
nested server01 vm01
nested router01 switch01
"$ui" snapshot "tree-$lang-nested" --window | tail -n 1

echo "== 2. a drop, Undo and Redo"
n=$(lines)
"$ui" sidebar-drop "$switch" "$server_id" >/dev/null
wait_log "$n" "resource moved path=\"$switch\" target=parent:$server_id"
contains "$switch" "parent: $server_id"
[ "$(changed_lines "$switch")" = 1 ] || fail "more than one line of $switch changed"
nested server01 switch01
selected switch01
"$ui" snapshot "tree-$lang-dropped" --window | tail -n 1
n=$(lines)
"$ui" undo | grep -q "ran=true" || fail "Undo did not run"
wait_log "$n" "resource moved path=\"$switch\" target=restore:$router_id"
same "$switch"
nested router01 switch01
n=$(lines)
"$ui" redo | grep -q "ran=true" || fail "Redo did not run"
wait_log "$n" "resource moved path=\"$switch\" target=parent:$server_id"
contains "$switch" "parent: $server_id"
n=$(lines)
"$ui" undo >/dev/null
wait_log "$n" "resource moved path=\"$switch\" target=restore:$router_id"
same "$switch"

echo "== 3. refused drops"
n=$(lines)
"$ui" sidebar-drop "$server" "$vm_id" >/dev/null
wait_log "$n" "sidebar drop refused file=\"$server\" reason=loop"
answer_alert "$n" "tree-$lang-refused-loop"
grep -q "vm01" "$test_dir/alert.txt" || fail "the refusal does not name vm01"
same "$server"
n=$(lines)
"$ui" sidebar-drop "$server" "$web_id" >/dev/null
wait_log "$n" "sidebar drop refused file=\"$server\" reason=other-space"
answer_alert "$n"
same "$server"

echo "== 4. the context menu"
# A resource's items: Edit, New, New Under, a separator, Move Under…,
# Move to Top Level.
"$ui" object-menu "$vm_id" | grep -q 'items=\[.*, "", .*\]' || fail "vm01's menu has no moves"
n=$(lines)
"$ui" object-menu-run "$vm_id" 5 >/dev/null
wait_log "$n" "resource moved path=\"$vm\" target=top"
lacks "$vm" "parent:"
n=$(lines)
"$ui" object-menu-run "$vm_id" 4 >/dev/null
wait_log "$n" "alert shown"
"$ui" snapshot "tree-$lang-move-under" --window | tail -n 1
"$ui" alert-press 0 >/dev/null
wait_log "$n" "resource moved path=\"$vm\" target=parent:"
contains "$vm" "parent: "
n=$(lines)
"$ui" undo >/dev/null
wait_log "$n" "resource moved path=\"$vm\" target=restore:-"
n=$(lines)
"$ui" undo >/dev/null
wait_log "$n" "resource moved path=\"$vm\" target=restore:$server_id"
same_lines "$vm"
contains "$vm" "parent: $server_id"

echo "== 5. New Resource Under"
n=$(lines)
"$ui" object-menu-run "$server_id" 2 >/dev/null
wait_log "$n" "object editing path="
# The parent is a field of the form, preset to server01.
"$ui" ax tree 40 | grep 'id=object.field./parent' | grep -q 'value="server01"' || fail "the form does not preset server01 as the parent"
"$ui" snapshot "tree-$lang-new-under" --window | tail -n 1
"$ui" object-set /name "guest02" >/dev/null
n=$(lines)
"$ui" object-save >/dev/null
wait_log "$n" "object created path=\"spaces/lab/resources/guest02.yml\""
contains "spaces/lab/resources/guest02.yml" "parent: $server_id"
nested server01 guest02
selected guest02
"$ui" open resource "$server" >/dev/null
open_details
"$ui" ax tree 40 | grep -q "resource.children" || fail "server01's page has no child resources"
"$ui" ax tree 40 | grep -q "guest02" || fail "server01's page does not list guest02"
"$ui" snapshot "tree-$lang-children" --window | tail -n 1

echo "== 6. a link to another space"
"$ui" open resource "$web" >/dev/null
n=$(lines)
"$ui" object-edit >/dev/null
wait_log "$n" "object editing path=\"$web\""
"$ui" object-add-link >/dev/null
"$ui" object-set /links/1/resource "$lab_id/$router_id" >/dev/null
"$ui" object-set /links/1/relation related >/dev/null
"$ui" snapshot "tree-$lang-links" --window | tail -n 1
n=$(lines)
"$ui" object-save >/dev/null
wait_log "$n" "object saved path=\"$web\""
# The page shows the new link in its Links section.
open_details
"$ui" ax tree 80 | grep -qF "$(T 'Links to other spaces')" || fail "web01's page has no Links section"
"$ui" snapshot "tree-$lang-links-page" --window | tail -n 1
contains "$web" "relation: related"
contains "$web" "resource: $router_id"
# The first link keeps its flow style and its line.
contains "$web" "  - {relation: depends-on,"

"$ui" quit >/dev/null 2>&1 || stop_app
echo "PASS: resources under their parents ($lang)"
