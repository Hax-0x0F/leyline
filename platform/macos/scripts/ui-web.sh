#!/bin/sh
# Drives the Debug app through the web tab against synthetic servers made for
# this run, and checks what the app shows and what the servers logged:
#
#   1. an entry whose URL is a loopback address is refused, with no request;
#   2. first use of a self-signed certificate: its key to confirm, then the
#      page loads, and the key is kept for this entry only;
#   3. loopback from an HTTPS page (prototype 4, R3): fetch, a short and a
#      numeric address, localhost, ::1, 0.0.0.0, HTTPS, an image, frames and
#      a WebSocket to services on 127.0.0.1 and ::1 are all blocked, while the
#      page's own origin answers; a port without a rule keeps the system's
#      checks;
#   4. the page cannot move the tab to another origin or to loopback
#      (R1, R2: a loopback page never loads in a tab);
#   5. ⌘V pastes into the page through the Edit menu;
#   6. another resource with the same address has its own store (no cookie)
#      and asks for its own confirmation; Open in New Tab gives a second tab
#      of the same entry that shares its store, with no question, and
#      opening the entry again goes to its first tab;
#   7. an expected key in the workspace that does not match: a hard stop,
#      and no request reaches the server;
#   8. a changed certificate: a hard stop, and no request reaches the server;
#   9. plain HTTP: a warning and a click before anything loads; loopback is
#      blocked from that page too (R4);
#  10. Basic authentication: the native form, a rejected login asks again,
#      a second tab of the resource uses the login (and the plain HTTP
#      consent) with no question, the login is forgotten when the last tab
#      of the resource closes, and only the protected path gets it;
#  11. a download is refused;
#  12. no password in the bridge's log; the run's stores are removed.
#
# The panel is a disposable container (python:3-alpine) in a Docker context
# that must be a local unix socket (default: orbstack). It publishes no port:
# it is reached at the container's own address, which only this Mac can reach
# (OrbStack's private network). Web tabs block loopback by design, so a test
# server on 127.0.0.1 could not stand for a panel. The only server on this
# Mac's loopback is the one that must never be reached. Certificates and the
# Basic login are synthetic, made for the run, and removed at the end with
# the container, also after a failure.
#
# Needs a logged-in session (scripts/check-ui-env.sh) and the Debug app
# (run.sh --debug --build-only). Leyline's real web state is never used.
set -eu
here="$(cd "$(dirname "$0")/.." && pwd -P)"
ui="$here/scripts/ui.sh"
log="$here/.build/ui/bridge.log"
context="${LEYLINE_UI_DOCKER_CONTEXT:-orbstack}"
image="python:3-alpine"
name="leyline-ui-web-$$"
label="leyline-ui-web"
ws="$here/.build/ui/web-test/workspace"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/leyline-ui-web.XXXXXX")"
tmp="$(cd "$tmp" && pwd -P)"
loop_pid=""
dk() { docker --context "$context" "$@"; }

