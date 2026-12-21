#!/bin/sh
# Drives the Debug app through SFTP and Telnet in the terminal tab and VNC in
# Screen Sharing, against disposable servers made for this run, and checks
# what the app shows and what the servers logged:
#
#   1. SFTP, first use: the host key to confirm first, then the core's
#      picker (Log In As…), a password typed in it, one attempt,
#      the sftp prompt, and the server's sftp subsystem;
#   2. SFTP with an expected fingerprint that does not match: a stop before
#      any login is asked for, and no attempt on the server;
#   3. Telnet: the plain text warning, where Cancel makes no connection;
#   4. Telnet after Connect Anyway: the login typed by the person, window
#      size and terminal type negotiated, an unknown option refused, a
#      resize that the server sees, and the end when the server closes;
#   5. VNC: the question names Screen Sharing; Cancel opens nothing, and
#      Open gives a vnc:// link with only the host and port (the app runs
#      with --no-external-apps, so Screen Sharing is never started);
#   6. the session records, and no password in the bridge's log.
#
# Step 1 also checks the terminal's look (ADR 0033, section 7): the light and
# the dark palette following the appearance, their Increase Contrast variants
# (the system's setting is not changed), and the theme, size
# and font set in Settings > Terminal changing the open terminal, with
# snapshots.
#
#   ui-terminal.sh [en|pl]   the interface language, en by default
#
# The SSH server is the image of prototype 5 (leyline-p5-sshd:local), on
# 127.0.0.1, with its built-in SFTP turned on for the run. The Telnet server
# (telnet_lab.py) runs in a python:3-alpine container that publishes no port
# and is reached at the container's own address, as the web tab's panel
# (ui-web.sh). The VNC host is a documentation address that is never
# contacted. Both use a Docker context that must be a local unix socket
# (default: orbstack). Logins are synthetic, made for the run, and removed at
# the end with the containers, also after a failure.
#
# Needs a logged-in session (scripts/check-ui-env.sh) and the Debug app
# (run.sh --debug --build-only). The person's own SSH agent, ~/.ssh and
# Leyline's real known_hosts are never used, and logins use a store in memory
# (--logins-state with no file), never the person's keychain.
set -eu
lang="${1:-en}"
case "$lang" in en | pl) ;; *) echo "usage: ui-terminal.sh [en|pl]" >&2; exit 2 ;; esac
here="$(cd "$(dirname "$0")/.." && pwd -P)"
repo="$(cd "$here/../.." && pwd -P)"
ui="$here/scripts/ui.sh"
log="$here/.build/ui/bridge.log"
context="${LEYLINE_UI_DOCKER_CONTEXT:-orbstack}"
sshd_image="leyline-p5-sshd:local"
lab_image="python:3-alpine"
sshd="leyline-ui-term-sshd-$$"
telnetd="leyline-ui-term-telnet-$$"
label="leyline-ui-terminal"
ws="$here/.build/ui/terminal-test/workspace"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/leyline-ui-terminal.XXXXXX")"
tmp="$(cd "$tmp" && pwd -P)"
dk() { docker --context "$context" "$@"; }
# An interface string in the language of the run, by its English key.
T() { python3 -I "$here/scripts/xc_text.py" "$lang" "$@" || exit 1; }
if [ "$lang" = pl ]; then plain="zwykłym tekstem"; outside="poza Leyline"; else plain="plain text"; outside="outside Leyline"; fi
# Git has a title with the same English key, which xc_text.py would take.
if [ "$lang" = pl ]; then hostkey_title="Zaufać kluczowi hosta zasobu filebox?"; else hostkey_title="Trust the host key of filebox?"; fi
# The terminal's settings and what the selected session shows, one line.
look() { "$ui" settings-terminal-state; }
look_has() { look | grep -qF -- "$1" || fail "the terminal does not have $1: $(look)"; }
grid() { look | sed -n 's/.* grid=\([0-9]*\)x\([0-9]*\).*/\2 \1/p'; }
reset_look() {
  "$ui" settings-terminal theme system >/dev/null
  "$ui" settings-terminal font "SF Mono" >/dev/null
  "$ui" settings-terminal size 13 >/dev/null
}

