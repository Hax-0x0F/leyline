#!/bin/sh
# Prototype 6 (RDP helper over FreeRDP 3) on macOS. See README.md.
#
#   ./run.sh                 automated tests against a synthetic local server
#   ./run.sh --update        the same, and replace results.md
#   ./run.sh build           build the server, the helper and the app only
#   ./run.sh live --host H --user U [--port N] [--fingerprint SHA256]
#                            opt-in, manual: one session with a real server;
#                            without --fingerprint, first use only
#     [--check clipboard,redirection,arc,hardware-off] [--drive DIR]
#     [--gfx auto|none|avc420|avc444|progressive|rfx] [--keyboard-layout 0x415]
#                            the second slice's live checks (README.md)
#   ./run.sh live-all --host H --user U --fingerprint F [--ssh TARGET]
#     [--outage shutdown|pf] [--big] [--only session,clipboard,...]
#                            every live check, unattended, outside herdr
set -eu
cd "$(dirname "$0")"

# FREERDP_PREFIX: the helper uses a FreeRDP 3 built into one folder
# (include, lib, lib/pkgconfig), such as the one platform/macos/freerdp
# builds, instead of Homebrew's. build.rs then sees only that folder's .pc
# files, links it with an rpath, and lets the helper's sandbox read it
# instead of /opt/homebrew. The synthetic server and winpr-hash need
# libfreerdp-server3, which such a prefix leaves out: they keep Homebrew's.
# They are separate processes, so the two builds never meet in one.
if [ -n "${FREERDP_PREFIX:-}" ]; then
  [ -f "$FREERDP_PREFIX/lib/pkgconfig/freerdp3.pc" ] || {
    echo "FREERDP_PREFIX has no lib/pkgconfig/freerdp3.pc: $FREERDP_PREFIX" >&2
    exit 2
  }
  FREERDP_PREFIX="$(cd "$FREERDP_PREFIX" && pwd -P)"
  export FREERDP_PREFIX
fi

if [ "$(uname -s)" != Darwin ]; then
  echo "Prototype 6's macOS kit needs macOS (IOSurface, Mach ports, Seatbelt)." >&2
  exit 2
fi
for tool in pkg-config cc cargo swift openssl winpr-hash python3; do
  command -v "$tool" >/dev/null || {
    echo "$tool is missing (FreeRDP 3 from Homebrew provides winpr-hash)" >&2
    exit 2
  }
done
pkg-config --exists 'freerdp3 >= 3.34' winpr3 freerdp-server3 || {
  echo "FreeRDP 3.34 or later is needed: brew install freerdp, or FREERDP_PREFIX" >&2
  exit 2
}
echo "FreeRDP $(pkg-config --modversion freerdp3) from $(pkg-config --variable=prefix freerdp3) (server)"
if [ -n "${FREERDP_PREFIX:-}" ]; then
  echo "FreeRDP $(PKG_CONFIG_LIBDIR="$FREERDP_PREFIX/lib/pkgconfig" pkg-config --modversion freerdp3) from $FREERDP_PREFIX (helper)"
fi

# The build stays outside the repository, so that no linter reads it.
build_dir="${TMPDIR:-/tmp}/leyline-p6-build"
server="$build_dir/synth-server"
helper="$build_dir/target/release/rdp-helper"
app="$build_dir/swiftpm/release/RdpProbe"
profile="$(pwd)/helper/helper.sb"

build() {
  mkdir -p "$build_dir"
  # shellcheck disable=SC2046 # pkg-config prints separate flags
  # -Wno-deprecated-declarations: WinPR's own headers use its deprecated types.
  cc -O1 -Wall -Wno-deprecated-declarations -o "$server" server/synth-server.c server/channels.c \
    $(pkg-config --cflags --libs freerdp-server3 freerdp3 winpr3)
  (cd helper && CARGO_TARGET_DIR="$build_dir/target" cargo build --quiet --release --locked)
  swift build --quiet -c release --scratch-path "$build_dir/swiftpm"
}

case "${1:-}" in
build)
  build
  exit 0
  ;;
live)
  shift
  build
  echo "Live run: the app connects; the helper runs in its sandbox."
  exec "$app" --live --helper "$helper" --profile "$profile" "$@"
  ;;
live-all)
  shift
  build
  # Every live check, unattended: README.md, "The unattended live run".
  exec python3 -I live_all.py --app "$app" --helper "$helper" --profile "$profile" \
    --results "$(pwd)/results.md" "$@"
  ;;
