#!/bin/sh
# Drives the Debug app through a slot on first run (issue #76), as a new
# person on the example's copy, against a disposable SSH server in Docker
# with synthetic accounts and keys made for this run:
#
#   1. the copy opens with an empty local state (an empty --logins-state
#      file), and the workspace's logins open: no manual form;
#   2. a new space whose SSH defaults name `{account: personal, slot:
#      admin}`, and a new resource in it with an SSH entry to the server,
#      both made in the app; the logins take the new load at once;
#   3. connecting before the slot is set up: the host key, then the picker
#      names the slot and offers to set it up, which opens its sheet in
#      Settings; nothing reaches the server;
#   4. the slot set up with alice's key, as the sheet's Save does; the first
#      use asks once, naming the protocol, and only that key logs in, in one
#      attempt;
#   5. connecting again runs without asking;
#   6. another key for the slot drops the binding, and the next use asks
#      again, naming the new key.
#
#   ui-slots.sh [pl|en]   the interface language, Polish by default
#
# Logins use a store in memory (--logins-state), never the person's
# keychain. The server is the image of prototype 5 (leyline-p5-sshd:local),
# built from prototypes/05-logins/sshd if it is missing, in a Docker context
# that must be a local unix socket (default: orbstack). It listens on
# 127.0.0.1 only. The container, the agent and every file made for the run
# are removed at the end, also after a failure.
#
# Needs a logged-in session and the Debug app (run.sh --debug --build-only).
# The person's own SSH agent, ~/.ssh and Documents are never used.
set -eu
here="$(cd "$(dirname "$0")/.." && pwd -P)"
repo="$(cd "$here/../.." && pwd -P)"
ui="$here/scripts/ui.sh"
log="$here/.build/ui/bridge.log"
context="${LEYLINE_UI_DOCKER_CONTEXT:-orbstack}"
image="leyline-p5-sshd:local"
name="leyline-ui-slots-$$"
label="leyline-ui-slots"
lang="${1:-pl}"
case "$lang" in pl | en) ;; *) echo "usage: ui-slots.sh [pl|en]" >&2; exit 2 ;; esac
# Keys, the agent's socket, the state and the example's copy stay outside
# the checkout, which scripts/check.sh scans, and in a short path for the
# socket.
tmp="$(mktemp -d "${TMPDIR:-/tmp}/leyline-ui-slots.XXXXXX")"
tmp="$(cd "$tmp" && pwd -P)"
docs="$tmp/documents"
copy="$docs/Leyline Example"
agent_pid=""
dk() { docker --context "$context" "$@"; }

cleanup() {
  "$ui" quit >/dev/null 2>&1 || true
  sleep 1
  tool="$here/.build/ui/uitool"
  if [ -x "$tool" ] && pid="$("$tool" pid "$here/.build/Leyline Debug.app" 2>/dev/null)"; then kill "$pid" 2>/dev/null || true; fi
  for cid in $(dk ps -aq --filter "name=^$name\$" --filter "label=$label" 2>/dev/null); do dk rm -f "$cid" >/dev/null 2>&1 || true; done
  [ -n "$agent_pid" ] && kill "$agent_pid" 2>/dev/null || true
  rm -rf "$tmp"
}
trap cleanup EXIT INT TERM

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

lines() { wc -l <"$log" | tr -d ' '; }

# Waits until the app's log has a line that matches, after the line count
# given, for up to $3 seconds (default 15).
wait_log() {
  i=0
  limit=$((${3:-15} * 10))
  while [ $i -lt $limit ]; do
    if tail -n +"$(($1 + 1))" "$log" | grep -q -- "$2"; then return 0; fi
    sleep 0.1
    i=$((i + 1))
  done
  fail "no log line matching '$2'"
}

# Whether the log has a line that matches, after the line count given.
has_log() { tail -n +"$(($1 + 1))" "$log" | grep -q -- "$2"; }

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

shot() { "$ui" snapshot "slots-$lang-$1" --window | tail -n 1; }

server_lines() { dk logs "$name" 2>&1 | wc -l | tr -d ' '; }
server_auth() { dk logs "$name" 2>&1 | tail -n +"$(($1 + 1))" | grep -E '(Accepted|Failed) (password|publickey|keyboard-interactive)' || true; }

