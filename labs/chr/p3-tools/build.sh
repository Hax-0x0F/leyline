#!/bin/sh
# Builds the two guest tools of prototype 3, step 5 as static Linux x86-64
# binaries, on the computer that runs lab.sh. See README.md.
#
# Needs rustup with the Rust release pinned in core/rust-toolchain.toml, its
# x86_64-unknown-linux-musl target and its llvm-tools component, and clang.
# On macOS, Xcode's clang is enough: ring's C code is compiled freestanding,
# and rust-lld links against the musl files that the Rust target ships. No
# system package is installed. Prints each binary's size and SHA-256.
#
# Cargo builds outside the repository, in CARGO_TARGET_DIR or a cache folder:
# its intermediate files hold the example keys of some crates' tests, which
# the secret scan of scripts/check.sh would find. Only the two binaries are
# copied to target/guest/ here, which Git ignores and lab.sh reads.
set -eu
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
repo=$(CDPATH='' cd -- "$here/../../.." && pwd)
target=x86_64-unknown-linux-musl
release=$(sed -n 's/^channel = "\(.*\)"$/\1/p' "$repo/core/rust-toolchain.toml")

command -v rustup >/dev/null || { echo "rustup is needed" >&2; exit 1; }
command -v clang >/dev/null || { echo "clang is needed" >&2; exit 1; }
sysroot=$(rustup run "$release" rustc --print sysroot) ||
  { echo "Rust $release is needed: rustup toolchain install $release" >&2; exit 1; }
host=$(rustup run "$release" rustc -vV | sed -n 's/^host: //p')
bin=$sysroot/lib/rustlib/$host/bin
[ -d "$sysroot/lib/rustlib/$target" ] ||
  { echo "the target is needed: rustup target add $target --toolchain $release" >&2; exit 1; }
[ -x "$bin/llvm-ar" ] ||
  { echo "llvm-ar is needed: rustup component add llvm-tools --toolchain $release" >&2; exit 1; }

export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/leyline-p3-tools}"
# The same paths on every computer, so that no local path is in a binary and
# two builds from the same sources and lockfile can match.
cargo_home=${CARGO_HOME:-$HOME/.cargo}
export RUSTFLAGS="--remap-path-prefix=$here=/p3-tools --remap-path-prefix=$cargo_home=/cargo --remap-path-prefix=$sysroot=/rust --remap-path-prefix=$CARGO_TARGET_DIR=/target"
export CC_x86_64_unknown_linux_musl=clang
# Apple's clang looks for musl's own headers, which are not needed: ring
# builds without the C library's headers when told so.
export CFLAGS_x86_64_unknown_linux_musl="--target=$target -ffreestanding -U__musl__ -DRING_CORE_NOSTDLIBINC=1 -ffile-prefix-map=$cargo_home=/cargo"
export AR_x86_64_unknown_linux_musl="$bin/llvm-ar"
export CARGO_TARGET_X86_64_UNKNOWN_LINUX_MUSL_LINKER="$bin/rust-lld"
export SOURCE_DATE_EPOCH=0

sha256() { if command -v sha256sum >/dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d ' ' -f 1; }

# rustup run does not always put the toolchain first in PATH, so do that here.
export PATH="$sysroot/bin:$PATH"
cd "$here"
cargo build --locked --release --target "$target" -p leyline-trap -p leyline-fake-vault
mkdir -p "$here/target/guest"
for tool in leyline-trap leyline-fake-vault; do
  file=$here/target/guest/$tool
  cp "$CARGO_TARGET_DIR/$target/release/$tool" "$file"
  printf '%s %s bytes, SHA-256 %s\n' "$tool" "$(wc -c <"$file" | tr -d ' ')" "$(sha256 "$file")"
done
