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
#   5. ⌘V pastes into the page through the Edit menu: needs a person to
#      click the window, else skipped (see the step);
#   6. another resource with the same address has its own store (no cookie)
#      and asks for its own confirmation; Open in New Tab gives a second tab
#      of the same entry that shares its store, with no question, and
#      opening the entry again goes to its most recently active tab; the
#      two tabs side by side in two tab groups (Move Tab to New Group, focus
#      between groups, Open going to the tab in the other group, drops in
#      the middle and at an edge, a group that loses its last tab closes,
#      and the groups' VoiceOver labels);
#   7. an expected key in the workspace that does not match: a hard stop,
#      and no request reaches the server;
#   8. a changed certificate: a hard stop, and no request reaches the server;
#   9. plain HTTP: a warning and a click before anything loads; loopback is
#      blocked from that page too (R4);
#  10. Basic authentication: the native form, a rejected login asks again,
#      a second tab of the entry uses the typed login (and the plain HTTP
#      consent) with no question, the login is forgotten when the last tab
#      of the entry closes, and only the protected path gets it;
#  11. a download is refused;
#  12. a login from a vault (the synthetic KDBX fixture, mapped as in
#      Settings): auto unlocks, confirms the binding once and fills the
#      clear form at the bound origin, with the page's input events, never
#      submits, and pauses Claude's view; the person submits, and the login
#      is recorded as accepted;
#  13. a second login form is not refilled: in the same tab after the
#      login, and in a new tab whose login comes back (the page's own script
#      changes the password before the person submits): unknown, the entry
#      stops, and Log In As… fills only after the person chooses;
#  14. unclear fields: auto does not fill, Fill Here does, into the field
#      the person clicked in; when the form comes back, Fill Here alone is
#      refused, and a login chosen with Log In As… fills it again;
#  15. a form that posts to another origin is refused, by auto and Fill
#      Here; a frame of the same origin takes Fill Here, a sandboxed frame
#      (another, opaque origin) is refused;
#  16. user name and password on separate pages, each checked and filled;
#  17. Basic authentication over HTTPS: Leyline's window filled from the
#      vault, the person logs in; a second tab of the entry goes through the
#      core and the window again, never the first tab's login;
#  18. emergency access: never auto, Log In As…, one emergency screen that
#      also shows the binding on the first use, and no second one (issue
#      #5), the reminder, and a record with emergency=true;
#  19. after a lock, a tab whose HTTP login came from the vault asks the
#      person, and nothing is filled;
#  20. no password in the bridge's log; the run's stores are removed.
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
repo="$(cd "$here/../.." && pwd -P)"
# The synthetic KDBX fixture's `router` entry: user ops, an obviously fake
# password, and the fixture's own obviously fake password (steps 12 to 18).
fixture="$repo/core/crates/leyline-vault/tests/fixtures/kdbx/v4-argon2id.kdbx"
fixture_pw="leyline-fixture-not-a-secret"
vault_pw="fake-password-router"
vault_entry="aaaaaaaa-0007-4000-8000-000000000001"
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

# How many lines of the app's log match, after the line count given.
count_log() { tail -n +"$(($1 + 1))" "$log" | grep -c -- "$2" || true; }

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

# The SHA-256 of a field's value, so no password reaches the bridge's log.
field_hash() {
  js "const v = $1; const d = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(v)); return [...new Uint8Array(d)].map(b => b.toString(16).padStart(2, '0')).join('')" | tr -d '"'
}

# Opens an entry of vaultweb and confirms its certificate (key c).
open_login() {
  n0=$(lines)
  "$ui" ssh-open "$V" "$1" >/dev/null
  wait_log "$n0" 'alert shown title="Trust the certificate of vaultweb?"'
  "$ui" alert | grep -qF "$key_c" || fail "the alert does not show the key $key_c"
  "$ui" alert-press 1 >/dev/null
  wait_log "$n0" "web certificate confirmed $key_c"
  wait_state loaded
}

# Confirms the binding of the next login, once per entry.
confirm_binding() {
  wait_log "$1" 'alert shown title="Use this login for vaultweb?"'
  "$ui" alert | grep -q "Account: ops" || fail "the confirmation does not name the vault entry's account"
  "$ui" alert-press 0 >/dev/null
}

