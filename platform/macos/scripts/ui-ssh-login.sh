#!/bin/sh
# Drives the Debug app through SSH logins that cannot work, and one that
# needs keyboard-interactive (issues #94 and #89), against the disposable
# server of fixtures/sshd-auth in Docker, with a synthetic account, password
# and agent made for this run. In English, then in Polish:
#
#   1. the login sheet with an agent that holds no key: one way to type a
#      password, no search without an unlocked vault, focus in the user
#      name, Connect dimmed until there is one, Remember hidden with its
#      reason on screen, where keys come from, and one attempt only;
#   2. a server that accepts only keys: the password is never sent (no
#      attempt on the server), and the bar says that a password cannot work,
#      with one button to log in again, no cursor and a note over the empty
#      terminal;
#   3. (English) a server that takes the password only through
#      keyboard-interactive: Log In Again… opens the picker, and the password
#      typed there logs in, in exactly one attempt;
#   4. a server that asks for a one-time code: refused, nothing sent;
#   5. failed connections: a host name that does not exist and a port that
#      does not answer show the same error colour, no cursor and the note;
#      the entry is named "SSH", never "SSH (ssh)".
#
# Logins use a store in memory (--logins-state with no file), never the
# person's keychain. The server listens on 127.0.0.1 only; nothing connects
# to any other host (`nohost.invalid` never resolves). The container, the
# agent and every file made for the run are removed at the end, also after
# a failure.
#
# Needs a logged-in session and the Debug app (run.sh --debug --build-only).
# Run under the shared GUI lock: lockf -t 3600 /tmp/leyline-gui.lock <this>.
set -eu
here="$(cd "$(dirname "$0")/.." && pwd -P)"
ui="$here/scripts/ui.sh"
log="$here/.build/ui/bridge.log"
context="${LEYLINE_UI_DOCKER_CONTEXT:-orbstack}"
image="leyline-sshd-auth:local"
name="leyline-ui-ssh-login-$$"
label="leyline-ui-ssh-login"
ws="$here/.build/ui/ssh-login-test/workspace"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/leyline-ui-ssh-login.XXXXXX")"
tmp="$(cd "$tmp" && pwd -P)"
agent_pid=""
dk() { docker --context "$context" "$@"; }