cleanup() {
  "$ui" quit >/dev/null 2>&1 || true
  sleep 1
  tool="$here/.build/ui/uitool"
  if [ -x "$tool" ] && pid="$("$tool" pid "$here/.build/Leyline Debug.app" 2>/dev/null)"; then kill "$pid" 2>/dev/null || true; fi
  for cid in $(dk ps -aq --filter "name=^$name\$" --filter "label=$label" 2>/dev/null); do dk rm -f "$cid" >/dev/null 2>&1 || true; done
  [ -n "$loop_pid" ] && kill "$loop_pid" 2>/dev/null || true
  rm -rf "$tmp" "$here/.build/ui/web-test"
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

wait_state() {
  i=0
  while [ $i -lt "$((${2:-15} * 5))" ]; do
    if "$ui" web-state | grep -q -- "state=$1 "; then return 0; fi
    sleep 0.2
    i=$((i + 1))
  done
  "$ui" web-state >&2 || true
  fail "the tab never reached state $1"
}

js() { "$ui" web-js "$1" | sed -n 's/^web js result=//p'; }

# Requests that the panel logged after the line count given.
panel_lines() { dk logs "$name" 2>/dev/null | wc -l | tr -d ' '; }
panel_since() { dk logs "$name" 2>/dev/null | tail -n +"$(($1 + 1))"; }
loop_hits() { wc -l <"$tmp/loopback.log" | tr -d ' '; }

echo "== setup"
endpoint="$(dk context inspect "$context" --format '{{.Endpoints.docker.Host}}')"
case "$endpoint" in unix://*) ;; *) fail "Docker context $context must be a local unix socket, not $endpoint" ;; esac
dk image inspect "$image" >/dev/null 2>&1 || dk pull -q "$image" >/dev/null

# Synthetic certificates and a Basic login, made now.
lab="$tmp/lab"
mkdir -p "$lab"
cp "$here/scripts/web_lab.py" "$lab/"
for c in a a2 b; do
  openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 2 \
    -subj "/CN=lab-$c.example.com" -keyout "$lab/$c.key" -out "$lab/$c.pem" 2>/dev/null
done
spki() { openssl x509 -in "$1" -pubkey -noout | openssl pkey -pubin -outform der | openssl dgst -sha256 -binary | base64; }
key_a="sha256/$(spki "$lab/a.pem")"
key_a2="sha256/$(spki "$lab/a2.pem")"
pw="Synth-$(od -An -N9 -tx1 /dev/urandom | tr -d ' \n')"
printf 'operator:%s\n' "$pw" >"$lab/basic.txt"
chmod -R go+rX "$lab"

dk run -d --rm --name "$name" --label "$label" -v "$lab:/lab:ro" "$image" python3 -I /lab/web_lab.py panel /lab >/dev/null
ip="$(dk inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$name")"
case "$ip" in 127.* | "") fail "the container has no address of its own: '$ip'" ;; esac
i=0
until curl -s -m 2 "http://$ip:8080/health" | grep -q ok; do
  i=$((i + 1)); [ $i -lt 50 ] || fail "the panel did not start at $ip"; sleep 0.2
done

# The service that must never be reached: 127.0.0.1 and ::1 on this Mac.
: >"$tmp/loopback.log"
python3 -I "$here/scripts/web_lab.py" loopback "$tmp/loopback.port" "$tmp/loopback.log" &
loop_pid=$!
i=0
until [ -s "$tmp/loopback.port" ]; do i=$((i + 1)); [ $i -lt 50 ] || fail "no loopback server"; sleep 0.1; done
lp="$(cat "$tmp/loopback.port")"
curl -s -m 2 "http://127.0.0.1:$lp/self-check" >/dev/null || fail "the loopback server does not answer on 127.0.0.1"
curl -s -m 2 -g "http://[::1]:$lp/self-check" >/dev/null || fail "the loopback server does not answer on ::1"
: >"$tmp/loopback.log"

mkdir -p "$ws/spaces/bench/resources"
cat >"$ws/leyline.yml" <<EOF
schema: leyline/v0
kind: workspace
id: eeeeeeee-0000-4000-8000-0000000000d0
name: Web test
EOF
cat >"$ws/spaces/bench/space.yml" <<EOF
schema: leyline/v0
kind: space
id: eeeeeeee-0000-4000-8000-0000000000d1
name: Test bench
EOF
cat >"$ws/spaces/bench/resources/panel.yml" <<EOF
schema: leyline/v0
kind: resource
id: eeeeeeee-0000-4000-8000-0000000000d2
name: panel
type: device
address: $ip
access:
  - id: web
    protocol: web
    url: https://$ip:8443/
  - id: plain
    protocol: web
    url: http://$ip:8080/
    login: {account: shared, user: operator}
  - id: expected
    protocol: web
    url: https://$ip:8443/expected
    identity:
      tls_spki: ["sha256/BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB="]
  - id: local
    protocol: web
    url: http://127.0.0.1:$lp/
EOF
cat >"$ws/spaces/bench/resources/twin.yml" <<EOF
schema: leyline/v0
kind: resource
id: eeeeeeee-0000-4000-8000-0000000000d3
name: twin
type: device
address: $ip
access:
  - id: web
    protocol: web
    url: https://$ip:8443/
EOF
P=spaces/bench/resources/panel.yml
T=spaces/bench/resources/twin.yml

