#!/bin/sh
# Drives and looks at THIS checkout's Debug app (run.sh --debug), without a
# person. Debug builds only: a release app has none of this.
#
#   ui.sh launch [app arguments]     start it, e.g. launch --open-example --logins-state <file>;
#                                    scripts/launch-guard.sh says which arguments it allows
#   ui.sh snapshot [name] [--window] save PNGs of its windows, print their paths
#   ui.sh select <object id>         select a sidebar item, and open it
#   ui.sh open overview <space> [<location id>] | resource <file> | document <path> | report
#   ui.sh palette <query>            Open Quickly with a query; palette-open opens the first
#   ui.sh filter <text>              filter the sidebar
#   ui.sh appearance light|dark|light-contrast|dark-contrast|system   the contrast values fail while the
#                                    system's Increase Contrast is off (macOS 27.2)
#   ui.sh state | reading | close-tab | quit
#   ui.sh new-note | edit | editor | note-info | save | cancel-edit | window-close | close-workspace
#   ui.sh new-workspace              File › New Workspace…: opens its kind sheet (ax press
#                                    newWorkspace.kind.* and newWorkspace.continue), then its panel
#   ui.sh new-workspace-choose <folder> <name> | new-workspace-cancel   answer that panel
#                                    (folder: under .build/ui or $TMPDIR/leyline-ui-<name> only)
#   ui.sh open-example               File › Open Example Workspace: the example's copy
#   ui.sh open-folder <folder>       open a folder as Open Workspace… does (same folders only)
#   ui.sh trash | drafts             move the note to the Trash; list drafts
#   ui.sh editor-set <text> | editor-append <text>   change the note being edited
#   ui.sh editor-tick <n> | editor-command-click <n>   tick box n; follow link n as Command-click does (from 0)
#   ui.sh editor-click box|link <n> [command]   a mouse-down on that box or link, through the view's own hit test
#   ui.sh links | link-click <n>     the selected note's links; click link n (not a broken one)
#   ui.sh insert-link resource|access|note <file or path> [access]   at the end of the text being edited
#   ui.sh fix-paths | links-window | move-note   fix out-of-date paths, list links to fix, rename or move the note
#   ui.sh alert                      every open alert and sheet, one line each, with its sheet number
#   ui.sh alert-press <n> [sheet] | alert-field <text> [sheet]   answer the shown alert, or sheet <sheet>
#   ui.sh ax tree [depth] | ax press <identifier>
#   ui.sh groups                     the tab groups, each group's tabs, * on its selected tab
#   ui.sh group-move new|next|previous   Move Tab to New, Next or Previous Group
#   ui.sh group-focus next|previous  Move Focus to Next or Previous Tab Group
#   ui.sh group-select <group> <tab> select a tab by its group and place, from 1
#   ui.sh group-drop <group> leading|trailing|center|bar:<n>   drop the active tab there
#   ui.sh sidebar-open <object id>   select a resource row and open it, as Return does
#   ui.sh ssh-open <file> <access>   open an access entry
#   ui.sh new-tab                    Session › Open in New Tab (any session or resource)
#   ui.sh ssh-log-in-as <file> <access>  open it with Log In As… (the picker on request)
#   ui.sh ssh-tab-log-in-as          Session › Log In As… on the selected tab
#   ui.sh ssh-login [user] [method]  fill in the open login form (method: index, from 0)
#   ui.sh logins-lock                lock as a screen lock does: vaults, typed passwords, HTTP logins
#   ui.sh logins-picker <row> [user] [password]  choose in the open picker (Log In As…):
#                                    typed-here, key:<fp>, entry:<id>, unlock:<vault>
#   ui.sh settings-open | settings-state | settings-close   the Settings window and its vaults
#   ui.sh settings-map-kdbx <vault> <path> [key file]  set up a KDBX vault, as the sheet's Save does
#   ui.sh settings-remove <vault> | settings-minutes <n>
#   ui.sh settings-pane vaults|logins | settings-slots-state   the Logins pane and its personal login slots
#   ui.sh settings-slot-key <slot> <user> <fingerprint> [resource file]  set up a slot (or a resource's own
#                                    login for it) with a key, as the sheet's Save does
#   ui.sh settings-slot-entry <slot> <user> <vault> <id> <field> [resource file]  the same, with a vault entry
#   ui.sh settings-slot-remove <slot> [resource file]
#   ui.sh settings-slot-edit <slot> | settings-slot-escape  open a slot's sheet; send Escape to the open sheet
#   ui.sh procedure-new | procedure-new-for <resource file> | procedure-details | procedure-move | procedure-delete | procedure-state
#   ui.sh procedure-form | procedure-set title|owner|effect|space|platform|resource <value> | procedure-save | procedure-cancel   the procedure sheet
#   ui.sh object-new-space | object-new-resource | object-new-location | object-delete | object-new-location-in-form | object-edit | object-command-i | object-state | object-save | object-cancel
#   ui.sh object-set <pointer> <value>   set a field of the open form, e.g. /address or /access/0/port
#   ui.sh object-add-access <protocol> | object-remove-access <n> | object-add-defaults <protocol>
#   ui.sh object-menu <object id> | object-menu-run <object id> <n or title>   the sidebar row's New, Edit and Delete items
#   ui.sh object-add-link | object-remove-link <n>   a link to another space in the open form
#   ui.sh reachability <object id> "<reachable|unreachable|unknown> [answered|refused|no-answer|jump|off|until-connect] [number]"
#                                    sets a resource's result as a check would
#   ui.sh reachability-check | reachability-state   checks the shown resources now; lists their results
#   ui.sh sidebar-tree                 the sidebar's rows, indented by level, with > or v when they can open
#   ui.sh sidebar-drop <file> <object id>   drops a resource's row on a row, as a drag that ends there
#   ui.sh sidebar-hover <object id|none>   shows a resource row's access buttons as the pointer over it would
#   ui.sh sidebar-buttons              each row that shows its access buttons: identifier|label|help tag
#   ui.sh sidebar-press <object id> <access>   clicks a shown access button
#   ui.sh sidebar-layout <kind> <step>   a LAYOUT line of the sidebar's rows for .baseline/layout_diff.py
#   ui.sh sidebar-scroll <points>      scrolls the sidebar, as the scroll wheel does
#   ui.sh sidebar-menu <object id> | sidebar-menu-run <object id> <access>   the row's context menu and its Connect With items
#   ui.sh sidebar-width <points or current> | sidebar-fit <object id> | sidebar-compact-menu <object id>   the sidebar's width; a row's
#                                    name, its width and how its buttons fit; the menu of a narrow row's one button
#   ui.sh undo | redo                  Edit › Undo or Redo in the main window
#   ui.sh object-validate new-space|new-resource|new-location|edit-space|edit-resource|edit-location|delete   whether the File menu item is enabled, and why not
#   ui.sh ssh-state | ssh-screen | ssh-disconnect | ssh-reconnect | sessions
#   ui.sh ssh-type <text> | ssh-key enter|tab|escape|up|down|left|right|backspace|ctrl-<letter>
#   ui.sh ssh-resize <width> <height>   the window's content size
#   ui.sh rdp-state | rdp-connect | rdp-disconnect | rdp-stop-sharing   the selected RDP tab
#   ui.sh rdp-type <text>            text as if typed (the stand-in helper: lose-link, log-off)
#   ui.sh rdp-share clipboard-on|clipboard-off|folder-off | folder <path>   the switches for the next connection
#                                    (folder: under .build/ui or $TMPDIR/leyline-ui-<name> only)
#   ui.sh web-state | web-consent | web-reload | web-back   the selected web tab
#   ui.sh web-new-tab                Session › Open in New Tab
#   ui.sh web-js <script>            run a script in the page, as its own script; logs the result
#   ui.sh web-login [user] [password] fill in the open HTTP login form (the password is not logged)
#   ui.sh web-paste <text> <id>      focus the element, paste with ⌘V through the Edit menu; the pasteboard is restored
#   ui.sh web-stores-remove          remove the website data stores that this run used
#   ui.sh web-focus <id> [child]     focus a field as a click would, in the page or its last frame
#   ui.sh web-fill-here | web-log-in-as | web-fill-state   Session › Fill Here, Log In As…, what was filled
#
# Requests go to a channel derived from this checkout's path, and the app is
# found by its exact bundle path, so another checkout's app is never touched.
# snapshot renders the views itself (no permission needed, but no glass or
# sidebar selection). --window captures this app's own windows with
# screencapture, by window id, when Screen Recording is granted; never the
# whole screen or another app.
set -eu
here="$(cd "$(dirname "$0")/.." && pwd -P)"
app="$here/.build/Leyline Debug.app"
out="$here/.build/ui"
log="$out/bridge.log"
channel="$(printf '%s' "$here" | shasum -a 256 | cut -c1-12)"
tool="$out/uitool"

