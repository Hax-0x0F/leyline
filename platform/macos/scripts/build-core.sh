#!/bin/sh
# Builds the Rust library of the core's adapter (core/crates/leyline-ffi) and
# writes its Swift bindings with UniFFI, for the Swift package in this folder.
#
#   .build/leyline-ffi/lib/libleyline_ffi.a     the static library
#   .build/leyline-ffi/bin/leyline-vault-helper the vault helper (one per vault)
#   .build/leyline-ffi/bin/leyline-askpass      OpenSSH's askpass helper
#   Sources/LeylineFFIC/leyline_ffiFFI.h        the C header (Git ignores it)
#   Sources/LeylineFFI/leyline_ffi.swift        the Swift bindings (ignored)
#
# The bindings are always written from the library that is linked, so the
# two cannot differ. Needs rustup (or Rust 1.100.1) and Xcode's command line
# tools.
set -eu
here="$(cd "$(dirname "$0")/.." && pwd)"
core="$(cd "$here/../../core" && pwd)"
out="$here/.build/leyline-ffi"

# The app's deployment target, so the linker does not warn about a newer one.
export MACOSX_DEPLOYMENT_TARGET=26.0

# A fresh clone has no generated files, and Git does not keep an empty
# folder, so make every folder that this script writes into.
mkdir -p "$out/lib" "$out/bin" "$out/bindings" "$here/Sources/LeylineFFIC" "$here/Sources/LeylineFFI"
(cd "$core" && cargo build --locked --release -p leyline-ffi)
cp "$core/target/release/libleyline_ffi.a" "$out/lib/libleyline_ffi.a"

# The helper programs that the app starts, built on their own so their
# features never change the library above. run.sh puts them in the bundle's
# Contents/Helpers.
(cd "$core" && cargo build --locked --release -p leyline-vault-helper -p leyline-askpass)
cp "$core/target/release/leyline-vault-helper" "$core/target/release/leyline-askpass" "$out/bin/"

# The bindgen program has its own target folder, so its extra features never
# change the library above.
(cd "$core" && CARGO_TARGET_DIR="$core/target/bindgen" cargo run --locked --release --quiet \
  -p leyline-ffi --features bindgen --bin uniffi-bindgen -- \
  generate "$out/lib/libleyline_ffi.a" --language swift --out-dir "$out/bindings")

cp "$out/bindings/leyline_ffiFFI.h" "$here/Sources/LeylineFFIC/leyline_ffiFFI.h"
cp "$out/bindings/leyline_ffi.swift" "$here/Sources/LeylineFFI/leyline_ffi.swift"
echo "Built the core library and its Swift bindings in $out"