"$ui" quit >/dev/null 2>&1 || true
sleep 1
"$ui" launch -AppleLanguages "(en)" --open "$ws" --web-state-dir "$tmp/state" --web-store-salt "ui-web-$$" \
  --logins-state "$tmp/no-logins-state.json" >/dev/null
n=$(lines)
wait_log 0 "launch state applied"

echo "== 1. a loopback entry is refused"
n=$(lines)
"$ui" ssh-open "$P" local >/dev/null
wait_log "$n" "web refused reason=loopback"
wait_log "$n" "alert shown title=\"Leyline cannot open panel\""
"$ui" alert | grep -q "points to this computer" || fail "the refusal does not say why"
"$ui" alert-press 0 >/dev/null
[ "$(loop_hits)" = 0 ] || fail "the loopback service was reached"

echo "== 2. first use of a self-signed certificate"
n=$(lines)
s=$(panel_lines)
"$ui" ssh-open "$P" web >/dev/null
i=0
until tail -n +"$((n + 1))" "$log" | grep -q 'alert shown title="Trust the certificate of panel?"'; do
  # The container answers this shell, so a refused connection here is the
  # system's Local Network privacy for the newly signed Debug app.
  if [ "$(tail -n +"$((n + 1))" "$log" | grep -c "web load failed domain=NSURLErrorDomain code=-1004")" = 1 ] && [ -z "${retried:-}" ]; then
    # The first connection after a launch can be refused while the system
    # checks the Local Network permission: Try Again once, as a person would.
    retried=1
    echo "   the first connection was refused; trying again once"
    sleep 2
    "$ui" web-consent >/dev/null
  fi
  [ "$(tail -n +"$((n + 1))" "$log" | grep -c "web load failed domain=NSURLErrorDomain code=-1004")" -ge 2 ] &&
    fail "the app cannot connect to $ip, which this shell reaches: allow Leyline Debug in System Settings › Privacy & Security › Local Network (macOS asks again after each new ad hoc signature; a local signing identity avoids it, see docs/signing.md), then run again"
  i=$((i + 1)); [ $i -lt 150 ] || fail "no certificate question"; sleep 0.1
done
"$ui" alert | grep -qF "$key_a" || fail "the alert does not show the key $key_a"
panel_since "$s" | grep -q '"path"' && fail "a request reached the panel before the key was confirmed"
"$ui" snapshot web-certificate >/dev/null
"$ui" alert-press 1 >/dev/null
wait_log "$n" "web certificate confirmed $key_a"
wait_state loaded
"$ui" web-state | grep -q "security=confirmed" || fail "the tab does not say that the key was confirmed"
[ "$(js 'return document.title')" = '"Leyline test panel"' ] || fail "the page did not load"
[ "$(wc -l <"$tmp/state/certificates" | tr -d ' ')" = 1 ] || fail "the store should hold one key"
grep -q "$ip" "$tmp/state/certificates" && fail "the store holds an address"
"$ui" snapshot web-loaded >/dev/null

echo "== 3. loopback from an HTTPS page (R3)"
s=$(panel_lines)
result="$(js "return await runProbes($lp, 'https://$ip:8444')")"
echo "   $result"
sleep 2
[ "$(loop_hits)" = 0 ] || fail "the loopback service was reached: $(cat "$tmp/loopback.log")"
echo "$result" | grep -q "own:answered 200" || fail "the page's own origin did not answer"
echo "$result" | grep -q "other-port:refused" || fail "a port without a rule was not refused by the system's checks"
panel_since "$s" | grep '"role": "other"' | grep -q '"path"' && fail "a request reached the port without a rule"

echo "== 4. the page cannot move the tab"
n=$(lines)
js "location.href = 'http://192.0.2.1/'; return 1" >/dev/null
wait_log "$n" "web message \"This tab shows only https://$ip:8443"
n=$(lines)
js "location.href = 'http://127.0.0.1:$lp/r-top'; return 1" >/dev/null
wait_log "$n" "web message \"Leyline blocked http://127.0.0.1:$lp/r-top"
n=$(lines)
js "location.href = 'http://localhost:$lp/r-top-localhost'; return 1" >/dev/null
wait_log "$n" "web message \"Leyline blocked http://localhost:$lp/r-top-localhost"
"$ui" snapshot web-message >/dev/null
js "window.open('http://[::1]:$lp/r-open'); return 1" >/dev/null
sleep 2
[ "$(loop_hits)" = 0 ] || fail "the loopback service was reached: $(cat "$tmp/loopback.log")"
"$ui" web-state | grep -q "url=\"https://$ip:8443/\"" || fail "the tab left its page"

