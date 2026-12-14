#!/bin/sh
# Drives the Debug app through locations and deletion (issues #92 and #93,
# ADR 0023), on a copy of the example workspace in .build/ui/delete-test and
# on a .leyline file made from it, and checks the files on disk:
#
#   1. New Location… from the File menu asks for a space and a name, opens
#      a form, and makes the file only at the first Save, with its defaults;
#   2. a location is edited and renamed in its own tab;
#   3. New Location… in a resource's Location pop-up saves the location at
#      once and chooses it, and the resource saves with it;
#   4. Delete Location… from the sidebar's menu lists what the plan changes,
#      moves the file to the Trash and clears the references; Undo puts
#      everything back byte for byte, and Redo deletes again without asking;
#   5. Delete… in the Edit menu deletes a resource; its tab closes, a note's
#      link to it is a link to fix, and Undo brings it back;
#   6. Cancel, and a form that is open for the object, delete nothing;
#   7. a space goes with its folder, and Undo brings the folder back;
#   8. in a .leyline file the alert says the files are gone for good, the
#      deletion is one save, and Undo brings the space back.
#
# What it does not drive: that a live session tab keeps running after its
# resource is deleted. A unit test covers that the tab stays and the alert
# counts it (aSessionTabKeepsRunningAndTheAlertCountsIt); a person or the
# SSH loop can check a real session.
#
# Files go to the real Trash of this login session: they are synthetic, and
# the script lists where they landed. Needs a logged-in session
# (scripts/check-ui-env.sh) and the Debug app (run.sh --debug --build-only).
# It never opens a real workspace, and never runs in herdr.
set -eu
here="$(cd "$(dirname "$0")/.." && pwd -P)"
ui="$here/scripts/ui.sh"
log="$here/.build/ui/bridge.log"
test_dir="$here/.build/ui/delete-test"
ws="$test_dir/workspace"
fixture="$here/fixtures/example-workspace"
no_logins="$test_dir/no-logins-state.json"
file_dir="$test_dir/file"
file="$file_dir/lab.leyline"
store="$test_dir/store"
drafts="$test_dir/drafts"
switch="spaces/lab/resources/switch01.yml"
switch_id="eeeeeeee-0000-4000-8000-000000000021"
router="spaces/lab/resources/router01.yml"
nas="spaces/lab/resources/nas01.yml"
nas_id="eeeeeeee-0000-4000-8000-000000000024"
rack="spaces/lab/locations/rack.yml"
rack_id="eeeeeeee-0000-4000-8000-000000000011"
lab_id="eeeeeeee-0000-4000-8000-000000000010"
office_id="eeeeeeee-0000-4000-8000-000000000040"

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

lines() { wc -l <"$log" | tr -d ' '; }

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

contains() { grep -qF -- "$2" "$ws/$1" || fail "$1 does not contain '$2'"; }
lacks() { if grep -qF -- "$2" "$ws/$1"; then fail "$1 contains '$2'"; fi; }
exists() { [ -e "$ws/$1" ] || fail "$1 is missing"; }
missing() { if [ -e "$ws/$1" ]; then fail "$1 is still there"; fi; }
same_as_fixture() { diff -r "$fixture/$1" "$ws/$1" >/dev/null || fail "$1 is not as it was"; }
state_has() { "$ui" object-state | grep -qF -- "$1" || fail "the form's state lacks '$1'"; }
alert_has() { "$ui" alert | grep -qF -- "$1" || fail "the alert lacks '$1'"; }
entry() { unzip -p "$1" "$2" 2>/dev/null || true; }

stop_app() {
  "$ui" quit >/dev/null 2>&1 || true
  tool="$here/.build/ui/uitool"
  if [ -x "$tool" ] && pid="$("$tool" pid "$here/.build/Leyline Debug.app")"; then
    kill "-${1:-TERM}" "$pid"
    sleep 1
  fi
}

trap 'stop_app' EXIT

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

