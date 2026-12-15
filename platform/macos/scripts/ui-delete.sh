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
#   8. a resource that has a session tab open is deleted: the alert counts the
#      session, the tab stays and the app runs on, and closing the tab
#      afterwards does not crash, nor does Reconnect (the session ends at a
#      closed port of 127.0.0.1, so no server is needed; ui-delete-session.sh
#      deletes a resource whose SFTP session is connected);
#   9. in a .leyline file the alert says the files are gone for good, the
#      deletion is one save, and Undo brings the space back;
#  10. a space that a jump route of another space goes through: the alert
#      names the route and its space apart, the route's file goes, the other
#      space's resource loses its route, the workspace has no new error, and
#      Undo puts all of it back, in a folder and in a .leyline file.
#
#   ui-delete.sh [en|pl]   the interface language, en by default
#
# What it does not drive: that a *connected* session keeps running after its
# resource is deleted: ui-delete-session.sh does that, with a server. Step 8
# uses a session that could not connect, so it shows that the tab stays, that
# the alert counts it and that Reconnect and closing it are safe; a unit test
# covers the same with a fake (aSessionTabKeepsRunningAndTheAlertCountsIt).
#
# Files go to the real Trash of this login session: they are synthetic, and
# the script lists where they landed. Needs a logged-in session
# (scripts/check-ui-env.sh) and the Debug app (run.sh --debug --build-only).
# It never opens a real workspace, and never runs in herdr.
set -eu
lang="${1:-en}"
case "$lang" in en | pl) ;; *) echo "usage: ui-delete.sh [en|pl]" >&2; exit 2 ;; esac
here="$(cd "$(dirname "$0")/.." && pwd -P)"
ui="$here/scripts/ui.sh"
log="$here/.build/ui/bridge.log"
test_dir="$here/.build/ui/delete-test-$lang"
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

# An interface string in the language of the run, by its English key
# (scripts/xc_text.py); %@ in the key takes the next argument.
T() { python3 -I "$here/scripts/xc_text.py" "$lang" "$@" || exit 1; }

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
"$ui" launch -AppleLanguages "($lang)" --logins-state "$no_logins" --open "$ws" --select "$lab_id"

echo "== 1. a new location from the File menu"
"$ui" object-validate new-location | grep -q "enabled=true" || fail "New Location… is not enabled"
n=$(lines)
"$ui" object-new-location >/dev/null
wait_log "$n" "alert shown title=\"$(T 'New Location')\""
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
"$ui" object-menu "$rack_id" | grep -qF "\"$(T 'Delete Location…')\"" || fail "the location's menu has no Delete Location…"
"$ui" object-menu "$lab_id" | grep -qF "\"$(T 'New Location…')\"" || fail "the space's menu has no New Location…"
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
wait_log "$n" "alert shown title=\"$(T 'New Location')\""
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
"$ui" object-menu-run "$rack_id" "$(T 'Delete Location…')" >/dev/null
wait_log "$n" "alert shown title=\"$(T 'Delete the location “%@”?' Rack)\""
alert_has "$(T 'Resources and networks that lose their location: %lld' --prefix)"
alert_has "$(T 'The files are moved to the Trash. Undo puts them back.')"
"$ui" snapshot delete-location >/dev/null
"$ui" alert | grep -qF "buttons=[\"$(T 'Cancel')\", \"$(T 'Delete')\"]" || fail "the alert's buttons are not Cancel and Delete"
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
wait_log "$n" "alert shown title=\"$(T 'Delete the resource “%@”?' nas01)\""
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
"$ui" object-menu-run "$switch_id" "$(T 'Delete Resource…')" >/dev/null
wait_log "$n" "alert shown title=\"$(T 'Delete the resource “%@”?' switch01)\""
"$ui" alert-press 0 >/dev/null
exists "$switch"
"$ui" select "$switch_id" >/dev/null
edit "$switch"
n=$(lines)
"$ui" object-menu-run "$switch_id" "$(T 'Delete Resource…')" >/dev/null
wait_log "$n" "alert shown title=\"$(T '“%@” was not deleted' switch01)\""
alert_has "$(T '“%@” is open in a form. Save or cancel the form first.' switch01)"
"$ui" alert-press 0 >/dev/null
exists "$switch"
"$ui" object-cancel >/dev/null