cleanup() {
  # The Debug app keeps the terminal's settings; leave the defaults.
  reset_look >/dev/null 2>&1 || true
  "$ui" quit >/dev/null 2>&1 || true
  sleep 1
  tool="$here/.build/ui/uitool"
  if [ -x "$tool" ] && pid="$("$tool" pid "$here/.build/Leyline Debug.app" 2>/dev/null)"; then kill "$pid" 2>/dev/null || true; fi
  for n in "$sshd" "$telnetd"; do
    for cid in $(dk ps -aq --filter "name=^$n\$" --filter "label=$label" 2>/dev/null); do dk rm -f "$cid" >/dev/null 2>&1 || true; done
  done
  rm -rf "$tmp" "$here/.build/ui/terminal-test"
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
  limit=$((${3:-15} * 10))
  while [ $i -lt $limit ]; do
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
  while [ $i -lt "$((${2:-15} * 5))" ]; do
    if "$ui" ssh-state | grep -q -- "state=$1 "; then return 0; fi
    sleep 0.2
    i=$((i + 1))
  done
  "$ui" ssh-state >&2 || true
  fail "the session never reached state $1"
}

# Log lines of a container after the line count given.
count() { dk logs "$1" 2>&1 | wc -l | tr -d ' '; }
since() { dk logs "$1" 2>&1 | tail -n +"$(($2 + 1))"; }
ssh_auth() { since "$sshd" "$1" | grep -E '(Accepted|Failed) (password|publickey|keyboard-interactive)' || true; }
wait_lab() {
  i=0
  while [ $i -lt 75 ]; do
    if since "$telnetd" "$1" | grep -qF -- "$2"; then return 0; fi
    sleep 0.2
    i=$((i + 1))
  done
  since "$telnetd" "$1" >&2
  fail "the Telnet lab never logged '$2'"
}

echo "== setup"
endpoint="$(dk context inspect "$context" --format '{{.Endpoints.docker.Host}}')"
case "$endpoint" in unix://*) ;; *) fail "Docker context $context must be a local unix socket, not $endpoint" ;; esac
dk image inspect "$sshd_image" >/dev/null 2>&1 || dk build -q -t "$sshd_image" "$repo/prototypes/05-logins/sshd" >/dev/null
dk image inspect "$lab_image" >/dev/null 2>&1 || dk pull -q "$lab_image" >/dev/null

# The SSH server, with sshd's built-in SFTP for this run only.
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
host_fp="$(dk exec "$sshd" cat /etc/ssh/ssh_host_ed25519_key.pub | /usr/bin/ssh-keygen -lf - | cut -d ' ' -f 2)"

# The Telnet server, with its own synthetic login.
tpw="Synth-$(od -An -N9 -tx1 /dev/urandom | tr -d ' \n')"
lab="$tmp/lab"
mkdir -p "$lab"
cp "$here/scripts/telnet_lab.py" "$lab/"
printf 'operator:%s\n' "$tpw" >"$lab/login.txt"
chmod -R go+rX "$lab"
dk run -d --rm --name "$telnetd" --label "$label" -v "$lab:/lab:ro" "$lab_image" python3 -I /lab/telnet_lab.py /lab/login.txt 2323 >/dev/null
ip="$(dk inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$telnetd")"
case "$ip" in 127.* | "") fail "the container has no address of its own: '$ip'" ;; esac
i=0
until dk logs "$telnetd" 2>&1 | grep -q '"listening"'; do
  i=$((i + 1)); [ $i -lt 50 ] || fail "the Telnet lab did not start"; sleep 0.2
done

# A synthetic workspace: a space without routes.
mkdir -p "$ws/spaces/bench/resources"
cat >"$ws/leyline.yml" <<EOF
schema: leyline/v0
kind: workspace
id: eeeeeeee-0000-4000-8000-0000000000d0
name: Terminal test
EOF
cat >"$ws/spaces/bench/space.yml" <<EOF
schema: leyline/v0
kind: space
id: eeeeeeee-0000-4000-8000-0000000000d1
name: Test bench
EOF
cat >"$ws/spaces/bench/resources/files.yml" <<EOF
schema: leyline/v0
kind: resource
id: eeeeeeee-0000-4000-8000-0000000000d2
name: filebox
type: device
address: 127.0.0.1
access:
  - id: sftp
    protocol: sftp
    port: $port
  - id: expect
    protocol: sftp
    port: $port
    identity:
      ssh: ["SHA256:BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB"]