stop_app
rm -rf "$test_dir"
mkdir -p "$ws" "$file_dir"
cp -R "$fixture/." "$ws/"
"$ui" launch -AppleLanguages "(en)" --logins-state "$no_logins" --open "$ws" --select "$lab_id"

echo "== 1. a new location from the File menu"
"$ui" object-validate new-location | grep -q "enabled=true" || fail "New Location… is not enabled"
n=$(lines)
"$ui" object-new-location >/dev/null
wait_log "$n" 'alert shown title="New Location"'
"$ui" alert-field "Attic" >/dev/null
"$ui" alert-press 0 >/dev/null
wait_log "$n" 'object editing path="spaces/lab/locations/Attic.yml" new=true'
missing "spaces/lab/locations/Attic.yml"
"$ui" object-set /description "Under the roof." >/dev/null
"$ui" object-add-defaults ssh >/dev/null
"$ui" object-set /defaults/ssh/port 2200 >/dev/null
save 'object created path="spaces/lab/locations/Attic.yml"'
contains "spaces/lab/locations/Attic.yml" "kind: location"
contains "spaces/lab/locations/Attic.yml" "name: Attic"
contains "spaces/lab/locations/Attic.yml" "port: 2200"
"$ui" sidebar-tree | grep -q "Attic" || fail "the sidebar has no Attic row"

echo "== 2. edit and rename a location"
"$ui" select "$rack_id" >/dev/null
"$ui" object-validate edit-location | grep -q "enabled=true" || fail "Edit Location is not enabled"
edit "$rack"
"$ui" object-set /name "Server rack" >/dev/null
save "object saved path=\"$rack\""
contains "$rack" "name: Server rack"
contains "$rack" "id: $rack_id"
"$ui" object-menu "$rack_id" | grep -q '"Delete Location…"' || fail "the location's menu has no Delete Location…"
"$ui" object-menu "$lab_id" | grep -q '"New Location…"' || fail "the space's menu has no New Location…"
# Back to its name through the form, so that the app and the disk agree.
edit "$rack"
"$ui" object-set /name "Rack" >/dev/null
save "object saved path=\"$rack\""
diff "$fixture/$rack" "$ws/$rack" >/dev/null || fail "the location is not as it was after the rename back"

echo "== 3. New Location… in a resource's Location pop-up"
"$ui" open resource "$switch" >/dev/null
edit "$switch"
n=$(lines)
"$ui" object-new-location-in-form >/dev/null
wait_log "$n" 'alert shown title="New Location"'
"$ui" alert-field "Loft" >/dev/null
"$ui" alert-press 0 >/dev/null
wait_log "$n" 'location added from form path="spaces/lab/locations/Loft.yml"'
state_has '"/location"'
save "object saved path=\"$switch\""
loft_id="$(sed -n 's/^id: //p' "$ws/spaces/lab/locations/Loft.yml")"
contains "$switch" "location: $loft_id"

echo "== 4. delete a location, Undo, Redo"
router_before="$(cat "$ws/$router")"
n=$(lines)
"$ui" object-menu-run "$rack_id" "Delete Location…" >/dev/null
wait_log "$n" 'alert shown title="Delete the location “Rack”?"'
alert_has "Resources and networks that lose their location:"
alert_has "The files are moved to the Trash."
"$ui" snapshot delete-location >/dev/null
"$ui" alert | grep -q 'buttons=\["Cancel", "Delete"\]' || "$ui" alert | grep -q "Delete" || fail "the alert has no Delete button"
"$ui" alert-press 1 >/dev/null
wait_log "$n" 'object deleted name="Rack" kind=location'
missing "$rack"
lacks "$router" "$rack_id"
landed="$(tail -n +"$((n + 1))" "$log" | sed -n 's/.*object deleted .* landed=\["\(.*\)"\]$/\1/p' | tail -n 1)"
[ -n "$landed" ] && [ -e "$landed" ] || fail "the location is not in the Trash ($landed)"
n=$(lines)
"$ui" undo >/dev/null
wait_log "$n" 'object deletion undone name="Rack"'
exists "$rack"
[ "$(cat "$ws/$router")" = "$router_before" ] || fail "router01 is not as it was after Undo"
diff "$fixture/$rack" "$ws/$rack" >/dev/null || fail "the location is not as it was after Undo"
n=$(lines)
"$ui" redo >/dev/null
wait_log "$n" 'object deleted name="Rack" kind=location'
missing "$rack"
if tail -n +"$((n + 1))" "$log" | grep -q 'alert shown title="Delete the location'; then fail "Redo asked for a second confirmation"; fi
n=$(lines)
"$ui" undo >/dev/null
wait_log "$n" 'object deletion undone name="Rack"'
exists "$rack"