echo "== setup"
endpoint="$(dk context inspect "$context" --format '{{.Endpoints.docker.Host}}')"
case "$endpoint" in unix://*) ;; *) fail "Docker context $context must be a local unix socket, not $endpoint" ;; esac
if ! dk image inspect "$image" >/dev/null 2>&1; then
  dk build -q -t "$image" "$repo/prototypes/05-logins/sshd" >/dev/null
fi
dk run -d --rm --name "$name" --label "$label" -p 127.0.0.1::22 "$image" >/dev/null
port="$(dk port "$name" 22/tcp | head -n 1 | sed 's/.*://')"
[ -n "$port" ] || fail "no port for the server"
i=0
until dk logs "$name" 2>&1 | grep -q "Server listening"; do
  i=$((i + 1)); [ $i -lt 50 ] || fail "sshd did not start"; sleep 0.2
done

# Synthetic keys, made now; only alice's logs in.
for k in alice bob; do /usr/bin/ssh-keygen -q -t ed25519 -N '' -C "synthetic-$k" -f "$tmp/$k"; done
alice_fp="$(/usr/bin/ssh-keygen -lf "$tmp/alice.pub" | cut -d ' ' -f 2)"
bob_fp="$(/usr/bin/ssh-keygen -lf "$tmp/bob.pub" | cut -d ' ' -f 2)"
dk exec "$name" adduser -D -s /bin/sh alice >/dev/null
{ echo "# synthetic test key"; cat "$tmp/alice.pub"; } | dk exec -i "$name" sh -c \
  'cd ~alice && mkdir -p .ssh && cat > .ssh/authorized_keys && chown -R alice:alice .ssh && chmod 700 .ssh && chmod 600 .ssh/authorized_keys'
# A password made now and never used: an account without one is locked,
# and sshd refuses its keys too.
printf 'alice:Synth-%s\n' "$(od -An -N9 -tx1 /dev/urandom | tr -d ' \n')" | dk exec -i "$name" chpasswd >/dev/null

sock="$tmp/agent.sock"
/usr/bin/ssh-agent -D -a "$sock" >/dev/null 2>&1 &
agent_pid=$!
i=0
until [ -S "$sock" ]; do i=$((i + 1)); [ $i -lt 50 ] || fail "no agent"; sleep 0.1; done
for k in bob alice; do SSH_AUTH_SOCK="$sock" /usr/bin/ssh-add -q "$tmp/$k" 2>/dev/null; done

mkdir -p "$docs"
# An empty file, as a person with no local state: it must read as new.
: >"$tmp/empty-logins-state.json"

"$ui" quit >/dev/null 2>&1 || true
sleep 1
"$ui" launch -AppleLanguages "($lang)" --open-example --example-folder "$docs" \
  --ssh-agent-socket "$sock" --ssh-state-dir "$tmp/state" \
  --logins-state "$tmp/empty-logins-state.json" >/dev/null

echo "== 1. the example's copy opens with its logins"
# A launch starts the bridge's log again, so it is read from its start.
wait_log 0 "example copied path=\"$copy\""
wait_log 0 "logins opened"
if has_log 0 "logins not opened"; then fail "the logins of the example's copy did not open"; fi

echo "== 2. a space and a resource made in the app"
n=$(lines)
"$ui" object-new-space >/dev/null
wait_log "$n" "alert shown title="
"$ui" alert-field "bench" >/dev/null
"$ui" alert-press 0 >/dev/null
wait_log "$n" 'object editing path="spaces/bench/space.yml" new=true'
"$ui" object-add-defaults ssh >/dev/null
"$ui" object-set /defaults/ssh/login personal:admin >/dev/null
"$ui" object-save >/dev/null
wait_log "$n" 'object created path="spaces/bench/space.yml"'
grep -q "slot: admin" "$copy/spaces/bench/space.yml" || fail "the space's SSH defaults do not name the slot"
n=$(lines)
"$ui" object-new-resource >/dev/null
wait_log "$n" "alert shown title="
"$ui" alert-field "testbox" >/dev/null
"$ui" alert-press 0 >/dev/null
wait_log "$n" 'object editing path="spaces/bench/resources/testbox.yml" new=true'
"$ui" object-set /address 127.0.0.1 >/dev/null
"$ui" object-add-access ssh >/dev/null
"$ui" object-set /access/0/port "$port" >/dev/null
"$ui" object-save >/dev/null
wait_log "$n" 'object created path="spaces/bench/resources/testbox.yml"'
wait_log "$n" "logins reloaded"
box="spaces/bench/resources/testbox.yml"

