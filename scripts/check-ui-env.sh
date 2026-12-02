#!/bin/sh
# Reports whether this Mac session can drive and look at the macOS shell's
# Debug app without a person (platform/macos/scripts/ui.sh). It only reads:
# it changes no setting and asks for no permission.
#
# Required checks print FAIL, recommended ones WARN, each with what to change.
# The exit status is the number of required checks that failed.
set -eu
root="$(cd "$(dirname "$0")/.." && pwd -P)"
failed=0

ok() { printf 'ok    %s\n' "$1"; }
warn() { printf 'WARN  %s\n      %s\n' "$1" "$2"; }
fail() {
  printf 'FAIL  %s\n      %s\n' "$1" "$2"
  failed=$((failed + 1))
}

if [ "$(uname -s)" != Darwin ]; then
  fail "macOS" "These checks are for macOS only."
  exit "$failed"
fi
if ! command -v swiftc >/dev/null 2>&1; then
  fail "Swift compiler" "Install Xcode or its command line tools (xcode-select --install)."
  exit "$failed"
fi

# The helper is built into the checkout's Git-ignored build folder.
out="$root/platform/macos/.build/ui"
tool="$out/uitool"
mkdir -p "$out"
if [ ! -x "$tool" ] || [ "$root/platform/macos/scripts/uitool.swift" -nt "$tool" ]; then
  swiftc -O -o "$tool" "$root/platform/macos/scripts/uitool.swift"
fi
state="$("$tool" env)"
value() { printf '%s\n' "$state" | sed -n "s/^$1=//p"; }

me="$(id -un)"
console="$(stat -f %Su /dev/console)"
if [ "$console" = "$me" ] && [ "$(value session_on_console)" = true ]; then
  ok "The console session is $me's"
else
  fail "The console session is $console's, not $me's" "Log in as $me at the Mac itself (or switch to that user), so its windows are drawn."
fi

if [ "$(value screen_locked)" = true ]; then
  fail "The screen is locked" "Unlock the Mac. Windows of a locked session are not drawn, so snapshots and accessibility do not work."
else
  ok "The screen is unlocked"
fi

if pmset -g assertions | grep -Eq '^ *PreventUserIdle(Display|System)Sleep +1'; then
  ok "Sleep is prevented"
else
  warn "Nothing prevents sleep" "Run 'caffeinate -dis' in another terminal while the app is driven, or the display may sleep and lock."
fi

if [ "$(value accessibility)" = true ]; then
  ok "Accessibility is granted to this process chain"
else
  fail "Accessibility is not granted to this process chain" "Add the terminal app that runs the agents in System Settings › Privacy & Security › Accessibility. ui.sh ax needs it."
fi

if [ "$(value screen_recording)" = true ]; then
  ok "Screen Recording is granted to this process chain"
else
  warn "Screen Recording is not granted to this process chain" "ui.sh snapshot --window needs it to capture glass and selection; without it the app renders its own views. Add the terminal app in System Settings › Privacy & Security › Screen & System Audio Recording."
fi

exit "$failed"