mkdir -p "$out"
if [ ! -x "$tool" ] || [ "$here/scripts/uitool.swift" -nt "$tool" ]; then
  swiftc -O -o "$tool" "$here/scripts/uitool.swift"
fi

app_pid() { "$tool" pid "$app"; }

need_app() {
  [ -d "$app" ] || { echo "No Debug app; run: $here/run.sh --debug --build-only" >&2; exit 2; }
  app_pid >/dev/null || { echo "The Debug app of this checkout is not running; run: $0 launch" >&2; exit 2; }
}

# Sends one request and prints the app's answer lines, waiting for the
# line that ends it.
request() {
  need_app
  id="$(date +%s)-$$-$(od -An -N4 -tx4 /dev/urandom | tr -d ' ')"
  : "${done_pattern:=req=$id }"
  start=$(wc -l <"$log" 2>/dev/null || echo 0)
  "$tool" post "$app" "$channel" "id=$id" "$@"
  i=0
  while [ $i -lt 100 ]; do
    if tail -n +"$((start + 1))" "$log" 2>/dev/null | grep -q -- "$done_pattern"; then
      tail -n +"$((start + 1))" "$log" | grep -- "req=$id " | sed 's/^[^ ]* req=[^ ]* //'
      return 0
    fi
    # A command that waits for a line of its own (web-focus, web-js, …)
    # never gets it after an error answer, such as `error no frame`: fail
    # at once with the app's words instead of waiting 10 s.
    if tail -n +"$((start + 1))" "$log" 2>/dev/null | grep -q -- "req=$id error "; then
      tail -n +"$((start + 1))" "$log" | grep -- "req=$id " | sed 's/^[^ ]* req=[^ ]* //' >&2
      return 1
    fi
    sleep 0.1
    i=$((i + 1))
  done
  echo "No answer from the app within 10 s" >&2
  return 1
}

