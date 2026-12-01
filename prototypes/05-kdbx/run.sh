#!/bin/sh
# Builds the harness, runs every automated test, compares the results with
# results.txt, and removes everything that it created. Usage: ./run.sh
# Exit 0 means that the results match results.txt, not that every test passed.
set -eu
cd "$(dirname "$0")"
command -v cargo >/dev/null || { echo "cargo is missing" >&2; exit 2; }
KEEPASSXC_CLI=${KEEPASSXC_CLI:-$(command -v keepassxc-cli)} || { echo "keepassxc-cli is missing" >&2; exit 2; }
export KEEPASSXC_CLI
umask 077
work=$(mktemp -d)
# A failed test can leave a read-only directory behind.
trap 'chmod -R u+rwX "$work"; rm -rf "$work"' EXIT
trap 'exit 130' INT TERM

CARGO_TARGET_DIR="$work/target" cargo build --quiet --release --locked
mkdir "$work/data"
"$work/target/release/kdbx-proto" "$work/data" >"$work/out.txt" || { cat "$work/out.txt"; exit 1; }
cat "$work/out.txt"
grep -E "$(printf '\t')(PASS|FAIL)$(printf '\t')" "$work/out.txt" | cut -f1,2 >"$work/results.txt"
if [ "${1:-}" = --update ]; then cp "$work/results.txt" results.txt; fi
diff results.txt "$work/results.txt" && echo "The results match results.txt."
