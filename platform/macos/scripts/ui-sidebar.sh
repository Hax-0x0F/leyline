#!/bin/sh
# Drives the Debug app through connecting from the sidebar (issue #99), on
# a copy of the example workspace in .build/ui/sidebar-test-<lang>, with a
# resource of two VNC entries (which ask before anything opens, so nothing
# connects) and enough resources to scroll:
#
#   1. hovering router01 shows a button for each entry that opens (SSH,
#      WebFig), each with a label and a help tag; nothing else shows them;
#   2. the selected row shows its buttons too;
#   3. the context menu's Connect With lists all four entries;
#   4. a double click opens the first entry the first time, a button opens
#      the second, the next double click opens the second, and Connect With
#      opens the first again: each is the last entry kept in local state;
#   5. hovering rows and scrolling move no row (.baseline/layout_diff.py).
#
#   ui-sidebar.sh [en|pl]   the interface language, en by default
#
# The pointer is not moved: `sidebar-hover` shows the buttons as the pointer
# over a row would, and `sidebar-open` takes the path of a double click and
# Return. The menu itself is not opened on screen. Needs a logged-in session
# (scripts/check-ui-env.sh) and the Debug app (run.sh --debug --build-only).
# It never opens a real workspace. Run it under the shared lock:
# lockf -t 3600 /tmp/leyline-gui.lock platform/macos/scripts/ui-sidebar.sh
set -eu
lang="${1:-en}"
case "$lang" in en | pl) ;; *) echo "usage: ui-sidebar.sh [en|pl]" >&2; exit 2 ;; esac
here="$(cd "$(dirname "$0")/.." && pwd -P)"
root="$(cd "$here/../.." && pwd -P)"
ui="$here/scripts/ui.sh"
log="$here/.build/ui/bridge.log"
test_dir="$here/.build/ui/sidebar-test-$lang"
ws="$test_dir/workspace"
fixture="$here/fixtures/example-workspace"
# A path to no file: logins use an empty store in memory, never the
# person's keychain (DebugBridge, --logins-state).
no_logins="$test_dir/no-logins-state.json"
lab_id="eeeeeeee-0000-4000-8000-000000000010"
router_id="eeeeeeee-0000-4000-8000-000000000020"
server_id="eeeeeeee-0000-4000-8000-000000000022"
screens_id="eeeeeeee-0000-4000-8000-0000000000e2"
many_id="eeeeeeee-0000-4000-8000-0000000000e4"
flaky_id="eeeeeeee-0000-4000-8000-0000000000e5"

# An interface string in the language of the run, by its English key
# (scripts/xc_text.py).
T() { python3 -I "$here/scripts/xc_text.py" "$lang" "$@" || exit 1; }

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

# The rows that show their buttons, as JSON: {name: [id|label|help, …]}.
buttons() { "$ui" sidebar-buttons | sed -n 's/^.*sidebar buttons rows=//p' | tail -n 1; }

