#!/bin/sh
# Drives the Debug app through the SSH tab against a disposable SSH server in
# Docker, with synthetic accounts, keys and passwords made for this run, and
# checks what the app shows and what the server logged:
#
#   1. an access entry that needs a route is refused, with no connection;
#   2. first use, from Connect next to the access entry in the resource's
#      details (selecting the row alone connects nothing): the host key's
#      fingerprint to confirm first, then the core's picker (Log In As…),
#      and a password typed in the terminal, exactly one attempt on the
#      server; the tab names the key exchange that OpenSSH and the server
#      agree on by default (issue #49);
#   3. Polish and wide text, and a resize that the server sees; the sidebar
#      has the width pinned at launch, so sizes do not depend on the last run;
#   4. disconnect and reconnect, which asks for the login again but not for
#      the host key; the server offers only a classic key exchange for the
#      reconnection, and the tab names it (issue #49);
#   5. a wrong password: one failed attempt, then nothing more;
#  5b. a paused server after the key was confirmed: "cannot be reached", not
#      a changed key, and the tab connects again once it answers;
#  5c. closing a connected tab: no OpenSSH left (not even a zombie), its
#      connection folder removed and its record ended;
#  5d. Open in New Tab gives the entry a second tab with its own login
#      (the picker again, not the host key), its own connection folder and
#      its own attempt on the server; the tabs side by side in two tab
#      groups show their own text; plain Open goes to the tab active last;
#      closing one ends only its session;
#   6. a key from a synthetic agent that holds two keys, suggested by the
#      workspace: one click confirms the binding, and only that key reaches
#      the server;
#   7. an expected fingerprint in the workspace that does not match: a stop;
#   8. a changed host key: a hard stop, and no attempt on the server;
#   9. the session records, and that no password reached the bridge's log;
#  10. Open Quickly lists the access entry above its resource and opens it,
#      and the bound key connects without asking (run after 6 and before 7,
#      while the server still has the host key that keybox confirmed);
#  11. with a session open, closing the workspace and closing the window ask
#      and can be cancelled, and quitting asks, then removes the folder;
#  12. after a relaunch with the entry's port changed: a changed address, not
#      a first connection;
#  13. after a relaunch with an expected fingerprint added to an entry whose
#      key was confirmed: a hard stop, and no login;
#  14. a login from a vault set up in Settings: the workspace's KDBX alias is
#      listed as not set up and the picker says so; the synthetic KDBX
#      fixture is mapped in Settings, then the vault is unlocked, the binding
#      confirmed with one click, and its password goes through the askpass
#      helper in exactly one attempt; the automatic lock time is set and
#      refused out of range; removing the mapping drops the binding.
#  15. a personal login slot set up in Settings: the workspace's slot is
#      listed as not set up, and the picker offers to set it up, which opens
#      the Logins pane with its sheet; Escape and Cancel close the sheet
#      and the app keeps running; set up with alice's key through the
#      same call as the sheet's Save, the binding is confirmed with one click
#      and only that key reaches the server, in one attempt; the sheet's own
#      Save closes it too; another key for the slot drops the binding and
#      asks again; removing the slot opens the picker again.
#  16. emergency access: an emergency entry is refused for auto, and the bar
#      names Session › Log In As…, which opens the picker; the vault entry
#      is chosen after unlocking; on its first use one emergency screen
#      also shows the binding, and one click confirms both (issue #5: no
#      second emergency screen, no separate binding screen); the record says
#      emergency=true; a second use shows the screen again, without the
#      binding. The same vault entry in another resource's picker (Log In
#      As… from the entry's menu) is an ordinary row: the ordinary binding,
#      no emergency screen, emergency=false (ADR 0004: on its resource only).
#
# Logins use a store in memory (--logins-state with no file), never the
# person's keychain; every vault starts locked and empty on each launch.
#
# The server is the image of prototype 5 (leyline-p5-sshd:local), built from
# prototypes/05-logins/sshd if it is missing, in a Docker context that must
# be a local unix socket (default: orbstack). It listens on 127.0.0.1 only.
# Nothing connects to any other host. The container, the agent and every
# file made for the run are removed at the end, also after a failure.
#
# Needs a logged-in session (scripts/check-ui-env.sh) and the Debug app
# (run.sh --debug --build-only). The person's own SSH agent, ~/.ssh and
# Leyline's real known_hosts are never used.
set -eu
here="$(cd "$(dirname "$0")/.." && pwd -P)"
repo="$(cd "$here/../.." && pwd -P)"
ui="$here/scripts/ui.sh"
log="$here/.build/ui/bridge.log"
context="${LEYLINE_UI_DOCKER_CONTEXT:-orbstack}"
image="leyline-p5-sshd:local"
name="leyline-ui-ssh-$$"
label="leyline-ui-ssh"
ws="$here/.build/ui/ssh-test/workspace"
# Keys, the agent's socket and the state stay outside the checkout, which
# scripts/check.sh scans, and in a short path for the socket.
tmp="$(mktemp -d "${TMPDIR:-/tmp}/leyline-ui-ssh.XXXXXX")"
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
  rm -rf "$tmp" "$here/.build/ui/ssh-test"
}
trap cleanup EXIT INT TERM

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

lines() { wc -l <"$log" | tr -d ' '; }

# How many lines of the app's log match, after the line count given.
count_log() { tail -n +"$(($1 + 1))" "$log" | grep -c -- "$2" || true; }

# Waits until the app's log has a line that matches, after the line count
# given, for up to $3 seconds (default 15).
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

# Waits until the visible screen holds the text, for up to 15 s.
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
  while [ $i -lt "$((${2:-15} * 5))" ]; do
    if "$ui" ssh-state | grep -q -- "state=$1 "; then return 0; fi
    sleep 0.2
    i=$((i + 1))
  done
  "$ui" ssh-state >&2 || true
  fail "the session never reached state $1"
}

# Authentication lines in the server's log, after the line count given.
server_lines() { dk logs "$name" 2>&1 | wc -l | tr -d ' '; }
server_auth() { dk logs "$name" 2>&1 | tail -n +"$(($1 + 1))" | grep -E '(Accepted|Failed) (password|publickey|keyboard-interactive)' || true; }

echo "== setup"
endpoint="$(dk context inspect "$context" --format '{{.Endpoints.docker.Host}}')"
case "$endpoint" in unix://*) ;; *) fail "Docker context $context must be a local unix socket, not $endpoint" ;; esac
if ! dk image inspect "$image" >/dev/null 2>&1; then
  dk build -q -t "$image" "$repo/prototypes/05-logins/sshd" >/dev/null
