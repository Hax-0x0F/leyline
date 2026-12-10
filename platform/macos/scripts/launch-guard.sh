#!/bin/sh
# The guard of ADR 0027 (docs/adr/0027-approvals-in-herdr-gui-loops.md): a
# GUI loop may approve sheets in the Debug app only on synthetic data. ui.sh
# runs it before every launch, and before it hands a vault file to the app;
# no launch of the Debug app goes around it.
#
#   launch-guard.sh launch [app arguments]   exit 0 if the launch may start
#   launch-guard.sh vault-file <path> [key]  exit 0 if the app may be given them
#
# A launch may start only when:
#   - it passes --logins-state: local state in memory, quick unlock off, no
#     login keychain item (the app checks this too, with --ui-test);
#   - it passes --open (or --open-example), so the app never reopens the
#     workspaces of an earlier run;
#   - every path argument is absolute and resolves, symbolic links followed,
#     under platform/macos/.build/ui or under $TMPDIR/leyline-ui-<name>;
#   - no path is in ~/.ssh or is a vault file (.kdbx);
#   - every other argument is one this file knows. An unknown flag, or a
#     -<key> <value> pair for the user defaults other than -Apple… and
#     -NSSplitView…, is refused: a new flag is added here, with its kind.
# A vault file may also be one of the synthetic fixtures in
# core/crates/leyline-vault/tests/fixtures, and never another .kdbx.
#
# Refusals go to standard error and end with exit status 2.
set -eu
here="$(cd "$(dirname "$0")/.." && pwd -P)"
repo="$(cd "$here/../.." && pwd -P)"

refuse() {
  echo "ui guard (ADR 0027): $*" >&2
  exit 2
}