# The VNC question: checks that it names the port, then presses Open in
# Screen Sharing. The app runs with --no-external-apps, so only the link is
# logged. Leyline keeps the entry as the last one after this yes.
open_vnc() {
  host="${4:-192.0.2.70}"
  wait_log "$1" "alert shown"
  "$ui" alert >"$test_dir/alert.txt"
  grep -qF "$host:$2" "$test_dir/alert.txt" || fail "the question does not name $host:$2"
  [ -n "${3:-}" ] && "$ui" snapshot "$3" --window | tail -n 1
  "$ui" alert-press 0 >/dev/null
  wait_log "$1" "vnc open url=vnc://$host:$2"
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
cat >"$ws/spaces/lab/resources/screens.yml" <<EOF
schema: leyline/v0
kind: resource
id: $screens_id
name: screens
type: device
address: 192.0.2.70
access:
  - id: first
    protocol: vnc
    port: 5901
  - id: second
    protocol: vnc
    port: 5902
EOF
# Five entries that all open: too many buttons for a narrow sidebar.
cat >"$ws/spaces/lab/resources/many.yml" <<EOF
schema: leyline/v0
kind: resource
id: $many_id
name: serwer01
type: device
address: 192.0.2.72
access:
  - id: a
    protocol: ssh
  - id: b
    protocol: sftp
  - id: c
    protocol: telnet
  - id: d
    protocol: vnc
    port: 5901
  - id: e
    protocol: rdp
EOF
# A screen that opens, and an SSH entry on a closed port: a refused attempt
# must not become the entry that the next double click opens. Two SSH
# entries too, for the Log In As… submenu.
cat >"$ws/spaces/lab/resources/flaky.yml" <<EOF
schema: leyline/v0
kind: resource
id: $flaky_id
name: flaky
type: device
address: 127.0.0.1
access:
  - id: screen
    protocol: vnc
    port: 5900
  - id: closed
    protocol: ssh
    port: 1
  - id: closed2
    protocol: ssh
    port: 1
EOF
# Enough rows to scroll, each with two entries.
for n in 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29; do
  cat >"$ws/spaces/lab/resources/rack-$n.yml" <<EOF
schema: leyline/v0
kind: resource
id: eeeeeeee-0000-4000-8000-0000000001$n
name: rack-$n
type: device
address: 192.0.2.1$n
access:
  - id: ssh
    protocol: ssh
  - id: web
    protocol: web
    url: https://rack-$n.example.com/
EOF
done
"$ui" launch -AppleLanguages "($lang)" --appearance light --logins-state "$no_logins" --ssh-state-dir "$test_dir/ssh-state" \
  --no-external-apps --open "$ws" --select "$lab_id"

echo "== 1. buttons on hover"
"$ui" sidebar-hover "$router_id" >/dev/null
connect_ssh="$(T 'Connect %@' SSH)"
buttons | python3 -I -c '
import json, sys
rows = json.loads(sys.stdin.read())
want = [
    "ssh|" + sys.argv[1] + "|SSH · 192.0.2.1:22",
    "panel|" + sys.argv[2] + "|WebFig · https://router01.lab.example.com/",
]
if list(rows) != ["router01"] or rows["router01"] != want:
    sys.exit("buttons: %r, expected router01: %r" % (rows, want))
' "$connect_ssh" "$(T 'Connect %@' WebFig)" || fail "router01's buttons are not SSH and WebFig with their labels and help tags"
# VoiceOver reads each by its label.
"$ui" ax tree 12 >"$test_dir/ax.txt"
grep -F "sidebar.access.$router_id.ssh" "$test_dir/ax.txt" | grep -qF "$connect_ssh" ||
  fail "the SSH button has no label in the accessibility tree"
"$ui" snapshot "sidebar-$lang-hover" --window | tail -n 1
"$ui" sidebar-hover none >/dev/null
[ "$(buttons)" = "{}" ] || fail "a row shows buttons without hover or selection"

echo "== 2. buttons on the selected row"
"$ui" select "$server_id" >/dev/null
buttons | grep -q '"server01"' || fail "the selected row shows no buttons"
"$ui" snapshot "sidebar-$lang-selected" --window | tail -n 1
"$ui" sidebar-hover "$router_id" >/dev/null
"$ui" appearance dark >/dev/null
"$ui" snapshot "sidebar-$lang-dark" --window | tail -n 1
"$ui" appearance light >/dev/null
"$ui" sidebar-hover none >/dev/null

echo "== 3. Connect With"
menu="$("$ui" sidebar-menu "$router_id")"
echo "$menu" | grep -qF "\"$(T 'Connect With')\"" || fail "router01's menu has no Connect With"
echo "$menu" | grep -q 'connectWith=\["SSH", "WinBox", "WebFig", "RouterOS API"\]' || fail "Connect With does not list every entry: $menu"

echo "== 4. a double click opens the entry opened last"
n=$(lines)
"$ui" sidebar-open "$screens_id" >/dev/null
wait_log "$n" "open resource access=first last=-"
open_vnc "$n" 5901
wait_log "$n" "last access remembered access=first saved=true"
"$ui" sidebar-hover "$screens_id" >/dev/null
"$ui" snapshot "sidebar-$lang-screens-hover" --window | tail -n 1
n=$(lines)
"$ui" sidebar-press "$screens_id" second >/dev/null
wait_log "$n" "sidebar access button access=second"
open_vnc "$n" 5902
wait_log "$n" "last access remembered access=second saved=true"
n=$(lines)
"$ui" sidebar-open "$screens_id" >/dev/null
wait_log "$n" "open resource access=second last=second"
open_vnc "$n" 5902 "sidebar-$lang-double-click-last"
n=$(lines)
"$ui" sidebar-menu-run "$screens_id" first >/dev/null
open_vnc "$n" 5901
wait_log "$n" "last access remembered access=first saved=true"
n=$(lines)
"$ui" sidebar-open "$screens_id" >/dev/null
wait_log "$n" "open resource access=first last=first"
open_vnc "$n" 5901

echo "== 4b. Cancel at the VNC question keeps the last entry as it was"
n=$(lines)
"$ui" sidebar-press "$screens_id" second >/dev/null
wait_log "$n" "alert shown"
"$ui" alert-press 1 >/dev/null
sleep 1
tail -n +"$((n + 1))" "$log" | grep -q "last access remembered access=second" && fail "a cancelled VNC question was remembered"
n=$(lines)
"$ui" sidebar-open "$screens_id" >/dev/null
wait_log "$n" "open resource access=first last=first"
open_vnc "$n" 5901

echo "== 4c. a refused attempt is not the entry opened last"
# The screen entry is the one opened last; then the SSH entry on a closed port fails.
"$ui" select "$flaky_id" >/dev/null
"$ui" sidebar-hover "$flaky_id" >/dev/null
n=$(lines)
"$ui" sidebar-press "$flaky_id" screen >/dev/null
wait_log "$n" "alert shown"
"$ui" alert-press 0 >/dev/null
wait_log "$n" "last access remembered access=screen saved=true"
n=$(lines)
"$ui" sidebar-press "$flaky_id" closed >/dev/null
wait_log "$n" "ssh tab opened access=closed"
wait_log "$n" "ssh state state=stopped"
state="$("$ui" ssh-state)"
echo "$state" | grep -qF "$(T 'The device at %@ answered and refused the connection. The port may be wrong, or the service is down. Leyline did not connect.' '127.0.0.1:1')" ||
  fail "a closed port is not described as a refusal: $state"
echo "$state" | grep -qi "check that the device is on\|sprawdź, czy urządzenie" && fail "a refused port is described as an unreachable device: $state"
"$ui" snapshot "sidebar-$lang-closed-port" --window | tail -n 1
# The tab is not connected: the error as text, Reconnect and Close.
"$ui" ax tree 40 >"$test_dir/ax.txt"
for id in session.name session.address session.error session.connect session.close; do
  grep -qF "id=$id" "$test_dir/ax.txt" || fail "the tab that did not connect has no $id"
done
tail -n +"$((n + 1))" "$log" | grep -q "last access remembered access=closed" && fail "the refused attempt was remembered"
"$ui" close-tab >/dev/null
n=$(lines)
"$ui" sidebar-open "$flaky_id" >/dev/null
wait_log "$n" "open resource access=screen last=screen"
wait_log "$n" "alert shown"
"$ui" alert-press 1 >/dev/null

echo "== 4c2. one preview tab, and selecting never connects"
"$ui" select "$server_id" >/dev/null
tabs="$("$ui" groups)"
n=$(lines)
"$ui" select "$router_id" >/dev/null
sleep 1
now="$("$ui" groups)"
[ "$(echo "$tabs" | grep -o ', ' | wc -l)" = "$(echo "$now" | grep -o ', ' | wc -l)" ] ||
  fail "selecting another resource added a tab: $tabs then $now"
tail -n +"$((n + 1))" "$log" | grep -q -e "tab opened" -e "open resource access" && fail "selecting a resource connected"
# Command-I opens the form in a sheet.
n=$(lines)
"$ui" object-command-i >/dev/null
wait_log "$n" "object editing path=\"spaces/lab/resources/router01.yml\""
"$ui" ax tree 6 | grep -qF "id=object.sheet" || fail "Command-I did not open the form in a sheet"
"$ui" object-cancel >/dev/null

echo "== 4d. a narrow sidebar keeps the name and shows one button"
restore_width="$("$ui" sidebar-width current | sed -n 's/^.*sidebar width=//p' | tail -n 1)"
"$ui" sidebar-width 420 >/dev/null
"$ui" select "$many_id" >/dev/null
"$ui" sidebar-hover "$many_id" >/dev/null
fit="$("$ui" sidebar-fit "$many_id" | sed -n 's/^.*sidebar fit //p' | tail -n 1)"
echo "$fit" | grep -q '^serwer01|.*|expanded$' || fail "a wide sidebar does not show five buttons: $fit"
buttons | python3 -I -c '
import json, sys
rows = json.loads(sys.stdin.read())
if len(rows.get("serwer01", [])) != 5:
    sys.exit("buttons: %r, expected five for serwer01" % (rows,))
' || fail "a wide row does not show a button for each of the five entries"
"$ui" sidebar-width 200 >/dev/null
fit="$("$ui" sidebar-fit "$many_id" | sed -n 's/^.*sidebar fit //p' | tail -n 1)"
echo "$fit" | grep -q '^serwer01|.*|compact$' || fail "a narrow sidebar does not show one button: $fit"
shown="$(echo "$fit" | cut -d'|' -f2)"
needed="$(echo "$fit" | cut -d'|' -f3)"
[ "$shown" -ge "$needed" ] || fail "the name is cut in a narrow row: $fit"
buttons | python3 -I -c '
import json, sys
rows = json.loads(sys.stdin.read())
got = rows.get("serwer01")
if not got or len(got) != 1 or not got[0].startswith("connectWith|" + sys.argv[1] + "|"):
    sys.exit("buttons: %r, expected one Connect With button for serwer01" % (rows,))
' "$(T 'Connect With')" || fail "a narrow row does not show the one Connect With button"
"$ui" ax tree 12 >"$test_dir/ax.txt"
grep -qF "sidebar.access.$many_id.connectWith" "$test_dir/ax.txt" || fail "the one button is not in the accessibility tree"
"$ui" sidebar-compact-menu "$many_id" | grep -qF 'items=["access.a", "access.b", "access.c", "access.d", "access.e"]' ||
  fail "the one button's menu does not list the five entries"
"$ui" snapshot "sidebar-$lang-narrow" --window | tail -n 1
n=$(lines)
"$ui" sidebar-press "$many_id" d >/dev/null
open_vnc "$n" 5901 "" 192.0.2.72
"$ui" sidebar-width "${restore_width:-260}" >/dev/null

echo "== 4e. Log In As… of several entries is one submenu"
menu="$("$ui" sidebar-menu "$flaky_id")"
echo "$menu" | grep -qF "\"$(T 'Log In As…')\"" || fail "flaky's menu has no Log In As…: $menu"
[ "$(echo "$menu" | grep -oF "$(T 'Log In As…')" | wc -l | tr -d ' ')" = 1 ] ||
  fail "Log In As… is not one item in the top level of the menu: $menu"

echo "== 5. layout while hovering and scrolling"
layout="$test_dir/layout.log"
# From the top, hovering rows on screen: a pointer never scrolls the list.
"$ui" sidebar-scroll -100000 >/dev/null
n=$(lines)
"$ui" sidebar-hover none >/dev/null
"$ui" sidebar-layout start "no hover" >/dev/null
for id in eeeeeeee-0000-4000-8000-000000000110 eeeeeeee-0000-4000-8000-000000000111 eeeeeeee-0000-4000-8000-000000000113 "$router_id"; do
  "$ui" sidebar-hover "$id" >/dev/null
  "$ui" sidebar-layout type "hover $id" >/dev/null
done
"$ui" sidebar-hover none >/dev/null
"$ui" sidebar-layout type "no hover again" >/dev/null
"$ui" sidebar-hover eeeeeeee-0000-4000-8000-000000000112 >/dev/null
for step in 1 2 3 4; do
  "$ui" sidebar-scroll 60 >/dev/null
  "$ui" sidebar-layout scroll "down $step" >/dev/null
done
for step in 1 2; do
  "$ui" sidebar-scroll -90 >/dev/null
  "$ui" sidebar-layout scroll "up $step" >/dev/null
done
tail -n +"$((n + 1))" "$log" | grep "LAYOUT " >"$layout"
python3 -I "$root/.baseline/layout_diff.py" "$layout" || fail "the sidebar's layout moved (see $layout)"
"$ui" snapshot "sidebar-$lang-scrolled" --window | tail -n 1

"$ui" quit >/dev/null 2>&1 || stop_app
echo "PASS: connecting from the sidebar ($lang)"