login_lines() { panel_since "$1" | grep '"role": "login"'; }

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
[ -f "$fixture" ] || fail "no KDBX fixture at $fixture"
for c in a a2 b c; do
  openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 2 \
    -subj "/CN=lab-$c.example.com" -keyout "$lab/$c.key" -out "$lab/$c.pem" 2>/dev/null
done
spki() { openssl x509 -in "$1" -pubkey -noout | openssl pkey -pubin -outform der | openssl dgst -sha256 -binary | base64; }
key_a="sha256/$(spki "$lab/a.pem")"
key_a2="sha256/$(spki "$lab/a2.pem")"
key_c="sha256/$(spki "$lab/c.pem")"
printf '%s\n' "$vault_pw" >"$lab/vault.txt"
vault_hash="$(printf %s "$vault_pw" | shasum -a 256 | cut -d ' ' -f 1)"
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
# Logins from the KDBX fixture, each page an access entry of its own
# (each has its own binding and certificate confirmation), and an
# emergency entry on a resource of its own.
vault_login="    login:
      account: shared
      user: ops
      secret: {provider: keepass, database: lab, entry: $vault_entry}"
{
  printf 'schema: leyline/v0\nkind: resource\nid: eeeeeeee-0000-4000-8000-0000000000d4\nname: vaultweb\ntype: device\naddress: %s\naccess:\n' "$ip"
  for page in login:login unclear:unclear elsewhere:elsewhere split:split framesame:frame-same frameother:frame-other basic:basic/; do
    printf '  - id: %s\n    protocol: web\n    url: https://%s:8445/%s\n%s\n' "${page%%:*}" "$ip" "${page#*:}" "$vault_login"
  done
} >"$ws/spaces/bench/resources/vaultweb.yml"
cat >"$ws/spaces/bench/resources/breakglass.yml" <<EOF
schema: leyline/v0
kind: resource
id: eeeeeeee-0000-4000-8000-0000000000d5
name: breakglass
type: device
address: $ip
access:
  - id: panel
    protocol: web
    url: https://$ip:8445/login
    emergency: true
$vault_login
EOF
P=spaces/bench/resources/panel.yml
T=spaces/bench/resources/twin.yml
V=spaces/bench/resources/vaultweb.yml
G=spaces/bench/resources/breakglass.yml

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
# A page has focus only in the key window, and macOS does not let the app
# take focus from the app in front (the terminal that runs this), so this
# step needs a person to click the Leyline Debug window. Without one it is
# skipped after LEYLINE_UI_WEB_PASTE_WAIT seconds (default 30, 0 to skip at
# once), and the run goes on.
pasted=""
asked=""
paste_wait="${LEYLINE_UI_WEB_PASTE_WAIT:-30}"
waited=0
while :; do
  out="$("$ui" web-paste "pasted-into-panel" field)"
  if echo "$out" | grep -q "key-window=true"; then
    echo "$out" | grep -q "menu-handled=true" || fail "⌘V did not go through the Edit menu"
    [ "$(js "return document.getElementById('field').value")" = '"pasted-into-panel"' ] ||
      fail "⌘V did not paste into the page of the key window"
    pasted=1
    break
  fi
  [ "$waited" -ge "$paste_wait" ] && break
  if [ -z "$asked" ]; then
    asked=1
    echo "   NEEDS A PERSON: click the Leyline Debug window, so that it becomes the key window (waiting ${paste_wait} s)"
  fi
  sleep 3
  waited=$((waited + 3))
done
if [ -z "$pasted" ]; then
  skipped="${skipped:+$skipped, }5 (paste: the window never became key)"
  echo "   SKIPPED: the window never became key, so pasting was not checked"
