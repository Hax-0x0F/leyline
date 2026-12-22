#!/bin/sh
# Drives the Debug app through editing a .leyline file (ADR 0015), made from
# a copy of the example workspace in .build/ui/leyline-test, and checks the
# file on disk with unzip:
#
#   1. the file opens writable, and its bar names the file;
#   2. a note is saved in the file;
#   3. a change made elsewhere is a conflict: nothing is overwritten, the
#      alert lists what differs, and Reapply keeps the text until Save;
#   4. Save a Copy after a conflict writes a new file and leaves the file;
#   5. an older version put back offers only Save a Copy and Keep Editing;
#   6. Delete Note… says the deletion is final, and removes the note;
#      Rename or Move… is refused in a file;
#   7. a resource's form is saved in the file;
#   8. an age file is refused with ADR 0024's words;
#   9. a file with a file outside the layout opens read-only, with why;
#  10. a file in a synced folder (Syncthing's .stfolder) is named once;
#  11. on an exFAT disk image, a save offers Save a Copy, and the copy is
#      saved.
#
# What it cannot drive, for a person (see docs/editing-leyline-files.md):
# a drop on the window and on the Dock icon, double-click in the Finder,
# Open Recent with its document symbol, the save panel itself, and a
# network share.
#
# Needs a logged-in session (scripts/check-ui-env.sh), the Debug app
# (run.sh --debug --build-only) and hdiutil. It never opens a real
# workspace, and never runs in herdr.
set -eu
here="$(cd "$(dirname "$0")/.." && pwd -P)"
ui="$here/scripts/ui.sh"
log="$here/.build/ui/bridge.log"
test_dir="$here/.build/ui/leyline-test"
source_ws="$test_dir/source"
folder="$test_dir/file"
file="$folder/lab.leyline"
copy="$folder/lab copy.leyline"
store="$test_dir/store"
drafts="$test_dir/drafts"
fixture="$here/fixtures/example-workspace"
no_logins="$test_dir/no-logins-state.json"
note="spaces/lab/notes/backups.md"
switch="spaces/lab/resources/switch01.yml"
switch_id="eeeeeeee-0000-4000-8000-000000000021"
# An exFAT label allows 11 characters; a longer one makes hdiutil create fail.
volume_name="LeylineTest"
image="$test_dir/exfat.dmg"
mounted=""

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

cleanup() {
  "$ui" quit >/dev/null 2>&1 || true
  if [ -n "$mounted" ]; then hdiutil detach "$mounted" -quiet || true; fi
}
trap cleanup EXIT

lines() { wc -l <"$log" | tr -d ' '; }

# Waits until the app's log has a line that matches, after the line count
# given, for up to 10 s.
wait_log() {
  from="$1"
  pattern="$2"
  i=0
  while [ $i -lt 100 ]; do
    if tail -n +"$((from + 1))" "$log" | grep -q -- "$pattern"; then return 0; fi
    sleep 0.1
    i=$((i + 1))
  done
  fail "no log line matching '$pattern'"
}

# A file's entry in an archive, or nothing.
entry() { unzip -p "$1" "$2" 2>/dev/null || true; }

# Builds a .leyline file from a folder: stored entries, leyline.yml at the
# top, no .DS_Store.
pack() {
  rm -f "$2"
  (cd "$1" && zip -q -0 -X -D -r "$2" . -x '*.DS_Store')
}

# Another computer changes the file: the archive is unpacked, a note is
# added, and it is packed again in place of the file.
change_elsewhere() {
  tmp="$test_dir/elsewhere"
  rm -rf "$tmp"
  mkdir -p "$tmp"
  (cd "$tmp" && unzip -q "$file")
  printf '# Elsewhere %s\n\nSynthetic.\n' "$1" >"$tmp/spaces/lab/notes/elsewhere-$1.md"
  pack "$tmp" "$test_dir/elsewhere.leyline"
  mv "$test_dir/elsewhere.leyline" "$file"
}

stop_app() {
  "$ui" quit >/dev/null 2>&1 || true
  tool="$here/.build/ui/uitool"
  if [ -x "$tool" ] && pid="$("$tool" pid "$here/.build/Leyline Debug.app")"; then
    kill "-${1:-TERM}" "$pid"
    sleep 1
  fi
}

launch() {
  stop_app
  "$ui" launch -AppleLanguages "(en)" --logins-state "$no_logins" --file-store "$store" --drafts "$drafts" \
    --file-copy-to "$copy" "$@"
}

edit_note() {
  "$ui" open document "$note" >/dev/null
  "$ui" edit >/dev/null
  "$ui" editor-set "$1" >/dev/null
}