# Quit and Close end the app, or ask a question first (unsaved notes, open
# sessions). Waits for one of them, or for the app's error, such as a sheet
# that blocks it, and fails with a message after 10 s, so a loop never
# waits on a quit that did nothing.
request_ending() {
  need_app
  action="$1"
  id="$(date +%s)-$$-$(od -An -N4 -tx4 /dev/urandom | tr -d ' ')"
  start=$(wc -l <"$log" 2>/dev/null || echo 0)
  "$tool" post "$app" "$channel" "id=$id" "action=$action"
  i=0
  while [ $i -lt 100 ]; do
    answer="$(tail -n +"$((start + 1))" "$log" 2>/dev/null | grep -- "req=$id " | sed 's/^[^ ]* req=[^ ]* //')"
    if printf '%s\n' "$answer" | grep -q '^error '; then
      printf '%s\n' "$answer" >&2
      return 1
    fi
    if printf '%s\n' "$answer" | grep -q "^$action asked: "; then
      printf '%s\n' "$answer"
      return 0
    fi
    if ! app_pid >/dev/null; then
      [ -z "$answer" ] || printf '%s\n' "$answer"
      echo "$action done: the app ended"
      return 0
    fi
    sleep 0.1
    i=$((i + 1))
  done
  echo "$action: the app neither ended nor asked within 10 s" >&2
  return 1
}

cmd="${1:-}"
[ $# -gt 0 ] && shift
case "$cmd" in
launch)
  # ADR 0027: synthetic data and local state in memory, or no launch. This
  # is the only place that starts the Debug app; --ui-test tells the app
  # that a GUI loop started it, and it then refuses to start without
  # --logins-state. scripts/test_launch_guard.py checks both.
  "$here/scripts/launch-guard.sh" launch "$@"
  [ -d "$app" ] || "$here/run.sh" --debug --build-only
  if app_pid >/dev/null; then echo "Already running (pid $(app_pid))"; exit 0; fi
  : >"$log"
  # -g: GUI loops drive the app through AX and the debug channel, so it
  # need not come to the front over the person's work. -g alone is not
  # enough: the app activates itself at launch unless it sees --ui-test
  # (AppActivation). Only web-paste and web-focus activate it, as a page
  # takes focus only in the key window. Windows go to level -1, under every
  # ordinary window of other apps, for the same reason (-g does not stop an
  # inactive app's window from coming over them).
  open -g -n "$app" --args -ApplePersistenceIgnoreState YES --ui-test "$@"
  i=0
  until grep -q "bridge ready" "$log" 2>/dev/null; do
    i=$((i + 1))
    [ $i -lt 150 ] || { echo "The app did not start within 15 s" >&2; exit 1; }
    sleep 0.1
  done
  grep -q "launch state applied" "$log" 2>/dev/null || sleep 1
  echo "Running: pid $(app_pid)"
  ;;