EOF
cat >"$ws/spaces/bench/resources/console.yml" <<EOF
schema: leyline/v0
kind: resource
id: eeeeeeee-0000-4000-8000-0000000000d3
name: consolebox
type: device
address: $ip
access:
  - id: telnet
    protocol: telnet
    port: 2323
EOF
cat >"$ws/spaces/bench/resources/screen.yml" <<EOF
schema: leyline/v0
kind: resource
id: eeeeeeee-0000-4000-8000-0000000000d4
name: screenbox
type: device
address: 192.0.2.50
access:
  - id: vnc
    protocol: vnc
    port: 5901
    login: {account: shared, user: viewer}
EOF

"$ui" quit >/dev/null 2>&1 || true
sleep 1
"$ui" launch -AppleLanguages "($lang)" --open "$ws" --ssh-state-dir "$tmp/state" --no-external-apps \
  --logins-state "$tmp/no-logins-state.json" >/dev/null
reset_look
"$ui" appearance light >/dev/null

echo "== 1. SFTP, first use"
n=$(lines)
s=$(count "$sshd")
"$ui" ssh-open spaces/bench/resources/files.yml sftp >/dev/null
wait_log "$n" "alert shown title=\"$hostkey_title\""
"$ui" alert | grep -qF "$host_fp" || fail "the alert does not show the host key's fingerprint $host_fp"
"$ui" alert-press 1 >/dev/null
wait_log "$n" "ssh host key confirmed $host_fp"
# SFTP follows SSH's login rules: the host key first, then the core's picker.
wait_log "$n" "logins step picker reason=nothing-to-use"
wait_log "$n" "alert shown title=\"$(T "Choose a login for %@" filebox)\""
"$ui" logins-picker typed-here alice "$pw" | grep -qF "selected=\"$(T "Type a password")\"" ||
  fail "the picker did not offer typing a password"
"$ui" alert-press 0 >/dev/null
wait_screen "sftp>"
wait_state connected
"$ui" ssh-state | grep -q "kind=sftp" || fail "the tab is not an SFTP tab"
"$ui" snapshot terminal-sftp >/dev/null
"$ui" ssh-type "pwd" >/dev/null
"$ui" ssh-key enter >/dev/null
wait_screen "Remote working directory: /"
[ "$(ssh_auth "$s" | grep -c 'Accepted password for alice')" = 1 ] || fail "expected one accepted password"
[ "$(ssh_auth "$s" | wc -l | tr -d ' ')" = 1 ] || fail "expected exactly one attempt: $(ssh_auth "$s")"
since "$sshd" "$s" | grep -q "subsystem 'sftp'" || fail "the server saw no sftp subsystem"
echo "== 1a. the terminal's palettes and settings"
"$ui" ssh-resize 900 560 >/dev/null
"$ui" settings-terminal-sample >/dev/null
look_has "theme=system font=\"SF Mono\" size=13 dark=false"
light="$(look | sed -n 's/.* bg=\(#[0-9a-f]*\).*/\1/p')"
"$ui" snapshot "terminal-light-$lang" --window
"$ui" appearance dark >/dev/null
look_has "dark=true"
dark="$(look | sed -n 's/.* bg=\(#[0-9a-f]*\).*/\1/p')"
[ -n "$light" ] && [ "$light" != "$dark" ] || fail "the background did not change: $light, $dark"
"$ui" snapshot "terminal-dark-$lang" --window
"$ui" settings-terminal theme light >/dev/null
look_has "dark=false bg=$light"
"$ui" appearance light >/dev/null
"$ui" settings-terminal theme dark >/dev/null
look_has "dark=true bg=$dark"
"$ui" settings-terminal theme system >/dev/null
look_has "dark=false bg=$light"