fi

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
# Tab groups: the two views of the panel side by side.
"$ui" group-move new | grep -q "count=2 focused=2" || fail "Move Tab to New Group did not make a second group: $("$ui" groups)"
# The group view is labelled before the bridge answers, but another
# process sees a new view in the accessibility tree only after AppKit
# updates it, which can take a moment: wait for it.
i=0
until "$ui" ax tree 16 >"$tmp/ax.txt" && grep -q 'id=tabgroup.1 label="Tab Group 2 of 2"' "$tmp/ax.txt" &&
  grep -q 'id=tabs.bar.1 label="Tabs in Tab Group 2"' "$tmp/ax.txt"; do
  i=$((i + 1))
  if [ $i -ge 15 ]; then
    grep -q 'id=tabgroup.1 label="Tab Group 2 of 2"' "$tmp/ax.txt" || fail "the second group has no VoiceOver label"
    fail "the second tab bar has no VoiceOver label"
  fi
  sleep 0.2
done
[ $i = 0 ] || echo "   the accessibility tree showed the second group after $i retries"
"$ui" group-focus previous | grep -q "count=2 focused=1" || fail "focus did not move to the first group"
"$ui" group-focus next | grep -q "count=2 focused=2" || fail "focus did not move back to the second group"
"$ui" ssh-open "$P" web >/dev/null
"$ui" groups | grep -q "count=2 focused=2" || fail "Open did not go to the most recently active tab, in the second group: $("$ui" groups)"
"$ui" group-drop 1 center | grep -q "count=1 focused=1" || fail "dropping the group's only tab into the first group did not close its group"
"$ui" group-drop 1 trailing | grep -q "count=2 focused=2" || fail "dropping a tab at the trailing edge did not split the area"
"$ui" group-drop 2 leading | grep -q "drop refused" || fail "a group's only tab dropped at its own edge was taken"
n=$(lines)
"$ui" close-tab >/dev/null
"$ui" groups | grep -q "count=1 focused=1" || fail "the group that lost its last tab did not close: $("$ui" groups)"
wait_log "$n" "tab selected"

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
tail -n +"$((n + 1))" "$log" | grep -q "alert shown" && fail "a second tab of the entry asked again"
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

echo "== 12. a login from a vault: auto fills, the person submits"
"$ui" settings-map-kdbx kdbx:lab "$fixture" | grep -q "settings map ok changed=true" || fail "the vault was not set up"
n=$(lines)
s=$(panel_lines)
open_login login
wait_log "$n" "web fill auto plan=form user=true password=true"
wait_log "$n" "logins step unlock vault=kdbx:lab"
wait_log "$n" 'alert shown title="Unlock KeePassXC database “lab”"'
"$ui" alert-field "$fixture_pw" >/dev/null
"$ui" alert-press 0 >/dev/null
wait_log "$n" "logins unlocked"
"$ui" snapshot web-fill-confirm >/dev/null
confirm_binding "$n"
wait_log "$n" "logins step ready method=password delivers=true"
wait_log "$n" "web claude paused"
wait_log "$n" "web fill filled=true user=true password=true emergency=false"
[ "$(js "return document.getElementById('user').value")" = '"ops"' ] || fail "the user name was not filled"
[ "$(field_hash "document.getElementById('pw').value")" = "$vault_hash" ] || fail "the vault's password was not filled"
# The bridge gives every result as a quoted string (a JavaScript true is
# "1"), so the page answers with a word of its own.
[ "$(js "return window.pageSawInput >= 2 ? 'yes' : 'no'")" = '"yes"' ] || fail "the page did not get the input events"
"$ui" web-fill-state | grep -q "password-filled=true awaiting=true claude-paused=true" ||
  fail "the fill state is wrong: $("$ui" web-fill-state)"
"$ui" snapshot web-filled >/dev/null
sleep 1
login_lines "$s" | grep -q '/login/submit' && fail "Leyline submitted the form"
# The person submits.
js "document.getElementById('go').click(); return 1" >/dev/null
wait_log "$n" "logins recorded result=accepted stopped=false"
[ "$(login_lines "$s" | grep -c '"login": true')" = 1 ] || fail "expected one accepted login: $(login_lines "$s")"
"$ui" sessions | grep "resource=eeeeeeee-0000-4000-8000-0000000000d4" | grep "method=filled-password" | grep -q "emergency=false" ||
  fail "the fill is not recorded: $("$ui" sessions)"

