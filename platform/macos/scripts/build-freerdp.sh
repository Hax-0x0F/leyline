#!/bin/sh
# Builds the FreeRDP 3 client libraries that Leyline's RDP helper links, and
# OpenSSL, which they need, from the pinned official source tarballs into one
# relocatable prefix, and prints that prefix on its last line:
#
#   <prefix>/include/         headers of FreeRDP, WinPR and OpenSSL
#   <prefix>/lib/*.dylib      shared libraries, install names @rpath/...
#   <prefix>/lib/pkgconfig/   freerdp3, freerdp-client3, winpr3, libssl,
#                             libcrypto, openssl; paths relative to the file
#   <prefix>/licenses/        the notices that a build must ship with
#
# Options, the contract for consumers, sizes and licences:
# ../freerdp/README.md. Downloads happen only here, at build time; the
# libraries never download anything. Each tarball's SHA-256 is checked
# against the pin below before it is unpacked.
#
# Downloads and build trees go to $LEYLINE_FREERDP_WORK, by default
# $TMPDIR/leyline-macos-freerdp-<digest of this checkout's path>, outside the
# checkout (scripts/check.sh also scans files that Git ignores). A prefix whose
# stamp matches the pins and options is reused. macOS on arm64 only.
set -eu
here="$(cd "$(dirname "$0")/.." && pwd -P)"

# OpenSSL 3.5.10, the 3.5 long-term release (supported until 2030-04-08,
# https://openssl-library.org/policies/releasestrat/, checked 2026-12-08).
# Hash: openssl-3.5.10.tar.gz.sha256 of the GitHub release openssl-3.5.10.
OPENSSL_VERSION=3.5.10
OPENSSL_FILE="openssl-$OPENSSL_VERSION.tar.gz"
OPENSSL_URL="https://github.com/openssl/openssl/releases/download/openssl-$OPENSSL_VERSION/$OPENSSL_FILE"
OPENSSL_SHA256=809c73022dfbda5dc7c6c6908cb838d59cbbace61c02f4e6b5cbf0b3c456ca03

# FreeRDP 3.34.1. Hash: freerdp-3.34.1.tar.gz.sha256 on pub.freerdp.com; the
# GitHub release file has the same hash (checked 2026-12-08).
FREERDP_VERSION=3.34.1
FREERDP_FILE="freerdp-$FREERDP_VERSION.tar.gz"
FREERDP_URL="https://pub.freerdp.com/releases/$FREERDP_FILE"
FREERDP_SHA256=2f20a4936ee0b996e99f9c4dbedc1aabc5c780552b12a3932871a1e343211c59

# The app's minimum macOS (LSMinimumSystemVersion in ../run.sh) and its only
# architecture today.
DEPLOYMENT_TARGET=26.0
ARCH=arm64

# OpenSSL: shared libraries only. Each option's reason is in the README.
OPENSSL_OPTIONS="shared no-module no-autoload-config no-apps no-docs no-tests"
# OpenSSL compiles its install prefix and its configuration folder into
# libcrypto (ENGINESDIR, MODULESDIR, OPENSSLDIR). It is configured for a fixed
# folder under /var/empty, which is empty and writable only by root, and
# installed with DESTDIR, so no build path is compiled in and a lookup there
# finds nothing. With no-module and no-autoload-config it reads none of them.
OPENSSL_DIR=/var/empty/leyline-openssl
# The same for FreeRDP: WinPR compiles in its prefix's etc and share folders,
# and FreeRDP looks for a system-wide configuration under etc
# (libwinpr/path/shell.c, GetPath_SYSTEM_CONFIG_HOME).
FREERDP_DIR=/var/empty/leyline-freerdp

