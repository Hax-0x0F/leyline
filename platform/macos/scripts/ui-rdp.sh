#!/bin/sh
# Drives the Debug app through the RDP tab with the stand-in helper
# (Tests/LeylineRDPTestHelper), which speaks the real helper's protocol
# without FreeRDP, so no RDP server and no network beyond 127.0.0.1 are
# needed. A listener on 127.0.0.1 takes the TCP connections that the app
# opens before it starts the helper; it reads and sends nothing.
#
# In light and dark appearance, in English and Polish, each run:
#   1. opens an RDP entry: the first-use question with both fingerprints,
#      no login before Trust and Connect, then the core's picker, a password
#      typed in Leyline for this connection only, and the session connected,
#      with the desktop at the tab's size;
#   2. a link lost in the first seconds comes back without a question, with
#      the password typed in step 1 and no new prompt for it;
#   3. a link lost later asks first (the reconnect prompt), and Reconnect
#      brings it back, again without a password prompt;
#   4. the switches are off by default; the clipboard and a folder turned on
#      for the next connection are shown in the bar, and Stop Sharing turns
#      both off for the rest of the session;
#   5. a changed server identity: a hard stop that shows both keys, with
#      no password asked for;
#   6. the typed password is never in the bridge's log;
#   7. a server that sends the session to another server: no socket and
#      no password go there, and the bar says why.
# The first run also checks that the desktop follows the window's size.
#
# Screenshots for a design review go to .build/ui/snapshots, named
# rdp-<step>-<appearance>-<language>-window-<id>.png.
#
# It launches only through ui.sh launch (the guard of ADR 0027), with
# synthetic data under .build/ui and $TMPDIR/leyline-ui-rdp.*, local state in
# memory, and may approve the sheets it opens. Needs a logged-in session
# (scripts/check-ui-env.sh) and the Debug app (run.sh --debug --build-only).
set -eu
here="$(cd "$(dirname "$0")/.." && pwd -P)"
ui="$here/scripts/ui.sh"
log="$here/.build/ui/bridge.log"
ws="$here/.build/ui/rdp-test/workspace"
helper="$here/.build/ui/rdp-test/helper"
share="$here/.build/ui/rdp-test/shared"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/leyline-ui-rdp.XXXXXX")"
tmp="$(cd "$tmp" && pwd -P)"
listener_pid=""
pw="synthetic-$(od -An -N6 -tx1 /dev/urandom | tr -d ' \n')"

cleanup() {
  "$ui" quit >/dev/null 2>&1 || true
  sleep 1
  tool="$here/.build/ui/uitool"
  if [ -x "$tool" ] && pid="$("$tool" pid "$here/.build/Leyline Debug.app" 2>/dev/null)"; then kill "$pid" 2>/dev/null || true; fi
  [ -z "$listener_pid" ] || kill "$listener_pid" 2>/dev/null || true
  rm -rf "$tmp" "$here/.build/ui/rdp-test"
}
trap cleanup EXIT INT TERM

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

lines() { wc -l <"$log" | tr -d ' '; }

# The width of the picture shown, in the desktop's pixels; empty without one.
desktop_width() { "$ui" rdp-state | sed -n 's/.*desktop=\([0-9]*\)x.*/\1/p'; }

wait_log() {
  from="$1"
  pattern="$2"
  i=0
  limit=$((${3:-15} * 10))
  while [ $i -lt $limit ]; do
    if tail -n +"$((from + 1))" "$log" | grep -q -- "$pattern"; then return 0; fi
    sleep 0.1
    i=$((i + 1))
  done
  fail "no log line matching '$pattern'"
}

wait_state() {
  i=0
  while [ $i -lt "$((${2:-15} * 5))" ]; do
    if "$ui" rdp-state | grep -q -- "state=$1 "; then return 0; fi
    sleep 0.2
    i=$((i + 1))
  done
  "$ui" rdp-state >&2 || true
  fail "the RDP tab never reached state $1"
}

# shot <step>: this app's windows, sheets included. It never brings the app
# to the front: a GUI loop must not take the person's focus, so the window
# may draw as inactive.
shot() {
  sleep 0.5
  "$ui" snapshot "rdp-$1-$appearance-$lang" --window | grep '^png ' | sed 's/^png //' >>"$tmp/shots"
}

echo "== setup"
(cd "$here" && swift build --product LeylineRDPTestHelper >/dev/null)
mkdir -p "$here/.build/ui/rdp-test" "$share"
cp "$(cd "$here" && swift build --show-bin-path)/LeylineRDPTestHelper" "$helper"
echo "a file the server may read" >"$share/readme.txt"