stop_app
# Mounts left by interrupted runs, before their folders are removed.
mount | sed -n 's/^.* on \(.*\) (exfat.*$/\1/p' | while IFS= read -r left; do
  case "$left" in "$test_dir"/exfat*) hdiutil detach "$left" -quiet || true ;; esac
done
rm -rf "$test_dir"
mkdir -p "$source_ws" "$folder"
cp -R "$fixture/." "$source_ws/"
pack "$source_ws" "$file"

echo "== 1. open the file"
launch --open "$file"
grep -q 'workspace opened .* file=true writable=true' "$log" || fail "the file did not open writable"
"$ui" open document "$note" >/dev/null
# The bar says nothing about files; More › Info does (ADR 0033, section 6).
"$ui" note-info >/dev/null
grep -q "note info shown .*File: lab.leyline" "$log" || fail "Info does not name the file"
"$ui" snapshot leyline-open >/dev/null

echo "== 2. save a note"
edit_note "# Backups

Saved in the file.
"
n=$(lines)
"$ui" save >/dev/null
wait_log "$n" "note saved path=\"$note\""
entry "$file" "$note" | grep -q "Saved in the file." || fail "the note is not in the file"

echo "== 3. a change elsewhere, reapplied"
edit_note "# Backups

Mine.
"
change_elsewhere one
before="$(shasum "$file")"
n=$(lines)
"$ui" save >/dev/null
wait_log "$n" 'alert shown title="“lab.leyline” changed on disk"'
"$ui" alert | grep -q "Note spaces/lab/notes/elsewhere-one.md: changed on disk" || fail "the alert does not list the note added elsewhere"
"$ui" alert | grep -q "changed by you" || fail "the alert does not list the change here"
[ "$(shasum "$file")" = "$before" ] || fail "the file was overwritten"
"$ui" snapshot leyline-conflict >/dev/null
n=$(lines)
"$ui" alert-press 0
wait_log "$n" "note reapplied path=\"$note\""
"$ui" editor | grep -q "editing=true .*reapplied=true" || fail "the text is not waiting in the editor"
entry "$file" "$note" | grep -q "Mine." && fail "Reapply saved without Save"
n=$(lines)
"$ui" save >/dev/null
wait_log "$n" "note saved path=\"$note\""
entry "$file" "$note" | grep -q "Mine." || fail "the reapplied text is not in the file"
entry "$file" "spaces/lab/notes/elsewhere-one.md" | grep -q "Elsewhere" || fail "the change made elsewhere was lost"

echo "== 4. Save a Copy after a conflict"
edit_note "# Backups

In the copy.
"
change_elsewhere two
before="$(shasum "$file")"
n=$(lines)
"$ui" save >/dev/null
wait_log "$n" 'alert shown title="“lab.leyline” changed on disk"'
n=$(lines)
"$ui" alert-press 1
wait_log "$n" "file copy saved"
wait_log "$n" 'alert shown title="A copy was saved" buttons=\["OK"\]'
"$ui" alert-press 0
[ "$(shasum "$file")" = "$before" ] || fail "the file changed when a copy was saved"
entry "$copy" "$note" | grep -q "In the copy." || fail "the copy does not hold the change"

echo "== 5. an older version put back"
# Open again: after Save a Copy the app still has the version before it.
launch --open "$file"
cp "$file" "$test_dir/older.leyline"
edit_note "# Backups

First.
"
n=$(lines)
"$ui" save >/dev/null
wait_log "$n" "note saved path=\"$note\""
cp "$test_dir/older.leyline" "$file"
edit_note "# Backups

Second.
"
n=$(lines)
"$ui" save >/dev/null
wait_log "$n" 'alert shown title="An older version of “lab.leyline” is on disk" buttons=\["Save a Copy…", "Keep Editing"\]'
"$ui" alert-press 1
cmp -s "$file" "$test_dir/older.leyline" || fail "the older version was overwritten"
n=$(lines)
"$ui" cancel-edit >/dev/null
wait_log "$n" "alert shown title=.*Discard"
"$ui" alert-press 1

echo "== 6. delete a note for good; no Rename or Move"
# Open again, so the file on disk is the one the app has.
launch --open "$file"
"$ui" open document "$note" >/dev/null
"$ui" move-note | grep -q "canMove=false" || fail "Rename or Move… is offered in a file"
n=$(lines)
"$ui" trash >/dev/null
wait_log "$n" 'alert shown title="Delete “Backups” for good?" buttons=\["Delete", "Cancel"\]'
"$ui" alert | grep -q "has no Trash" || fail "the confirmation does not say that the deletion is final"
n=$(lines)
"$ui" alert-press 0
wait_log "$n" "note deleted from file path=\"$note\""
unzip -l "$file" | grep -q "$note" && fail "the note is still in the file"