fi
dk run -d --rm --name "$name" --label "$label" -p 127.0.0.1::22 -p 127.0.0.1::2222 "$image" >/dev/null
port="$(dk port "$name" 22/tcp | head -n 1 | sed 's/.*://')"
port2="$(dk port "$name" 2222/tcp | head -n 1 | sed 's/.*://')"
[ -n "$port" ] && [ -n "$port2" ] || fail "no port for the server"
i=0
until dk logs "$name" 2>&1 | grep -q "Server listening"; do
  i=$((i + 1)); [ $i -lt 50 ] || fail "sshd did not start"; sleep 0.2
done
# A second port of the same server, for an entry whose port changes (12).
dk exec "$name" sh -c 'echo "Port 2222" >>/etc/ssh/sshd_config && kill -HUP 1'
i=0
until /usr/bin/ssh-keyscan -T 3 -t ed25519 -p "$port2" 127.0.0.1 2>/dev/null | grep -q ssh-ed25519; do
  i=$((i + 1)); [ $i -lt 30 ] || fail "sshd did not listen on the second port"; sleep 0.3
done

# The key exchange that the system's OpenSSH and the server agree on: the
# first of the client's default list that the server also offers.
client_kex="$(/usr/bin/ssh -F /dev/null -G 127.0.0.1 | sed -n 's/^kexalgorithms //p' | tr ',' '\n')"
server_kex="$(dk exec "$name" /usr/sbin/sshd -T 2>/dev/null | sed -n 's/^kexalgorithms //p' | tr ',' '\n')"
default_kex="$(printf '%s\n' "$client_kex" | while read -r k; do printf '%s\n' "$server_kex" | grep -qx "$k" && { echo "$k"; break; }; done)"
[ -n "$default_kex" ] || fail "no key exchange that the client and the server share"
# Restarts the server with its configuration and waits for both ports.
server_reload() {
  dk exec "$name" sh -c 'kill -HUP 1'
  i=0
  until /usr/bin/ssh-keyscan -T 3 -t ed25519 -p "$port" 127.0.0.1 2>/dev/null | grep -q ssh-ed25519; do
    i=$((i + 1)); [ $i -lt 30 ] || fail "sshd did not come back"; sleep 0.3
  done
}

# Synthetic keys and passwords, made now.
for k in alice bob; do /usr/bin/ssh-keygen -q -t ed25519 -N '' -C "synthetic-$k" -f "$tmp/$k"; done
alice_fp="$(/usr/bin/ssh-keygen -lf "$tmp/alice.pub" | cut -d ' ' -f 2)"
bob_fp="$(/usr/bin/ssh-keygen -lf "$tmp/bob.pub" | cut -d ' ' -f 2)"
pw="Synth-$(od -An -N9 -tx1 /dev/urandom | tr -d ' \n')"
dk exec "$name" adduser -D -s /bin/sh alice >/dev/null
printf 'alice:%s\n' "$pw" | dk exec -i "$name" chpasswd >/dev/null
{ echo "# synthetic test key"; cat "$tmp/alice.pub"; } | dk exec -i "$name" sh -c \
  'cd ~alice && mkdir -p .ssh && cat > .ssh/authorized_keys && chown -R alice:alice .ssh && chmod 700 .ssh && chmod 600 .ssh/authorized_keys'
host_fp="$(dk exec "$name" cat /etc/ssh/ssh_host_ed25519_key.pub | /usr/bin/ssh-keygen -lf - | cut -d ' ' -f 2)"
# The synthetic KDBX fixture's `router` entry: user ops, an obviously fake
# password, and the fixture's own obviously fake password (step 14).
fixture="$repo/core/crates/leyline-vault/tests/fixtures/kdbx/v4-argon2id.kdbx"
fixture_pw="leyline-fixture-not-a-secret"
[ -f "$fixture" ] || fail "no KDBX fixture at $fixture"
dk exec "$name" adduser -D -s /bin/sh ops >/dev/null
printf 'ops:fake-password-router\n' | dk exec -i "$name" chpasswd >/dev/null

# A synthetic agent with both keys.
sock="$tmp/agent.sock"
/usr/bin/ssh-agent -D -a "$sock" >/dev/null 2>&1 &
agent_pid=$!
i=0
until [ -S "$sock" ]; do i=$((i + 1)); [ $i -lt 50 ] || fail "no agent"; sleep 0.1; done
for k in bob alice; do SSH_AUTH_SOCK="$sock" /usr/bin/ssh-add -q "$tmp/$k" 2>/dev/null; done

