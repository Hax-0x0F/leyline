#!/bin/sh
# An end-to-end check of logins from a vault, without the app (no GUI
# session needed): the core's Logins through the FFI, the real vault helper
# on the synthetic KDBX fixture, Leyline's askpass helper and the system's
# OpenSSH with the SSH tab's arguments, against prototype 5's disposable
# sshd on 127.0.0.1. It checks that a vault password logs in with exactly one
# attempt, that a wrong one stops after one attempt, that no password goes
# before a confirmed host key, and that a changed host key stops before any
# login. A second run starts with nothing mapped and maps the fixture through
# the FFI calls that the Settings window's Vaults pane uses, then logs in,
# and moving the vault asks again before anything is read. A third run
# sets up a personal login slot through the FFI calls of the Logins pane
# (`set_login_slot`, with the fixture's entry), logs in with one attempt,
# and checks that changing the slot drops the binding
# (Tests/LeylineKitTests/LoginsEndToEndTests.swift).
#
#   scripts/logins-e2e.sh      needs a local Docker context (LEYLINE_UI_DOCKER_CONTEXT, orbstack by default)
#
# The account and passwords are synthetic: user `ops` with the fixture's
# obviously fake password. The container is removed at the end.
set -eu
here="$(cd "$(dirname "$0")/.." && pwd -P)"
repo="$(cd "$here/../.." && pwd -P)"
context="${LEYLINE_UI_DOCKER_CONTEXT:-orbstack}"
image="leyline-p5-sshd:local"
name="leyline-logins-e2e-$$"
label="leyline-logins-e2e"
dk() { docker --context "$context" "$@"; }
cleanup() {
  for cid in $(dk ps -aq --filter "name=^$name\$" --filter "label=$label" 2>/dev/null); do dk rm -f "$cid" >/dev/null 2>&1 || true; done
}
trap cleanup EXIT INT TERM
fail() { echo "FAIL: $*" >&2; exit 1; }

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
# The fixture's `router` entry: user ops, an obviously fake password.
dk exec "$name" adduser -D -s /bin/sh ops >/dev/null
printf 'ops:fake-password-router\n' | dk exec -i "$name" chpasswd >/dev/null

"$here/scripts/build-core.sh" >/dev/null
"$here/scripts/build-vt.sh" >/dev/null
LEYLINE_E2E_PORT="$port" \
LEYLINE_E2E_HELPERS="$here/.build/leyline-ffi/bin" \
LEYLINE_E2E_KDBX="$repo/core/crates/leyline-vault/tests/fixtures/kdbx/v4-argon2id.kdbx" \
LEYLINE_E2E_CONTAINER="$name" \
LEYLINE_E2E_CONTEXT="$context" \
  swift test --package-path "$here" --filter LoginsEndToEndTests
echo "PASS: logins from a vault, end to end"
