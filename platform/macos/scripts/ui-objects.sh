#!/bin/sh
# Drives the Debug app through editing spaces and resources (ADR 0023), on a
# copy of the example workspace in .build/ui/objects-test, and checks the
# files on disk:
#
#   1. a changed field of a resource is saved as one changed line, and the
#      resource's view shows it without reopening;
#   2. an access entry is added with a port and a personal login;
#   3. New Resource… from the sidebar's context menu opens a form, and the
#      file is made only at the first Save;
#   4. New Space… from the File menu does the same, and a new resource
#      that is cancelled leaves no file;
#   5. a generated resource and a file that does not pass its checks show
#      no form, and say why;
#   6. invalid values are refused and placed at their field;
#   7. a suspected secret asks once per save and is not saved without a
#      choice;
#   8. a change on disk while editing is a conflict: nothing is
#      overwritten, and Reload and Reapply puts the person's change back;
#   9. a form keeps its tab when the sidebar selects another row, and
#      closing it with changes asks;
#  10. in a workspace that opens read-only, the commands are dimmed with
#      the reason, and Edit says why.
#
#   ui-objects.sh [en|pl]   the interface language, en by default
#
# Needs a logged-in session (scripts/check-ui-env.sh) and the Debug app
# (run.sh --debug --build-only). It never opens a real workspace. Run it
# under the shared lock: lockf -t 3600 /tmp/leyline-gui.lock <this script>
set -eu
lang="${1:-en}"
case "$lang" in en | pl) ;; *) echo "usage: ui-objects.sh [en|pl]" >&2; exit 2 ;; esac
here="$(cd "$(dirname "$0")/.." && pwd -P)"
ui="$here/scripts/ui.sh"
log="$here/.build/ui/bridge.log"
test_dir="$here/.build/ui/objects-test-$lang"
ws="$test_dir/workspace"
fixture="$here/fixtures/example-workspace"
# A path to no file: logins use an empty store in memory, never the
# person's keychain (DebugBridge, --logins-state).
no_logins="$test_dir/no-logins-state.json"
switch="spaces/lab/resources/switch01.yml"
switch_id="eeeeeeee-0000-4000-8000-000000000021"
router_id="eeeeeeee-0000-4000-8000-000000000020"
lab_id="eeeeeeee-0000-4000-8000-000000000010"

# An interface string in the language of the run, by its English key
# (scripts/xc_text.py); %@ in the key takes the next argument, and --prefix
# gives the text before the first one.
T() { python3 -I "$here/scripts/xc_text.py" "$lang" "$@" || exit 1; }

# "read-only" in the language of the run, for the reasons that dimmed
# commands give.
if [ "$lang" = pl ]; then read_only="tylko do odczytu"; else read_only="read-only"; fi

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
state_has() { "$ui" object-state | grep -qF -- "$1" || fail "the form's state lacks '$1'"; }

# The number of lines that differ between the fixture's file and the copy.
changed_lines() {
  diff "$fixture/$1" "$ws/$1" | grep -c '^>' || true
}

# Stops this checkout's Debug app, found by its exact bundle path.
stop_app() {
  tool="$here/.build/ui/uitool"
  if [ -x "$tool" ] && pid="$("$tool" pid "$here/.build/Leyline Debug.app")"; then
    kill "-${1:-TERM}" "$pid"
    sleep 1
  fi
}

edit() {
  n=$(lines)
  "$ui" object-edit >/dev/null
  wait_log "$n" "object editing path=\"$1\""
}

save() {
  n=$(lines)
  "$ui" object-save >/dev/null
  wait_log "$n" "$1"
}

