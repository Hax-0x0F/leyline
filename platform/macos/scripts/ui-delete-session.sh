#!/bin/sh
# Drives the Debug app through deleting a resource while its SFTP session is
# connected (issue #93, ADR 0023, "Deleting"): the session must keep running.
# ui-delete.sh step 8 covers the tab of a session that never connected; this
# one needs a server, so it is a script of its own.
#
#   1. an SFTP session to a disposable SSH server on 127.0.0.1 (the image of
#      prototype 5, as ui-terminal.sh) is connected;
#   2. Delete Resource… for its resource: the alert counts one open session;
#      the file goes to the Trash, and the tab stays;
#   3. the session still answers: a command typed into it runs on the server;
#   4. when the session ends, Reconnect on the tab of the deleted resource
#      does not crash the app, and closing the tab afterwards is safe.
#
# English only: the steps match the app's English texts. Needs a logged-in
# session (scripts/check-ui-env.sh), the Debug app (run.sh --debug
# --build-only) and Docker with a local unix socket (default context:
# orbstack). The container, its login and its files are removed at the end,
# also after a failure. The deleted file goes to the real Trash of this
# login session; it is synthetic. Run it under the shared lock.
set -eu
here="$(cd "$(dirname "$0")/.." && pwd -P)"
repo="$(cd "$here/../.." && pwd -P)"
ui="$here/scripts/ui.sh"
log="$here/.build/ui/bridge.log"
context="${LEYLINE_UI_DOCKER_CONTEXT:-orbstack}"
sshd_image="leyline-p5-sshd:local"
sshd="leyline-ui-delsess-sshd-$$"
label="leyline-ui-delete-session"
test_dir="$here/.build/ui/delete-session-test"
ws="$test_dir/workspace"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/leyline-ui-delsess.XXXXXX")"
tmp="$(cd "$tmp" && pwd -P)"
dk() { docker --context "$context" "$@"; }
file="spaces/bench/resources/files.yml"
file_id="eeeeeeee-0000-4000-8000-0000000000d2"

cleanup() {
  "$ui" quit >/dev/null 2>&1 || true
  sleep 1
  tool="$here/.build/ui/uitool"
  if [ -x "$tool" ] && pid="$("$tool" pid "$here/.build/Leyline Debug.app" 2>/dev/null)"; then kill "$pid" 2>/dev/null || true; fi
  for cid in $(dk ps -aq --filter "name=^$sshd\$" --filter "label=$label" 2>/dev/null); do dk rm -f "$cid" >/dev/null 2>&1 || true; done
  rm -rf "$tmp" "$test_dir"
}
trap cleanup EXIT INT TERM

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

lines() { wc -l <"$log" | tr -d ' '; }

wait_log() {
  from="$1"
  pattern="$2"
  i=0
  while [ $i -lt 150 ]; do
    if tail -n +"$((from + 1))" "$log" | grep -q -- "$pattern"; then return 0; fi
    sleep 0.1
    i=$((i + 1))
  done
  fail "no log line matching '$pattern'"
}

wait_screen() {
  i=0
  while [ $i -lt 75 ]; do
    if "$ui" ssh-screen | grep -qF -- "$1"; then return 0; fi
    sleep 0.2
    i=$((i + 1))
  done
  "$ui" ssh-screen >&2 || true
  fail "the screen never showed '$1'"
}

wait_state() {
  i=0
  while [ $i -lt 75 ]; do
    if "$ui" ssh-state | grep -q -- "state=$1 "; then return 0; fi
    sleep 0.2
    i=$((i + 1))
  done
  "$ui" ssh-state >&2 || true
  fail "the session never reached state $1"
}