cleanup() {
  "$ui" quit >/dev/null 2>&1 || true
  sleep 1
  tool="$here/.build/ui/uitool"
  if [ -x "$tool" ] && pid="$("$tool" pid "$here/.build/Leyline Debug.app" 2>/dev/null)"; then kill "$pid" 2>/dev/null || true; fi
  for cid in $(dk ps -aq --filter "name=^$name\$" --filter "label=$label" 2>/dev/null); do dk rm -f "$cid" >/dev/null 2>&1 || true; done
  [ -n "$agent_pid" ] && kill "$agent_pid" 2>/dev/null || true
  rm -rf "$tmp" "$here/.build/ui/ssh-login-test"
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

wait_state() {
  i=0
  while [ $i -lt "$((${2:-15} * 5))" ]; do
    if "$ui" ssh-state | grep -q -- "state=$1 "; then return 0; fi
    sleep 0.2
    i=$((i + 1))
  done
  "$ui" ssh-state >&2 || true
  fail "the session never reached state $1"
}

server_lines() { dk logs "$name" 2>&1 | wc -l | tr -d ' '; }
server_auth() { dk logs "$name" 2>&1 | tail -n +"$(($1 + 1))" | grep -E '(Accepted|Failed) (password|publickey|keyboard-interactive)' || true; }

# Switches the server's methods and waits until it answers again.
mode() {
  dk exec "$name" leyline-mode "$1" >/dev/null
  i=0
  until /usr/bin/ssh-keyscan -T 3 -t ed25519 -p "$port" 127.0.0.1 2>/dev/null | grep -q ssh-ed25519; do
    i=$((i + 1)); [ $i -lt 30 ] || fail "sshd did not come back after mode $1"; sleep 0.2
  done
}

echo "== setup"
endpoint="$(dk context inspect "$context" --format '{{.Endpoints.docker.Host}}')"
case "$endpoint" in unix://*) ;; *) fail "Docker context $context must be a local unix socket, not $endpoint" ;; esac
dk build -q -t "$image" "$here/fixtures/sshd-auth" >/dev/null
dk run -d --rm --name "$name" --label "$label" -p 127.0.0.1::22 "$image" >/dev/null
port="$(dk port "$name" 22/tcp | head -n 1 | sed 's/.*://')"
[ -n "$port" ] || fail "no port for the server"
i=0
until dk logs "$name" 2>&1 | grep -q "Server listening"; do
  i=$((i + 1)); [ $i -lt 50 ] || fail "sshd did not start"; sleep 0.2
done
pw="$("$here/fixtures/sshd-auth/add-user.sh" "$context" "$name" carol)"
host_fp="$(dk exec "$name" cat /etc/ssh/ssh_host_ed25519_key.pub | /usr/bin/ssh-keygen -lf - | cut -d ' ' -f 2)"
# A port on 127.0.0.1 that nothing listens on: the server's port, once the
# container that held it is gone, is not known; a fresh one is asked for.
closed="$(python3 -I -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')"

# A synthetic agent that holds no key.
sock="$tmp/agent.sock"
/usr/bin/ssh-agent -D -a "$sock" >/dev/null 2>&1 &
agent_pid=$!
i=0
until [ -S "$sock" ]; do i=$((i + 1)); [ $i -lt 50 ] || fail "no agent"; sleep 0.1; done
[ -z "$(SSH_AUTH_SOCK="$sock" /usr/bin/ssh-add -L 2>/dev/null | grep ssh- || true)" ] || fail "the agent holds a key"

mkdir -p "$ws/spaces/bench/resources"
cat >"$ws/leyline.yml" <<EOF
schema: leyline/v0
kind: workspace
id: eeeeeeee-0000-4000-8000-0000000009b0
name: SSH login test
EOF
cat >"$ws/spaces/bench/space.yml" <<EOF
schema: leyline/v0
kind: space
id: eeeeeeee-0000-4000-8000-0000000009b1
name: Test bench
EOF
resource() { # file id name address port
  cat >"$ws/spaces/bench/resources/$1.yml" <<EOF
schema: leyline/v0
kind: resource
id: $2
name: $3
type: device
address: $4
access:
  - id: ssh
    protocol: ssh
    port: $5
EOF
}
resource authbox eeeeeeee-0000-4000-8000-0000000009c1 authbox 127.0.0.1 "$port"
resource nohost eeeeeeee-0000-4000-8000-0000000009c2 nohost nohost.invalid 22
resource closedbox eeeeeeee-0000-4000-8000-0000000009c3 closedbox 127.0.0.1 "$closed"

launch() {
  "$ui" quit >/dev/null 2>&1 || true
  i=0
  while "$here/.build/ui/uitool" pid "$here/.build/Leyline Debug.app" >/dev/null 2>&1; do
    i=$((i + 1)); [ $i -lt 50 ] || fail "the app did not quit"; sleep 0.2
  done
  "$ui" launch -AppleLanguages "($1)" --open "$ws" --ssh-agent-socket "$sock" --ssh-state-dir "$tmp/state-$1" \
    --logins-state "$tmp/no-logins-state.json" >/dev/null
}

# Waits for the picker after the line count given and checks it: one row
# to type a password, focus in the user name, Remember hidden, Connect
# dimmed while the user name is empty.
check_picker() {
  wait_log "$1" "logins step picker reason=$2"
  wait_log "$1" "alert shown"
  picker="$("$ui" logins-picker)"
  # The debug log quotes a row twice: rows=["\"Type a password\""].
  echo "$picker" | grep -qF "rows=[\"\\\"$3\\\"\"]" || fail "the picker should offer only \"$3\": $picker"
  echo "$picker" | grep -q "remember=false" || fail "Remember is on: $picker"
  echo "$picker" | grep -q "focus=logins.picker.user" || fail "focus is not in the user name: $picker"
  echo "$picker" | grep -q "connect=false" || fail "Connect is offered without a user name: $picker"
  "$ui" alert | grep -qF "$only_once" || fail "the sheet does not promise one attempt: $("$ui" alert)"
}

# The bar's state: no cursor, and the note over the empty terminal.
check_failed() {
  st="$("$ui" ssh-state)"
  echo "$st" | grep -q "cursor=false" || fail "the cursor is shown after a failure: $st"
  echo "$st" | grep -q 'placeholder="-"' && fail "no note over the empty terminal: $st"
  "$ui" ax tree 14 | grep -q "SSH (ssh)" && fail "the entry is named SSH (ssh)"
  return 0
}

for lang in en pl; do
  echo "== $lang: launch"
  launch "$lang"
  if [ "$lang" = en ]; then
    type_row="Type a password"; only_once="Leyline tries the chosen login only once."
  else
    type_row="Wpisz hasło"; only_once="Leyline próbuje wybranego logowania tylko raz."
  fi

  echo "== $lang 1. the login sheet without agent keys"
  mode keys
  n=$(lines)
  s=$(server_lines)
  "$ui" ssh-open spaces/bench/resources/authbox.yml ssh >/dev/null
  wait_log "$n" "alert shown"
  "$ui" alert | grep -qF "$host_fp" || fail "the first alert is not the host key: $("$ui" alert)"
  "$ui" alert-press 1 >/dev/null
  wait_log "$n" "ssh host key confirmed $host_fp"
  check_picker "$n" nothing-to-use "$type_row"
  text="$("$ui" alert)"
  echo "$text" | grep -q "ssh-add" || fail "the sheet does not say how to add a key: $text"
  echo "$text" | grep -qF ".ssh/config" || fail "the sheet does not say that ~/.ssh/config is not read: $text"
  "$ui" snapshot "ssh-login-no-keys-$lang" --window >/dev/null

  echo "== $lang 2. a server that accepts only keys"
  "$ui" logins-picker typed-here carol "$pw" | grep -q "connect=true" || fail "Connect stays dimmed with a user name"
  "$ui" alert-press 0 >/dev/null
  wait_state "ended:rejected"
  "$ui" ssh-state | grep -q "refusal=keys-only" || fail "the refusal is not keys-only: $("$ui" ssh-state)"
  sleep 1
  [ -z "$(server_auth "$s")" ] || fail "a password reached a key-only server: $(server_auth "$s")"
  check_failed
  # Over an empty terminal the buttons are the overlay's, else the line's.
  "$ui" ax tree 14 | grep -q "id=\(ssh\|session\)\.logInAs" && fail "two buttons are offered after a refusal"
  again="$("$ui" ax tree 14 | grep -o "id=\(ssh\|session\)\.connect" | head -n 1 | cut -d= -f2)"
  [ -n "$again" ] || fail "there is no way to log in again"
  "$ui" snapshot "ssh-keys-only-$lang" --window >/dev/null

  if [ "$lang" = en ]; then
    echo "== en 3. keyboard-interactive with one password prompt"
    mode kbd
    n=$(lines)
    s=$(server_lines)
    # Nothing was sent, so Log In Again… opens the picker on request.
    "$ui" ax press "$again" >/dev/null
    check_picker "$n" person-asked "$type_row"
    "$ui" alert | grep -qF "Emergency access is listed apart" && fail "the picker names emergency access that it does not list"
    "$ui" logins-picker typed-here carol "$pw" >/dev/null
    "$ui" alert-press 0 >/dev/null
    wait_log "$n" "ssh keyboard-interactive only, connecting once more"
    wait_state connected
    sleep 1
    [ "$(server_auth "$s" | wc -l | tr -d ' ')" = 1 ] || fail "expected exactly one attempt: $(server_auth "$s")"
    server_auth "$s" | grep -q "Accepted keyboard-interactive/pam for carol" || fail "no keyboard-interactive login: $(server_auth "$s")"
    "$ui" ssh-state | grep -q "cursor=true" || fail "no cursor in a running session"
    "$ui" snapshot "ssh-kbd-connected-$lang" --window >/dev/null
    "$ui" ssh-disconnect >/dev/null
    wait_state "ended:ended"
  fi

  echo "== $lang 4. a server that asks for a one-time code"
  mode otp
  n=$(lines)
  s=$(server_lines)
  "$ui" ssh-reconnect >/dev/null
  wait_log "$n" "logins step picker"
  wait_log "$n" "alert shown"
  "$ui" logins-picker typed-here carol "$pw" >/dev/null
  "$ui" alert-press 0 >/dev/null
  wait_state "ended:rejected" 30
  "$ui" ssh-state | grep -q "refusal=not-a-password-prompt" || fail "the refusal does not name the code: $("$ui" ssh-state)"
  wait_log "$n" "nothing-sent=true"
  server_auth "$s" | grep -q "Accepted" && fail "the code prompt was answered"
  "$ui" snapshot "ssh-otp-$lang" --window >/dev/null

  echo "== $lang 5. failed connections"
  "$ui" ssh-open spaces/bench/resources/nohost.yml ssh >/dev/null
  wait_state stopped 30
  check_failed
  "$ui" snapshot "ssh-no-host-$lang" --window >/dev/null
  "$ui" ssh-open spaces/bench/resources/closedbox.yml ssh >/dev/null
  wait_state stopped 30
  check_failed
  "$ui" snapshot "ssh-closed-port-$lang" --window >/dev/null
done

grep -qF -- "$pw" "$log" && fail "the password is in the bridge's log"
echo "PASS: SSH logins say why they cannot work"