# Increase Contrast: the Debug app cannot make a high-contrast appearance
# while the system's setting is off, so the bridge stands in for the setting
# and sends the system's notification. The open terminal switches at once,
# also under a forced theme. The light background stays white, so the text
# and the engine's red tell the palettes apart.
value() { look | sed -n "s/.* $1=\(#[0-9a-f]*\).*/\1/p"; }
colours() { echo "bg=$(value bg) contrast=$1 fg=$(value fg) red=$(value red)"; }
usual_light="$(colours false)"
"$ui" appearance dark >/dev/null
usual_dark="$(colours false)"
"$ui" appearance light >/dev/null
"$ui" settings-terminal contrast on >/dev/null
look_has "dark=false"
look_has "contrast=true"
more_light="$(colours true)"
[ "${more_light#*fg=}" != "${usual_light#*fg=}" ] || fail "Increase Contrast did not change the light palette: $(look)"
"$ui" snapshot "terminal-light-contrast-$lang" --window
"$ui" appearance dark >/dev/null
look_has "dark=true"
more_dark="$(colours true)"
[ "${more_dark#*fg=}" != "${usual_dark#*fg=}" ] || fail "Increase Contrast did not change the dark palette: $(look)"
"$ui" snapshot "terminal-dark-contrast-$lang" --window
"$ui" settings-terminal theme light >/dev/null
look_has "dark=false $more_light"
"$ui" appearance light >/dev/null
"$ui" settings-terminal theme dark >/dev/null
look_has "dark=true $more_dark"
"$ui" settings-terminal contrast off >/dev/null
look_has "dark=true $usual_dark"
"$ui" settings-terminal theme system >/dev/null
look_has "dark=false $usual_light"

before="$(grid)"
"$ui" settings-terminal size 18 >/dev/null
look_has "size=18"
after="$(grid)"
[ "${after#* }" -lt "${before#* }" ] && [ "${after% *}" -lt "${before% *}" ] ||
  fail "a larger size did not give fewer cells: $before, $after"
# The session's PTY has the new grid too: sftp's local shell asks it.
"$ui" ssh-type "!stty size" >/dev/null
"$ui" ssh-key enter >/dev/null
wait_screen "$after"
"$ui" settings-terminal font "Menlo" >/dev/null
look_has "font=\"Menlo\" size=18"
"$ui" snapshot "terminal-menlo-18-$lang" --window

"$ui" settings-open >/dev/null
"$ui" settings-pane terminal | grep -qF "pane=terminal title=\"$(T "Terminal")\"" || fail "the Terminal pane is not shown"
sleep 1
for id in theme font size; do
  "$ui" ax tree 12 | grep -q "settings.terminal.$id" || fail "the Terminal pane has no control settings.terminal.$id"
done
"$ui" snapshot "settings-terminal-light-$lang" --window
"$ui" appearance dark >/dev/null
"$ui" snapshot "settings-terminal-dark-$lang" --window
"$ui" appearance light >/dev/null
reset_look
"$ui" settings-close >/dev/null
look_has "font=\"SF Mono\" size=13"
"$ui" ssh-type "bye" >/dev/null
"$ui" ssh-key enter >/dev/null
# A working SFTP session ends as a working session, not as ended before the
# login: the outcome is kept once the login is accepted, although sftp's
# output is dropped then.
wait_state "ended:ended"
"$ui" ssh-state | grep -qF "bar=\"$(T "Disconnected")\"" || fail "the bar does not say Disconnected: $("$ui" ssh-state)"
"$ui" close-tab >/dev/null

echo "== 2. SFTP, an expected fingerprint that does not match"
n=$(lines)
s=$(count "$sshd")
"$ui" ssh-open spaces/bench/resources/files.yml expect >/dev/null
wait_log "$n" "alert shown title=\"$(T "The host key is not the expected one")\""
"$ui" alert-press 0 >/dev/null
wait_state "stopped-hard"
tail -n +"$((n + 1))" "$log" | grep -qF "$(T "Log In As…")" && fail "a login was asked for before the host key was checked"
[ -z "$(ssh_auth "$s")" ] || fail "a login reached the server: $(ssh_auth "$s")"
"$ui" close-tab >/dev/null

echo "== 3. Telnet, Cancel makes no connection"
n=$(lines)
t=$(count "$telnetd")
"$ui" ssh-open spaces/bench/resources/console.yml telnet >/dev/null
wait_log "$n" "alert shown title=\"$(T "Connect to %@ without encryption?" consolebox)\""
"$ui" alert | grep -qF "$plain" || fail "the warning does not say plain text"
"$ui" snapshot terminal-telnet-warning >/dev/null
"$ui" alert-press 1 >/dev/null
wait_log "$n" "telnet consent cancelled"
sleep 1
since "$telnetd" "$t" | grep -q '"connected"' && fail "Cancel connected to the server"
"$ui" ssh-state | grep -q "state=idle " || fail "the tab is not idle after Cancel"

