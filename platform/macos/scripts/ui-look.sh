#!/bin/sh
# Shows the main window's look (ADR 0033, sections 1, 3, 4, 5 and 8) on a
# synthetic workspace, a copy of the example with a location of 40 resources
# in several categories, colours, a description, and a note with a
# four-column table and an HTML comment. It saves snapshots of the sidebar,
# a location's table, a resource's details and edit sheet, the note, a
# Telnet session, a session that failed and Settings, in light and dark.
#
#   ui-look.sh [en|pl]   the interface language, en by default
#
# Reachability results are injected (`reachability`): the loops reach
# loopback only, which the core never checks. The Telnet session goes to a
# server of this script on 127.0.0.1. Needs a logged-in session
# (scripts/check-ui-env.sh) and the Debug app (run.sh --debug --build-only).
# It never opens a real workspace. Run it under the shared lock:
# lockf -t 3600 /tmp/leyline-gui.lock platform/macos/scripts/ui-look.sh
set -eu
lang="${1:-en}"
case "$lang" in en | pl) ;; *) echo "usage: ui-look.sh [en|pl]" >&2; exit 2 ;; esac
here="$(cd "$(dirname "$0")/.." && pwd -P)"
ui="$here/scripts/ui.sh"
log="$here/.build/ui/bridge.log"
test_dir="$here/.build/ui/look-test-$lang"
ws="$test_dir/workspace"
fixture="$here/fixtures/example-workspace"
# A path to no file: logins use an empty store in memory, never the
# person's keychain (DebugBridge, --logins-state).
no_logins="$test_dir/no-logins-state.json"
port=$((20000 + $$ % 20000))
lab_id="eeeeeeee-0000-4000-8000-000000000010"
rack_id="eeeeeeee-0000-4000-8000-0000000a0000"

T() { python3 -I "$here/scripts/xc_text.py" "$lang" "$@" || exit 1; }
rid() { printf 'eeeeeeee-0000-4000-8000-0000000b%04d' "$1"; }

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
wait_state() {
  i=0
  while [ $i -lt 100 ]; do
    if "$ui" ssh-state | grep -q -- "state=$1"; then return 0; fi
    sleep 0.2
    i=$((i + 1))
  done
  "$ui" ssh-state >&2 || true
  fail "the session never reached state $1"
}

# Ends this checkout's Debug app: a plain quit asks first while the Telnet
# session is open, so it may not end.
stop_app() {
  "$ui" quit >/dev/null 2>&1 || true
  sleep 1
  tool="$here/.build/ui/uitool"
  if [ -x "$tool" ] && pid="$("$tool" pid "$here/.build/Leyline Debug.app")"; then
    kill "$pid"
    sleep 1
  fi
}

server_pid=""
cleanup() {
  stop_app
  [ -z "$server_pid" ] || kill "$server_pid" 2>/dev/null || true
}
trap cleanup EXIT

stop_app
rm -rf "$test_dir"
mkdir -p "$ws"
cp -R "$fixture/." "$ws/"
mkdir -p "$ws/spaces/lab/locations" "$ws/spaces/lab/notes"
cat >"$ws/spaces/lab/locations/rack-room.yml" <<END
schema: leyline/v0
kind: location
id: $rack_id
name: Rack room
description: The two racks by the north wall.
colour: purple
END

# 40 resources: name, category, colour or "-".
kinds="router switch firewall access-point server vm nas camera recorder phone ups printer website other"
colours="- red - orange - yellow - green - blue - grey"
i=0
while [ $i -lt 40 ]; do
  i=$((i + 1))
  kind="$(echo "$kinds" | cut -d' ' -f$(((i - 1) % 14 + 1)))"
  colour="$(echo "$colours" | cut -d' ' -f$(((i - 1) % 12 + 1)))"
  n="$(printf '%02d' $i)"
  {
    echo "schema: leyline/v0"
    echo "kind: resource"
    echo "id: $(rid $i)"
    echo "name: $kind-$n"
    echo "type: device"
    [ "$kind" = other ] || echo "category: $kind"
    [ "$colour" = - ] || echo "colour: $colour"
    [ $i -ne 1 ] || echo "description: Edge router of the rack. It carries the uplink to the internet and the VPN for people who work from home."
    echo "location: $rack_id"
    echo "address: 192.0.2.$((100 + i))"
    echo "access:"
    echo "  - id: ssh"
    echo "    protocol: ssh"
    echo "    login: {account: personal, slot: admin}"
  } >"$ws/spaces/lab/resources/$kind-$n.yml"