snapshot)
  name="snapshot"
  window=false
  for a in "$@"; do
    case "$a" in --window) window=true ;; *) name="$a" ;; esac
  done
  # A plain file name, so a snapshot can never be written elsewhere.
  case "$name" in
  "" | . | .. | *[!A-Za-z0-9._-]*)
    echo "A snapshot name has only letters, digits, '.', '_' and '-'." >&2
    exit 2
    ;;
  esac
  if [ "$window" = true ]; then
    need_app
    if "$tool" env | grep -q '^screen_recording=true'; then
      mkdir -p "$out/snapshots"
      n=0
      for wid in $("$tool" windows "$(app_pid)"); do
        file="$out/snapshots/$name-window-$wid.png"
        screencapture -x -o -l "$wid" "$file"
        echo "png $file"
        n=$((n + 1))
      done
      echo "captured $n window(s) of pid $(app_pid)"
      exit 0
    fi
    echo "Screen Recording is not granted to this process chain, so the app renders its own views instead (no glass or sidebar selection)." >&2
  fi
  done_pattern="snapshot done" request action=snapshot "name=$name"
  ;;
select) request action=select "id_value=${1:?object id}" ;;
open)
  kind="${1:?overview|resource|document|report}"
  if [ "$kind" = overview ] && [ $# -ge 3 ]; then
    request action=open kind=overview "value=$2" "location=$3"
  else
    request action=open "kind=$kind" "value=${2:-}"
  fi
  ;;
palette) request action=palette "query=${1:-}" ;;
palette-open) request action=palette-open ;;
filter) request action=filter "query=${1:-}" ;;
appearance) request action=appearance "value=${1:?light|dark|light-contrast|dark-contrast|system}" ;;
state) request action=state ;;
reading) request action=reading ;;
close-tab) request action=close-tab ;;
new-note) request action=new-note ;;
edit) request action=edit ;;
note-info) request action=note-info ;;
editor) request action=editor ;;
editor-set) request action=editor-set "value=${1?text}" ;;
editor-append) request action=editor-append "value=${1?text}" ;;
editor-tick) request action=editor-tick "value=${1:?box number, from 0}" ;;
editor-command-click) request action=editor-command-click "value=${1:?link number, from 0}" ;;
editor-click) request action=editor-click "kind=${1:?box or link}" "value=${2:?its number, from 0}" "modifiers=${3:-none}" ;;
save) request action=save ;;
trash) request action=trash ;;
drafts) request action=drafts ;;
cancel-edit) request action=cancel-edit ;;
links) request action=links ;;
link-click) request action=link-click "value=${1:?link number, from 0}" ;;
insert-link) request action=insert-link "kind=${1:?resource, access or note}" "value=${2:?file or path}" "access=${3:-}" ;;
fix-paths) request action=fix-paths ;;
links-window) request action=links-window ;;
move-note) request action=move-note ;;
alert) done_pattern="alert none\|alert done count=" request action=alert ;;
alert-press) request action=alert-press "value=${1:?button index, from 0}" ${2+"sheet=$2"} ;;
alert-field) request action=alert-field "value=${1?text}" ${2+"sheet=$2"} ;;
window-close) request_ending window-close ;;
close-workspace) request action=close-workspace ;;
new-workspace) request action=new-workspace ;;
new-workspace-choose) request action=new-workspace-choose "folder=${1:?absolute folder path}" "name=${2:?name}" ;;
new-workspace-cancel) request action=new-workspace-cancel ;;
open-example) request action=open-example ;;
open-folder) request action=open-folder "folder=${1:?absolute folder path}" ;;
quit) request_ending quit ;;
groups) request action=groups ;;
group-move) request action=group-move "value=${1:?new, next or previous}" ;;
group-focus) request action=group-focus "value=${1:-next}" ;;
group-select) request action=group-select "group=${1:?group, from 1}" "tab=${2:?tab, from 1}" ;;
group-drop) request action=group-drop "group=${1:?group, from 1}" "value=${2:?leading, trailing, center or bar:<n>}" ;;
sidebar-open) request action=sidebar-open "id_value=${1:?object id}" ;;
new-tab) request action=new-tab ;;
ssh-open) request action=ssh-open "file=${1:?resource file}" "access=${2:?access id}" ;;
ssh-log-in-as) request action=ssh-log-in-as "file=${1:?resource file}" "access=${2:?access id}" ;;
ssh-tab-log-in-as) request action=ssh-tab-log-in-as ;;
ssh-login)
  if [ $# -ge 2 ]; then request action=ssh-login "user=$1" "method=$2"; elif [ $# -ge 1 ]; then request action=ssh-login "user=$1"; else request action=ssh-login; fi
  ;;
logins-lock) request action=logins-lock ;;
logins-picker)
  # row: typed-here | key:<fingerprint> | entry:<id> | unlock:<vault>
  set -- action=logins-picker "row=${1:-}" ${2+"user=$2"} ${3+"password=$3"}
  request "$@"
  ;;