echo "== 4. Telnet after Connect Anyway"
n=$(lines)
t=$(count "$telnetd")
"$ui" ssh-reconnect >/dev/null
wait_log "$n" "alert shown title=\"$(T "Connect to %@ without encryption?" consolebox)\""
"$ui" alert-press 0 >/dev/null
wait_screen "login:"
wait_state connected
"$ui" ssh-state | grep -q "kind=telnet" || fail "the tab is not a Telnet tab"
wait_lab "$t" '"ttype", "value": "xterm-256color"'
wait_lab "$t" '"verb": "WONT", "option": 39'
since "$telnetd" "$t" | grep -q '"verb": "WILL", "option": 39' && fail "the client agreed to an unknown option"
"$ui" ssh-type "operator" >/dev/null
"$ui" ssh-key enter >/dev/null
wait_screen "Password:"
"$ui" ssh-type "$tpw" >/dev/null
"$ui" ssh-key enter >/dev/null
wait_screen "Welcome operator"
wait_lab "$t" '"user": "operator", "accepted": true'
"$ui" ssh-screen | grep -qF "$tpw" && fail "the password was shown on the screen"
"$ui" snapshot terminal-telnet >/dev/null
"$ui" ssh-resize 1000 560 >/dev/null
size="$("$ui" ssh-state | sed -n 's/.* size=\([0-9]*\)x\([0-9]*\).*/\2 \1/p')"
[ -n "$size" ] || fail "the session state has no size"
"$ui" ssh-type "size" >/dev/null
"$ui" ssh-key enter >/dev/null
wait_screen "size $size"
"$ui" ssh-resize 760 420 >/dev/null
size2="$("$ui" ssh-state | sed -n 's/.* size=\([0-9]*\)x\([0-9]*\).*/\2 \1/p')"
[ -n "$size2" ] || fail "the session state has no size after the resize"
[ "$size" != "$size2" ] || fail "the size did not change ($size, $size2)"
"$ui" ssh-type "size" >/dev/null
"$ui" ssh-key enter >/dev/null
wait_screen "size $size2"

"$ui" ssh-type "exit" >/dev/null
"$ui" ssh-key enter >/dev/null
wait_state "ended:ended"
wait_lab "$t" '"closed"'
"$ui" close-tab >/dev/null

echo "== 5. VNC in Screen Sharing"
n=$(lines)
"$ui" ssh-open spaces/bench/resources/screen.yml vnc >/dev/null
wait_log "$n" "alert shown title=\"$(T "Open %@ in Screen Sharing?" screenbox)\""
"$ui" alert | grep -qF "$outside" || fail "the question does not say that it opens outside Leyline"
"$ui" snapshot terminal-vnc >/dev/null
"$ui" alert-press 1 >/dev/null
wait_log "$n" "vnc cancelled"
tail -n +"$((n + 1))" "$log" | grep -q "vnc open" && fail "Cancel opened the link"
n=$(lines)
"$ui" ssh-open spaces/bench/resources/screen.yml vnc >/dev/null
wait_log "$n" "alert shown title=\"$(T "Open %@ in Screen Sharing?" screenbox)\""
"$ui" alert-press 0 >/dev/null
wait_log "$n" "vnc open url=vnc://192.0.2.50:5901\$"
tail -n +"$((n + 1))" "$log" | grep "vnc open" | grep -q "viewer" && fail "the link holds a user name"

echo "== 6. records and the bridge's log"
records="$("$ui" sessions)"
echo "$records" | grep -q "access=sftp account=alice method=delivered-password .* result=ended" || fail "no SFTP record: $records"
echo "$records" | grep -q "access=telnet account= method=typed .* result=ended" || fail "no Telnet record: $records"
echo "$records" | grep -q "access=vnc account= method=external .* result=opened-outside-leyline" || fail "no VNC record: $records"
grep -qF "$pw" "$log" && fail "the SSH password is in the bridge's log"
grep -qF "$tpw" "$log" && fail "the Telnet password is in the bridge's log"
echo "PASS: SFTP, Telnet and VNC ($lang)"