"$ui" quit >/dev/null 2>&1 || true
sleep 1
stop_app
rm -rf "$test_dir"
mkdir -p "$ws"
cp -R "$fixture/." "$ws/"
# Synthetic files for the refusals: a resource that an inventory owns, and
# one whose type the schema does not have.
cat >"$ws/spaces/lab/resources/vm02.yml" <<'EOF'
schema: leyline/v0
kind: resource
id: eeeeeeee-0000-4000-8000-0000000000f3
name: vm02
type: device
source: {system: inventory, key: vm02}
EOF
cat >"$ws/spaces/lab/resources/broken.yml" <<'EOF'
schema: leyline/v0
kind: resource
id: eeeeeeee-0000-4000-8000-0000000000f1
name: broken
type: spaceship
EOF
"$ui" launch -AppleLanguages "($lang)" --logins-state "$no_logins" --open "$ws" --select "$switch_id"

echo "== 1. change a resource"
"$ui" open resource "$switch"
"$ui" object-validate edit-resource | grep -q "enabled=true" || fail "Edit Resource is not enabled"
edit "$switch"
# The access entries come right after Address, before what says more about
# the resource (issue #125).
form="$("$ui" ax tree 40)"
line_of() { printf '%s\n' "$form" | grep -nF -- "$1" | head -1 | cut -d: -f1; }
[ "$(line_of object.field./address)" -lt "$(line_of object.access.0)" ] \
  && [ "$(line_of object.access.0)" -lt "$(line_of object.field./category)" ] \
  || fail "the access entries do not come right after Address"
"$ui" object-set /address 192.0.2.12
state_has 'changed=["/address"]'
state_has "edited=true"
"$ui" snapshot objects-form >/dev/null
save "object saved path=\"$switch\""
state_has "edited=false"
contains "$switch" "address: 192.0.2.12"
[ "$(changed_lines "$switch")" = 1 ] || fail "more than one line of $switch changed"
state_has "editing=false"
"$ui" ax tree 30 | grep -q "192.0.2.12" || fail "the resource's view does not show the new address"

echo "== 2. add an access entry"
edit "$switch"
"$ui" object-add-access ssh
"$ui" object-set /access/1/port 2222
"$ui" object-set /access/1/login personal:admin
save "object saved path=\"$switch\""
contains "$switch" "port: 2222"
contains "$switch" "slot: admin"
contains "$switch" "id: ssh"

echo "== 3. a new resource from the sidebar"
"$ui" object-menu "$lab_id" | grep -qF "\"$(T 'New Resource…')\"" || fail "the space's context menu has no New Resource…"
n=$(lines)
"$ui" object-menu-run "$lab_id" 1
# The form opens at once, in a sheet, with no alert first (issue #110).
wait_log "$n" 'object editing path=".*" new=true'
"$ui" snapshot objects-new-resource >/dev/null
"$ui" ax tree 40 | grep -q "object.workspace" || fail "the new resource's form does not say which workspace it goes to"
"$ui" object-set /name "edge02"
[ ! -e "$ws/spaces/lab/resources/edge02.yml" ] || fail "a new resource was written before Save"
state_has "new=true"
"$ui" object-set /address 192.0.2.60
save 'object saved path="spaces/lab/resources/edge02.yml"'
wait_log "$n" 'object created path="spaces/lab/resources/edge02.yml"'
contains spaces/lab/resources/edge02.yml "name: edge02"
contains spaces/lab/resources/edge02.yml "address: 192.0.2.60"

echo "== 4. a new space"
n=$(lines)
"$ui" object-new-space
wait_log "$n" 'object editing path=".*" new=true'
"$ui" object-set /name "branch"
[ ! -e "$ws/spaces/branch" ] || fail "a new space was written before Save"
"$ui" object-set /description "A branch office."
"$ui" object-add-defaults ssh
"$ui" object-set /defaults/ssh/port 2200
save 'object saved path="spaces/branch/space.yml"'
wait_log "$n" 'object created path="spaces/branch/space.yml"'
contains spaces/branch/space.yml "description: A branch office."
contains spaces/branch/space.yml "port: 2200"
# Cancel on a new resource writes nothing, and closes its sheet.
n=$(lines)
"$ui" object-new-resource
# The space is preset from the active tab, the new space's overview.
wait_log "$n" 'object editing path="spaces/[a-z]*/resources/.*" new=true'
"$ui" object-set /name "edge03"
"$ui" object-cancel >/dev/null
wait_log "$n" "alert shown title=\"$(T 'Discard the new “%@”?' edge03)\""
"$ui" alert-press 1
wait_log "$n" 'object editing cancelled path=".*/resources/.*" new=true'
if find "$ws" -name 'edge03.yml' | grep -q .; then fail "a cancelled new resource left a file"; fi
if "$ui" groups | grep -q "edge03"; then fail "the cancelled new resource's tab is still open"; fi