python3 -I -c '
import socket, sys
s = socket.socket()
s.bind(("127.0.0.1", 0))
s.listen(16)
print(s.getsockname()[1], flush=True)
held = []
while True:
    held.append(s.accept()[0])
' >"$tmp/port" &
listener_pid=$!
i=0
until [ -s "$tmp/port" ]; do
  i=$((i + 1))
  [ $i -lt 50 ] || fail "the listener did not start"
  sleep 0.1
done
port="$(cat "$tmp/port")"

# A synthetic workspace: two resources at the listener, so each keeps its
# own confirmed key.
mkdir -p "$ws/spaces/bench/resources"
cat >"$ws/leyline.yml" <<EOF
schema: leyline/v0
kind: workspace
id: eeeeeeee-0000-4000-8000-0000000000e0
name: RDP test
EOF
cat >"$ws/spaces/bench/space.yml" <<EOF
schema: leyline/v0
kind: space
id: eeeeeeee-0000-4000-8000-0000000000e1
name: Test bench
EOF
cat >"$ws/spaces/bench/resources/desktop.yml" <<EOF
schema: leyline/v0
kind: resource
id: eeeeeeee-0000-4000-8000-0000000000e2
name: desktop
type: device
address: 127.0.0.1
access:
  - id: rdp
    protocol: rdp
    port: $port
EOF
cat >"$ws/spaces/bench/resources/moved.yml" <<EOF
schema: leyline/v0
kind: resource
id: eeeeeeee-0000-4000-8000-0000000000e4
name: moved
type: device
address: 127.0.0.1
access:
  - id: rdp
    protocol: rdp
    port: $port
EOF
cat >"$ws/spaces/bench/resources/changed.yml" <<EOF
schema: leyline/v0
kind: resource
id: eeeeeeee-0000-4000-8000-0000000000e3
name: changed
type: device
address: 127.0.0.1
access:
  - id: rdp
    protocol: rdp
    port: $port
EOF

