#!/bin/sh
# Builds and runs prototype 16's test app on macOS.
#   ./run.sh setup              fetch.sh and build-vt.sh (once)
#   ./run.sh hooks              headless tests of Leyline's hooks, both candidates
#   ./run.sh bench [MB]         headless speed test, each candidate in its own process
#   ./run.sh app [args]         the window with both terminals
# P16_VT_OUT may point at another libghostty-vt build, such as the no-kitty one.
set -eu
cd "$(dirname "$0")"
# shellcheck source=SCRIPTDIR/env.sh
. ./env.sh

if [ "$(uname -s)" != Darwin ]; then
  echo "run.sh: prototype 16 runs on macOS only" >&2
  exit 2
fi

build() {
  if [ ! -f "$P16_VT_OUT/lib/pkgconfig/libghostty-vt.pc" ]; then
    echo "run.sh: no libghostty-vt build in $P16_VT_OUT; run ./run.sh setup" >&2
    exit 1
  fi
  PKG_CONFIG_PATH="$P16_VT_OUT/lib/pkgconfig" swift build -c release \
    --scratch-path "$P16_WORK/swiftpm" >&2
  bin="$(PKG_CONFIG_PATH="$P16_VT_OUT/lib/pkgconfig" swift build -c release \
    --scratch-path "$P16_WORK/swiftpm" --show-bin-path)/p16"
}

case "${1:-}" in
setup)
  ./fetch.sh
  ./build-vt.sh
  ;;
hooks)
  build
  "$bin" hooks "$PWD/server"
  ;;
bench)
  build
  for candidate in ghostty swiftterm; do
    for workload in logs long fullscreen; do
      "$bin" bench "$candidate" "$workload" "${2:-200}"
    done
  done
  ;;
app)
  build
  shift
  "$bin" app --server "$PWD/server" "$@"
  ;;
*)
  echo "usage: $0 setup | hooks | bench [MB] | app [--selftest | --snapshot <dir>]" >&2
  exit 2
  ;;
esac
