#!/bin/sh
# Local tests of the guest tools of prototype 3, step 5. Run them where lab.sh
# runs, never on the lab's host. See README.md.
#
# Needs what build.sh needs, plus python3, ssh, ssh-keygen and curl. With
# P3_TEST_IMAGE set to a container image that is already on this computer and
# has python3, ssh, ssh-keygen and curl, the Linux binaries are tested in it
# too, as nobody and without a network. Nothing is pulled.
set -eu
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
repo=$(CDPATH='' cd -- "$here/../../.." && pwd)
release=$(sed -n 's/^channel = "\(.*\)"$/\1/p' "$repo/core/rust-toolchain.toml")
sysroot=$(rustup run "$release" rustc --print sysroot)
export PATH="$sysroot/bin:$PATH"
# Outside the repository, as in build.sh.
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/leyline-p3-tools}"
cd "$here"

cargo fmt --all --check
cargo clippy --locked --all-targets -- -D warnings
cargo test --locked
cargo build --locked --release
echo "== This computer's own build"
python3 -I test_tools.py "$CARGO_TARGET_DIR/release/leyline-trap" "$CARGO_TARGET_DIR/release/leyline-fake-vault"

echo "== The guest's Linux build"
./build.sh
linux=target/guest
if [ -n "${P3_TEST_IMAGE:-}" ]; then
  docker run --rm --network none --pull never --user 65534:65534 --read-only \
    --tmpfs /tmp:rw,exec,size=64m -v "$here:/t:ro" -w /tmp "$P3_TEST_IMAGE" \
    python3 -I /t/test_tools.py "/t/$linux/leyline-trap" "/t/$linux/leyline-fake-vault"
else
  echo "NOT TESTED: the Linux binaries; set P3_TEST_IMAGE to test them in a local container image"
fi

if command -v cargo-deny >/dev/null 2>&1; then
  cargo-deny --locked check licenses bans sources advisories
else
  echo "NOT TESTED: licences and advisories; cargo-deny is not installed"
fi