echo "== 5. refusals: generated, and not checked"
"$ui" open resource spaces/lab/resources/vm02.yml
n=$(lines)
"$ui" object-edit >/dev/null
wait_log "$n" "alert shown title=\"$(T '“%@” is generated' vm02)\""
"$ui" alert | grep -qF "$(T 'It comes from %@, so change it there.' --prefix)" || "$ui" alert | grep -qF "$(T 'It comes from an inventory, so change it there.')" || fail "the refusal does not say where to change it"
"$ui" snapshot objects-generated >/dev/null
"$ui" alert-press 0
state_has "editing=false"
"$ui" open resource spaces/lab/resources/broken.yml
n=$(lines)
"$ui" object-edit >/dev/null
wait_log "$n" "object refused path=\"spaces/lab/resources/broken.yml\" reason=notChecked"
"$ui" alert | grep -qF "$(T 'The file does not pass its checks. Fix its problems first: the check report lists them.')" || fail "the refusal does not say why"
"$ui" alert-press 0
state_has "editing=false"

echo "== 6. invalid values"
"$ui" open resource "$switch"
cp "$ws/$switch" "$test_dir/before.yml"
edit "$switch"
"$ui" object-set /access/0/url ""
save 'object invalid path=.* pointers=\["/access/0"\]'
state_has 'problems=["/access/0"]'
state_has "unplaced=0"
"$ui" ax tree 40 | grep -q "object.problem./access/0" || fail "the problem is not shown at its access entry"
"$ui" snapshot objects-invalid >/dev/null
cmp -s "$test_dir/before.yml" "$ws/$switch" || fail "an invalid form changed the file"
n=$(lines)
"$ui" object-cancel
wait_log "$n" "alert shown title=\"$(T 'Discard your changes to “%@”?' switch01)\""
"$ui" alert-press 1
wait_log "$n" "object editing cancelled"

echo "== 7. a suspected secret waits for a choice"
edit "$switch"
"$ui" object-set /access/0/label "admin password: Tr0ub4dor-3"
save "alert shown title=\"$(T 'Some fields may contain a secret')\""
"$ui" alert | grep -q "$(T 'Access entry %lld' 1) (.*): $(T 'Label'), $(T 'line %lld' 1)" || fail "the alert does not name the field"
"$ui" snapshot objects-secret >/dev/null
"$ui" alert-press 0
state_has 'suspected=["/access/0/label"]'
state_has "editing=true"
lacks "$switch" "Tr0ub4dor-3"
# Each save asks again.
save "alert shown title=\"$(T 'Some fields may contain a secret')\""
"$ui" alert-press 0
lacks "$switch" "Tr0ub4dor-3"
n=$(lines)
"$ui" object-cancel
wait_log "$n" "alert shown title=\"$(T 'Discard your changes to “%@”?' switch01)\""
"$ui" alert-press 1
wait_log "$n" "object editing cancelled"