: >"$tmp/shots"
first=true
# Increase Contrast is not run here: the app cannot make it while the
# system's setting is off (debug-driving.md), so a person checks it.
for combo in en:light en:dark pl:light pl:dark; do
  lang="${combo%%:*}"
  appearance="${combo#*:}"
  echo "== $lang, $appearance"
  "$ui" quit >/dev/null 2>&1 || true
  sleep 1
  rm -rf "$tmp/state"
  "$ui" launch -AppleLanguages "($lang)" --open "$ws" --rdp-state-dir "$tmp/state" \
    --rdp-helper "$helper" --no-external-apps --logins-state "$tmp/no-logins-state.json" >/dev/null
  "$ui" appearance "$appearance" >/dev/null
  # A known size: the app keeps the window's size between runs, and the step
  # that narrows it needs a change of width.
  "$ui" ssh-resize 1200 800 >/dev/null

  echo "-- 1. first use, login, connected"
  n=$(lines)
  "$ui" ssh-open spaces/bench/resources/desktop.yml rdp >/dev/null
  wait_log "$n" "rdp tab opened access=rdp"
  wait_log "$n" "alert shown title="
  "$ui" alert | grep -qF "sha256/zc3N" || fail "the first-use question does not show the key's fingerprint"
  "$ui" alert | grep -qF "AB:AB:AB" || fail "the first-use question does not show the certificate's fingerprint"
  if tail -n +"$((n + 1))" "$log" | grep -q "logins step"; then fail "a login step came before the identity was trusted"; fi
  shot first-use
  "$ui" alert-press 1 >/dev/null
  wait_log "$n" "rdp event identity confirmed"
  wait_log "$n" "logins step picker reason=nothing-to-use"
  "$ui" logins-picker typed-here session "$pw" >/dev/null
  "$ui" alert-press 0 >/dev/null
  wait_state connected
  "$ui" rdp-state | grep -q "user=session " || fail "the bar does not name the user"
  "$ui" rdp-state | grep -q "desktop=-" && fail "no picture is shown"
  if [ "$first" = true ]; then
    before="$(desktop_width)"
    "$ui" ssh-resize 900 640 >/dev/null
    i=0
    # Narrower, not only another size: the window was 1200 wide.
    until w="$(desktop_width)" && [ -n "$w" ] && [ "$w" -lt "$before" ]; do
      i=$((i + 1))
      [ $i -lt 30 ] || fail "the desktop did not follow the window's size ($before, now $w)"
      sleep 0.2
    done
  fi

  echo "-- 2. a link lost in the first seconds"
  n=$(lines)
  "$ui" rdp-type lose-link >/dev/null
  wait_log "$n" "rdp event reconnect without asking"
  wait_log "$n" "rdp event reconnected"
  if tail -n +"$((n + 1))" "$log" | grep -q "alert shown"; then fail "a question came for a link lost in the first seconds"; fi
  if tail -n +"$((n + 1))" "$log" | grep -q "logins step"; then fail "the reconnection asked for the password again"; fi
  # After the first seconds, whose window the screenshot would eat.
  shot connected

  echo "-- 3. the reconnect prompt"
  sleep 11
  n=$(lines)
  "$ui" rdp-type lose-link >/dev/null
  wait_log "$n" "rdp event reconnect asked"
  wait_log "$n" "alert shown title="
  "$ui" rdp-state | grep -q "state=connection-lost " || fail "the bar does not say the connection was lost"
  shot reconnect-prompt
  "$ui" alert-press 0 >/dev/null
  wait_log "$n" "rdp event reconnected"
  wait_state connected
  if tail -n +"$((n + 1))" "$log" | grep -q "logins step"; then fail "the reconnection asked for the password again"; fi

  echo "-- 4. the switches"
  "$ui" rdp-state | grep -q "share-clipboard=false share-folder=false shared-now=false" ||
    fail "something is shared by default"
  n=$(lines)
  "$ui" rdp-disconnect >/dev/null
  wait_state "ended:disconnected"
  "$ui" rdp-share clipboard-on >/dev/null
  "$ui" rdp-share folder "$share" >/dev/null
  "$ui" rdp-connect >/dev/null
  wait_log "$n" "logins step picker"
  "$ui" logins-picker typed-here session "$pw" >/dev/null
  "$ui" alert-press 0 >/dev/null
  wait_state connected
  "$ui" rdp-state | grep -q "shared-now=true" || fail "the session does not share what the switches chose"
  shot connected-sharing
  n=$(lines)
  "$ui" rdp-stop-sharing >/dev/null
  wait_log "$n" "rdp event redirection off"
  "$ui" rdp-state | grep -q "shared-now=false" || fail "Stop Sharing did not end the sharing"
  "$ui" rdp-share clipboard-off >/dev/null
  "$ui" rdp-share folder-off >/dev/null
  "$ui" rdp-disconnect >/dev/null
  wait_state "ended:disconnected"

  echo "-- 5. a changed identity"
  n=$(lines)
  "$ui" ssh-open spaces/bench/resources/changed.yml rdp >/dev/null
  wait_log "$n" "alert shown title="
  "$ui" alert-press 1 >/dev/null
  wait_log "$n" "logins step picker"
  # The stand-in reports another certificate for this user.
  "$ui" logins-picker typed-here mismatch "$pw" >/dev/null
  n=$(lines)
  "$ui" alert-press 0 >/dev/null
  wait_log "$n" "rdp event identity mismatch"
  wait_log "$n" "alert shown title="
  "$ui" alert | grep -qF "sha256/zc3N" || fail "the stop does not show the confirmed key"
  "$ui" alert | grep -qF "sha256/7+/v" || fail "the stop does not show the presented key"
  "$ui" alert | grep -qF "12:12:12" || fail "the stop does not show the presented certificate"
  shot mismatch
  "$ui" alert-press 0 >/dev/null
  wait_state stopped-hard
  if tail -n +"$((n + 1))" "$log" | grep -q "logins recorded"; then fail "an attempt was recorded for a changed identity"; fi

  echo "-- 6. no password in the log"
  if grep -qF "$pw" "$log"; then fail "the typed password is in the bridge's log"; fi

  echo "-- 7. a redirection to another server"
  n=$(lines)
  "$ui" ssh-open spaces/bench/resources/moved.yml rdp >/dev/null
  wait_log "$n" "alert shown title="
  "$ui" alert-press 1 >/dev/null
  wait_log "$n" "logins step picker"
  # The stand-in asks for a socket at rdp2.example.com for this user.
  "$ui" logins-picker typed-here redirect-away "$pw" >/dev/null
  "$ui" alert-press 0 >/dev/null
  wait_log "$n" "rdp event elsewhere refused rdp2.example.com"
  wait_state "ended:elsewhere"
  wait_log "$n" "alert shown title="
  "$ui" alert | grep -qF "rdp2.example.com" || fail "the stop does not name the other server"
  shot elsewhere
  "$ui" alert-press 0 >/dev/null
  first=false
done

echo "screenshots:"
sort -u "$tmp/shots"
cp "$tmp/shots" "$here/.build/ui/rdp-shots.txt"
echo "PASS: the RDP tab with the stand-in helper"
