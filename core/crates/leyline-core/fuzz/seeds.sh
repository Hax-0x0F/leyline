#!/bin/sh
# Makes the seed corpus for the fuzz target: every test fixture as a .leyline
# file, stored and deflated, made by Info-ZIP's zip. The corpus is not
# committed; libFuzzer adds what it finds to the same folder.
set -eu
here="$(cd "$(dirname "$0")" && pwd)"
fixtures="$here/../tests/fixtures"
corpus="$here/corpus/archive_from_bytes"
mkdir -p "$corpus"
for fixture in "$fixtures"/*/; do
  name="$(basename "$fixture")"
  (cd "$fixture" && zip -q -r -X -0 "$corpus/$name-stored.leyline" . &&
    zip -q -r -X -9 "$corpus/$name-deflated.leyline" .)
done
find "$corpus" -type f | wc -l
