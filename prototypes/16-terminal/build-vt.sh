#!/bin/sh
# Builds libghostty-vt offline, as PACKAGING-LIBGHOSTTY.md at tag vt-1.0.2
# describes: the source tarball, the dependency tarball as --system (no
# fetching), a new empty Zig cache, ReleaseFast and the baseline CPU.
# Run fetch.sh first. Output: $P16_VT_OUT/{lib,include}.
#   ./build-vt.sh            every feature (the default build)
#   ./build-vt.sh no-kitty   without Kitty graphics, into $P16_VT_OUT-no-kitty
set -eu
cd "$(dirname "$0")"
# shellcheck source=SCRIPTDIR/env.sh
. ./env.sh

features=""
case "${1:-}" in
"") ;;
no-kitty)
  features="-Dvt-features=-kitty-graphics"
  P16_VT_OUT="$P16_VT_OUT-no-kitty"
  ;;
*)
  echo "usage: $0 [no-kitty]" >&2
  exit 2
  ;;
esac

cache="$P16_WORK/zig-cache-$$"
rm -rf "$P16_VT_OUT" "$cache"
mkdir -p "$cache"
start=$(date +%s)
(
  cd "$P16_VT_SRC"
  ZIG_GLOBAL_CACHE_DIR="$cache" "$P16_ZIG" build \
    --prefix "$P16_VT_OUT" \
    --system "$P16_VT_DEPS" \
    -Doptimize=ReleaseFast \
    -Dcpu=baseline \
    ${features:+"$features"}
)
end=$(date +%s)
rm -rf "$cache" "$P16_VT_SRC/.zig-cache"
echo "build-vt.sh: built in $((end - start)) s into $P16_VT_OUT"
