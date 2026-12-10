#!/bin/sh
# Drives the Debug app through the example's routes on first run (issue #78),
# as a new person on the example's copy, against a disposable SSH server in
# Docker with a synthetic account and key made for this run:
#
#   1. the copy opens with an empty local state, and its logins open;
#   2. fw01's SSH entry takes the office space's external route: refused
#      before any connection, with words that say what the person can change;
#   3. nas01's SSH entry takes the lab space's direct route: pointed at the
#      server with a synthetic host and port, edited in the app, it connects
#      with the lab's personal slot, after the host key and one question, in
#      one attempt;
#   4. the bastion's SSH entry has its own direct route: pointed at the
#      server with a synthetic host and port, edited in the app, it is not
#      refused for its route, and the example's expected host key, which the
#      server does not have, stops it before anything is sent;
#   5. with that expected key taken out of the copy's file, as a person
#      does for their own server, and a new launch with an empty local
#      state, it connects with the office's personal slot, after the host
#      key and one question, in one attempt.
#
#   ui-routes.sh [pl|en]   the interface language, Polish by default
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
name="leyline-ui-routes-$$"
label="leyline-ui-routes"
lang="${1:-pl}"
case "$lang" in pl | en) ;; *) echo "usage: ui-routes.sh [pl|en]" >&2; exit 2 ;; esac
# Keys, the agent's socket, the state and the example's copy stay outside
# the checkout, which scripts/check.sh scans, and in a short path for the
# socket.
tmp="$(mktemp -d "${TMPDIR:-/tmp}/leyline-ui-routes.XXXXXX")"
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

shot() { "$ui" snapshot "routes-$lang-$1" --window | sed -n 's/^png //p' | tr '\n' ' '; }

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
/usr/bin/ssh-keygen -q -t ed25519 -N "" -C synthetic-alice -f "$tmp/alice"
alice_fp="$(/usr/bin/ssh-keygen -lf "$tmp/alice.pub" | cut -d ' ' -f 2)"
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
SSH_AUTH_SOCK="$sock" /usr/bin/ssh-add -q "$tmp/alice" 2>/dev/null

mkdir -p "$docs"
# An empty file, as a person with no local state: it must read as new.
: >"$tmp/empty-logins-state.json"

"$ui" quit >/dev/null 2>&1 || true
sleep 1
"$ui" launch -AppleLanguages "($lang)" --open-example --example-folder "$docs" \
  --ssh-agent-socket "$sock" --ssh-state-dir "$tmp/state" \
  --logins-state "$tmp/empty-logins-state.json" >/dev/null

echo "== 1. the example's copy opens with its logins"
wait_log 0 "example copied path=\"$copy\""
wait_log 0 "logins opened"
if has_log 0 "logins not opened"; then fail "the logins of the example's copy did not open"; fi

echo "== 2. an external route is refused"
case "$lang" in
  pl) said="Leyline nie sprawdza jeszcze tras" ;;
  *) said="Leyline does not check routes yet" ;;
esac
n=$(lines)
s=$(server_lines)
"$ui" ssh-open spaces/office/resources/fw01.yml ssh >/dev/null
wait_log "$n" "ssh refused reason=route-needed"
wait_log "$n" "alert shown title="
sleep 1
"$ui" alert | grep -qF "$said" || fail "the refusal does not say why: $("$ui" alert)"
"$ui" alert | grep -qF "Office VPN" || fail "the refusal does not name the route"
echo "refused: $(shot refused)"
"$ui" alert-press 0 >/dev/null
[ -z "$(server_auth "$s")" ] || fail "the refused entry reached the server"

echo "== 3. the lab's direct route connects on first run"
nas="spaces/lab/resources/nas01.yml"
grep -q "route: eeeeeeee-0000-4000-8000-000000000013" "$copy/spaces/lab/space.yml" || fail "the lab's SSH route is not the direct one"
"$ui" open resource "$nas" >/dev/null
n=$(lines)
"$ui" object-edit >/dev/null
wait_log "$n" "object editing path=\"$nas\""
"$ui" object-set /access/1/host 127.0.0.1 >/dev/null
"$ui" object-set /access/1/port "$port" >/dev/null
"$ui" object-save >/dev/null
wait_log "$n" "object saved path=\"$nas\""
wait_log "$n" "logins reloaded"
grep -q "route" "$copy/$nas" && fail "nas01's entry should take the space's route"
"$ui" settings-slot-key admin alice "$alice_fp" | grep -q "settings slot ok changed=true" ||
  fail "the slot was not set up"