echo "== 13. a second login form is not refilled"
n=$(lines)
js "location.href = '/login'; return 1" >/dev/null
wait_log "$n" "web fill auto plan=refused reason=already-filled"
"$ui" web-state | grep -q "already filled a password" || fail "the tab does not offer the picker"
[ "$(js "return document.getElementById('pw').value")" = '""' ] || fail "the second form was filled"
# A new tab is a new connection: filled once, with no question. The page's
# own script changes the password before the person submits, so the form
# comes back: unknown, the entry stops, and nothing fills it again.
n=$(lines)
"$ui" web-new-tab >/dev/null
wait_log "$n" "web fill filled=true user=true password=true"
tail -n +"$((n + 1))" "$log" | grep -q 'alert shown title="Use this login' && fail "the binding was asked again"
js "document.getElementById('pw').value = 'changed-by-the-page'; document.getElementById('go').click(); return 1" >/dev/null
wait_log "$n" "logins recorded result=unknown stopped=true"
"$ui" web-state | grep -q "appeared again" || fail "the tab does not say that the form appeared again"
"$ui" snapshot web-form-again >/dev/null
[ "$(js "return document.getElementById('pw').value")" = '""' ] || fail "the form that came back was filled"
[ "$(tail -n +"$((n + 1))" "$log" | grep -c "web fill filled=true")" = 1 ] || fail "the form that came back was filled"
# Log In As…: the person chooses, and only then it fills. A fresh line count,
# so "logins step ready" below is the pick's and not the new tab's.
n=$(lines)
"$ui" web-log-in-as >/dev/null
wait_log "$n" 'alert shown title="Choose a login for vaultweb"'
"$ui" logins-picker "entry:$vault_entry" | grep -q "selected=" || fail "the picker has no vault entry"
"$ui" alert-press 0 >/dev/null
wait_log "$n" "logins step ready method=password delivers=true"
i=0
until [ "$(tail -n +"$((n + 1))" "$log" | grep -c "web fill filled=true")" = 1 ]; do
  i=$((i + 1)); [ $i -lt 100 ] || fail "the chosen login was not filled"; sleep 0.1
done
js "document.getElementById('go').click(); return 1" >/dev/null
wait_log "$n" "logins recorded result=accepted stopped=false"
"$ui" close-tab >/dev/null
"$ui" close-tab >/dev/null

echo "== 14. unclear fields: Fill Here"
n=$(lines)
open_login unclear
wait_log "$n" "web fill auto plan=unclear"
"$ui" web-state | grep -q "cannot pick by itself" || fail "the tab does not say to use Fill Here"
"$ui" web-focus pw | grep -q "focused=true" || fail "the field did not take focus"
wait_log "$n" "web fill focus type=password main=true"
"$ui" web-fill-here >/dev/null
wait_log "$n" "web fill here plan=password-field"
confirm_binding "$n"
wait_log "$n" "web fill filled=true user=false password=true"
[ "$(field_hash "document.getElementById('pw').value")" = "$vault_hash" ] || fail "Fill Here did not fill the password"
[ "$(js "return document.getElementById('pw2').value")" = '""' ] || fail "Fill Here filled another field"
# Review S2: the ambiguous form comes back. Fill Here with auto's login is
# refused; the person's own choice with Log In As… fills it again.
n=$(lines)
js "location.reload(); return 1" >/dev/null
wait_log "$n" "logins recorded result=unknown stopped=true"
"$ui" web-focus pw | grep -q "focused=true" || fail "the field did not take focus"
wait_log "$n" "web fill focus type=password main=true"
"$ui" web-fill-here >/dev/null
wait_log "$n" "web fill here plan=refused reason=already-filled"
n=$(lines)
js "location.reload(); return 1" >/dev/null
sleep 1
"$ui" web-log-in-as >/dev/null
wait_log "$n" 'alert shown title="Choose a login for vaultweb"'
"$ui" logins-picker "entry:$vault_entry" | grep -q "selected=" || fail "the picker has no vault entry"
"$ui" alert-press 0 >/dev/null
wait_log "$n" "web fill staged"
"$ui" web-focus pw | grep -q "focused=true" || fail "the field did not take focus"
wait_log "$n" "web fill focus type=password main=true"
"$ui" web-fill-here >/dev/null
wait_log "$n" "web fill here plan=password-field"
wait_log "$n" "web fill filled=true user=false password=true"
[ "$(field_hash "document.getElementById('pw').value")" = "$vault_hash" ] || fail "Log In As… then Fill Here did not fill"
"$ui" close-tab >/dev/null