echo "== 8. a conflict, reloaded and reapplied"
edit "$switch"
"$ui" object-set /address 192.0.2.14
sed 's/^platform: swos$/platform: swos-lite/' "$ws/$switch" >"$test_dir/changed.yml"
cat "$test_dir/changed.yml" >"$ws/$switch"
save "alert shown title=\"$(T '“%@” changed on disk' switch01)\""
"$ui" snapshot objects-conflict >/dev/null
lacks "$switch" "192.0.2.14"
n=$(lines)
"$ui" alert-press 0
wait_log "$n" "object reapplied path=\"$switch\" gone=0"
state_has 'changed=["/address"]'
state_has "notice=true"
contains "$switch" "platform: swos-lite"
save "object saved path=\"$switch\""
state_has "edited=false"
contains "$switch" "platform: swos-lite"
contains "$switch" "address: 192.0.2.14"

echo "== 9. a form keeps its tab, and closing it asks"
edit "$switch"
"$ui" object-set /address 192.0.2.15
"$ui" select "$router_id" >/dev/null
"$ui" groups | grep -q "switch01" || fail "the form's tab was replaced"
"$ui" open resource "$switch"
state_has "editing=true"
n=$(lines)
"$ui" close-tab
wait_log "$n" "alert shown title=\"$(T 'Do you want to save the changes to “%@”?' switch01)\""
"$ui" alert-press 2
lacks "$switch" "192.0.2.15"

echo "== 10. a workspace that opens read-only"
"$ui" quit >/dev/null 2>&1 || true
sleep 1
stop_app
cat >"$ws/spaces/lab/resources/future.yml" <<'EOF'
schema: leyline/v0
kind: resource
id: eeeeeeee-0000-4000-8000-0000000000f2
name: future
type: device
future-field: 1
EOF
"$ui" launch -AppleLanguages "($lang)" --logins-state "$no_logins" --open "$ws" --select "$switch_id"
"$ui" open resource "$switch"
"$ui" object-validate new-space | grep -q "enabled=false reason=\".*$read_only" || fail "New Space… is not dimmed with the reason"
"$ui" object-validate edit-resource | grep -q "enabled=false" || fail "Edit Resource is not dimmed"
"$ui" object-menu "$lab_id" | grep -q "items=\[\]" || fail "the context menu offers New or Edit"
"$ui" ax tree 30 | grep -q "$read_only" || fail "the bar does not say why"
n=$(lines)
"$ui" object-edit >/dev/null
wait_log "$n" "object refused path=\"$switch\" reason=workspace"
"$ui" alert-press 0
"$ui" quit >/dev/null 2>&1 || true

echo "== 11. changes waiting to be combined"
sleep 1
stop_app
conflict="$test_dir/conflict"
mkdir -p "$conflict"
cp -R "$here/fixtures/example-workspace/." "$conflict/"
"$here/scripts/merge-repo.sh" "$conflict"
# The chosen git says 2.54.0, which lacks the fix, and runs the real one; the
# ssh reaches nothing.
# shellcheck disable=SC2016 # the wrapper's own variables, not this script's
printf '#!/bin/sh\nif [ "$1" = --version ]; then echo "git version 2.54.0"; exit 0; fi\nexec /usr/bin/git "$@"\n' >"$test_dir/git"
printf '#!/bin/sh\nexit 255\n' >"$test_dir/no-ssh"
chmod +x "$test_dir/git" "$test_dir/no-ssh"
"$ui" launch -AppleLanguages "($lang)" --logins-state "$no_logins" --git-program "$test_dir/git" --git-ssh-program "$test_dir/no-ssh" \
  --git-state-dir "$test_dir/git-state" --open "$conflict" --select "$switch_id"
"$ui" open resource "$switch"
"$ui" ax tree 60 >"$test_dir/banner.txt"
grep -qF "$(T 'Changes are waiting to be combined. Nothing is saved until then.')" "$test_dir/banner.txt" ||
  fail "the resource has no banner"
"$ui" ssh-resize 900 640 >/dev/null
"$ui" snapshot --window "objects-banner-$lang" | tail -n 1
n=$(lines)
"$ui" ax press object.warning.combine >/dev/null
wait_log "$n" "git merge preview"
"$ui" ax press git.merge.later >/dev/null
"$ui" quit >/dev/null 2>&1 || true

echo "PASS: editing spaces and resources"