done
cat >"$ws/spaces/lab/resources/console.yml" <<END
schema: leyline/v0
kind: resource
id: $(rid 41)
name: console
type: device
category: server
colour: green
description: A synthetic console server on this computer.
address: 127.0.0.1
macs: ["02:00:00:00:00:01"]
access:
  - id: telnet
    protocol: telnet
    port: $port
    route: eeeeeeee-0000-4000-8000-000000000013
  - id: closed
    protocol: ssh
    port: 1
    route: eeeeeeee-0000-4000-8000-000000000013
END
cat >"$ws/spaces/lab/notes/rack-cabling.md" <<END
# Rack cabling

<!-- Ask before changing this table: it is not for readers. -->

| Port | Device | Cable | What it is for |
|---|---|---|---|
| 1 | router-01 | blue | The uplink to the internet provider, which must stay in this port, because the provider's technician labelled the cable and the router's configuration names the port by number. |
| 2 | switch-02 | grey | Trunk to the second rack |
| 3 | access-point-04 | yellow | Power over Ethernet for the access point in the hall |

See the first router's notes before moving a cable.
END
python3 -I -c '
import socket, sys
s = socket.socket()
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("127.0.0.1", int(sys.argv[1])))
s.listen(4)
open_ones = []
while True:
    c, _ = s.accept()
    c.sendall(b"Synthetic console\r\nlab$ ")
    open_ones.append(c)
' "$port" &
server_pid=$!

"$ui" launch -AppleLanguages "($lang)" --open "$ws" --logins-state "$no_logins" >/dev/null
"$ui" ssh-resize 1280 860 >/dev/null

# Injected results, so the three marks and a reason show.
inject() { "$ui" reachability "$(rid "$1")" "$2" >/dev/null; }

shot() {
  "$ui" snapshot "look-$1-$lang-$mode" --window | grep '^png' | tail -n 1
}

for mode in light dark; do
  "$ui" appearance "$mode" >/dev/null
  "$ui" select "$lab_id" >/dev/null
  "$ui" open overview lab spaces/lab/locations/rack-room.yml >/dev/null
  sleep 1
  inject 1 "reachable answered 22"
  inject 2 "unreachable refused 22"
  inject 3 "unknown jump"
  inject 4 "reachable answered 22"
  inject 5 "unreachable no-answer 3"
  sleep 1
  shot table
  "$ui" select "$(rid 1)" >/dev/null
  sleep 1
  shot details
  "$ui" object-edit >/dev/null
  sleep 1
  shot edit
  "$ui" object-cancel >/dev/null
  sleep 1
  "$ui" open document spaces/lab/notes/rack-cabling.md >/dev/null
  sleep 2
  shot note
  n=$(lines)
  "$ui" ssh-open spaces/lab/resources/console.yml telnet >/dev/null
  if [ "$mode" = light ]; then
    wait_log "$n" "alert shown title=\"$(T "Connect to %@ without encryption?" console)\""
    "$ui" alert-press 0 >/dev/null
  fi
  wait_state connected
  sleep 1
  shot session
  "$ui" ssh-open spaces/lab/resources/console.yml closed >/dev/null
  sleep 3
  "$ui" ssh-state
  shot session-failed
  "$ui" settings-open >/dev/null
  "$ui" settings-pane reachability >/dev/null
  sleep 1
  shot settings
  "$ui" settings-close >/dev/null
done
echo "PASS: ui-look ($lang)"
