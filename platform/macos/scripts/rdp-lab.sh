#!/bin/sh
# Runs LeylineRDPTests with a lab: the real RDP helper against prototype 6's
# synthetic RDP server on 127.0.0.1, through LeylineRDP (docs/rdp.md#tests).
# Nothing reaches another host.
#
#   scripts/rdp-lab.sh            the helper built against the FreeRDP prefix
#   scripts/rdp-lab.sh --bundle   the helper in .build/Leyline.app, as run.sh
#                                 packaged and signed it (run run.sh first)
#
# Needs what run.sh needs, and Homebrew's FreeRDP (brew install freerdp) for
# the synthetic server and winpr-hash only: the server needs
# libfreerdp-server3, which the app's prefix leaves out. The two FreeRDP
# builds never meet in one process. The lab's certificates, account and
# random password live in a temporary folder that is removed at the end.
set -eu
here="$(cd "$(dirname "$0")/.." && pwd -P)"
core="$(cd "$here/../../core" && pwd -P)"
proto="$(cd "$here/../../prototypes/06-rdp" && pwd -P)"

bundle=false
case "${1:-}" in
--bundle) bundle=true ;;
"") ;;
*) echo "usage: scripts/rdp-lab.sh [--bundle]" >&2; exit 2 ;;
esac

for tool in pkg-config cc openssl winpr-hash swift cargo; do
  command -v "$tool" >/dev/null || {
    echo "$tool is missing (Homebrew's freerdp provides winpr-hash)" >&2
    exit 2
  }
done
pkg-config --exists 'freerdp-server3 >= 3.34' || {
  echo "The synthetic server needs Homebrew's FreeRDP 3.34 or later: brew install freerdp" >&2
  exit 2
}

umask 077
work="$(mktemp -d "${TMPDIR:-/tmp}/leyline-rdp-lab.XXXXXX")"
work="$(cd "$work" && pwd -P)"
trap 'pkill -f "$work/synth-server" 2>/dev/null || true; rm -rf "$work"' EXIT INT TERM

if [ "$bundle" = true ]; then
  helper="$here/.build/Leyline.app/Contents/Helpers/leyline-rdp-helper"
  [ -x "$helper" ] || { echo "No packaged helper: run ./run.sh --build-only first" >&2; exit 2; }
else
  prefix="$("$here/scripts/build-freerdp.sh" | tail -n 1)"
  (cd "$core" && FREERDP_PREFIX="$prefix" MACOSX_DEPLOYMENT_TARGET=26.0 \
    cargo build --locked --release -p leyline-rdp-helper)
  helper="$core/target/release/leyline-rdp-helper"
fi

# shellcheck disable=SC2046 # pkg-config prints separate flags
cc -O1 -Wall -Wno-deprecated-declarations -o "$work/synth-server" \
  "$proto/server/synth-server.c" "$proto/server/channels.c" \
  $(pkg-config --cflags --libs freerdp-server3 freerdp3 winpr3)

# A synthetic server identity and account, for this run only.
openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj /CN=rdp.example.com \
  -keyout "$work/key.pem" -out "$work/cert.pem" 2>/dev/null
openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj /CN=rdp.example.com \
  -keyout "$work/key-other.pem" -out "$work/cert-other.pem" 2>/dev/null
cert_sha="$(openssl x509 -in "$work/cert.pem" -outform der | shasum -a 256 | cut -d ' ' -f 1)"
key_sha="$(openssl x509 -in "$work/cert.pem" -pubkey -noout |
  openssl pkey -pubin -outform der | shasum -a 256 | cut -d ' ' -f 1)"
other_sha="$(openssl x509 -in "$work/cert-other.pem" -outform der | shasum -a 256 | cut -d ' ' -f 1)"
# Non-ASCII on purpose: the helper passes UTF-8, NTLM hashes UTF-16.
password="$(openssl rand -hex 8)-zażółć"
printf '%s\n' "$password" >"$work/password"
# winpr-hash takes the synthetic password as an argument; it lives for this
# run only.
winpr-hash -u alice -p "$password" -f sam >"$work/SAM"
winpr-hash -u alice -p "$(openssl rand -hex 8)-changed" -f sam >"$work/SAM-other"
unset password

cat >"$work/lab.json" <<JSON
{
  "work": "$work",
  "helper": "$helper",
  "server": "$work/synth-server",
  "cert": "$work/cert.pem",
  "key": "$work/key.pem",
  "sam": "$work/SAM",
  "sam_other": "$work/SAM-other",
  "user": "alice",
  "password_file": "$work/password",
  "cert_sha256": "$cert_sha",
  "key_sha256": "$key_sha",
  "other_sha256": "$other_sha"
}
JSON

cd "$here"
echo "Lab in $work, helper $helper"
LEYLINE_RDP_LAB="$work/lab.json" swift test --filter LeylineRDPTests