echo "== 7. delete a space with its folder"
n=$(lines)
"$ui" object-menu-run "$office_id" "$(T 'Delete Space…')" >/dev/null
wait_log "$n" "alert shown title=\"$(T 'Delete the space “%@”?' 'Example office')\""
alert_has "$(T 'It goes with everything in it:')"
alert_has "$(T 'Resources: %lld' --prefix)"
"$ui" snapshot delete-space >/dev/null
"$ui" alert-press 1 >/dev/null
wait_log "$n" 'object deleted name="Example office" kind=space'
missing "spaces/office"
n=$(lines)
"$ui" undo >/dev/null
wait_log "$n" 'object deletion undone name="Example office"'
same_as_fixture "spaces/office"

echo "== 8. a resource with a session tab open"
stop_app
# A resource whose SSH access ends at a closed port of this Mac: the tab is a
# session tab, in the state "cannot be reached".
cat >"$ws/spaces/lab/resources/probe01.yml" <<'EOF'
schema: leyline/v0
kind: resource
id: eeeeeeee-0000-4000-8000-0000000000e1
name: probe01
type: device
address: 127.0.0.1
access:
  - id: ssh
    protocol: ssh
    port: 1
EOF
probe="spaces/lab/resources/probe01.yml"
probe_id="eeeeeeee-0000-4000-8000-0000000000e1"
"$ui" launch -AppleLanguages "($lang)" --logins-state "$no_logins" --ssh-state-dir "$test_dir/ssh-state" --no-external-apps --open "$ws" --select "$lab_id"
"$ui" ssh-open "$probe" ssh >/dev/null
i=0
until "$ui" groups | grep -q "session:probe01"; do
  i=$((i + 1))
  [ $i -lt 50 ] || fail "no session tab of probe01"
  sleep 0.2
done
n=$(lines)
"$ui" object-menu-run "$probe_id" "$(T 'Delete Resource…')" >/dev/null
wait_log "$n" "alert shown title=\"$(T 'Delete the resource “%@”?' probe01)\""
alert_has "$(T 'Open sessions: %lld. They keep running until you close them.' 1)"
"$ui" snapshot "delete-resource-session-$lang" --window | tail -n 1
"$ui" alert-press 1 >/dev/null
wait_log "$n" 'object deleted name="probe01" kind=resource'
missing "$probe"
"$ui" groups | grep -q "session:probe01" || fail "the session tab went with its resource"
"$ui" state >/dev/null || fail "the app does not answer after the deletion"
if "$ui" sidebar-tree | grep -q "probe01"; then fail "the sidebar still has probe01"; fi
# Reconnect on the tab of a resource that is gone must not crash the app.
"$ui" ssh-reconnect >/dev/null 2>&1 || true
sleep 2
"$ui" state >/dev/null || fail "the app does not answer after Reconnect on a deleted resource"
"$ui" groups | grep -q "session:probe01" || fail "the session tab went after Reconnect"
"$ui" close-tab >/dev/null
i=0
while "$ui" groups | grep -q "session:probe01"; do
  i=$((i + 1))
  [ $i -lt 50 ] || fail "the session tab did not close"
  sleep 0.2
done
"$ui" state >/dev/null || fail "the app does not answer after the session tab closed"

echo "== 9. in a .leyline file"
stop_app
rm -f "$ws/$probe"
rm -f "$file"
(cd "$ws" && zip -q -0 -X -D -r "$file" . -x '*.DS_Store')
"$ui" launch -AppleLanguages "($lang)" --logins-state "$no_logins" --file-store "$store" --drafts "$drafts" --open "$file" --select "$office_id"
n=$(lines)
"$ui" object-menu-run "$office_id" "$(T 'Delete Space…')" >/dev/null
wait_log "$n" "alert shown title=\"$(T 'Delete the space “%@”?' 'Example office')\""
alert_has "$(T 'They are gone for good: a .leyline file has no Trash. Undo brings them back, but only while Leyline stays open.')"
"$ui" alert-press 1 >/dev/null
wait_log "$n" 'object deleted name="Example office" kind=space'
[ -z "$(entry "$file" spaces/office/space.yml)" ] || fail "the space is still in the file"
n=$(lines)
"$ui" undo >/dev/null
wait_log "$n" 'object deletion undone name="Example office"'
[ -n "$(entry "$file" spaces/office/space.yml)" ] || fail "Undo did not bring the space back into the file"

echo "== 10. a space that a jump route of another space goes through"
# The office has a jump route through the lab's server01 and a resource that
# is reached through it. Deleting the lab removes the route's file with the
# lab's folder, clears the resource's route, and Undo puts all three back.
cli="$here/../../core/target/debug/leyline"
if [ ! -x "$cli" ]; then
  (cd "$here/../../core" && cargo build -q --locked -p leyline-cli) || fail "cannot build the command line tool"