# FreeRDP: the client library and only the channels that the helper loads
# (core/crates/leyline-rdp-helper/src/channels.rs). Each option's reason is in the
# README. Rail is built but never loaded: 3.34.1 does not compile without it
# (client/common/client.c uses railIpc, which client.h declares only with
# CHANNEL_RAIL_CLIENT).
# rdpsnd is joined with its fake backend, which plays nothing, whenever the
# drive is redirected: Windows Server 2025 starts drive redirection only for
# a client that joined rdpsnd (docs/findings/rdp.md). Every real audio
# backend stays off below.
KEEP_CHANNELS="cliprdr disp drdynvc drive rdpdr rdpgfx rdpsnd rail"
OFF_CHANNELS="ainput audin echo encomsp geometry gfxredir location parallel printer
rdp2tcp rdpear rdpecam rdpei rdpemsc rdpewa remdesk serial smartcard sshagent
telemetry tsmf urbdrc video"
FREERDP_OPTIONS="
-DBUILD_SHARED_LIBS=ON
-DWITH_CLIENT_COMMON=ON
-DWITH_CLIENT=OFF
-DWITH_CLIENT_SDL=OFF
-DWITH_X11=OFF
-DWITH_SERVER=OFF
-DWITH_SAMPLE=OFF
-DWITH_WINPR_TOOLS=OFF
-DWITH_MANPAGES=OFF
-DWITH_DOCUMENTATION=OFF
-DBUILD_TESTING=OFF
-DWITH_CHANNELS=ON
-DWITH_ABSOLUTE_PLUGIN_LOAD_PATHS=OFF
-DWITH_APPLE_VIDEOTOOLBOX=ON
-DWITH_FFMPEG=OFF
-DWITH_SWSCALE=OFF
-DWITH_OPENH264=OFF
-DWITH_CAIRO=OFF
-DWITH_JPEG=OFF
-DWITH_OPUS=OFF
-DWITH_FDK_AAC=OFF
-DWITH_MACAUDIO=OFF
-DWITH_ALSA=OFF
-DWITH_PULSE=OFF
-DWITH_OSS=OFF
-DWITH_SNDIO=OFF
-DWITH_SDL_AUDIO=OFF
-DWITH_KRB5=OFF
-DWITH_PCSC=OFF
-DWITH_SMARTCARD_PCSC=OFF
-DWITH_PKCS11=OFF
-DWITH_SMARTCARD_EMULATE=OFF
-DWITH_FUSE=OFF
-DWITH_CLIPRDR_FILE_APPLE=OFF
-DWITH_CUPS=OFF
-DWITH_URIPARSER=OFF
-DWITH_JSON_DISABLED=ON
-DWITH_AAD=OFF
-DWITH_VERBOSE_WINPR_ASSERT=OFF
-DWITH_CCACHE=OFF
-DWITH_CLANG_FORMAT=OFF
"

stamp="$(printf '%s' "openssl=$OPENSSL_SHA256 $OPENSSL_OPTIONS dir=$OPENSSL_DIR freerdp=$FREERDP_SHA256 dir=$FREERDP_DIR target=$ARCH-$DEPLOYMENT_TARGET channels=$KEEP_CHANNELS off=$OFF_CHANNELS $FREERDP_OPTIONS" | tr -s '\n ' '  ')"

if [ "$(uname -s)/$(uname -m)" != "Darwin/$ARCH" ]; then
  echo "build-freerdp.sh: only macOS on $ARCH is pinned here" >&2
  exit 2
fi
for tool in cmake ninja curl shasum xcrun perl make; do
  command -v "$tool" >/dev/null || {
    echo "build-freerdp.sh: $tool is needed to build (see the README)" >&2
    exit 2
  }
done
cmake="$(command -v cmake)"
ninja="$(command -v ninja)"

checkout="$(printf '%s' "$here" | shasum -a 256 | cut -c 1-12)"
work="${LEYLINE_FREERDP_WORK:-${TMPDIR:-/tmp}/leyline-macos-freerdp-$checkout}"
mkdir -p "$work/downloads"
work="$(cd "$work" && pwd -P)"
downloads="$work/downloads"
prefix="$work/prefix"

if [ -f "$prefix/stamp" ] && [ "$(cat "$prefix/stamp")" = "$stamp" ]; then
  echo "FreeRDP $FREERDP_VERSION with OpenSSL $OPENSSL_VERSION is built in:"
  echo "$prefix"
  exit 0
fi

# get <url> <file> <sha256>
get() {
  if [ ! -f "$downloads/$2" ]; then
    curl --fail --silent --show-error --location --proto '=https' -o "$downloads/$2.part" "$1"
    mv "$downloads/$2.part" "$downloads/$2"
  fi
  have="$(shasum -a 256 "$downloads/$2" | cut -d ' ' -f 1)"
  if [ "$have" != "$3" ]; then
    echo "build-freerdp.sh: SHA-256 of $2 is $have, expected $3. Nothing was built." >&2
    rm -f "$downloads/$2"
    exit 1
  fi
}