# A synthetic workspace: a space without routes, so its entries connect
# directly, and one routed resource.
mkdir -p "$ws/spaces/bench/resources" "$ws/spaces/bench/routes"
cat >"$ws/leyline.yml" <<EOF
schema: leyline/v0
kind: workspace
id: eeeeeeee-0000-4000-8000-0000000000b0
name: SSH test
EOF
cat >"$ws/spaces/bench/space.yml" <<EOF
schema: leyline/v0
kind: space
id: eeeeeeee-0000-4000-8000-0000000000b1
name: Test bench
EOF
cat >"$ws/spaces/bench/routes/vpn.yml" <<EOF
schema: leyline/v0
kind: route
id: eeeeeeee-0000-4000-8000-0000000000b2
name: Test VPN
type: external
profile: test-vpn
EOF
resource() { # file id name extra-access-lines [port]
  cat >"$ws/spaces/bench/resources/$1.yml" <<EOF
schema: leyline/v0
kind: resource
id: $2
name: $3
type: device
address: 127.0.0.1
access:
  - id: ssh
    protocol: ssh
    port: ${5:-$port}
$4
EOF
}
resource box eeeeeeee-0000-4000-8000-0000000000c1 box ""
resource keybox eeeeeeee-0000-4000-8000-0000000000c2 keybox "    login: {account: shared, user: alice, key: {provider: ssh-agent, fingerprint: \"$alice_fp\"}}"
resource expectbox eeeeeeee-0000-4000-8000-0000000000c3 expectbox "    identity:
      ssh: [\"SHA256:BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB\"]"
resource routed eeeeeeee-0000-4000-8000-0000000000c4 routed "    route: eeeeeeee-0000-4000-8000-0000000000b2"
resource movebox eeeeeeee-0000-4000-8000-0000000000c5 movebox ""
resource slotbox eeeeeeee-0000-4000-8000-0000000000c7 slotbox "    login: {account: personal, slot: admin, method: key}"
# An emergency entry with the KDBX fixture's `router` entry, and an entry
# without a login (16). Its marks are remembered when the workspace loads.
resource emerbox eeeeeeee-0000-4000-8000-0000000000c8 emerbox "    emergency: true
    login:
      account: shared
      user: ops
      secret: {provider: keepass, database: lab, entry: aaaaaaaa-0007-4000-8000-000000000001}"
resource plainbox eeeeeeee-0000-4000-8000-0000000000c9 plainbox ""
resource vaultbox eeeeeeee-0000-4000-8000-0000000000c6 vaultbox "    login:
      account: shared
      user: ops
      secret: {provider: keepass, database: lab, entry: aaaaaaaa-0007-4000-8000-000000000001}"

app_pid() { "$here/.build/ui/uitool" pid "$here/.build/Leyline Debug.app" 2>/dev/null; }
# The app's own temporary folder, which holds each connection's folder.
app_tmp="$(getconf DARWIN_USER_TEMP_DIR)"
# OpenSSH processes of the app, zombies included.
app_ssh() { ps -A -o ppid=,pid=,stat=,comm= | awk -v p="$1" '$1 == p && $4 ~ /ssh$/'; }
# The folder of the newest connection after the line count given.
new_folder() { tail -n +"$(($1 + 1))" "$log" | sed -n 's/.*ssh started folder=\(leyline-ssh-[0-9a-f-]*\).*/\1/p' | tail -n 1; }

# The sidebar's width, pinned for every launch. The main window saves it as
# split view frames, which `-ApplePersistenceIgnoreState` does not cover, so
# each run would start with the width of the last run. A value in the
# argument domain wins over the saved one. 260 pt is not the minimum (200),
# so a width that was not restored does not pass by chance.
sidebar_width=260
sidebar_frames="(\"0, 0, $sidebar_width, 780, NO, NO\", \"$((sidebar_width + 1)), 0, $((1199 - sidebar_width)), 780, NO, NO\")"

launch() {
  "$ui" launch -AppleLanguages "(en)" -"NSSplitView Subview Frames LeylineMainSplit" "$sidebar_frames" \
    --open "$ws" --ssh-agent-socket "$sock" --ssh-state-dir "$tmp/state" \
    --logins-state "$tmp/no-logins-state.json" >/dev/null
}

# Chooses "Password, typed in the terminal" in the open picker, as alice,
# and connects; the password is then typed at OpenSSH's prompt.
typed_in_terminal() {
  wait_log "$1" "alert shown title=\"Log In As… · $2\""
  "$ui" logins-picker typed-terminal alice | grep -q 'selected="Password, typed in the terminal"' ||
    fail "the picker did not offer typing the password in the terminal"
  "$ui" alert-press 0 >/dev/null
}

# Quits with no session open, waits until the app is gone, and starts it.
relaunch() {
  # A sheet left open blocks Quit: say which instead of waiting.
  if ! said="$("$ui" quit 2>&1)"; then fail "the app did not quit: $said"; fi
  i=0
  while app_pid >/dev/null; do i=$((i + 1)); [ $i -lt 50 ] || fail "the app did not quit"; sleep 0.2; done
  launch
}

"$ui" quit >/dev/null 2>&1 || true
sleep 1
launch

# A picker row in the log: the debug log writes each title with
# `debugDescription` inside an array, which quotes it a second time
# (`rows=["\"Emergency access\"", …]`), so the row's text carries backslashes.
emergency_row='\"Emergency access\"'

echo "== 1. a route is refused"
n=$(lines)
s=$(server_lines)
"$ui" ssh-open spaces/bench/resources/routed.yml ssh >/dev/null
wait_log "$n" "ssh refused reason=route-needed"
wait_log "$n" "alert shown title=\"Leyline cannot open routed\""
"$ui" alert | grep -q "Leyline does not check routes yet" || fail "the refusal does not say why"
"$ui" alert-press 0 >/dev/null
[ -z "$(server_auth "$s")" ] || fail "the routed entry reached the server"

echo "== 2. first use, password, from Connect in the resource's details"
n=$(lines)
s=$(server_lines)
"$ui" select eeeeeeee-0000-4000-8000-0000000000c1 >/dev/null
sleep 1
[ "$(count_log "$n" "ssh tab opened")" = 0 ] || fail "selecting a resource opened a session"
"$ui" snapshot ssh-resource-connect --window >/dev/null
"$ui" ax press resource.access.ssh.connect >/dev/null || fail "no Connect button next to the SSH entry"
wait_log "$n" "alert shown title=\"Trust the host key of box?\""
"$ui" alert | grep -qF "$host_fp" || fail "the alert does not show the host key's fingerprint $host_fp"
"$ui" snapshot ssh-hostkey >/dev/null
"$ui" alert-press 1 >/dev/null
wait_log "$n" "ssh host key confirmed $host_fp"
# The host key comes first; only then does the core choose a login.
wait_log "$n" "logins step picker reason=nothing-to-use"
"$ui" snapshot ssh-login >/dev/null
typed_in_terminal "$n" box
wait_screen "password:"
"$ui" ssh-type "$pw" >/dev/null
"$ui" ssh-key enter >/dev/null
wait_state connected
"$ui" ssh-state | grep -q " kex=$default_kex " || fail "the tab does not name the key exchange $default_kex: $("$ui" ssh-state)"
[ "$(wc -l <"$tmp/state/known_hosts" | tr -d ' ')" = 1 ] || fail "known_hosts should hold one key"
"$ui" snapshot ssh-connected >/dev/null
[ "$(server_auth "$s" | grep -c 'Accepted password for alice')" = 1 ] || fail "expected one accepted password"
[ "$(server_auth "$s" | wc -l | tr -d ' ')" = 1 ] || fail "expected exactly one attempt: $(server_auth "$s")"

echo "== 3. unicode and resize"
width="$("$ui" ssh-state | sed -n 's/.* sidebar=\([0-9-]*\) .*/\1/p')"
[ "$width" = "$sidebar_width" ] || fail "the sidebar is ${width:-unknown} pt wide, not the pinned $sidebar_width pt"
"$ui" ssh-type "printf 'za\\305\\274\\303\\263\\305\\202\\304\\207 \\346\\227\\245\\346\\234\\254\\350\\252\\236 ok\\n'" >/dev/null
"$ui" ssh-key enter >/dev/null
wait_screen "zażółć 日本語 ok"
"$ui" ssh-resize 1000 560 >/dev/null
size="$("$ui" ssh-state | sed -n 's/.* size=\([0-9]*\)x\([0-9]*\).*/\2 \1/p')"
[ -n "$size" ] || fail "the session state has no size"
"$ui" ssh-type "stty size" >/dev/null
"$ui" ssh-key enter >/dev/null
wait_screen "$size"
"$ui" ssh-resize 760 420 >/dev/null
size2="$("$ui" ssh-state | sed -n 's/.* size=\([0-9]*\)x\([0-9]*\).*/\2 \1/p')"
[ -n "$size2" ] || fail "the session state has no size after the resize"
[ "$size" != "$size2" ] || fail "the size did not change ($size, $size2)"
"$ui" ssh-type "clear; stty size" >/dev/null
"$ui" ssh-key enter >/dev/null
wait_screen "$size2"
"$ui" snapshot ssh-unicode >/dev/null

echo "== 4. disconnect and reconnect"
n=$(lines)
"$ui" ssh-disconnect >/dev/null
wait_state "ended:ended"
# A classic key exchange only, for this reconnection.
dk exec "$name" sh -c 'echo "KexAlgorithms curve25519-sha256" >>/etc/ssh/sshd_config'
server_reload
n=$(lines)
s=$(server_lines)
"$ui" ssh-reconnect >/dev/null
typed_in_terminal "$n" box
wait_screen "password:"
tail -n +"$((n + 1))" "$log" | grep -q "Trust the host key" && fail "a known host key was asked again"
"$ui" ssh-type "$pw" >/dev/null
"$ui" ssh-key enter >/dev/null
wait_state connected
"$ui" ssh-state | grep -q " kex=curve25519-sha256 " || fail "the tab does not name the classic key exchange: $("$ui" ssh-state)"
"$ui" snapshot ssh-classic-kex >/dev/null
dk exec "$name" sh -c 'sed -i "/^KexAlgorithms /d" /etc/ssh/sshd_config'
server_reload
"$ui" ssh-type "exit" >/dev/null
"$ui" ssh-key enter >/dev/null
wait_state "ended:ended"
[ "$(server_auth "$s" | grep -c 'Accepted password for alice')" = 1 ] || fail "the reconnection made other than one attempt"

echo "== 5. a wrong password stops after one attempt"
n=$(lines)
s=$(server_lines)
"$ui" ssh-reconnect >/dev/null
typed_in_terminal "$n" box
wait_screen "password:"
"$ui" ssh-type "wrong-$pw" >/dev/null
"$ui" ssh-key enter >/dev/null
wait_state "ended:rejected"
sleep 3
"$ui" ssh-state | grep -q "state=ended:rejected" || fail "the session did not stay stopped"
[ "$(server_auth "$s" | wc -l | tr -d ' ')" = 1 ] || fail "expected one attempt: $(server_auth "$s")"
server_auth "$s" | grep -q "Failed password for alice" || fail "no failed password on the server"
"$ui" snapshot ssh-rejected >/dev/null

echo "== 5b. a server that does not answer is not a changed key"
n=$(lines)
dk pause "$name" >/dev/null
"$ui" ssh-reconnect >/dev/null
# The host key is read first, so no login is asked for.
wait_state stopped 30
tail -n +"$((n + 1))" "$log" | grep -q "Log In As" && fail "a login was asked for before the host key was read"
"$ui" ssh-state | grep -q "cannot be reached" || fail "the stop does not say the host cannot be reached: $("$ui" ssh-state)"
tail -n +"$((n + 1))" "$log" | grep -q "The host key changed" && fail "no answer was shown as a changed host key"
"$ui" snapshot ssh-unreachable >/dev/null
dk unpause "$name" >/dev/null
n=$(lines)
s=$(server_lines)
"$ui" ssh-reconnect >/dev/null
typed_in_terminal "$n" box
wait_screen "password:"
"$ui" ssh-type "$pw" >/dev/null
"$ui" ssh-key enter >/dev/null
wait_state connected
[ "$(server_auth "$s" | grep -c 'Accepted password for alice')" = 1 ] || fail "the tab did not connect again"

echo "== 5c. closing a connected tab ends everything"
pid="$(app_pid)" || fail "no app"
folder="$(new_folder "$n")"
[ -n "$folder" ] && [ -d "$app_tmp/$folder" ] || fail "no connection folder ($folder)"
[ -n "$(app_ssh "$pid")" ] || fail "no OpenSSH process of the app"
n=$(lines)
"$ui" close-tab >/dev/null
wait_log "$n" "alert shown title=\"Disconnect from box?\""
"$ui" alert | grep -q "Closing the tab ends the session" || fail "the question does not say what closing does"
"$ui" alert-press 0 >/dev/null
wait_log "$n" "ssh ended folder=$folder"
sleep 1
[ -z "$(app_ssh "$pid")" ] || fail "OpenSSH is left after the tab closed: $(app_ssh "$pid")"
[ ! -e "$app_tmp/$folder" ] || fail "the connection folder is left after the tab closed"
"$ui" sessions | grep "^session" | grep -q "end=-" && fail "a closed tab's session has no end"

echo "== 5d. a second SSH tab of the same entry is its own session"
n=$(lines)
s=$(server_lines)
"$ui" sidebar-open eeeeeeee-0000-4000-8000-0000000000c1 >/dev/null
typed_in_terminal "$n" box
wait_screen "password:"
"$ui" ssh-type "$pw" >/dev/null
"$ui" ssh-key enter >/dev/null
wait_state connected
first_folder="$(new_folder "$n")"
n=$(lines)
"$ui" new-tab >/dev/null
wait_log "$n" "ssh tab opened access=ssh"
# Its own login flow: the picker again, but not the host key, which is
# confirmed for this access entry.
typed_in_terminal "$n" box
wait_screen "password:"
tail -n +"$((n + 1))" "$log" | grep -q "Trust the host key" && fail "the second tab asked for a confirmed host key"
"$ui" ssh-type "$pw" >/dev/null
"$ui" ssh-key enter >/dev/null
wait_state connected
second_folder="$(new_folder "$n")"
[ -n "$second_folder" ] && [ "$second_folder" != "$first_folder" ] || fail "the second tab has no connection of its own"
[ "$(server_auth "$s" | grep -c 'Accepted password for alice')" = 2 ] || fail "expected one attempt per tab: $(server_auth "$s")"
[ "$("$ui" state | grep -o 'session:box' | wc -l | tr -d ' ')" = 2 ] || fail "expected two tabs of box: $("$ui" state)"
# Side by side; Open goes to the tab that was active last.
"$ui" group-move new | grep -q "count=2 focused=2" || fail "the second tab did not move to a new group: $("$ui" groups)"
"$ui" ssh-type "echo second-tab-only" >/dev/null
"$ui" ssh-key enter >/dev/null
wait_screen "second-tab-only"
"$ui" group-focus previous | grep -q "count=2 focused=1" || fail "focus did not move to the first group"
"$ui" ssh-screen | grep -q "second-tab-only" && fail "the first tab shows the second tab's text"
"$ui" group-focus next >/dev/null
"$ui" ssh-open spaces/bench/resources/box.yml ssh >/dev/null
"$ui" groups | grep -q "count=2 focused=2" || fail "Open did not go to the most recently active tab: $("$ui" groups)"
[ "$("$ui" state | grep -o 'session:box' | wc -l | tr -d ' ')" = 2 ] || fail "plain Open added a tab"
# Closing one tab ends only its session.
n=$(lines)
"$ui" close-tab >/dev/null
wait_log "$n" "alert shown title=\"Disconnect from box?\""
"$ui" alert-press 0 >/dev/null
wait_log "$n" "ssh ended folder=$second_folder"
"$ui" groups | grep -q "count=1 focused=1" || fail "the second group did not close with its last tab"
wait_state connected
[ -d "$app_tmp/$first_folder" ] || fail "closing the second tab removed the first tab's connection folder"
[ "$("$ui" sessions | grep '^session' | grep -c 'end=-')" = 1 ] || fail "expected the first tab's session to run on"
n=$(lines)
"$ui" close-tab >/dev/null
wait_log "$n" "alert shown title=\"Disconnect from box?\""
"$ui" alert-press 0 >/dev/null
wait_log "$n" "ssh ended folder=$first_folder"

echo "== 6. a key from the agent"
n=$(lines)
s=$(server_lines)
"$ui" ssh-open spaces/bench/resources/keybox.yml ssh >/dev/null
wait_log "$n" "alert shown title=\"Trust the host key of keybox?\""
"$ui" alert-press 1 >/dev/null
# The workspace suggests alice with her key: one screen and one click
# confirm the binding and the first use.
wait_log "$n" "alert shown title=\"Use this login for keybox?\""
confirm="$("$ui" alert)"
echo "$confirm" | grep -q "Account: alice" || fail "the confirmation does not name the account: $confirm"
echo "$confirm" | grep -qF "$alice_fp" || fail "the confirmation does not name the key: $confirm"
"$ui" snapshot ssh-confirm >/dev/null
"$ui" alert-press 0 >/dev/null
wait_log "$n" "logins step ready method=key"
wait_state connected
auth="$(server_auth "$s")"
[ "$(echo "$auth" | wc -l | tr -d ' ')" = 1 ] || fail "expected one attempt: $auth"
echo "$auth" | grep -q "Accepted publickey for alice .*$alice_fp" || fail "not alice's key: $auth"
dk logs "$name" 2>&1 | tail -n +"$((s + 1))" | grep -qF "$bob_fp" && fail "bob's key reached the server"
"$ui" ssh-type "exit" >/dev/null
"$ui" ssh-key enter >/dev/null
wait_state "ended:ended"

echo "== 10. Open Quickly offers the access entry"
n=$(lines)
"$ui" palette "keybox ssh" | grep -q "palette results=keybox › SSH (ssh) | keybox" ||
  fail "Open Quickly does not list the access entry first: $(tail -1 "$log")"
"$ui" palette-open >/dev/null
# The key's binding was confirmed in step 6, so auto connects without
# asking, with the one key. It runs before 7 and 8, since step 8 changes the
# server's host key, which would then stop keybox hard.
wait_log "$n" "logins step ready method=key"
wait_state connected
tail -n +"$((n + 1))" "$log" | grep -q "alert shown" && fail "a bound login asked again"
"$ui" ssh-type "exit" >/dev/null
"$ui" ssh-key enter >/dev/null
wait_state "ended:ended"
# Eight records, as the GUI run of #4 counted: step 5d adds two (the second tab), and this step one.
"$ui" sessions | grep -q "sessions count=8" || fail "expected eight session records"

echo "== 7. an expected fingerprint that does not match"
n=$(lines)
s=$(server_lines)
"$ui" ssh-open spaces/bench/resources/expectbox.yml ssh >/dev/null
wait_log "$n" "alert shown title=\"The host key is not the expected one\""
"$ui" alert-press 0 >/dev/null
wait_state stopped-hard
[ -z "$(server_auth "$s")" ] || fail "a login reached the server"

echo "== 8. a changed host key"
dk exec "$name" sh -c "rm -f /etc/ssh/ssh_host_ed25519_key /etc/ssh/ssh_host_ed25519_key.pub && ssh-keygen -q -t ed25519 -N '' -f /etc/ssh/ssh_host_ed25519_key && kill -HUP 1"
sleep 1
i=0
until /usr/bin/ssh-keyscan -T 3 -t ed25519 -p "$port" 127.0.0.1 2>/dev/null | grep -q ssh-ed25519; do
  i=$((i + 1)); [ $i -lt 30 ] || fail "sshd did not come back"; sleep 0.3
done
n=$(lines)
s=$(server_lines)
"$ui" ssh-open spaces/bench/resources/box.yml ssh >/dev/null
wait_log "$n" "alert shown title=\"The host key changed\""
"$ui" alert | grep -qF "$host_fp" || fail "the stop does not name the confirmed key"
"$ui" snapshot ssh-changed >/dev/null
"$ui" alert-press 0 >/dev/null
wait_state stopped-hard
sleep 1
[ -z "$(server_auth "$s")" ] || fail "a login reached the server after the key changed"
[ "$(wc -l <"$tmp/state/known_hosts" | tr -d ' ')" = 2 ] || fail "the confirmed keys changed"

echo "== 9. session records and the log"
records="$("$ui" sessions)"
echo "$records" | grep -q "sessions count=8" || fail "expected 8 session records: $records"
echo "$records" | grep -q "result=rejected" || fail "no rejected record"
echo "$records" | grep -q "method=agent-key key=$alice_fp" || fail "no agent key record"
echo "$records" | grep "^session" | grep -q "end=-" && fail "a session has no end"
grep -qF -- "$pw" "$log" && fail "the password is in the bridge's log"
dk logs "$name" >/dev/null 2>&1

echo "== 11. closing the workspace, the window and the app with a session open"
n=$(lines)
"$ui" ssh-open spaces/bench/resources/movebox.yml ssh >/dev/null
wait_log "$n" "alert shown title=\"Trust the host key of movebox?\""
"$ui" alert-press 1 >/dev/null
typed_in_terminal "$n" movebox
wait_screen "password:"
"$ui" ssh-type "$pw" >/dev/null
"$ui" ssh-key enter >/dev/null
wait_state connected
folder="$(new_folder "$n")"
[ -n "$folder" ] && [ -d "$app_tmp/$folder" ] || fail "no connection folder ($folder)"
n=$(lines)
"$ui" close-workspace >/dev/null
wait_log "$n" "alert shown title=\"Disconnect from movebox?\""
"$ui" alert | grep -q "Closing the workspace ends the session" || fail "closing the workspace does not say it ends the session"
"$ui" alert-press 1 >/dev/null
sleep 1
"$ui" ssh-state | grep -q "state=connected " || fail "the session ended after Cancel"
n=$(lines)
"$ui" window-close >/dev/null
wait_log "$n" "alert shown title=\"Disconnect from movebox?\""
"$ui" alert | grep -q "Quitting Leyline ends the session" || fail "closing the window does not say it ends the session"
"$ui" alert-press 1 >/dev/null
sleep 1
"$ui" ssh-state | grep -q "state=connected " || fail "the session ended after Cancel"
n=$(lines)
"$ui" quit >/dev/null
wait_log "$n" "alert shown title=\"Disconnect from movebox?\""
"$ui" alert-press 0 >/dev/null
i=0
while app_pid >/dev/null; do i=$((i + 1)); [ $i -lt 50 ] || fail "the app did not quit after Disconnect"; sleep 0.2; done
[ ! -e "$app_tmp/$folder" ] || fail "the connection folder is left after quitting"

echo "== 12. a changed port is a changed address"
resource movebox eeeeeeee-0000-4000-8000-0000000000c5 movebox "" "$port2"
launch
n=$(lines)
s=$(server_lines)
"$ui" ssh-open spaces/bench/resources/movebox.yml ssh >/dev/null
wait_log "$n" "alert shown title=\"The address of movebox changed\""
"$ui" alert | grep -qF "127.0.0.1:$port2" || fail "the question does not name the new address"
"$ui" snapshot ssh-address-changed >/dev/null
"$ui" alert-press 0 >/dev/null
wait_state idle
[ -z "$(server_auth "$s")" ] || fail "a login reached the server"

echo "== 13. an expected fingerprint added after a confirmation"
resource movebox eeeeeeee-0000-4000-8000-0000000000c5 movebox "    identity:
      ssh: [\"SHA256:BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB\"]"
relaunch
n=$(lines)
s=$(server_lines)
"$ui" ssh-open spaces/bench/resources/movebox.yml ssh >/dev/null
wait_log "$n" "alert shown title=\"The host key is not the expected one\""
"$ui" alert | grep -q "confirmed earlier" || fail "the stop does not say the key was confirmed earlier"
"$ui" alert-press 0 >/dev/null
wait_state stopped-hard
sleep 1
[ -z "$(server_auth "$s")" ] || fail "a login reached the server although the workspace expects another key"

echo "== 14. a login from a vault set up in Settings"
n=$(lines)
s=$(server_lines)
"$ui" settings-open >/dev/null
state="$("$ui" settings-state)"
echo "$state" | grep -q '\[kdbx:lab status=notSetUp workspace=true mapping=none\]' ||
  fail "Settings do not list the workspace's KDBX alias as not set up: $state"
"$ui" snapshot settings-unmapped >/dev/null
# Before it is set up, the picker says why, and nothing is sent.
"$ui" ssh-open spaces/bench/resources/vaultbox.yml ssh >/dev/null
wait_log "$n" "alert shown title=\"Trust the host key of vaultbox?\""
"$ui" alert-press 1 >/dev/null
wait_log "$n" "logins step picker reason=vault-not-mapped"
wait_log "$n" "alert shown title=\"Log In As… · vaultbox\""
"$ui" alert | grep -q "not set up on this computer" || fail "the picker does not say the vault is not set up"
"$ui" alert-press 1 >/dev/null
wait_state idle
# Set up in Settings, through the same call as the sheet's Save. The path
# is the synthetic fixture's, kept as given; a relative path is refused.
"$ui" settings-map-kdbx kdbx:lab "lab.kdbx" | grep -q "settings map failed" || fail "a relative path was accepted"
"$ui" settings-map-kdbx kdbx:lab "$fixture" | grep -q "settings map ok changed=true dropped=0" ||
  fail "the vault was not set up"
"$ui" settings-state | grep -qF "[kdbx:lab status=locked workspace=true mapping=kdbx path=\"$fixture\"" ||
  fail "Settings do not show the vault set up and locked"
"$ui" snapshot settings-mapped >/dev/null
# The automatic lock time: kept, and refused out of range.
"$ui" settings-minutes 30 | grep -q "ok=true now=30" || fail "the automatic lock time was not set"
"$ui" settings-minutes 241 | grep -q "ok=false now=30" || fail "241 minutes were accepted"
# The stepper tells VoiceOver the minutes, not 0.
"$ui" ax tree 30 | grep "id=settings.minutes.stepper" | grep -q 'value="30"' ||
  fail "the automatic lock stepper does not report 30 minutes to accessibility"
# Connect: unlock, confirm once, one attempt with the vault's password.
n=$(lines)
"$ui" ssh-reconnect >/dev/null
wait_log "$n" "logins step unlock vault=kdbx:lab"
wait_log "$n" 'alert shown title="Unlock KeePassXC database “lab”"'
"$ui" alert-field "$fixture_pw" >/dev/null
"$ui" alert-press 0 >/dev/null
wait_log "$n" "logins unlocked"
wait_log "$n" "alert shown title=\"Use this login for vaultbox?\""
"$ui" alert | grep -q "Account: ops" || fail "the confirmation does not name the vault entry's account"
"$ui" alert-press 0 >/dev/null
wait_log "$n" "logins step ready method=password delivers=true"
wait_state connected
auth="$(server_auth "$s")"
[ "$(echo "$auth" | wc -l | tr -d ' ')" = 1 ] || fail "expected one attempt: $auth"
echo "$auth" | grep -q "Accepted password for ops" || fail "the vault's password did not log in: $auth"
"$ui" settings-state | grep -q '\[kdbx:lab status=unlocked' || fail "Settings do not show the vault unlocked"
"$ui" ssh-type "exit" >/dev/null
"$ui" ssh-key enter >/dev/null
wait_state "ended:ended"
# Removing the mapping drops the binding and locks the vault.
"$ui" settings-remove kdbx:lab | grep -q "settings remove ok changed=true dropped=1" ||
  fail "removing the mapping did not drop its binding"
"$ui" settings-state | grep -q '\[kdbx:lab status=notSetUp' || fail "the vault is still set up"
"$ui" settings-minutes 15 >/dev/null
"$ui" settings-close >/dev/null
grep -qF -- "$fixture_pw" "$log" && fail "the vault's password is in the bridge's log"

echo "== 15. a personal login slot set up in Settings"
n=$(lines)
s=$(server_lines)
"$ui" settings-open >/dev/null
"$ui" settings-pane logins | grep -q 'pane=logins title="Logins"' || fail "the Logins pane is not shown"
state="$("$ui" settings-slots-state)"
echo "$state" | grep -q '\[admin status=notSetUp workspace=true login=none separate=-\]' ||
  fail "Settings do not list the workspace's slot as not set up: $state"
"$ui" snapshot settings-slots-unset >/dev/null
# Before it is set up, the picker names the slot and offers to set it up;
# nothing is sent.
"$ui" ssh-open spaces/bench/resources/slotbox.yml ssh >/dev/null
wait_log "$n" "alert shown title=\"Trust the host key of slotbox?\""
"$ui" alert-press 1 >/dev/null
wait_log "$n" "logins step picker reason=slot-not-mapped slot=admin"
wait_log "$n" "alert shown title=\"Log In As… · slotbox\""
"$ui" alert | grep -qF 'Set Up Your Login for “admin”…' || fail "the picker does not offer to set up the slot"
"$ui" snapshot ssh-slot-picker >/dev/null
"$ui" alert-press 2 >/dev/null
wait_log "$n" "logins set up slot=admin"
wait_log "$n" "settings slot editor opened slot=admin resource=-"
wait_state idle
"$ui" settings-slots-state | grep -q "editing=admin" || fail "the sheet for the slot is not open"
"$ui" snapshot settings-slot-sheet >/dev/null
[ -z "$(server_auth "$s")" ] || fail "a login reached the server before the slot was set up"
# Escape closes the sheet, and so does Cancel, with the app still running
# (closing it crashed the app before).
"$ui" settings-slot-escape | grep -q "settings slot escape sent" || fail "no sheet to send Escape to"
sleep 1
app_pid >/dev/null || fail "the app ended when Escape closed the slot's sheet"
"$ui" settings-slots-state | grep -q "editing=-" || fail "Escape did not close the slot's sheet"
"$ui" settings-slot-edit admin | grep -q "editing=admin" || fail "the slot's sheet did not open again"
"$ui" ax press settings.slot.editor.cancel >/dev/null
sleep 1
app_pid >/dev/null || fail "the app ended when Cancel closed the slot's sheet"
"$ui" settings-slots-state | grep -q "editing=-" || fail "Cancel did not close the slot's sheet"
# Set up with alice's key, through the same call as the sheet's Save. A
# user name with a space is refused, and nothing changes.
"$ui" settings-slot-key admin "al ice" "$alice_fp" | grep -q "settings slot failed Invalid(check: .*badUser)" ||
  fail "a user name with a space was accepted"
"$ui" settings-slot-key admin alice "$alice_fp" | grep -q "settings slot ok changed=true dropped=0" ||
  fail "the slot was not set up"
"$ui" settings-slots-state | grep -q '\[admin status=setUp workspace=true login=user="alice" methods=key preferred=key' ||
  fail "Settings do not show the slot set up"
"$ui" snapshot settings-slot-set >/dev/null
# VoiceOver reads the row's buttons with the slot's name (issue #10).
"$ui" ax tree 30 | grep "id=settings.slot.admin.edit" | grep -q 'label=".*admin' ||
  fail "the slot's Change button does not name the slot for VoiceOver"
# The sheet's own Save, with the login as it is: saved, closed, and the app
# keeps running.
n=$(lines)
"$ui" settings-slot-edit admin | grep -q "editing=admin" || fail "the slot's sheet did not open"
"$ui" ax press settings.slot.editor.save >/dev/null
wait_log "$n" "settings slot saved slot=admin resource=-"
sleep 1
app_pid >/dev/null || fail "the app ended when Save closed the slot's sheet"
"$ui" settings-slots-state | grep -q "editing=-" || fail "Save did not close the slot's sheet"
# Connect: confirm once, one attempt with only alice's key.
n=$(lines)
"$ui" ssh-reconnect >/dev/null
wait_log "$n" "alert shown title=\"Use this login for slotbox?\""
"$ui" alert | grep -q "Account: alice" || fail "the confirmation does not name the slot's account"
"$ui" alert | grep -qF "$alice_fp" || fail "the confirmation does not name the slot's key"
"$ui" alert-press 0 >/dev/null
wait_log "$n" "logins step ready method=key delivers=false"
wait_state connected
auth="$(server_auth "$s")"
[ "$(echo "$auth" | wc -l | tr -d ' ')" = 1 ] || fail "expected one attempt: $auth"
echo "$auth" | grep -q "Accepted publickey for alice" || fail "the slot's key did not log in: $auth"
"$ui" ssh-type "exit" >/dev/null
"$ui" ssh-key enter >/dev/null
wait_state "ended:ended"
# Another key for the slot: the binding goes, and the next use asks again.
"$ui" settings-slot-key admin alice "$bob_fp" | grep -q "settings slot ok changed=true dropped=1" ||
  fail "changing the slot did not drop its binding"
n=$(lines)
"$ui" ssh-reconnect >/dev/null
wait_log "$n" "alert shown title=\"Use this login for slotbox?\""
"$ui" alert | grep -qF "$bob_fp" || fail "the question does not name the new key"
"$ui" alert-press 1 >/dev/null
wait_state idle
# Removing the slot: the picker names it again.
"$ui" settings-slot-remove admin | grep -q "settings slot remove ok changed=true" || fail "the slot was not removed"
"$ui" settings-slots-state | grep -q '\[admin status=notSetUp' || fail "the slot is still set up"
n=$(lines)
"$ui" ssh-reconnect >/dev/null
wait_log "$n" "logins step picker reason=slot-not-mapped slot=admin"
"$ui" alert-press 1 >/dev/null
wait_state idle
"$ui" settings-pane vaults >/dev/null
"$ui" settings-close >/dev/null

echo "== 16. emergency access"
router="aaaaaaaa-0007-4000-8000-000000000001"
"$ui" settings-map-kdbx kdbx:lab "$fixture" | grep -q "settings map ok" || fail "the vault was not set up again"
# Auto never uses an emergency entry; the bar names the command that does.
n=$(lines)
s=$(server_lines)
"$ui" ssh-open spaces/bench/resources/emerbox.yml ssh >/dev/null
wait_log "$n" "alert shown title=\"Trust the host key of emerbox?\""
"$ui" alert-press 1 >/dev/null
wait_log "$n" "logins step refused reason=emergency-never-automatic"
wait_state stopped
"$ui" ssh-state | grep -qF "Session › Log In As…" || fail "the refusal does not name Session › Log In As…: $("$ui" ssh-state)"
"$ui" ssh-state | grep -qF "Log In As….." && fail "the refusal has a doubled full stop"
"$ui" ax tree 14 | grep -q "id=ssh.logInAs" || fail "the bar does not offer Log In As…"
"$ui" snapshot ssh-emergency-refused >/dev/null
# Session › Log In As…: the picker on request; unlock, then the entry.
n=$(lines)
"$ui" ssh-tab-log-in-as >/dev/null
wait_log "$n" "logins step picker reason=person-asked"
wait_log "$n" "alert shown title=\"Log In As… · emerbox\""
"$ui" logins-picker unlock:kdbx:lab >/dev/null
"$ui" alert-press 0 >/dev/null
wait_log "$n" 'alert shown title="Unlock KeePassXC database “lab”"'
"$ui" alert-field "$fixture_pw" >/dev/null
n=$(lines)
"$ui" alert-press 0 >/dev/null
wait_log "$n" "logins unlocked"
wait_log "$n" "alert shown title=\"Log In As… · emerbox\""
"$ui" logins-picker "entry:$router" | grep -qF "$emergency_row" || fail "the picker does not list the entry under Emergency access"
"$ui" alert-press 0 >/dev/null
# Issue #5: one emergency screen, which on the first use also shows the
# binding; one click confirms both, and the attempt follows with no second
# emergency screen and no separate binding screen.
wait_log "$n" "logins step confirm-emergency binding=true"
wait_log "$n" "alert shown title=\"Use emergency access to emerbox?\""
"$ui" alert | grep -q "This login is for emergencies" || fail "the emergency screen does not say so"
"$ui" alert | grep -qF "Account: ops" || fail "the emergency screen does not name the account"
"$ui" alert | grep -qF "Method: Password" || fail "the emergency screen does not show the binding's method"
"$ui" alert | grep -qF "Uses: " || fail "the emergency screen does not show the vault entry it binds"
"$ui" alert | grep -qF "Leyline remembers which login goes to this target on this computer." ||
  fail "the emergency screen does not say the binding is remembered"
"$ui" snapshot ssh-emergency-screen >/dev/null
"$ui" alert-press 0 >/dev/null
wait_log "$n" "logins step ready method=password delivers=true"
[ "$(count_log "$n" 'alert shown title="Use emergency access to emerbox?"')" = 1 ] ||
  fail "the emergency screen was shown more than once (issue #5)"
[ "$(count_log "$n" 'alert shown title="Use this login for emerbox?"')" = 0 ] ||
  fail "the binding had its own screen after the emergency screen (issue #5)"
wait_state connected
wait_log "$n" "alert shown title=\"You used emergency access to emerbox\""
"$ui" alert-press 0 >/dev/null
auth="$(server_auth "$s")"
[ "$(echo "$auth" | wc -l | tr -d ' ')" = 1 ] || fail "expected one attempt: $auth"
echo "$auth" | grep -q "Accepted password for ops" || fail "the emergency login did not log in: $auth"
"$ui" ssh-type "exit" >/dev/null
"$ui" ssh-key enter >/dev/null
wait_state "ended:ended"
"$ui" sessions | grep "resource=eeeeeeee-0000-4000-8000-0000000000c8" | grep -q "emergency=true" ||
  fail "the emergency use is not recorded as emergency=true: $("$ui" sessions)"
# Never remembered: Log In As… again on emerbox asks for the emergency
# screen again; the binding is saved, so it shows the access without it.
n=$(lines)
"$ui" ssh-tab-log-in-as >/dev/null
wait_log "$n" "alert shown title=\"Log In As… · emerbox\""
"$ui" logins-picker "entry:$router" | grep -qF "$emergency_row" || fail "the picker does not list the entry under Emergency access"
"$ui" alert-press 0 >/dev/null
wait_log "$n" "logins step confirm-emergency binding=false"
wait_log "$n" "alert shown title=\"Use emergency access to emerbox?\""
"$ui" alert | grep -qF "Uses: " && fail "a second use shows the binding again"
"$ui" alert-press 1 >/dev/null
wait_state idle
# An emergency account is recognised on its resource only (ADR 0004): the
# same vault entry in plainbox's picker is an ordinary row, and it fills
# with the ordinary binding, without the emergency screen or record.
n=$(lines)
s=$(server_lines)
"$ui" ssh-log-in-as spaces/bench/resources/plainbox.yml ssh >/dev/null
wait_log "$n" "alert shown title=\"Trust the host key of plainbox?\""
"$ui" alert-press 1 >/dev/null
wait_log "$n" "logins step picker reason=person-asked"
wait_log "$n" "alert shown title=\"Log In As… · plainbox\""
picked="$("$ui" logins-picker "entry:$router")"
echo "$picked" | grep -q "selected=" || fail "the picker has no vault entry: $picked"
echo "$picked" | grep -qF "$emergency_row" && fail "plainbox's picker lists emerbox's emergency entry under Emergency access"
"$ui" alert-press 0 >/dev/null
wait_log "$n" "alert shown title=\"Use this login for plainbox?\""
"$ui" alert-press 0 >/dev/null
wait_log "$n" "logins step ready method=password delivers=true"
[ "$(count_log "$n" 'alert shown title="Use emergency access to plainbox?"')" = 0 ] ||
  fail "an emergency secret of another resource took the emergency path"
wait_state connected
[ "$(server_auth "$s" | wc -l | tr -d ' ')" = 1 ] || fail "expected one attempt: $(server_auth "$s")"
"$ui" ssh-type "exit" >/dev/null
"$ui" ssh-key enter >/dev/null
wait_state "ended:ended"
"$ui" sessions | grep "resource=eeeeeeee-0000-4000-8000-0000000000c9" | grep -q "emergency=false" ||
  fail "the ordinary row was recorded as emergency access: $("$ui" sessions)"
[ "$(count_log "$n" 'alert shown title="You used emergency access to plainbox"')" = 0 ] ||
  fail "the ordinary row showed the emergency reminder"
"$ui" settings-remove kdbx:lab >/dev/null
grep -qF -- "$fixture_pw" "$log" && fail "the vault's password is in the bridge's log"

echo "PASS: SSH tab"