fi
cross_orig="$test_dir/cross-original"
via_lab="spaces/office/routes/via-lab.yml"
db01="spaces/office/resources/db01.yml"
via_name="Through the lab server"
stop_app
rm -rf "$cross_orig" "$ws"
mkdir -p "$cross_orig"
cp -R "$fixture/." "$cross_orig/"
cat >"$cross_orig/$via_lab" <<'EOF'
schema: leyline/v0
kind: route
id: eeeeeeee-0000-4000-8000-000000000090
name: Through the lab server
type: jump
jump: {space: eeeeeeee-0000-4000-8000-000000000010, resource: eeeeeeee-0000-4000-8000-000000000022, access: ssh}
EOF
cat >"$cross_orig/$db01" <<'EOF'
schema: leyline/v0
kind: resource
id: eeeeeeee-0000-4000-8000-000000000091
name: db01
type: device
address: 192.0.2.70
access:
  - id: ssh
    protocol: ssh
    route: eeeeeeee-0000-4000-8000-000000000090
EOF
"$cli" check "$cross_orig" >/dev/null || fail "the workspace with the cross-space route does not pass its check"
cp -R "$cross_orig" "$ws"
"$ui" launch -AppleLanguages "($lang)" --logins-state "$no_logins" --open "$ws" --select "$lab_id"
exists "$via_lab"
n=$(lines)
"$ui" object-menu-run "$lab_id" "$(T 'Delete Space…')" >/dev/null
wait_log "$n" "alert shown title=\"$(T 'Delete the space “%@”?' 'Home lab')\""
alert_has "$(T 'Jump routes of other spaces that go with it: %@' --prefix)"
alert_has "$(T '%1$@ in the space %2$@' "$via_name" 'Example office')"
"$ui" snapshot "delete-space-jump-$lang" --window | tail -n 1
"$ui" alert-press 1 >/dev/null
wait_log "$n" 'object deleted name="Home lab" kind=space'
missing "spaces/lab"
missing "$via_lab"
exists "$db01"
lacks "$db01" "route"
"$cli" check "$ws" >/dev/null || fail "the workspace has an error after the deletion"
n=$(lines)
"$ui" undo >/dev/null
wait_log "$n" 'object deletion undone name="Home lab"'
diff -r "$cross_orig" "$ws" >/dev/null || fail "the folder is not as it was after Undo"
"$cli" check "$ws" >/dev/null || fail "the workspace has an error after Undo"

echo "== 10b. the same in a .leyline file"
stop_app
rm -f "$file"
(cd "$cross_orig" && zip -q -0 -X -D -r "$file" . -x '*.DS_Store')
route_before="$(entry "$file" "$via_lab")"
db_before="$(entry "$file" "$db01")"
[ -n "$route_before" ] && [ -n "$db_before" ] || fail "the file lacks the route or db01"
"$ui" launch -AppleLanguages "($lang)" --logins-state "$no_logins" --file-store "$store" --drafts "$drafts" --open "$file" --select "$lab_id"
n=$(lines)
"$ui" object-menu-run "$lab_id" "$(T 'Delete Space…')" >/dev/null
wait_log "$n" "alert shown title=\"$(T 'Delete the space “%@”?' 'Home lab')\""
alert_has "$(T '%1$@ in the space %2$@' "$via_name" 'Example office')"
alert_has "$(T 'They are gone for good: a .leyline file has no Trash. Undo brings them back, but only while Leyline stays open.')"
"$ui" alert-press 1 >/dev/null
wait_log "$n" 'object deleted name="Home lab" kind=space'
[ -z "$(entry "$file" spaces/lab/space.yml)" ] || fail "the lab is still in the file"
[ -z "$(entry "$file" "$via_lab")" ] || fail "the route is still in the file"
if entry "$file" "$db01" | grep -q "route"; then fail "db01 still has a route"; fi
"$cli" check "$file" >/dev/null || fail "the file has an error after the deletion"
n=$(lines)
"$ui" undo >/dev/null
wait_log "$n" 'object deletion undone name="Home lab"'
[ "$(entry "$file" "$via_lab")" = "$route_before" ] || fail "the route is not as it was after Undo"
[ "$(entry "$file" "$db01")" = "$db_before" ] || fail "db01 is not as it was after Undo"
[ -n "$(entry "$file" spaces/lab/space.yml)" ] || fail "Undo did not bring the lab back into the file"
"$cli" check "$file" >/dev/null || fail "the file has an error after Undo"

echo "PASS: locations and deletion"