echo "== 3. before the slot is set up: the picker names it"
n=$(lines)
s=$(server_lines)
"$ui" ssh-open "$box" ssh >/dev/null
wait_log "$n" "alert shown title="
"$ui" alert | grep -q "SHA256:" || fail "no host key to confirm"
"$ui" alert-press 1 >/dev/null
wait_log "$n" "logins step picker reason=slot-not-mapped slot=admin"
if has_log "$n" "logins unavailable"; then fail "the manual form was used"; fi
sleep 1
"$ui" alert | grep -q "admin" || fail "the picker does not name the slot"
echo "picker: $(shot picker)"
"$ui" alert-press 2 >/dev/null
wait_log "$n" "logins set up slot=admin"
wait_log "$n" "settings slot editor opened slot=admin resource=-"
wait_state idle
sleep 1
echo "sheet: $(shot sheet)"
"$ui" ax press settings.slot.editor.cancel >/dev/null
sleep 1
[ -z "$(server_auth "$s")" ] || fail "a login reached the server before the slot was set up"

echo "== 4. the slot set up: the first use asks once"
"$ui" settings-slot-key admin alice "$alice_fp" | grep -q "settings slot ok changed=true dropped=0" ||
  fail "the slot was not set up"
"$ui" settings-slots-state | grep -q '\[admin status=setUp workspace=true login=user="alice" methods=key' ||
  fail "Settings do not show the slot set up"
echo "settings: $(shot settings)"
"$ui" settings-close >/dev/null
n=$(lines)
"$ui" ssh-reconnect >/dev/null
wait_log "$n" "logins step confirm"
sleep 1
"$ui" alert | grep -q "alice" || fail "the confirmation does not name the slot's account"
"$ui" alert | grep -qF "$alice_fp" || fail "the confirmation does not name the slot's key"
# A slot's password also goes to web and RDP entries (ADR 0028), so the
# confirmation names the protocol.
case "$lang" in pl) protocol_line="Protokół: SSH" ;; *) protocol_line="Protocol: SSH" ;; esac
"$ui" alert | grep -qF "$protocol_line" || fail "the confirmation does not name the protocol"
echo "confirm: $(shot confirm)"
"$ui" alert-press 0 >/dev/null
wait_log "$n" "logins step ready method=key delivers=false"
wait_state connected
auth="$(server_auth "$s")"
[ "$(echo "$auth" | wc -l | tr -d ' ')" = 1 ] || fail "expected one attempt: $auth"
echo "$auth" | grep -q "Accepted publickey for alice" || fail "the slot's key did not log in: $auth"
echo "connected: $(shot connected)"
"$ui" ssh-type "exit" >/dev/null
"$ui" ssh-key enter >/dev/null
wait_state "ended:ended"

echo "== 5. connecting again runs without asking"
n=$(lines)
s=$(server_lines)
"$ui" ssh-reconnect >/dev/null
wait_log "$n" "logins step ready method=key delivers=false"
if has_log "$n" "logins step confirm"; then fail "the second use asked again"; fi
wait_state connected
server_auth "$s" | grep -q "Accepted publickey for alice" || fail "the second use did not log in"
"$ui" ssh-type "exit" >/dev/null
"$ui" ssh-key enter >/dev/null
wait_state "ended:ended"

echo "== 6. another key for the slot asks again"
"$ui" settings-slot-key admin alice "$bob_fp" | grep -q "settings slot ok changed=true dropped=1" ||
  fail "changing the slot did not drop its binding"
"$ui" settings-close >/dev/null
n=$(lines)
s=$(server_lines)
"$ui" ssh-reconnect >/dev/null
wait_log "$n" "logins step confirm"
sleep 1
"$ui" alert | grep -qF "$bob_fp" || fail "the question does not name the new key"
echo "asks again: $(shot asks-again)"
"$ui" alert-press 1 >/dev/null
wait_state idle
[ -z "$(server_auth "$s")" ] || fail "a login reached the server after the slot changed"

echo "PASS: a slot on first run ($lang)"