echo "== 15. other origins: a form that posts elsewhere, frames"
n=$(lines)
open_login elsewhere
wait_log "$n" "web fill auto plan=refused reason=form-submits-elsewhere"
"$ui" web-state | grep -q "sends to https://other.example.com" || fail "the tab does not say where the form posts"
"$ui" web-focus pw >/dev/null
"$ui" web-fill-here >/dev/null
wait_log "$n" "web fill here plan=refused reason=form-submits-elsewhere"
[ "$(js "return document.getElementById('pw').value")" = '""' ] || fail "a form that posts elsewhere was filled"
"$ui" close-tab >/dev/null
n=$(lines)
open_login framesame
wait_log "$n" "web fill auto plan=nothing"
"$ui" web-focus pw child | grep -q "focused=true" || fail "the field in the frame did not take focus"
wait_log "$n" "web fill focus type=password main=false origin=https://$ip:8445"
"$ui" web-fill-here >/dev/null
wait_log "$n" "web fill here plan=password-field"
confirm_binding "$n"
wait_log "$n" "web fill filled=true user=false password=true"
[ "$(field_hash "document.getElementById('f').contentDocument.getElementById('pw').value")" = "$vault_hash" ] ||
  fail "Fill Here did not fill the field in a frame of the same origin"
"$ui" close-tab >/dev/null
n=$(lines)
open_login frameother
"$ui" web-focus pw child | grep -q "focused=true" || fail "the field in the sandboxed frame did not take focus"
wait_log "$n" "web fill focus type=password main=false origin=-"
"$ui" web-fill-here >/dev/null
wait_log "$n" "web fill here plan=refused reason=frame-of-another-origin"
"$ui" web-state | grep -q "frame from another origin" || fail "the tab does not say why"
tail -n +"$((n + 1))" "$log" | grep -q "web fill filled=true" && fail "a frame of another origin was filled"
"$ui" close-tab >/dev/null

echo "== 16. user name and password on separate pages"
n=$(lines)
open_login split
wait_log "$n" "web fill auto plan=form user=true password=false"
confirm_binding "$n"
wait_log "$n" "web fill filled=true user=true password=false"
[ "$(js "return document.getElementById('user').value")" = '"ops"' ] || fail "the user name page was not filled"
js "document.getElementById('next').click(); return 1" >/dev/null
wait_log "$n" "web fill auto plan=form user=false password=true"
wait_log "$n" "web fill filled=true user=false password=true"
[ "$(field_hash "document.getElementById('pw').value")" = "$vault_hash" ] || fail "the password page was not filled"
js "document.getElementById('go').click(); return 1" >/dev/null
wait_log "$n" "logins recorded result=accepted stopped=false"
"$ui" close-tab >/dev/null

echo "== 17. Basic authentication over HTTPS, filled from the vault"
n=$(lines)
"$ui" ssh-open "$V" basic >/dev/null
wait_log "$n" 'alert shown title="Trust the certificate of vaultweb?"'
"$ui" alert-press 1 >/dev/null
confirm_binding "$n"
wait_log "$n" "web http login filled emergency=false"
wait_log "$n" 'alert shown title="Log in to vaultweb"'
"$ui" alert | grep -q "filled in this login from your vault" || fail "the window does not say that it was filled"
"$ui" web-login | grep -q 'user="ops" password-set=true' || fail "the window was not filled: $("$ui" web-login)"
"$ui" snapshot web-basic-filled >/dev/null
"$ui" alert-press 0 >/dev/null
wait_log "$n" "logins recorded result=accepted stopped=false"
[ "$(js "return document.getElementById('ok') ? 'ok' : 'no'")" = '"ok"' ] || fail "the filled login did not open the page"
# Review S1: a login from a vault answers only the tab (connection) it was
# filled in. A second tab of the same entry asks the core and shows the
# window again.
n=$(lines)
"$ui" web-new-tab >/dev/null
wait_log "$n" "web http login filled emergency=false"
wait_log "$n" 'alert shown title="Log in to vaultweb"'
"$ui" alert-press 0 >/dev/null
wait_log "$n" "web http login given rejected=false vault=true"
wait_log "$n" "logins recorded result=accepted stopped=false"
"$ui" close-tab >/dev/null
"$ui" close-tab >/dev/null