# The real path of an absolute path, as `pwd -P` gives it, also when its
# last parts do not exist yet. Symbolic links are followed, at most 40.
# Fails for a relative path, or a '.' or '..' in a part that does not exist.
resolve() {
  r_path="$1"
  r_links=0
  case "$r_path" in /*) ;; *) return 1 ;; esac
  while :; do
    if [ -L "$r_path" ]; then
      r_links=$((r_links + 1))
      [ "$r_links" -le 40 ] || return 1
      r_target="$(readlink "$r_path")"
      case "$r_target" in
      /*) r_path="$r_target" ;;
      *) r_path="$(dirname -- "$r_path")/$r_target" ;;
      esac
      continue
    fi
    if [ -d "$r_path" ]; then
      (cd -P -- "$r_path" && pwd -P)
      return
    fi
    r_base="$(basename -- "$r_path")"
    case "$r_base" in . | .. | /) return 1 ;; esac
    r_dir="$(resolve "$(dirname -- "$r_path")")" || return 1
    r_path="${r_dir%/}/$r_base"
    if [ -L "$r_path" ]; then continue; fi
    printf '%s\n' "$r_path"
    return 0
  done
}

# under <path> <root>: the path is the root or inside it.
under() {
  case "$1" in "$2" | "$2"/*) return 0 ;; esac
  return 1
}

ui_root="$(resolve "$here/.build/ui")" || refuse "cannot resolve $here/.build/ui"
tmp_root="$(resolve "${TMPDIR:-/tmp}")" || refuse "cannot resolve the temporary folder ${TMPDIR:-/tmp}"
fixtures="$(resolve "$repo/core/crates/leyline-vault/tests/fixtures")" || refuse "cannot resolve the vault fixtures"
# Only the path is built: ~/.ssh is never listed or read.
home_real="$(resolve "${HOME:?}")" || refuse "cannot resolve the home folder"
ssh_dir="$home_real/.ssh"

# in_roots <real path>: under .build/ui or in a $TMPDIR/leyline-ui-<name> folder.
in_roots() {
  under "$1" "$ui_root" && return 0
  case "$1" in
  "$tmp_root"/leyline-ui-?*)
    # The first part below the temporary folder, not a deeper one.
    first="${1#"$tmp_root"/}"
    first="${first%%/*}"
    case "$first" in leyline-ui-?*) return 0 ;; esac
    ;;
  esac
  return 1
}

# A vault file: .kdbx in any case.
is_vault() {
  case "$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')" in *.kdbx) return 0 ;; esac
  return 1
}

# check_path <flag> <path> [vault]: refuses a path that is not allowed. With
# "vault", one of the synthetic vault fixtures is allowed too.
check_path() {
  flag="$1"
  given="$2"
  case "$given" in
  /*) ;;
  *) refuse "$flag needs an absolute path, not '$given': the app is started by open(1), in /" ;;
  esac
  case "$given" in */../* | */.. | */./* | */.) refuse "$flag: no '.' or '..' parts in '$given'" ;; esac
  real="$(resolve "$given")" || refuse "$flag: cannot resolve '$given'"
  if under "$real" "$ssh_dir"; then refuse "$flag: '$given' is in ~/.ssh"; fi
  case "$given/ $real/" in */.ssh/*) refuse "$flag: '$given' is in a .ssh folder" ;; esac
  if is_vault "$real" || is_vault "$given"; then
    if [ "${3:-}" = vault ] && under "$real" "$fixtures"; then return 0; fi
    refuse "$flag: '$given' is a vault file; only the synthetic fixtures in core/crates/leyline-vault/tests/fixtures may be used"
  fi
  if [ "${3:-}" = vault ] && under "$real" "$fixtures"; then return 0; fi
  in_roots "$real" ||
    refuse "$flag: '$given' resolves to '$real', which is neither under $ui_root nor under $tmp_root/leyline-ui-<name>"
}

check_launch() {
  logins=false
  opens=false
  while [ $# -gt 0 ]; do
    flag="$1"
    shift
    case "$flag" in
    # Paths the app reads or writes.
    --open | --file-store | --drafts | --logins-state | --file-copy-to | --example-folder | \
      --ssh-state-dir | --web-state-dir | --git-state-dir | --rdp-state-dir | --rdp-helper | \
      --git-program | --git-ssh-program | --ssh-agent-socket)
      [ $# -gt 0 ] || refuse "$flag needs a value"
      check_path "$flag" "$1"
      [ "$flag" != --logins-state ] || logins=true
      [ "$flag" != --open ] || opens=true
      shift
      ;;
    # A path inside the open workspace.
    --document)
      [ $# -gt 0 ] || refuse "$flag needs a value"
      case "$1" in
      "" | /* | .. | ../* | */.. | */../*) refuse "--document takes a path inside the workspace, not '$1'" ;;
      esac
      shift
      ;;
    # Values that are not paths.
    --select | --palette | --appearance | --web-store-salt)
      [ $# -gt 0 ] || refuse "$flag needs a value"
      shift
      ;;
    --open-example) opens=true ;;
    --no-external-apps | --ui-test) ;;
    # The argument domain of the user defaults: only Apple's and AppKit's
    # own keys, never one of Leyline's local defaults (a program's path).
    -Apple* | "-NSSplitView Subview Frames "*)
      [ $# -gt 0 ] || refuse "$flag needs a value"
      shift
      ;;
    *) refuse "unknown argument '$flag': add it to platform/macos/scripts/launch-guard.sh with its kind" ;;
    esac
  done
  [ "$logins" = true ] ||
    refuse "a GUI loop launches the Debug app only with --logins-state <file>, so it reads and writes no login keychain item"
  [ "$opens" = true ] ||
    refuse "a GUI loop launches the Debug app only with --open <path>, so it never reopens the workspaces of an earlier run"
}

cmd="${1:-}"
[ $# -gt 0 ] && shift
case "$cmd" in
launch) check_launch "$@" ;;
vault-file)
  [ $# -ge 1 ] || refuse "vault-file needs a path"
  # A relative path goes through: the app refuses it before reading
  # anything, and ui-ssh.sh checks that it does.
  case "$1" in /*) check_path "vault file" "$1" vault ;; esac
  # A key file, if given, is held to the same rule.
  case "${2:-}" in /*) check_path "key file" "$2" vault ;; esac
  ;;
*)
  echo "usage: $0 launch [app arguments] | vault-file <path> [key file]" >&2
  exit 2
  ;;
esac