"" | --update) ;;
*)
  echo "usage: $0 [--update|build|live --host H --user U [--port N] [--fingerprint F] [--check ...] [--drive DIR] [--gfx C]]" >&2
  exit 2
  ;;
esac

if pgrep -f "$app --test" >/dev/null; then
  echo "Another run is in progress. Wait for it to end." >&2
  exit 1
fi
build
(cd helper && CARGO_TARGET_DIR="$build_dir/target" cargo test --quiet --release --locked)
# live_all.py's offline tests: no lab and no network.
python3 -I test_live_all.py

umask 077
run="$(mktemp -d "${TMPDIR:-/tmp}/leyline-p6.XXXXXX")"
trap 'pkill -f "$server" 2>/dev/null || true; rm -rf "$run"' EXIT INT TERM
# realpath: the sandbox profile names real paths, and $TMPDIR is a symlink.
run="$(cd "$run" && pwd -P)"

# A synthetic server identity and account, for this run only.
openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj /CN=rdp.example.com \
  -keyout "$run/key.pem" -out "$run/cert.pem" 2>/dev/null
cert_sha="$(openssl x509 -in "$run/cert.pem" -outform der | shasum -a 256 | cut -d ' ' -f 1)"
key_sha="$(openssl x509 -in "$run/cert.pem" -pubkey -noout |
  openssl pkey -pubin -outform der | shasum -a 256 | cut -d ' ' -f 1)"
# Non-ASCII on purpose: the helper passes UTF-8, NTLM hashes UTF-16.
password="$(openssl rand -hex 8)-zażółć"
printf '%s\n' "$password" >"$run/password"
# winpr-hash takes the synthetic password as an argument; it lives for
# this run only.
winpr-hash -u alice -p "$password" -f sam >"$run/SAM"
# A synthetic RD Gateway (server/stub-gateway.py): its own identity, and an
# account of its own (bob) for the tests with separate gateway credentials.
# alice has the same password there as on the server.
openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj /CN=gateway.example.com \
  -keyout "$run/gw-key.pem" -out "$run/gw-cert.pem" 2>/dev/null
openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj /CN=gateway.example.com \
  -keyout "$run/gw-key-other.pem" -out "$run/gw-cert-other.pem" 2>/dev/null
gw_sha="$(openssl x509 -in "$run/gw-cert.pem" -outform der | shasum -a 256 | cut -d ' ' -f 1)"
gw_password="$(openssl rand -hex 8)-brama-ąę"
printf '%s\n' "$gw_password" >"$run/gw-password"
{
  winpr-hash -u alice -p "$password" -f sam
  winpr-hash -u bob -p "$gw_password" -f sam
} >"$run/SAM-gateway"
unset gw_password
# The reconnection tests: the account's password changed on the server, and
# another server identity.
winpr-hash -u alice -p "$(openssl rand -hex 8)-changed" -f sam >"$run/SAM-other"
openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj /CN=rdp.example.com \
  -keyout "$run/key-other.pem" -out "$run/cert-other.pem" 2>/dev/null
unset password

cat >"$run/lab.json" <<JSON
{
  "work": "$run",
  "helper": "$helper",
  "profile": "$profile",
  "server": "$server",
  "cert": "$run/cert.pem",
  "key": "$run/key.pem",
  "sam": "$run/SAM",
  "user": "alice",
  "password_file": "$run/password",
  "cert_sha256": "$cert_sha",
  "key_sha256": "$key_sha",
  "sam_other": "$run/SAM-other",
  "cert_other": "$run/cert-other.pem",
  "key_other": "$run/key-other.pem",
  "gateway_stub": "$(pwd)/server/stub-gateway.py",
  "gateway_cert": "$run/gw-cert.pem",
  "gateway_key": "$run/gw-key.pem",
  "gateway_cert_sha256": "$gw_sha",
  "gateway_cert_other": "$run/gw-cert-other.pem",
  "gateway_key_other": "$run/gw-key-other.pem",
  "gateway_sam": "$run/SAM-gateway",
  "gateway_user": "bob",
  "gateway_password_file": "$run/gw-password"
}
JSON

"$app" --test "$run/lab.json" --out "$run/results.jsonl"
"$helper" --version >"$run/freerdp.txt"
python3 -I report.py "$run" results.md >"$run/results.md"
if [ "${1:-}" = --update ]; then
  cp "$run/results.md" results.md
  echo "Updated results.md"
else
  cat "$run/results.md"
fi