echo "== 5. paste with the Edit menu"
# A page has focus only in the key window. macOS may keep another app in
# front while a person works in it, so this tries a few times.
pasted=""
for i in 1 2 3 4 5; do
  out="$("$ui" web-paste "pasted-into-panel" field)"
  echo "$out" | grep -q "menu-handled=true" || fail "⌘V did not go through the Edit menu"
  if [ "$(js "return document.getElementById('field').value")" = '"pasted-into-panel"' ]; then pasted=1; break; fi
  echo "$out" | grep -q "key-window=true" && fail "⌘V did not paste into the page of the key window"
  echo "   the window was not key (another app in front); trying again"
  sleep 2
done
[ -n "$pasted" ] || fail "the window never became key, so pasting could not be checked"

echo "== 6. another resource with the same address has its own store"
js "document.cookie = 'seen=panel; path=/'; return document.cookie" | grep -q "seen=panel" || fail "no cookie set"
n=$(lines)
"$ui" ssh-open "$T" web >/dev/null
wait_log "$n" "alert shown title=\"Trust the certificate of twin?\""
"$ui" alert-press 1 >/dev/null
wait_state loaded
[ "$(js 'return document.cookie')" = '""' ] || fail "twin sees panel's cookie"
[ "$(wc -l <"$tmp/state/certificates" | tr -d ' ')" = 2 ] || fail "twin's key is not its own"
"$ui" ssh-open "$P" web >/dev/null
sleep 1
js 'return document.cookie' | grep -q "seen=panel" || fail "panel lost its cookie"
n=$(lines)
tabs_before="$("$ui" state | grep -o 'session:' | wc -l | tr -d ' ')"
"$ui" web-new-tab >/dev/null
wait_log "$n" "web tab opened access=web"
wait_state loaded
tail -n +"$((n + 1))" "$log" | grep -q "alert shown" && fail "a new tab of the entry asked again"
js 'return document.cookie' | grep -q "seen=panel" || fail "the new tab does not share the resource's store"
[ "$("$ui" state | grep -o 'session:' | wc -l | tr -d ' ')" = "$((tabs_before + 1))" ] || fail "Open in New Tab did not add a tab"
"$ui" ssh-open "$P" web >/dev/null
[ "$("$ui" state | grep -o 'session:' | wc -l | tr -d ' ')" = "$((tabs_before + 1))" ] || fail "opening the entry again added a tab"
"$ui" close-tab >/dev/null

echo "== 7. an expected key that does not match"
n=$(lines)
s=$(panel_lines)
"$ui" ssh-open "$P" expected >/dev/null
wait_log "$n" "alert shown title=\"The certificate is not the expected one\""
"$ui" alert | grep -qF "$key_a" || fail "the stop does not name the key"
"$ui" alert-press 0 >/dev/null
wait_state stopped-hard
sleep 1
panel_since "$s" | grep -q '"/expected"' && fail "a request reached the panel although the key is not the expected one"

echo "== 8. a changed certificate"
curl -s -m 3 "http://$ip:8080/control/swap" | grep -q swapped || fail "the certificate was not swapped"
n=$(lines)
s=$(panel_lines)
"$ui" ssh-open "$P" web >/dev/null
"$ui" web-reload >/dev/null
wait_log "$n" "alert shown title=\"The certificate changed\"" 20
"$ui" alert | grep -qF "$key_a2" || fail "the stop does not name the new key"
"$ui" alert-press 0 >/dev/null
wait_state stopped-hard
"$ui" snapshot web-changed >/dev/null
sleep 1
panel_since "$s" | grep '"role": "https"' | grep -q '"path"' && fail "a request reached the panel after its certificate changed"