# unpack <file> <directory it creates>
unpack() {
  rm -rf "${work:?}/$2"
  tar -xzf "$downloads/$1" -C "$work"
  test -d "$work/$2"
}

get "$OPENSSL_URL" "$OPENSSL_FILE" "$OPENSSL_SHA256"
get "$FREERDP_URL" "$FREERDP_FILE" "$FREERDP_SHA256"
unpack "$OPENSSL_FILE" "openssl-$OPENSSL_VERSION"
unpack "$FREERDP_FILE" "freerdp-$FREERDP_VERSION"

# Nothing from Homebrew or /usr/local may reach the build: a minimal PATH for
# OpenSSL's Configure (Apple's perl and make), pkg-config limited to the
# prefix, and CMake told to ignore both trees. The build tools themselves
# (cmake, ninja) may come from anywhere; they are not part of the result.
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
unset PKG_CONFIG_PATH CPATH C_INCLUDE_PATH LIBRARY_PATH CFLAGS LDFLAGS CPPFLAGS
export PKG_CONFIG_LIBDIR="$prefix/lib/pkgconfig"
export MACOSX_DEPLOYMENT_TARGET="$DEPLOYMENT_TARGET"
sdk="$(xcrun --sdk macosx --show-sdk-path)"
jobs="$(sysctl -n hw.ncpu)"
rm -rf "$prefix"
mkdir -p "$prefix"
started="$(date +%s)"

# --- OpenSSL ---------------------------------------------------------------
(
  cd "$work/openssl-$OPENSSL_VERSION"
  # shellcheck disable=SC2086 # separate options
  ./Configure "darwin64-$ARCH-cc" $OPENSSL_OPTIONS \
    --prefix="$OPENSSL_DIR" --libdir=lib --openssldir="$OPENSSL_DIR" \
    -mmacosx-version-min="$DEPLOYMENT_TARGET" -isysroot "$sdk" >"$work/openssl-configure.log"
  make -j"$jobs" >"$work/openssl-build.log" 2>&1
  rm -rf "$work/openssl-stage"
  make install_sw DESTDIR="$work/openssl-stage" >"$work/openssl-install.log" 2>&1
)
cp -R "$work/openssl-stage$OPENSSL_DIR/include" "$work/openssl-stage$OPENSSL_DIR/lib" "$prefix/"
# Empty with no-module; nothing loads from them.
rmdir "$prefix/lib/engines-3" "$prefix/lib/ossl-modules"
# OpenSSL records its install path as each library's id. Make them
# @rpath/..., so FreeRDP links against @rpath names, then sign again:
# install_name_tool breaks the ad-hoc signature, and arm64 refuses unsigned code.
for lib in libcrypto.3.dylib libssl.3.dylib; do
  install_name_tool -id "@rpath/$lib" "$prefix/lib/$lib"
done
install_name_tool -change "$OPENSSL_DIR/lib/libcrypto.3.dylib" "@rpath/libcrypto.3.dylib" "$prefix/lib/libssl.3.dylib"
install_name_tool -add_rpath @loader_path "$prefix/lib/libssl.3.dylib"
for lib in libcrypto.3.dylib libssl.3.dylib; do
  codesign --force --sign - "$prefix/lib/$lib" 2>/dev/null