echo "== 18. emergency access"
n=$(lines)
"$ui" ssh-open "$G" panel >/dev/null
wait_state consent
"$ui" web-consent >/dev/null
wait_log "$n" 'alert shown title="Trust the certificate of breakglass?"'
"$ui" alert-press 1 >/dev/null
wait_state loaded
wait_log "$n" "logins step refused reason=emergency-never-automatic"
"$ui" web-state | grep -q "never used automatically" || fail "the tab does not say why"
tail -n +"$((n + 1))" "$log" | grep -q "web fill filled=true" && fail "auto filled emergency access"
"$ui" web-log-in-as >/dev/null
wait_log "$n" 'alert shown title="Choose a login for breakglass"'
"$ui" logins-picker "entry:$vault_entry" >/dev/null
"$ui" alert-press 0 >/dev/null
# Issue #5: one screen shows the emergency access and its binding, and
# one click fills; no second emergency screen, no separate binding screen.
wait_log "$n" "logins step confirm-emergency binding=true"
wait_log "$n" 'alert shown title="Use emergency access to breakglass?"'
"$ui" alert | grep -q "This login is for emergencies" || fail "the emergency screen does not say so"
"$ui" alert | grep -qF "Method: Password" || fail "the emergency screen does not show the binding's method"
"$ui" alert | grep -qF "Uses: " || fail "the emergency screen does not show the vault entry it binds"
"$ui" snapshot web-emergency-screen >/dev/null
"$ui" alert-press 0 >/dev/null
wait_log "$n" "web fill filled=true user=true password=true emergency=true"
[ "$(count_log "$n" 'alert shown title="Use emergency access to breakglass?"')" = 1 ] ||
  fail "the emergency screen was shown more than once (issue #5)"
[ "$(count_log "$n" 'alert shown title="Use this login for breakglass?"')" = 0 ] ||
  fail "the binding had its own screen after the emergency screen (issue #5)"
js "document.getElementById('go').click(); return 1" >/dev/null
wait_log "$n" 'alert shown title="You used emergency access to breakglass"'
"$ui" alert-press 0 >/dev/null
"$ui" sessions | grep "resource=eeeeeeee-0000-4000-8000-0000000000d5" | grep "method=filled-password" | grep -q "emergency=true" ||
  fail "the emergency use is not recorded as emergency=true: $("$ui" sessions)"
"$ui" close-tab >/dev/null

echo "== 19. a lock forgets a vault's HTTP login"
n=$(lines)
"$ui" ssh-open "$V" basic >/dev/null
wait_log "$n" "web http login filled emergency=false"
wait_log "$n" 'alert shown title="Log in to vaultweb"'
"$ui" alert-press 0 >/dev/null
wait_log "$n" "web http login given rejected=false vault=true"
n=$(lines)
"$ui" logins-lock >/dev/null
wait_log "$n" "logins lock event=screenLocked"
"$ui" web-reload >/dev/null
wait_log "$n" 'alert shown title="Log in to vaultweb"'
tail -n +"$((n + 1))" "$log" | grep -q "web http login filled" && fail "a vault login was filled after the lock"
"$ui" alert | grep -q "filled in this login from your vault" && fail "the window says it was filled after the lock"
"$ui" alert-press 1 >/dev/null
wait_log "$n" "web http login cancelled"
"$ui" close-tab >/dev/null

echo "== 20. no password in the log; stores removed"
grep -qF "$pw" "$log" && fail "the Basic password reached the bridge's log"
grep -qF "$vault_pw" "$log" && fail "the vault's password reached the bridge's log"
for i in 1 2 3 4 5 6; do "$ui" close-tab >/dev/null 2>&1 || true; done
"$ui" web-stores-remove 2>/dev/null | grep -q "web stores removed=" || true
[ "$(loop_hits)" = 0 ] || fail "the loopback service was reached: $(cat "$tmp/loopback.log")"

if [ -n "${skipped:-}" ]; then
  echo "PASS: web tab, except skipped steps: $skipped"
else
  echo "PASS: web tab"
fi
