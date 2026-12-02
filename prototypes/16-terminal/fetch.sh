#!/bin/sh
# Downloads the pinned Zig toolchain and the libghostty-vt source and
# dependency tarballs into .vendor/downloads/ (ignored by Git), checks each
# file's SHA-256 against the pin below and its minisign signature against the
# publisher's key, and only then unpacks it into the work directory, outside
# the repo. Nothing is installed on the system. macOS on arm64 only.
#
# Unpacked trees stay outside the checkout because scripts/check.sh also scans
# files that Git ignores (yamllint, gitleaks dir), and third-party sources hold
# YAML and test keys that would fail it.
set -eu
cd "$(dirname "$0")"

# Zig 0.17.1, https://ziglang.org/download/ (index.json, checked 2026-12-02).
ZIG_VERSION=0.17.1
ZIG_FILE="zig-aarch64-macos-$ZIG_VERSION.tar.xz"
ZIG_URL="https://ziglang.org/download/$ZIG_VERSION/$ZIG_FILE"
ZIG_SHA256=75f1bc7a1e9852f17ec9a0c1895f767c4ec56d46bc8a834920eece1d0359dd8d
# Published minisign public keys, not secrets: gitleaks reads them as API keys.
ZIG_KEY=RWSGOq2NVecA2UPNdBUZykf1CCb147pkmdtYxgb3Ti+JO/wCYvhbAb/U # gitleaks:allow

# libghostty-vt 1.0.2, PACKAGING-LIBGHOSTTY.md at tag vt-1.0.2 (commit
# 573c4a21e02311ae87844af26b6a7a179f82858e). Hashes from the signed SHA256SUMS.
VT_VERSION=1.0.2
VT_BASE="https://release.files.ghostty.org/libghostty-vt/$VT_VERSION"
VT_FILE="libghostty-vt-$VT_VERSION.tar.gz"
VT_SHA256=1dcafa8a3357f3a6bbf4f2696e61de611400c5469518716793dfffd35f008b3e
DEPS_FILE="libghostty-vt-$VT_VERSION-deps.tar.gz"
DEPS_SHA256=c56156dbea82fdf71f13bf0d704cdf4393b6a04208d7f9691e0d7f60c7f9ca4d
GHOSTTY_KEY=RWQlAjJC23149WL2sEpT/l0QKy7hMIFhYdQOFy0Z7z7PbneUgvlsnYcV # gitleaks:allow

if [ "$(uname -s)/$(uname -m)" != Darwin/arm64 ]; then
  echo "fetch.sh: only macOS on arm64 is pinned here" >&2
  exit 2
fi

# shellcheck source=SCRIPTDIR/env.sh
. ./env.sh
downloads="$P16_DOWNLOADS"
vendor="$P16_WORK"
mkdir -p "$downloads" "$vendor"

# get <url> <file> <sha256> <minisign key>
get() {
  if [ ! -f "$downloads/$2" ]; then
    curl --fail --silent --show-error --location --proto '=https' -o "$downloads/$2.part" "$1"
    mv "$downloads/$2.part" "$downloads/$2"
  fi
  curl --fail --silent --show-error --location --proto '=https' -o "$downloads/$2.minisig" "$1.minisig"
  have="$(shasum -a 256 "$downloads/$2" | cut -d ' ' -f 1)"
  if [ "$have" != "$3" ]; then
    echo "fetch.sh: SHA-256 of $2 is $have, expected $3" >&2
    exit 1
  fi
  echo "sha256: OK $2"
  uv run --quiet --script minisign_verify.py "$4" "$downloads/$2" "$downloads/$2.minisig"
}

# unpack <file> <directory it creates>
unpack() {
  rm -rf "${vendor:?}/$2"
  tar -xf "$downloads/$1" -C "$vendor"
  test -d "$vendor/$2"
}

get "$ZIG_URL" "$ZIG_FILE" "$ZIG_SHA256" "$ZIG_KEY"
get "$VT_BASE/$VT_FILE" "$VT_FILE" "$VT_SHA256" "$GHOSTTY_KEY"
get "$VT_BASE/$DEPS_FILE" "$DEPS_FILE" "$DEPS_SHA256" "$GHOSTTY_KEY"

unpack "$ZIG_FILE" "zig-aarch64-macos-$ZIG_VERSION"
unpack "$VT_FILE" "libghostty-vt-$VT_VERSION"
unpack "$DEPS_FILE" "libghostty-vt-$VT_VERSION-deps"
"$vendor/zig-aarch64-macos-$ZIG_VERSION/zig" version