"$ui" settings-close >/dev/null
n=$(lines)
s=$(server_lines)
"$ui" ssh-open "$nas" ssh >/dev/null
wait_log "$n" "alert shown title="
if has_log "$n" "ssh refused"; then fail "the lab's direct route was refused"; fi
"$ui" alert | grep -q "SHA256:" || fail "no host key to confirm"
"$ui" alert-press 1 >/dev/null
wait_log "$n" "ssh host key confirmed"
wait_log "$n" "logins step confirm"
sleep 1
"$ui" alert | grep -qF "$alice_fp" || fail "the confirmation does not name the slot's key"
"$ui" alert-press 0 >/dev/null
wait_log "$n" "logins step ready method=key delivers=false"
wait_state connected
auth="$(server_auth "$s")"
[ "$(echo "$auth" | wc -l | tr -d ' ')" = 1 ] || fail "expected one attempt: $auth"
echo "$auth" | grep -q "Accepted publickey for alice" || fail "the slot's key did not log in: $auth"
echo "lab connected: $(shot lab-connected)"
"$ui" ssh-type "exit" >/dev/null
"$ui" ssh-key enter >/dev/null
wait_state "ended:ended"

echo "== 4. the bastion's direct route: its expected key still stops it"
bastion="spaces/office/resources/bastion.yml"
grep -q "route: eeeeeeee-0000-4000-8000-000000000047" "$copy/$bastion" || fail "the bastion's entry does not name the direct route"
# A synthetic host and port, as a person who points the entry at their own
# server; the route stays the example's direct one.
"$ui" open resource "$bastion" >/dev/null
n=$(lines)
"$ui" object-edit >/dev/null
wait_log "$n" "object editing path=\"$bastion\""
"$ui" object-set /access/0/host 127.0.0.1 >/dev/null
"$ui" object-set /access/0/port "$port" >/dev/null
"$ui" object-save >/dev/null
wait_log "$n" "object saved path=\"$bastion\""
wait_log "$n" "logins reloaded"
grep -q "route: eeeeeeee-0000-4000-8000-000000000047" "$copy/$bastion" || fail "saving dropped the direct route"
n=$(lines)
s=$(server_lines)
"$ui" ssh-open "$bastion" ssh >/dev/null
wait_log "$n" "alert shown title="
if has_log "$n" "ssh refused"; then fail "the direct route was refused"; fi
wait_log "$n" "ssh state state=stopped-hard"
"$ui" alert | grep -qF "SHA256:CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC" || fail "the stop does not name the expected key"
echo "unexpected key: $(shot unexpected-key)"
"$ui" alert-press 0 >/dev/null
[ -z "$(server_auth "$s")" ] || fail "a login reached the server with an unexpected host key"

echo "== 5. without the example's expected key: it connects"
"$ui" quit >/dev/null 2>&1 || true
sleep 1
grep -q "SHA256:CCCC" "$copy/$bastion" || fail "the copy lost its expected key"
sed -e '/^    identity:$/d' -e '/^      ssh: \["SHA256:CCCC/d' "$copy/$bastion" >"$tmp/bastion.yml"
cat "$tmp/bastion.yml" >"$copy/$bastion"
grep -q "identity" "$copy/$bastion" && fail "the expected key is still in the copy"
grep -q "route: eeeeeeee-0000-4000-8000-000000000047" "$copy/$bastion" || fail "the direct route is gone"
: >"$tmp/empty-logins-state.json"
rm -rf "$tmp/state"
"$ui" launch -AppleLanguages "($lang)" --open-example --example-folder "$docs" \
  --ssh-agent-socket "$sock" --ssh-state-dir "$tmp/state" \
  --logins-state "$tmp/empty-logins-state.json" >/dev/null
wait_log 0 "example copy found path=\"$copy\""
wait_log 0 "logins opened"
"$ui" settings-slot-key admin alice "$alice_fp" | grep -q "settings slot ok changed=true" ||
  fail "the slot was not set up"
"$ui" settings-close >/dev/null
n=$(lines)
s=$(server_lines)
"$ui" ssh-open "$bastion" ssh >/dev/null
wait_log "$n" "alert shown title="
if has_log "$n" "ssh refused"; then fail "the direct route was refused"; fi
"$ui" alert | grep -q "SHA256:" || fail "no host key to confirm"
echo "host key: $(shot hostkey)"
"$ui" alert-press 1 >/dev/null
wait_log "$n" "ssh host key confirmed"
wait_log "$n" "logins step confirm"
sleep 1
"$ui" alert | grep -qF "$alice_fp" || fail "the confirmation does not name the slot's key"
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

echo "PASS: the example's direct route on first run ($lang)"
