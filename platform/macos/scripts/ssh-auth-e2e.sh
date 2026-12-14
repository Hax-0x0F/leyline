#!/bin/sh
# An end-to-end check of SSH logins with a password typed in Leyline, without
# the app (no GUI session needed): the core's Logins through the FFI,
# Leyline's askpass helper and the system's OpenSSH with the SSH tab's
# arguments, against the disposable server of fixtures/sshd-auth on
# 127.0.0.1, switched between its login methods (issue #94). It checks that
# a server that accepts only keys gets no password and is named as such,
# that a keyboard-interactive server gets the password for its one prompt in
# exactly one attempt, that a one-time code never gets it, and that a
# password followed by a code is refused with that reason
# (Tests/LeylineKitTests/SSHAuthEndToEndTests.swift).
#
#   scripts/ssh-auth-e2e.sh    needs a local Docker context (LEYLINE_UI_DOCKER_CONTEXT, orbstack by default)
#
# The account, its password and its one-time code's secret are synthetic and
# made for this run. The container is removed at the end.
set -eu
here="$(cd "$(dirname "$0")/.." && pwd -P)"
context="${LEYLINE_UI_DOCKER_CONTEXT:-orbstack}"
image="leyline-sshd-auth:local"
name="leyline-ssh-auth-e2e-$$"
label="leyline-ssh-auth-e2e"
dk() { docker --context "$context" "$@"; }
cleanup() {
  for cid in $(dk ps -aq --filter "name=^$name\$" --filter "label=$label" 2>/dev/null); do dk rm -f "$cid" >/dev/null 2>&1 || true; done
}
trap cleanup EXIT INT TERM
fail() { echo "FAIL: $*" >&2; exit 1; }

endpoint="$(dk context inspect "$context" --format '{{.Endpoints.docker.Host}}')"
case "$endpoint" in unix://*) ;; *) fail "Docker context $context must be a local unix socket, not $endpoint" ;; esac
# Built each run from the fixture, so a changed fixture is never stale; the
# layers are cached.
dk build -q -t "$image" "$here/fixtures/sshd-auth" >/dev/null
dk run -d --rm --name "$name" --label "$label" -p 127.0.0.1::22 "$image" >/dev/null
port="$(dk port "$name" 22/tcp | head -n 1 | sed 's/.*://')"
[ -n "$port" ] || fail "no port for the server"
i=0
until dk logs "$name" 2>&1 | grep -q "Server listening"; do
  i=$((i + 1)); [ $i -lt 50 ] || fail "sshd did not start"; sleep 0.2
done
"$here/fixtures/sshd-auth/add-user.sh" "$context" "$name" carol >"${TMPDIR:-/tmp}/leyline-auth-$$.pw"
pw="$(cat "${TMPDIR:-/tmp}/leyline-auth-$$.pw")"
rm -f "${TMPDIR:-/tmp}/leyline-auth-$$.pw"

"$here/scripts/build-core.sh" >/dev/null
LEYLINE_AUTH_PORT="$port" \
LEYLINE_AUTH_HELPERS="$here/.build/leyline-ffi/bin" \
LEYLINE_AUTH_CONTAINER="$name" \
LEYLINE_AUTH_CONTEXT="$context" \
LEYLINE_AUTH_PASSWORD="$pw" \
  swift test --package-path "$here" --filter SSHAuthEndToEndTests
echo "PASS: SSH logins say why a password works or not, end to end"