done
rm -f "$prefix"/lib/*.a
# The .pc files name the prefix; make them relative to their own folder.
for pc in "$prefix"/lib/pkgconfig/*.pc; do
  sed "s|^prefix=.*|prefix=\${pcfiledir}/../..|" "$pc" >"$pc.new"
  mv "$pc.new" "$pc"
done

# --- FreeRDP ---------------------------------------------------------------
channel_flags=""
for c in $KEEP_CHANNELS; do
  u="$(echo "$c" | tr '[:lower:]' '[:upper:]')"
  channel_flags="$channel_flags -DCHANNEL_$u=ON -DCHANNEL_${u}_CLIENT=ON -DCHANNEL_${u}_SERVER=OFF"
done
for c in $OFF_CHANNELS; do
  u="$(echo "$c" | tr '[:lower:]' '[:upper:]')"
  channel_flags="$channel_flags -DCHANNEL_$u=OFF"
done
build="$work/freerdp-build"
rm -rf "$build"
# shellcheck disable=SC2086 # separate options
"$cmake" -S "$work/freerdp-$FREERDP_VERSION" -B "$build" -G Ninja \
  -DCMAKE_MAKE_PROGRAM="$ninja" \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_INSTALL_PREFIX="$FREERDP_DIR" \
  -DCMAKE_INSTALL_LIBDIR=lib \
  -DCMAKE_INSTALL_NAME_DIR=@rpath \
  -DCMAKE_INSTALL_RPATH=@loader_path \
  -DCMAKE_OSX_ARCHITECTURES="$ARCH" \
  -DCMAKE_OSX_DEPLOYMENT_TARGET="$DEPLOYMENT_TARGET" \
  -DCMAKE_OSX_SYSROOT="$sdk" \
  -DCMAKE_IGNORE_PREFIX_PATH="/opt/homebrew;/usr/local" \
  -DOPENSSL_ROOT_DIR="$prefix" \
  -DOPENSSL_USE_STATIC_LIBS=OFF \
  $FREERDP_OPTIONS $channel_flags >"$work/freerdp-configure.log" 2>&1 || {
  tail -40 "$work/freerdp-configure.log" >&2
  exit 1
}
# Only the build tools' own entries may name another tree.
if grep -i -e /opt/homebrew -e /usr/local "$build/CMakeCache.txt" |
  grep -v -e '^# It was generated by CMake' -e '^CMAKE_[A-Z_]*COMMAND:' -e '^CMAKE_ROOT:' \
    -e '^CMAKE_MAKE_PROGRAM:' -e '^CMAKE_IGNORE_PREFIX_PATH:' >&2; then
  echo "build-freerdp.sh: the configuration found something outside the SDK and the prefix" >&2
  exit 1
fi
"$cmake" --build "$build" -j "$jobs" >"$work/freerdp-build.log" 2>&1 || {
  tail -40 "$work/freerdp-build.log" >&2
  exit 1
}
rm -rf "$work/freerdp-stage"
DESTDIR="$work/freerdp-stage" "$cmake" --install "$build" >"$work/freerdp-install.log"
cp -R "$work/freerdp-stage$FREERDP_DIR/include" "$work/freerdp-stage$FREERDP_DIR/lib" "$prefix/"
# Nothing but libraries, headers and pkg-config files ships.
rm -rf "${prefix:?}/lib/cmake" "${prefix:?}"/lib/*.a

# --- Notices ---------------------------------------------------------------
mkdir -p "$prefix/licenses"
cp "$work/freerdp-$FREERDP_VERSION/LICENSE" "$prefix/licenses/FreeRDP-LICENSE"
cp "$work/openssl-$OPENSSL_VERSION/LICENSE.txt" "$prefix/licenses/OpenSSL-LICENSE.txt"

# --- Checks ----------------------------------------------------------------
fail() {
  echo "build-freerdp.sh: $*" >&2
  exit 1
}
for lib in "$prefix"/lib/*.dylib; do
  [ -L "$lib" ] && continue
  # Every dependency is @rpath/... or a system library.
  otool -L "$lib" | tail -n +2 | awk '{print $1}' | while read -r dep; do
    case "$dep" in
      @rpath/* | /usr/lib/* | /System/Library/*) ;;
      *) fail "$(basename "$lib") depends on $dep" ;;
    esac
  done
  otool -D "$lib" | tail -n +2 | grep -q '^@rpath/' || fail "$(basename "$lib") has no @rpath id"
  if strings -a "$lib" | grep -e "$work" -e /opt/homebrew -e /usr/local; then
    fail "$(basename "$lib") names a build or Homebrew path (above)"
  fi
  minos="$(otool -l "$lib" | awk '/minos/ {print $2; exit}')"
  [ "$minos" = "$DEPLOYMENT_TARGET" ] || fail "$(basename "$lib") has minos $minos"
done
if grep -l -e "$work" -e /opt/homebrew "$prefix"/lib/pkgconfig/*.pc; then
  fail "a pkg-config file above names a build or Homebrew path"
fi
for pc in freerdp3 freerdp-client3 winpr3 libssl libcrypto; do
  [ -f "$prefix/lib/pkgconfig/$pc.pc" ] || fail "$pc.pc is missing"
done

echo "built in $(($(date +%s) - started)) s" >"$work/build-time.txt"
printf '%s' "$stamp" >"$prefix/stamp"
echo "Built FreeRDP $FREERDP_VERSION with OpenSSL $OPENSSL_VERSION ($(cat "$work/build-time.txt")) in:"
echo "$prefix"
