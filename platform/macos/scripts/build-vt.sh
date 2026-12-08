#!/bin/sh
# Builds libghostty-vt, the terminal parser of the SSH tab (ADR 0008), as a
# static library for the Swift package in this folder.
#
#   .build/ghostty-vt/lib/libghostty-vt.a   the static library, and nothing else
#   .build/ghostty-vt/include/ghostty/      its C headers
#
# It downloads the pinned Zig toolchain and the libghostty-vt source and
# dependency tarballs, checks each file's SHA-256 against the pins below and
# its minisign signature against the publisher's key, and only then unpacks
# them. The build is offline (--system), with an empty Zig cache, as
# PACKAGING-LIBGHOSTTY.md at tag vt-1.0.2 describes. Nothing is installed on
# the system. Versions and licences: DEPENDENCIES.md.
#
# Downloads and unpacked trees go to $LEYLINE_VT_WORK, by default
# $TMPDIR/leyline-macos-vt-<digest of this checkout's path>, outside the
# checkout: scripts/check.sh also scans files that Git ignores, and
# third-party sources hold YAML and test keys. One folder per checkout,
# because two worktrees that built at the same time in one shared folder
# removed each other's unpacked trees (Zig failed with FileNotFound).
# A build whose stamp matches the pins is reused. macOS on arm64 only.
set -eu
here="$(cd "$(dirname "$0")/.." && pwd -P)"
out="$here/.build/ghostty-vt"

# Zig 0.17.1, https://ziglang.org/download/ (index.json, checked 2026-12-02).
ZIG_VERSION=0.17.1
ZIG_FILE="zig-aarch64-macos-$ZIG_VERSION.tar.xz"
ZIG_URL="https://ziglang.org/download/$ZIG_VERSION/$ZIG_FILE"
ZIG_SHA256=75f1bc7a1e9852f17ec9a0c1895f767c4ec56d46bc8a834920eece1d0359dd8d
# Published minisign public keys, not secrets: gitleaks reads them as API keys.
ZIG_KEY=RWSGOq2NVecA2UPNdBUZykf1CCb147pkmdtYxgb3Ti+JO/wCYvhbAb/U # gitleaks:allow

# libghostty-vt 1.0.2, tag vt-1.0.2 (commit
# 573c4a21e02311ae87844af26b6a7a179f82858e). Hashes from the signed SHA256SUMS.
VT_VERSION=1.0.2
VT_BASE="https://release.files.ghostty.org/libghostty-vt/$VT_VERSION"
VT_FILE="libghostty-vt-$VT_VERSION.tar.gz"
VT_SHA256=1dcafa8a3357f3a6bbf4f2696e61de611400c5469518716793dfffd35f008b3e
DEPS_FILE="libghostty-vt-$VT_VERSION-deps.tar.gz"
DEPS_SHA256=c56156dbea82fdf71f13bf0d704cdf4393b6a04208d7f9691e0d7f60c7f9ca4d
GHOSTTY_KEY=RWQlAjJC23149WL2sEpT/l0QKy7hMIFhYdQOFy0Z7z7PbneUgvlsnYcV # gitleaks:allow

# Kitty graphics stay out of the build: the SSH tab shows no images, and
# without them the library has no file or shared memory calls left to reach
# (prototype 16, "No network or files").
FEATURES="-Dvt-features=-kitty-graphics"
# Symbols that the archive's copy of Zig's compiler-rt must not export,
# because Apple's libclang_rt.osx.a defines them too (see localize_rt below).
LOCALIZE="___isPlatformVersionAtLeast"
stamp="vt=$VT_SHA256 deps=$DEPS_SHA256 zig=$ZIG_SHA256 features=$FEATURES localize=$LOCALIZE"

if [ -f "$out/stamp" ] && [ "$(cat "$out/stamp")" = "$stamp" ] && [ -f "$out/lib/libghostty-vt.a" ]; then
  echo "libghostty-vt $VT_VERSION is built in $out"
  exit 0
fi

if [ "$(uname -s)/$(uname -m)" != Darwin/arm64 ]; then
  echo "build-vt.sh: only macOS on arm64 is pinned here" >&2
  exit 2
fi

checkout="$(printf '%s' "$here" | shasum -a 256 | cut -c 1-12)"
work="${LEYLINE_VT_WORK:-${TMPDIR:-/tmp}/leyline-macos-vt-$checkout}"
mkdir -p "$work/downloads"
# A physical path: with a symlink in it (macOS /var -> /private/var), Zig
# 0.17.1 computes a wrong relative path to a generated tool and the build fails.
work="$(cd "$work" && pwd -P)"
downloads="$work/downloads"

# get <url> <file> <sha256> <minisign key>
get() {
  if [ ! -f "$downloads/$2" ]; then
    curl --fail --silent --show-error --location --proto '=https' -o "$downloads/$2.part" "$1"
    mv "$downloads/$2.part" "$downloads/$2"
  fi
  if [ ! -f "$downloads/$2.minisig" ]; then
    curl --fail --silent --show-error --location --proto '=https' -o "$downloads/$2.minisig" "$1.minisig"
  fi
  have="$(shasum -a 256 "$downloads/$2" | cut -d ' ' -f 1)"
  if [ "$have" != "$3" ]; then
    echo "build-vt.sh: SHA-256 of $2 is $have, expected $3" >&2
    rm -f "$downloads/$2"
    exit 1
  fi
  uv run --quiet --script "$here/scripts/minisign_verify.py" "$4" "$downloads/$2" "$downloads/$2.minisig"
}