settings-open) request action=settings-open ;;
settings-state) request action=settings-state ;;
settings-map-kdbx)
  # Only a synthetic vault fixture, never a real vault (ADR 0027).
  "$here/scripts/launch-guard.sh" vault-file "${2:?database path}" "${3:-}"
  request action=settings-map-kdbx "vault=${1:?vault, such as kdbx:lab}" "path=$2" "key=${3:-}"
  ;;
settings-remove) request action=settings-remove "vault=${1:?vault}" ;;
settings-minutes) request action=settings-minutes "value=${1?minutes}" ;;
settings-terminal) request action=settings-terminal "field=${1:?theme|font|size|contrast}" "value=${2?value}" ;;
settings-terminal-state) request action=settings-terminal-state ;;
settings-terminal-sample) request action=settings-terminal-sample ;;
settings-close) request action=settings-close ;;
settings-pane) request action=settings-pane "value=${1:?vaults or logins}" ;;
settings-slots-state) request action=settings-slots-state ;;
settings-slot-key)
  request action=settings-slot-key "slot=${1:?slot}" "user=${2?user}" "fingerprint=${3?fingerprint}" "resource=${4:-}" ;;
settings-slot-entry)
  request action=settings-slot-entry "slot=${1:?slot}" "user=${2?user}" "vault=${3?vault}" "id=${4?id}" "field=${5?field}" "resource=${6:-}" ;;
