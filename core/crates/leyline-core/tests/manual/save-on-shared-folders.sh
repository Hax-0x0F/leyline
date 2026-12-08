#!/bin/sh
# Saving a .leyline file in a synced folder or on a network share, by a
# person (prototype 12, item 2). herdr cannot reach such folders, so this is
# not run by CI. Steps and what to record: core/docs/single-file.md.
#
#   save-on-shared-folders.sh init <folder>         make a synthetic file there
#   save-on-shared-folders.sh run <folder> <label>  50 saves, from each computer
#   save-on-shared-folders.sh check <folder>        open it and list the folder
#
# Only synthetic data: the file holds one space and one note made here.
set -eu
here="$(cd "$(dirname "$0")" && pwd)"
core="$here/../../../.."
cmd="${1:-}"
folder="${2:-}"
[ -n "$cmd" ] && [ -d "$folder" ] || {
  echo "usage: $0 init|run|check <folder> [label]" >&2
  exit 2
}
file="$folder/leyline-probe.leyline"
store="${TMPDIR:-/tmp}/leyline-probe-store"

case "$cmd" in
  init)
    [ ! -e "$file" ] || {
      echo "$file exists" >&2
      exit 1
    }
    work="$(mktemp -d)"
    mkdir -p "$work/spaces/probe/notes"
    printf 'schema: leyline/v0\nkind: workspace\nid: 0f0f0f0f-0000-4000-8000-000000000001\nname: Probe\n' >"$work/leyline.yml"
    printf 'schema: leyline/v0\nkind: space\nid: 0f0f0f0f-0000-4000-8000-000000000002\nname: Probe\n' >"$work/spaces/probe/space.yml"
    printf '# Log\n\n' >"$work/spaces/probe/notes/log.md"
    (cd "$work" && zip -q -r -X -D -0 "$file" .)
    rm -r "$work"
    echo "made $file"
    ;;
  run)
    label="${3:?a label, such as the computer name}"
    (cd "$core" && cargo run --quiet --release -p leyline-core --example single_file_probe -- \
      "$file" "$store" 50 "$label")
    ;;
  check)
    (cd "$core" && cargo run --quiet --release -p leyline-cli -- check "$file") || true
    ls -la "$folder"
    ;;
  *)
    echo "unknown command: $cmd" >&2
    exit 2
    ;;
esac