echo "== setup"
endpoint="$(dk context inspect "$context" --format '{{.Endpoints.docker.Host}}')"
case "$endpoint" in unix://*) ;; *) fail "Docker context $context must be a local unix socket, not $endpoint" ;; esac
dk image inspect "$sshd_image" >/dev/null 2>&1 || dk build -q -t "$sshd_image" "$repo/prototypes/05-logins/sshd" >/dev/null
dk run -d --rm --name "$sshd" --label "$label" -p 127.0.0.1::22 "$sshd_image" >/dev/null
port="$(dk port "$sshd" 22/tcp | head -n 1 | sed 's/.*://')"
[ -n "$port" ] || fail "no port for the SSH server"
i=0
until dk logs "$sshd" 2>&1 | grep -q "Server listening"; do
  i=$((i + 1)); [ $i -lt 50 ] || fail "sshd did not start"; sleep 0.2
done
dk exec "$sshd" sh -c 'echo "Subsystem sftp internal-sftp" >>/etc/ssh/sshd_config && kill -HUP 1'
i=0
until /usr/bin/ssh-keyscan -T 3 -t ed25519 -p "$port" 127.0.0.1 2>/dev/null | grep -q ssh-ed25519; do
  i=$((i + 1)); [ $i -lt 30 ] || fail "sshd did not come back after the reload"; sleep 0.3
done
pw="Synth-$(od -An -N9 -tx1 /dev/urandom | tr -d ' \n')"
dk exec "$sshd" adduser -D -s /bin/sh alice >/dev/null
printf 'alice:%s\n' "$pw" | dk exec -i "$sshd" chpasswd >/dev/null

mkdir -p "$ws/spaces/bench/resources"
cat >"$ws/leyline.yml" <<EOF
schema: leyline/v0
kind: workspace
id: eeeeeeee-0000-4000-8000-0000000000d0
name: Delete session test
EOF
cat >"$ws/spaces/bench/space.yml" <<EOF
schema: leyline/v0
kind: space
id: eeeeeeee-0000-4000-8000-0000000000d1
name: Test bench
EOF
cat >"$ws/$file" <<EOF
schema: leyline/v0
kind: resource
id: $file_id
name: filebox
type: device
address: 127.0.0.1
access:
  - id: sftp
    protocol: sftp
    port: $port
EOF

"$ui" quit >/dev/null 2>&1 || true
sleep 1
"$ui" launch -AppleLanguages "(en)" --open "$ws" --ssh-state-dir "$tmp/state" --no-external-apps \
  --logins-state "$tmp/no-logins-state.json" >/dev/null

echo "== 1. a connected SFTP session"
n=$(lines)
"$ui" ssh-open "$file" sftp >/dev/null
wait_log "$n" "alert shown title=\"Trust the host key of filebox?\""
"$ui" alert-press 1 >/dev/null
wait_log "$n" "alert shown title=\"Choose a login for filebox\""
"$ui" logins-picker typed-here alice "$pw" >/dev/null
"$ui" alert-press 0 >/dev/null
wait_screen "sftp>"
wait_state connected

echo "== 2. delete the resource while the session is connected"
n=$(lines)
"$ui" object-menu-run "$file_id" "Delete Resource…" >/dev/null
wait_log "$n" 'alert shown title="Delete the resource “filebox”?"'
"$ui" alert | grep -qF "Open sessions: 1. They keep running until you close them." || fail "the alert does not count the session"
"$ui" alert-press 1 >/dev/null
wait_log "$n" 'object deleted name="filebox" kind=resource'
[ ! -e "$ws/$file" ] || fail "the file is still there"
"$ui" groups | grep -q "session:filebox" || fail "the session tab went with its resource"
"$ui" ssh-state | grep -q "state=connected " || fail "the session is not connected any more: $("$ui" ssh-state)"

echo "== 3. the session still answers"
"$ui" ssh-type "pwd" >/dev/null
"$ui" ssh-key enter >/dev/null
wait_screen "Remote working directory: /"

echo "== 4. it ends, Reconnect and close are safe"
"$ui" ssh-type "bye" >/dev/null
"$ui" ssh-key enter >/dev/null
wait_state "ended:ended"
"$ui" ssh-reconnect >/dev/null 2>&1 || true
sleep 2
"$ui" state >/dev/null || fail "the app does not answer after Reconnect on a deleted resource"
"$ui" close-tab >/dev/null
"$ui" state >/dev/null || fail "the app does not answer after the tab closed"

echo "PASS: deleting a resource with a connected session"