settings-slot-remove) request action=settings-slot-remove "slot=${1:?slot}" "resource=${2:-}" ;;
settings-slot-edit) request action=settings-slot-edit "slot=${1:?slot}" ;;
settings-slot-escape) request action=settings-slot-escape ;;
object-new-space) request action=object-new-space ;;
object-new-resource) request action=object-new-resource ;;
object-new-location) request action=object-new-location ;;
procedure-new) request action=procedure-new ;;
procedure-new-for) request action=procedure-new-for "value=${1:?resource file}" ;;
procedure-details) request action=procedure-details ;;
procedure-move) request action=procedure-move ;;
procedure-delete) request action=procedure-delete ;;
procedure-state) request action=procedure-state ;;
procedure-form) request action=procedure-form ;;
procedure-set) request action=procedure-set "field=${1:?title, owner, effect, space, platform or resource}" "value=${2?value}" ;;
procedure-save) request action=procedure-save ;;
procedure-cancel) request action=procedure-cancel ;;
object-delete) request action=object-delete ;;
object-new-location-in-form) request action=object-new-location-in-form ;;
object-edit) request action=object-edit ;;
object-command-i) request action=object-command-i ;;
object-state) request action=object-state ;;
object-save) request action=object-save ;;
object-cancel) request action=object-cancel ;;
object-set) request action=object-set "pointer=${1:?pointer}" "value=${2?value}" ;;
object-add-access) request action=object-add-access "value=${1:?protocol}" ;;
object-remove-access) request action=object-remove-access "value=${1:?index, from 0}" ;;
object-add-defaults) request action=object-add-defaults "value=${1:?protocol}" ;;
object-menu) request action=object-menu "id_value=${1:?object id}" ;;
object-menu-run) request action=object-menu-run "id_value=${1:?object id}" "value=${2:?item, from 0, or its title}" ;;
object-validate) request action=object-menu-validate "value=${1:?new-space, new-resource, new-location, edit-space, edit-resource, edit-location or delete}" ;;
object-add-link) request action=object-add-link ;;
object-remove-link) request action=object-remove-link "value=${1:?index, from 0}" ;;
reachability) request action=reachability "id_value=${1:?object id}" "value=${2:?mark [reason] [number]}" ;;
reachability-check) request action=reachability-check ;;
reachability-state) done_pattern='reachability done' request action=reachability-state ;;
sidebar-tree) request action=sidebar-tree ;;
sidebar-drop) request action=sidebar-drop "value=${1:?resource file}" "id_value=${2:?target object id}" ;;
sidebar-hover) request action=sidebar-hover "id_value=${1:?object id or none}" ;;
sidebar-buttons) request action=sidebar-buttons ;;
sidebar-press) request action=sidebar-press "id_value=${1:?object id}" "value=${2:?access id}" ;;
sidebar-layout) request action=sidebar-layout "value=${1:?start, type or scroll} ${2:?step}" ;;
sidebar-scroll) request action=sidebar-scroll "value=${1:?points, down is positive}" ;;
sidebar-menu) request action=sidebar-menu "id_value=${1:?object id}" ;;
sidebar-menu-run) request action=sidebar-menu-run "id_value=${1:?object id}" "value=${2:?access id}" ;;
sidebar-width) request action=sidebar-width "value=${1:?points}" ;;
sidebar-fit) request action=sidebar-fit "id_value=${1:?object id}" ;;
sidebar-compact-menu) request action=sidebar-compact-menu "id_value=${1:?object id}" ;;
undo) request action=undo ;;
redo) request action=redo ;;
ssh-state) request action=ssh-state ;;
ssh-screen) request action=ssh-screen ;;
ssh-type) request action=ssh-type "value=${1?text}" ;;
ssh-key) request action=ssh-key "value=${1:?key}" ;;
ssh-resize) request action=ssh-resize "width=${1:?width}" "height=${2:?height}" ;;
ssh-disconnect) request action=ssh-disconnect ;;
ssh-reconnect) request action=ssh-reconnect ;;
sessions) done_pattern="sessions done" request action=sessions ;;
rdp-state) request action=rdp-state ;;
rdp-type) request action=rdp-type "value=${1?text}" ;;
rdp-share)
  case "${1:-}" in
  clipboard-on | clipboard-off | folder-off) request action=rdp-share "value=$1" ;;
  folder) request action=rdp-share value=folder "path=${2:?absolute folder path}" ;;
  *) echo "usage: $0 rdp-share clipboard-on|clipboard-off|folder-off | folder <path>" >&2; exit 2 ;;
  esac
  ;;
rdp-stop-sharing) request action=rdp-stop-sharing ;;
rdp-disconnect) request action=rdp-disconnect ;;
rdp-connect) request action=rdp-connect ;;
web-state) request action=web-state ;;
web-new-tab) request action=web-new-tab ;;
web-consent) request action=web-consent ;;
web-reload) request action=web-reload ;;
web-back) request action=web-back ;;
web-js) done_pattern="web js " request action=web-js "value=${1?script}" ;;
web-login)
  if [ $# -ge 2 ]; then request action=web-login "user=$1" "password=$2"; elif [ $# -ge 1 ]; then request action=web-login "user=$1"; else request action=web-login; fi
  ;;
web-paste) done_pattern="web paste " request action=web-paste "value=${1?text}" "focus=${2:?element id}" ;;
web-stores-remove) done_pattern="web stores " request action=web-stores-remove ;;
web-focus) done_pattern="web focus " request action=web-focus "value=${1:?element id}" "frame=${2:-main}" ;;
web-fill-here) request action=web-fill-here ;;
web-log-in-as) request action=web-log-in-as ;;
web-fill-state) request action=web-fill-state ;;
ax)
  need_app
  case "${1:-}" in
  tree) "$tool" ax-tree "$(app_pid)" "${2:-8}" ;;
  press) "$tool" ax-press "$(app_pid)" "${2:?identifier}" ;;
  *) echo "usage: $0 ax tree [depth] | ax press <identifier>" >&2; exit 2 ;;
  esac
  ;;
*) sed -n '2,66p' "$0"; exit 2 ;;
esac