echo "== 5. delete a resource from the Edit menu"
"$ui" select "$nas_id" >/dev/null
"$ui" object-validate delete | grep -q "enabled=true" || fail "Delete… is not enabled"
nas_before="$(cat "$ws/$nas")"
n=$(lines)
"$ui" object-delete >/dev/null
wait_log "$n" 'alert shown title="Delete the resource “nas01”?"'
"$ui" snapshot delete-resource >/dev/null
"$ui" alert-press 1 >/dev/null
wait_log "$n" 'object deleted name="nas01" kind=resource'
missing "$nas"
"$ui" sidebar-tree | grep -q "nas01" && fail "the sidebar still has nas01"
"$ui" links-window | grep -q "links window count=[1-9]" || fail "Links to Fix does not list the notes that link to nas01"
n=$(lines)
"$ui" undo >/dev/null
wait_log "$n" 'object deletion undone name="nas01"'
[ "$(cat "$ws/$nas")" = "$nas_before" ] || fail "nas01 is not as it was after Undo"

echo "== 6. Cancel, and a form that is open, delete nothing"
n=$(lines)
"$ui" object-menu-run "$switch_id" "Delete Resource…" >/dev/null
wait_log "$n" 'alert shown title="Delete the resource “switch01”?"'
"$ui" alert-press 0 >/dev/null
exists "$switch"
"$ui" select "$switch_id" >/dev/null
edit "$switch"
n=$(lines)
"$ui" object-menu-run "$switch_id" "Delete Resource…" >/dev/null
wait_log "$n" 'alert shown title="“switch01” was not deleted"'
alert_has "is open in a form"
"$ui" alert-press 0 >/dev/null
exists "$switch"
"$ui" object-cancel >/dev/null

echo "== 7. delete a space with its folder"
n=$(lines)
"$ui" object-menu-run "$office_id" "Delete Space…" >/dev/null
wait_log "$n" 'alert shown title="Delete the space “Example office”?"'
alert_has "It goes with everything in it:"
alert_has "Resources:"
"$ui" snapshot delete-space >/dev/null
"$ui" alert-press 1 >/dev/null
wait_log "$n" 'object deleted name="Example office" kind=space'
missing "spaces/office"
n=$(lines)
"$ui" undo >/dev/null
wait_log "$n" 'object deletion undone name="Example office"'
same_as_fixture "spaces/office"

echo "== 8. in a .leyline file"
stop_app
rm -f "$file"
(cd "$ws" && zip -q -0 -X -D -r "$file" . -x '*.DS_Store')
"$ui" launch -AppleLanguages "(en)" --logins-state "$no_logins" --file-store "$store" --drafts "$drafts" --open "$file" --select "$office_id"
n=$(lines)
"$ui" object-menu-run "$office_id" "Delete Space…" >/dev/null
wait_log "$n" 'alert shown title="Delete the space “Example office”?"'
alert_has "gone for good"
"$ui" alert-press 1 >/dev/null
wait_log "$n" 'object deleted name="Example office" kind=space'
[ -z "$(entry "$file" spaces/office/space.yml)" ] || fail "the space is still in the file"
n=$(lines)
"$ui" undo >/dev/null
wait_log "$n" 'object deletion undone name="Example office"'
[ -n "$(entry "$file" spaces/office/space.yml)" ] || fail "Undo did not bring the space back into the file"

echo "PASS: locations and deletion"
