# shellcheck shell=sh
# Sourced by the scripts of prototype 16. Not executable on its own.
# P16_DOWNLOADS: verified archives, in the checkout and ignored by Git.
# P16_WORK: unpacked toolchain and sources, and all build output. It is outside
# the checkout, because scripts/check.sh also scans files that Git ignores.
P16_ROOT="$(pwd)"
P16_DOWNLOADS="$P16_ROOT/.vendor/downloads"
P16_WORK="${P16_WORK:-${TMPDIR:-/tmp}/leyline-p16}"
# A physical path: with a symlink in it (macOS /var -> /private/var), Zig 0.17.1
# computes a wrong relative path to a generated tool and the build fails.
mkdir -p "$P16_WORK"
P16_WORK="$(cd "$P16_WORK" && pwd -P)"
P16_ZIG="$P16_WORK/zig-aarch64-macos-0.17.1/zig"
P16_VT_SRC="$P16_WORK/libghostty-vt-1.0.2"
P16_VT_DEPS="$P16_WORK/libghostty-vt-1.0.2-deps"
P16_VT_OUT="$P16_WORK/vt-out"
export P16_ROOT P16_DOWNLOADS P16_WORK P16_ZIG P16_VT_SRC P16_VT_DEPS P16_VT_OUT