echo "== 9. plain HTTP"
n=$(lines)
s=$(panel_lines)
"$ui" ssh-open "$P" plain >/dev/null
wait_state consent
"$ui" web-state | grep -q "This panel uses plain HTTP" || fail "no warning before plain HTTP"
sleep 1
panel_since "$s" | grep -q '"role": "http"' && fail "the plain HTTP page loaded before the click"
"$ui" snapshot web-plain-warning >/dev/null
"$ui" web-consent >/dev/null
wait_state loaded
"$ui" web-state | grep -q "security=plain" || fail "the tab does not say that the page is not encrypted"
result="$(js "return await runProbes($lp, 'https://$ip:8444')")"
echo "   $result"
sleep 2
[ "$(loop_hits)" = 0 ] || fail "the loopback service was reached from a plain HTTP page (R4): $(cat "$tmp/loopback.log")"
echo "$result" | grep -q "own:answered 200" || fail "the plain page's own origin did not answer"

echo "== 10. Basic authentication"
n=$(lines)
s=$(panel_lines)
js "location.href = '/basic/'; return 1" >/dev/null
wait_log "$n" "alert shown title=\"Log in to panel\""
"$ui" snapshot web-basic >/dev/null
"$ui" web-login | grep -q 'user="operator"' || fail "the suggested user name is not filled in"
"$ui" web-login operator "wrong-$pw" >/dev/null
"$ui" alert-press 0 >/dev/null
wait_log "$n" "web http login given rejected=false"
i=0
until [ "$(tail -n +"$((n + 1))" "$log" | grep -c 'alert shown title="Log in to panel"')" -ge 2 ]; do
  i=$((i + 1)); [ $i -lt 100 ] || fail "a rejected login was not asked again"; sleep 0.1
done
"$ui" alert | grep -q "rejected the login" || fail "a rejected login does not say so"
"$ui" web-login operator "$pw" >/dev/null
"$ui" alert-press 0 >/dev/null
wait_log "$n" "web http login given rejected=true"
sleep 1
[ "$(js "return document.getElementById('ok') ? 'ok' : 'no'")" = '"ok"' ] || fail "the login did not open the protected page"
n=$(lines)
"$ui" web-reload >/dev/null
sleep 2
tail -n +"$((n + 1))" "$log" | grep -q "alert shown" && fail "the login was asked again in the same tab"
panel_since "$s" | grep '"auth": true' | grep -qv '"/basic/' && fail "the login went to a path outside the protected area"
js "return await (await fetch('/ping')).text()" >/dev/null
panel_since "$s" | grep '"/ping"' | grep -q '"auth": true' && fail "the login went to /ping"
"$ui" web-new-tab >/dev/null
wait_state loaded
js "location.href = '/basic/'; return 1" >/dev/null
sleep 2
tail -n +"$((n + 1))" "$log" | grep -q "alert shown" && fail "a second tab of the resource asked again"
[ "$(js "return document.getElementById('ok') ? 'ok' : 'no'")" = '"ok"' ] || fail "the second tab did not use the login"
"$ui" close-tab >/dev/null
# The login and the consent end with the resource's last tab.
for i in 1 2 3 4 5 6 7 8; do "$ui" close-tab >/dev/null 2>&1 || true; done
"$ui" state | grep -q "session:" && fail "tabs are still open"
n=$(lines)
"$ui" ssh-open "$P" plain >/dev/null
wait_state consent
"$ui" web-consent >/dev/null
wait_state loaded
js "location.href = '/basic/'; return 1" >/dev/null
wait_log "$n" "alert shown title=\"Log in to panel\""
"$ui" alert-press 1 >/dev/null
wait_log "$n" "web http login cancelled"

echo "== 11. a download is refused"
n=$(lines)
js "location.href = '/download'; return 1" >/dev/null
wait_log "$n" "web message \"Downloads are not available"

echo "== 12. no password in the log; stores removed"
grep -qF "$pw" "$log" && fail "the Basic password reached the bridge's log"
for i in 1 2 3 4 5 6; do "$ui" close-tab >/dev/null 2>&1 || true; done
"$ui" web-stores-remove 2>/dev/null | grep -q "web stores removed=" || true
[ "$(loop_hits)" = 0 ] || fail "the loopback service was reached: $(cat "$tmp/loopback.log")"

echo "PASS: web tab"