# unpack <file> <directory it creates>
unpack() {
  rm -rf "${work:?}/$2"
  tar -xf "$downloads/$1" -C "$work"
  test -d "$work/$2"
}

get "$ZIG_URL" "$ZIG_FILE" "$ZIG_SHA256" "$ZIG_KEY"
get "$VT_BASE/$VT_FILE" "$VT_FILE" "$VT_SHA256" "$GHOSTTY_KEY"
get "$VT_BASE/$DEPS_FILE" "$DEPS_FILE" "$DEPS_SHA256" "$GHOSTTY_KEY"
unpack "$ZIG_FILE" "zig-aarch64-macos-$ZIG_VERSION"
unpack "$VT_FILE" "libghostty-vt-$VT_VERSION"
unpack "$DEPS_FILE" "libghostty-vt-$VT_VERSION-deps"

zig="$work/zig-aarch64-macos-$ZIG_VERSION/zig"
prefix="$work/vt-out"
cache="$work/zig-cache-$$"
rm -rf "$prefix" "$cache"
mkdir -p "$cache"
(
  cd "$work/libghostty-vt-$VT_VERSION"
  ZIG_GLOBAL_CACHE_DIR="$cache" "$zig" build \
    --prefix "$prefix" \
    --system "$work/libghostty-vt-$VT_VERSION-deps" \
    -Doptimize=ReleaseFast \
    -Dcpu=baseline \
    "$FEATURES"
)
rm -rf "$cache"

# The static library bundles Zig's compiler-rt as the member compiler_rt.o,
# and the build gives no option to leave it out. It cannot go anyway: the other
# members need its f128 conversions (___extenddftf2, ___extendxftf2), which
# neither libSystem nor Apple's compiler runtime defines. But it also defines
# ___isPlatformVersionAtLeast, as Apple's libclang_rt.osx.a does; when the app's
# link loads Apple's os_version_check.c.o as well (Xcode 26.6 does), ld stops
# with "duplicate symbol". So this makes each name in $LOCALIZE non-external
# in compiler_rt.o with nmedit, leaving Apple's runtime as the only definition,
# and stops if one stays global. It is the technique libghostty-vt itself uses
# for libSystem's names in src/build/libsystem_override.sh (tag vt-1.0.2).
# localize_rt <archive>
localize_rt() {
  rt="$work/rt-$$"
  rm -rf "$rt"
  mkdir -p "$rt/check"
  (
    cd "$rt"
    xcrun ar t "$1" >members
    [ "$(grep -cx compiler_rt.o members)" = 1 ] || {
      echo "build-vt.sh: expected one compiler_rt.o in $1" >&2
      exit 1
    }
    xcrun ar x "$1" compiler_rt.o
    chmod 644 compiler_rt.o
    printf '%s\n' $LOCALIZE >localize
    xcrun nm -gUj compiler_rt.o >before
    for name in $LOCALIZE; do
      grep -qx "$name" before || {
        echo "build-vt.sh: compiler_rt.o does not define $name; update LOCALIZE" >&2
        exit 1
      }
    done
    grep -vxF -f localize before >keep
    xcrun nmedit -s keep compiler_rt.o
    xcrun ar r "$1" compiler_rt.o 2>/dev/null
    xcrun ranlib "$1"
    (cd check && xcrun ar x "$1" compiler_rt.o && chmod 644 compiler_rt.o)
    xcrun nm -gUj check/compiler_rt.o >after
    if grep -xF -f localize after; then
      echo "build-vt.sh: the names above are still global in compiler_rt.o" >&2
      exit 1
    fi
  )
  rm -rf "$rt"
}
localize_rt "$prefix/lib/libghostty-vt.a"

# Only the static library goes into the package's folder, so the linker can
# never pick a dylib, which Hardened Runtime would refuse (prototype 16).
rm -rf "$out"
mkdir -p "$out/lib" "$out/include" "$out/licenses"
cp "$prefix/lib/libghostty-vt.a" "$out/lib/"
cp -R "$prefix/include/ghostty" "$out/include/"
# The notices that a build must ship with: the library's own licence and
# those of the dependencies linked into it (deps/libghostty-vt-third-party.json,
# "use": "linked"). DEPENDENCIES.md lists them.
src="$work/libghostty-vt-$VT_VERSION"
deps="$work/libghostty-vt-$VT_VERSION-deps"
notice() { # notice <name> <file>...
  name="$1"
  shift
  for file in "$@"; do
    cp "$file" "$out/licenses/$name-$(basename "$file")"
  done
}
notice libghostty-vt "$src/LICENSE"
notice simdutf "$src/pkg/simdutf/vendor/LICENSE-APACHE" "$src/pkg/simdutf/vendor/LICENSE-MIT"
notice highway "$deps"/N-V-__8AAGmZhABbsPJLfbqrh6JTHsXhY6qCaLAQyx25e0XE/LICENSE*
notice wuffs "$deps"/N-V-__8AAP5JWgCGP_AD0teWpa4krRvE9VPZzvviGdbmN4jI/LICENSE*
notice translate_c "$deps"/translate_c-2.0.0-*/LICENSE
notice uucode "$deps"/uucode-0.2.0-*/LICENSE.md
printf '%s' "$stamp" >"$out/stamp"
echo "Built libghostty-vt $VT_VERSION into $out"