echo "== 7. save a resource"
cp "$test_dir/older.leyline" "$file"
launch --open "$file" --select "$switch_id"
"$ui" open resource "$switch" >/dev/null
"$ui" object-edit >/dev/null
"$ui" object-set /address 192.0.2.12
n=$(lines)
"$ui" object-save >/dev/null
wait_log "$n" "object saved path=\"$switch\""
entry "$file" "$switch" | grep -q "address: 192.0.2.12" || fail "the resource is not saved in the file"

echo "== 8. an age file"
printf 'age-encryption.org/v1\n-> X25519 c3ludGhldGlj\nAAAA\n--- AAAA\n' >"$test_dir/encrypted.leyline"
launch --open "$test_dir/encrypted.leyline"
wait_log 0 'alert shown title="“encrypted.leyline” could not be opened"'
"$ui" alert | grep -q "This file uses encryption that this version of Leyline cannot read. Update Leyline." ||
  fail "the refusal does not use ADR 0024's words"
"$ui" alert-press 0

echo "== 9. a file that opens read-only"
printf 'synthetic\n' >"$source_ws/outside.txt"
pack "$source_ws" "$test_dir/readonly.leyline"
rm "$source_ws/outside.txt"
launch --open "$test_dir/readonly.leyline"
wait_log 0 'alert shown title="“readonly.leyline” opens read-only"'
"$ui" alert | grep -q "does not read" || fail "the read-only alert does not say why"
"$ui" alert-press 0
"$ui" open resource "$switch" >/dev/null
"$ui" object-validate edit-resource | grep -q "enabled=false" || fail "Edit Resource is enabled in a read-only file"

echo "== 10. a synced folder, named once"
# A new folder each run: the notice is shown once for each path.
synced="$test_dir/synced-$$"
mkdir -p "$synced/inner"
: >"$synced/.stfolder"
cp "$file" "$synced/inner/lab.leyline"
launch --open "$synced/inner/lab.leyline"
wait_log 0 'alert shown title="“lab.leyline” is in a synced folder"'
"$ui" alert | grep -q "not tested" || fail "the notice does not say that saving there is not tested"
"$ui" alert-press 0
launch --open "$synced/inner/lab.leyline"
sleep 2
grep -q 'is in a synced folder' "$log" && fail "the notice was shown again"

echo "== 11. an exFAT volume: only a copy"
hdiutil create -quiet -size 40m -fs ExFAT -volname "$volume_name" "$image" ||
  fail "hdiutil create failed for the exFAT image (label \"$volume_name\")"
# Mounted in the test folder, not in /Volumes: the launch guard (ADR 0027)
# allows paths under .build/ui only. A new folder each run, as in step 10:
# the app says once for each path that only a copy can be saved.
mkdir -p "$test_dir/exfat-$$"
hdiutil attach -quiet -nobrowse -mountpoint "$test_dir/exfat-$$" "$image" ||
  fail "hdiutil attach failed for $image"
mounted="$test_dir/exfat-$$"
mount | grep -qF " on $mounted (exfat" || fail "the exFAT image did not mount"
mkdir -p "$mounted/work"
cp "$file" "$mounted/work/lab.leyline"
copy="$mounted/work/lab copy.leyline"
launch --open "$mounted/work/lab.leyline"
wait_log 0 'alert shown title="“lab.leyline” can only be saved as a copy"'
"$ui" alert-press 0
edit_note "# Backups

On exFAT.
"
before="$(shasum "$mounted/work/lab.leyline")"
n=$(lines)
"$ui" save >/dev/null
wait_log "$n" 'alert shown title="“lab.leyline” cannot be replaced on this volume" buttons=\["Save a Copy…", "Keep Editing"\]'
n=$(lines)
"$ui" alert-press 0
wait_log "$n" 'alert shown title="A copy was saved" buttons=\["OK"\]'
"$ui" alert | grep -q "it too can only be saved as a copy" || fail "the alert does not say that the copy is on the same volume"
"$ui" alert-press 0
[ "$(shasum "$mounted/work/lab.leyline")" = "$before" ] || fail "the file on exFAT was replaced"
entry "$copy" "$note" | grep -q "On exFAT." || fail "the copy on exFAT does not hold the change"

stop_app
echo "PASS: editing .leyline files"
