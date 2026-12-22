#!/bin/sh
# Drives the Debug app through making workspaces (issue #70) and the
# example's copy (issue #72), in $TMPDIR/leyline-ui-workspace-<language>, and checks the
# files on disk:
#
#   1. the first Open Example copies the example to “Leyline Example” in the
#      test's Documents and opens the copy; the example in the app bundle
#      does not change in the whole run;
#   2. with no workspace open, the welcome view offers Add Your First
#      Device, Join a Team and Recent; Add Your First Device asks for the
#      device only and makes a git workspace in the Leyline folder, whose one
#      commit waits for an author without a question (ADR 0033, section 9);
#   3. New Workspace… asks for a name; by default it makes a folder in the
#      Leyline folder with leyline.yml (a new id, the name), runs git init,
#      commits the file as the first commit after the author is given,
#      skips the remote with Not Now, and a space and a resource can be
#      added, each committed;
#   4. a name that is taken is said in the sheet and makes nothing;
#   5. a folder without leyline.yml, opened, offers to become a workspace;
#      Create adds only leyline.yml, Not Now leaves it without git, and
#      Cancel writes nothing;
#   6. a folder workspace without git, opened, becomes a repository: the
#      first commit takes only leyline.yml, and the README stays untracked;
#   7. Add Server… on it: the address, its confirmation with the host, the
#      key, the host key, and the first push through the push sheet reach a
#      local bare remote;
#   7b. when git lists none of Leyline's files (a .gitignore ignores them),
#      Keep History says so and commits nothing;
#   8a. an address that is refused (the bracketed scp form, a password in
#      the URL) says why, with no password in the text, and asks again;
#   8. Join a Team… clones into the Leyline folder a bare remote whose default
#      branch is trunk, with the upstream set, and binds the key;
#   8b. Join a Team over HTTPS asks for a token in a secure field, git gets
#      it for that host only, and it is in no log, alert listing or file;
#   9. a clone of a remote with a symbolic link is refused, names the path,
#      and the folder goes to the Trash;
#  10. a .leyline file is made and opens;
#  11. Rename Workspace… changes the name in a .leyline file and, from the
#      sidebar row's context menu, in a git workspace, committed as a save;
#  12. Remove Workspace…: a git workspace without a remote says that its
#      folder holds the only copy, one with a remote that the remote keeps
#      its copy; Move to Trash moves a folder to the Trash, and
#      Forget on This Computer (from the row's context menu) keeps it;
#  12b. a second copy of an open workspace (the same id in another folder)
#      is refused: the alert names the folder it is open from and the one
#      that stays where it is; Cancel leaves everything, Show selects the
#      open one; the copy is never opened beside it;
#  13. the second Open Example opens the same copy; a folder of that name
#      that is not the copy is left alone.
#
# The remotes are ssh://example.com URLs that a stand-in ssh script answers
# by running git's own server programs on local bare repositories, as in
# the core's tests; the chosen git is a wrapper that says 2.57.0, so no
# old-git warning stops the run.
#
#   ui-workspace.sh [en|pl] [light|dark]   the interface language (en by
#                             default) and the appearance (light by default)
#
# Needs a logged-in session and the Debug app (run.sh --debug --build-only).
# It never opens a real workspace and never writes in the person's Documents.
set -eu
here="$(cd "$(dirname "$0")/.." && pwd -P)"
lang="${1:-en}"
appearance="${2:-light}"
ui="$here/scripts/ui.sh"
log="$here/.build/ui/bridge.log"
# Outside the repository: a folder inside it would be "inside another git
# repository", and Keep History is not offered there. The launch
# guard accepts $TMPDIR/leyline-ui-<name>.
tmp_base="${TMPDIR:-/tmp}"
test_dir="${tmp_base%/}/leyline-ui-workspace-$lang"
docs="$test_dir/documents"
# Leyline's folder in a Debug launch: next to the local state.
leyline="$test_dir/Leyline"
app="$here/.build/Leyline Debug.app"
# The example inside the app, only read: its digest before and after the run
# shows that nothing wrote into the bundle. The app starts only through
# "$ui" launch.
example="$app/Contents/Resources/Example Workspace"
no_logins="$test_dir/no-logins-state.json"
tool="$here/.build/ui/uitool"
channel="$(printf '%s' "$here" | shasum -a 256 | cut -c1-12)"

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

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

lines() { wc -l <"$log" | tr -d ' '; }

# Waits until at least $2 alerts were shown after line $1.
wait_alerts() {
  i=0
  while [ $i -lt 100 ]; do
    if [ "$(tail -n +"$(($1 + 1))" "$log" | grep -c "alert shown title=")" -ge "$2" ]; then
      sleep 0.3
      return 0
    fi
    sleep 0.1
    i=$((i + 1))
  done
  fail "fewer than $2 alerts after line $1"
}

# An interface string of the app in the run's language.
T() { python3 -I "$here/scripts/xc_text.py" "$lang" "$@" || exit 1; }

# Posts one action to this checkout's Debug app and prints its answer.
post() {
  action="$1"
  shift
  if [ $# -ge 1 ]; then set -- "value=$1" ${2+"value2=$2"}; fi
  id="ws-$(date +%s)-$$-$(od -An -N4 -tx4 /dev/urandom | tr -d ' ')"
  start=$(lines)
  "$tool" post "$app" "$channel" "id=$id" "action=$action" "$@"
  i=0
  while [ $i -lt 200 ]; do
    reply="$(tail -n +"$((start + 1))" "$log" | grep -- "req=$id " | sed 's/^[^ ]* req=[^ ]* //' || true)"
    if [ -n "$reply" ]; then
      printf '%s\n' "$reply"
      case "$reply" in error*) fail "$action: $reply" ;; esac
      return 0
    fi
    sleep 0.1
    i=$((i + 1))
  done
  fail "$action: no answer"
}

# Files below a folder, without git's own folder.
count_files() { find "$1" -path "$1/.git" -prune -o -print | wc -l | tr -d ' '; }

# Runs the system git for the test's own setup and checks.
tgit() { env -i PATH=/usr/bin:/bin GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null \
  GIT_AUTHOR_NAME=Setup GIT_AUTHOR_EMAIL=setup@example.com GIT_COMMITTER_NAME=Setup \
  GIT_COMMITTER_EMAIL=setup@example.com "$real_git" "$@"; }

# A bare remote with one commit of what `fill` put in a seed folder, on
# branch $2. Prints its ssh:// URL.
seed_remote() {
  name="$1"
  branch="$2"
  fill="$3"
  tgit init -q --bare -b "$branch" "$test_dir/$name.git"
  mkdir -p "$test_dir/$name-seed"
  (cd "$test_dir/$name-seed" && tgit init -q -b "$branch" && $fill && tgit add --all && tgit commit -q -m Seed &&
    tgit push -q "$test_dir/$name.git" "$branch")
  printf 'ssh://example.com%s\n' "$test_dir/$name.git"
}
# The example's files with an id of their own: a clone of the example's own
# id would meet the open example copy, which has that id and would be
# refused as a second copy (step 12b).
fill_fixture() {
  cp -R "$here/fixtures/example-workspace/." .
  sed -i '' 's/^id: .*/id: aaaaaaaa-0000-4000-8000-0000000000c5/' leyline.yml
}
fill_link() {
  printf 'schema: leyline/v0\nkind: workspace\nid: aaaaaaaa-0000-4000-8000-0000000000c1\nname: Linked\n' >leyline.yml
  mkdir docs && ln -s ../../outside docs/link
}

# A digest of every file name and its bytes below a folder.
digest() { (cd "$1" && find . -type f -print0 | LC_ALL=C sort -z | xargs -0 shasum -a 256 | shasum -a 256 | cut -c1-16); }

is_new_workspace_file() {
  grep -qE '^id: [0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$' "$1" ||
    fail "$1 has no new version 4 id"
  grep -qx "kind: workspace" "$1" || fail "$1 is not a workspace file"
  grep -qx "name: $2" "$1" || fail "$1 is not named '$2'"
}

stop_app() {
  tool="$here/.build/ui/uitool"
  if [ -x "$tool" ] && pid="$("$tool" pid "$here/.build/Leyline Debug.app")"; then
    kill "-${1:-TERM}" "$pid"
    sleep 1
  fi
}

"$ui" quit >/dev/null 2>&1 || true
sleep 1
stop_app
rm -rf "$test_dir"
mkdir -p "$docs" "$test_dir/empty" "$test_dir/with-files/scripts" "$test_dir/cancelled" "$test_dir/created" \
  "$test_dir/plain" "$test_dir/ignored" "$test_dir/trash-me" "$test_dir/state"
printf '# Notes\n' >"$test_dir/with-files/README.md"
printf '#!/bin/sh\n' >"$test_dir/with-files/scripts/run.sh"
printf 'schema: leyline/v0\nkind: workspace\nid: aaaaaaaa-0000-4000-8000-0000000000c2\nname: Plain\n' >"$test_dir/plain/leyline.yml"
printf '# Not Leyline'"'"'s\n' >"$test_dir/plain/README.md"
printf 'schema: leyline/v0\nkind: workspace\nid: aaaaaaaa-0000-4000-8000-0000000000c3\nname: Trash me\n' >"$test_dir/trash-me/leyline.yml"
printf 'schema: leyline/v0\nkind: workspace\nid: aaaaaaaa-0000-4000-8000-0000000000c4\nname: Ignored\n' >"$test_dir/ignored/leyline.yml"
printf '*.yml\n' >"$test_dir/ignored/.gitignore"
[ -d "$example" ] || "$here/run.sh" --debug --build-only
bundle_before="$(digest "$example")"

# The remotes, the stand-in ssh with a host key, the person's key and the
# chosen git (ADR 0030; as in ui-git.sh).
real_git="$(command -v git)" || fail "git is not installed"
command -v ssh-keygen >/dev/null || fail "ssh-keygen is not installed"
ssh-keygen -q -t ed25519 -N '' -C '' -f "$test_dir/host" >/dev/null
ssh-keygen -q -t ed25519 -N '' -C 'lab@example.com' -f "$test_dir/lab" >/dev/null
printf 'example.com %s\n' "$(cut -d' ' -f1-2 "$test_dir/host.pub")" >"$test_dir/hostkey"
plain_url="$(printf 'ssh://example.com%s' "$test_dir/plain.git")"
tgit init -q --bare -b main "$test_dir/plain.git"
team_url="$(seed_remote team trunk fill_fixture)"
# The same files with an id of their own, for Join a Team over HTTPS.
fill_secure() {
  fill_fixture
  sed -i '' 's/^id: .*/id: aaaaaaaa-0000-4000-8000-0000000000c6/' leyline.yml
}
seed_remote secure main fill_secure >/dev/null
token="synthetic-https-token-7c1a"
linked_url="$(seed_remote linked main fill_link)"
exec_path="$(tgit --exec-path)"
cat >"$test_dir/fake-ssh" <<EOF
#!/bin/sh
known=''
probe=0
while [ \$# -gt 1 ]; do
  case "\$1" in
    -o)
      shift
      case "\$1" in
        UserKnownHostsFile\\ *) known=\${1#UserKnownHostsFile }; known=\${known#\\"}; known=\${known%\\"} ;;
        StrictHostKeyChecking=accept-new) probe=1 ;;
      esac ;;
  esac
  shift
done
key="\$(cat '$test_dir/hostkey')"
if [ "\$probe" = 1 ]; then
  printf '%s\n' "\$key" >> "\$known"
  echo 'example.com: Permission denied (publickey).' >&2
  exit 255
fi
if ! grep -qxF "\$key" "\$known" 2>/dev/null; then
  echo 'Host key verification failed.' >&2
  exit 255
fi
PATH='$exec_path':/usr/bin:/bin
export PATH
exec /bin/sh -c "\$1"
EOF
chmod 755 "$test_dir/fake-ssh"
cat >"$test_dir/git" <<EOF
#!/bin/sh
if [ "\$1" = --version ]; then echo 'git version 2.57.0'; exit 0; fi
url=''
net=''
for a in "\$@"; do
  case "\$a" in
    https://example.com/*) url="\$a" ;;
    fetch|push|ls-remote) net=1 ;;
  esac
done
if [ -n "\$net" ] && [ -n "\$url" ]; then
  "\$GIT_ASKPASS" "Password for 'https://example.com': " >'$test_dir/https-answer' 2>/dev/null
  "\$GIT_ASKPASS" "Password for 'https://example.net': " >'$test_dir/https-other' 2>/dev/null
  if [ -f '$test_dir/https-refuse' ] || [ "\$(cat '$test_dir/https-answer')" != synthetic-https-token-7c1a ]; then
    echo "fatal: Authentication failed for '\$url/'" >&2
    exit 128
  fi
  n=\$#
  while [ \$n -gt 0 ]; do
    a="\$1"
    shift
    [ "\$a" = "\$url" ] && a='$test_dir/secure.git'
    set -- "\$@" "\$a"
    n=\$((n - 1))
  done
  GIT_ALLOW_PROTOCOL=file exec '$real_git' "\$@"
fi
exec '$real_git' "\$@"
EOF
chmod 755 "$test_dir/git"

"$ui" launch -AppleLanguages "($lang)" --appearance "$appearance" --logins-state "$no_logins" --open-example --example-folder "$docs" \
  --git-program "$test_dir/git" --git-ssh-program "$test_dir/fake-ssh" --git-state-dir "$test_dir/state"

echo "== 1. the first Open Example makes the copy"
wait_log 0 "example copied path=\"$docs/Leyline Example\""
wait_log 0 "workspace opened"
[ "$(digest "$docs/Leyline Example")" = "$(digest "$example")" ] || fail "the copy differs from the example"
"$ui" snapshot "workspace-$lang-example-copy" | tail -n 2

echo "== 2. the welcome view: Add Your First Device asks for the device only"
n=$(lines)
"$ui" close-workspace >/dev/null
sleep 1
tree="$("$ui" ax tree 30)"
for id in welcome.addDevice welcome.join welcome.recent.0 welcome.open welcome.example; do
  printf '%s\n' "$tree" | grep -q "$id" || fail "the welcome view has no $id"
done
"$ui" snapshot "workspace-$lang-welcome" --window | tail -n 2 || true
n=$(lines)
"$ui" ax press welcome.addDevice >/dev/null
wait_log "$n" "first device sheet shown"
[ ! -e "$leyline" ] || [ -z "$(ls -A "$leyline")" ] || fail "something was made before Add"
post first-device-set "router01" "192.0.2.1" >/dev/null
"$ui" snapshot "workspace-$lang-first-device" --window | tail -n 2 || true
"$ui" ax press firstDevice.add >/dev/null
wait_log "$n" "first device made path=\".*/Leyline/.*problem=false"
wait_log "$n" 'workspace opened name=".*" problems="[^"]*" file=false writable=true git=true'
wait_log "$n" "git auto queued\|tab selected kind=resource"
devices="$leyline/$(T 'My Devices')"
[ -d "$devices/.git" ] || fail "the first device's workspace is not a git repository"
is_new_workspace_file "$devices/leyline.yml" "$(T 'My Devices')"
device_file="$(cd "$devices" && find spaces -name router01.yml)"
[ -n "$device_file" ] || fail "the device was not written"
grep -q "address: 192.0.2.1" "$devices/$device_file" || fail "the device has no address"
grep -q "protocol: ssh" "$devices/$device_file" || fail "the device has no SSH access"
# No question for an author: the commit waits, and the line says so.
sleep 1
"$ui" alert | grep -q "alert none" || fail "Add Your First Device asked a second question: $("$ui" alert)"
tgit -C "$devices" rev-parse -q --verify HEAD >/dev/null && fail "a commit was made without an author"
"$ui" sidebar-tree | grep -qF "$(T 'No author yet')" || fail "the line does not ask for the author"
"$ui" snapshot "workspace-$lang-first-device-made" --window | tail -n 2 || true
post git-author "Ann" "ann@example.com" >/dev/null
wait_log "$n" "git auto commit [0-9a-f]\{40\} "
[ "$(tgit -C "$devices" rev-list --count HEAD)" = 1 ] || fail "the first device is not one commit"
[ "$(tgit -C "$devices" ls-files | wc -l | tr -d ' ')" = 3 ] || fail "the commit has other files: $(tgit -C "$devices" ls-files)"
"$ui" close-workspace >/dev/null
sleep 1

echo "== 3. New Workspace… makes a git repository and opens it"
n=$(lines)
"$ui" new-workspace >/dev/null
wait_log "$n" "new workspace sheet shown"
"$ui" ax press newWorkspace.more >/dev/null
wait_log "$n" "new workspace more options shown=true"
"$ui" ax tree 40 | grep -q "newWorkspace.kind.place" || fail "More Options has no other place"
"$ui" ax tree 40 | grep -q "newWorkspace.kind.file" || fail "More Options has no .leyline file choice"
"$ui" snapshot "workspace-$lang-new-sheet" --window | tail -n 2 || true
"$ui" alert-field "Home lab" >/dev/null
"$ui" ax press newWorkspace.continue >/dev/null
wait_log "$n" "new workspace kind chosen kind=repository"
wait_log "$n" "workspace created path=\"$leyline/Home lab\""
wait_log "$n" "git init done"
wait_log "$n" 'workspace opened name="Home lab" problems="[^"]*" file=false writable=true git=true'
is_new_workspace_file "$leyline/Home lab/leyline.yml" "Home lab"
[ "$(count_files "$leyline/Home lab")" = 2 ] || fail "New Workspace… wrote more than leyline.yml"
[ ! -e "$leyline/Home lab/.git/hooks" ] || fail "git init copied a template"
# The author, asked once, then the first commit.
wait_alerts "$n" 1
"$ui" snapshot "workspace-$lang-author" --window | tail -n 2 || true
post git-author "Ann" "ann@example.com" >/dev/null
"$ui" alert-press 0 >/dev/null
wait_log "$n" "workspace first commit [0-9a-f]"
# The remote: Not Now.
wait_alerts "$n" 2
"$ui" snapshot "workspace-$lang-remote-ask" --window | tail -n 2 || true
"$ui" alert-press 1 >/dev/null
wait_log "$n" "remote skipped"
[ "$(tgit -C "$leyline/Home lab" ls-files)" = leyline.yml ] || fail "the first commit is not only leyline.yml"
[ "$(tgit -C "$leyline/Home lab" rev-parse --abbrev-ref HEAD)" = main ] || fail "the branch is not main"

# The new workspace shows New Space… and no check report window.
"$ui" ax tree 30 | grep -q "workspace.newSpace" || fail "the empty workspace offers no New Space…"
"$ui" ax tree 30 | grep -q "sidebar.newSpaceRow" || fail "the empty workspace has no New Space… row in the sidebar"
"$ui" snapshot "workspace-$lang-new-empty" | grep -q "report.window" && fail "a check report window opened for a new workspace"
n=$(lines)
"$ui" ax press workspace.newSpace >/dev/null
wait_log "$n" 'object editing path=".*" new=true'
"$ui" object-set /name "lab"
"$ui" object-save >/dev/null
wait_log "$n" 'object created path="spaces/lab/space.yml"'
"$ui" sidebar-tree | grep -qF "[new space]" && fail "the New Space… row stays after the first space"
n=$(lines)
"$ui" object-new-resource
wait_log "$n" 'object editing path=".*" new=true'
"$ui" object-set /name "router01"
"$ui" object-set /address 192.0.2.1
"$ui" object-save >/dev/null
wait_log "$n" 'object created path="spaces/lab/resources/router01.yml"'
grep -q "address: 192.0.2.1" "$leyline/Home lab/spaces/lab/resources/router01.yml" ||
  fail "the resource was not written"
wait_log "$n" "git auto commit [0-9a-f]* paths=\[\"spaces/lab/resources/router01.yml\"\]"
[ "$(tgit -C "$leyline/Home lab" rev-list --count HEAD)" = 3 ] || fail "the space and resource were not committed"
"$ui" snapshot "workspace-$lang-new-with-resource" | tail -n 2

echo "== 4. a taken name is said in the sheet"
n=$(lines)
"$ui" new-workspace >/dev/null
wait_log "$n" "new workspace sheet shown"
before="$(digest "$leyline/Home lab")"
"$ui" alert-field "Home lab" >/dev/null
"$ui" ax press newWorkspace.continue >/dev/null
sleep 1
"$ui" ax tree 40 | grep -q "newWorkspace.taken" || fail "the sheet does not say that the name is taken"
"$ui" snapshot "workspace-$lang-name-taken" --window | tail -n 2 || true
if tail -n +"$((n + 1))" "$log" | grep -q "workspace created"; then fail "a taken name made a workspace"; fi
# The sheet is still open.
"$ui" ax press newWorkspace.cancel >/dev/null || fail "the sheet closed after a taken name"
wait_log "$n" "new workspace kind cancelled"
[ "$(digest "$leyline/Home lab")" = "$before" ] || fail "the refused name changed files"

echo "== 5. a folder without leyline.yml offers to become a workspace"
n=$(lines)
"$ui" open-folder "$test_dir/empty" >/dev/null
wait_log "$n" "workspace file missing path=\"$test_dir/empty\""
wait_log "$n" "alert shown title="
"$ui" alert
"$ui" snapshot "workspace-$lang-offer" --window | tail -n 2
"$ui" alert-press 0
wait_log "$n" "workspace created path=\"$test_dir/empty\""
wait_log "$n" 'workspace opened name="empty"'
# Then the offer to make it a git repository: Not Now.
wait_alerts "$n" 2
"$ui" alert-press 1
wait_log "$n" "git repository not now"
[ ! -e "$test_dir/empty/.git" ] || fail "Not Now made a repository"
is_new_workspace_file "$test_dir/empty/leyline.yml" "empty"

n=$(lines)
other_before="$(digest "$test_dir/with-files")"
"$ui" open-folder "$test_dir/with-files" >/dev/null
wait_log "$n" "alert shown title="
"$ui" alert-field "Docs"
"$ui" alert-press 0
wait_log "$n" 'workspace opened name="Docs"'
wait_alerts "$n" 2
"$ui" alert-press 1
wait_log "$n" "git repository not now"
is_new_workspace_file "$test_dir/with-files/leyline.yml" "Docs"
mv "$test_dir/with-files/leyline.yml" "$test_dir/with-files.leyline.yml"
[ "$(digest "$test_dir/with-files")" = "$other_before" ] || fail "other files in the folder changed"
mv "$test_dir/with-files.leyline.yml" "$test_dir/with-files/leyline.yml"

n=$(lines)
"$ui" open-folder "$test_dir/cancelled" >/dev/null
wait_log "$n" "alert shown title="
"$ui" alert-press 1
sleep 1
[ -z "$(ls -A "$test_dir/cancelled")" ] || fail "Cancel wrote in the folder"

echo "== 6. a folder workspace without git becomes a repository"
n=$(lines)
"$ui" open-folder "$test_dir/plain" >/dev/null
wait_log "$n" 'workspace opened name="Plain" .* git=false'
wait_alerts "$n" 1
"$ui" snapshot "workspace-$lang-make-git" --window | tail -n 2 || true
"$ui" alert-press 0
wait_log "$n" "git init done path=\"$test_dir/plain\""
wait_alerts "$n" 2
post git-author "Ann" "ann@example.com" >/dev/null
"$ui" alert-press 0 >/dev/null
wait_log "$n" 'workspace first commit [0-9a-f]* paths=\["leyline.yml"\]'
wait_log "$n" 'git repository other files=\["README.md"\]'
wait_alerts "$n" 3
"$ui" snapshot "workspace-$lang-other-files" --window | tail -n 2 || true
"$ui" alert-press 0
wait_alerts "$n" 4
"$ui" alert-press 1
wait_log "$n" "remote skipped"
[ "$(tgit -C "$test_dir/plain" ls-files)" = leyline.yml ] || fail "the first commit took more than Leyline's files"
tgit -C "$test_dir/plain" status --porcelain | grep -qx '?? README.md' || fail "the README is not left untracked"

echo "== 7. Add Server… and the first push"
post git-key-next "$test_dir/lab.pub" >/dev/null
n=$(lines)
post workspace-command add-remote | grep -q "enabled=true" || fail "Add Server… is dimmed"
wait_alerts "$n" 1
# The person chose this menu item: no word about skipping it or about
# finding it later in the File menu.
"$ui" alert >"$test_dir/add-remote-alert.txt"
grep -qF "$(T 'People who can read the server get the workspace from it, and you send your changes there.')" "$test_dir/add-remote-alert.txt" ||
  fail "Add Server… does not ask for the address: $(cat "$test_dir/add-remote-alert.txt")"
grep -qF "$(T 'People who can read the server get the workspace from it, and you send your changes there. You can skip this and add it later from the File menu (Add Server…).')" "$test_dir/add-remote-alert.txt" &&
  fail "Add Server… from the menu tells the person that they can skip it and find it in the File menu"
grep -qiF "$(T 'Not Now')" "$test_dir/add-remote-alert.txt" && fail "Add Server… from the menu offers Not Now"
"$ui" alert-field "$plain_url"
"$ui" alert-press 0
wait_log "$n" "remote url shown host=example.com"
wait_alerts "$n" 2
"$ui" snapshot "workspace-$lang-remote-confirm" --window | tail -n 2 || true
"$ui" ax tree 40 | grep -q "remote.host" || fail "the host is not shown"
"$ui" alert-press 1
wait_log "$n" "remote set host=example.com"
[ "$(tgit -C "$test_dir/plain" config --local remote.origin.url)" = "$plain_url" ] || fail "remote.origin.url was not written"
[ "$(tgit -C "$test_dir/plain" config --local branch.main.merge)" = refs/heads/main ] || fail "the upstream was not written"
# The key's question, then the host key at the fetch before the sheet.
wait_alerts "$n" 3
"$ui" alert-press 0
wait_log "$n" "git key bound"
wait_alerts "$n" 4
"$ui" alert-press 1
wait_log "$n" "git push sheet shown"
post git-push-confirm >/dev/null
wait_alerts "$n" 5
"$ui" alert-press 1
wait_log "$n" "git pushed"
[ "$(tgit --git-dir="$test_dir/plain.git" rev-parse main)" = "$(tgit -C "$test_dir/plain" rev-parse HEAD)" ] ||
  fail "the remote did not get the first commit"

echo "== 7b. Keep History when git lists no Leyline file"
n=$(lines)
"$ui" open-folder "$test_dir/ignored" >/dev/null
wait_log "$n" 'workspace opened name="Ignored" .* git=false'
wait_alerts "$n" 1
"$ui" alert-press 0
wait_log "$n" "git init done path=\"$test_dir/ignored\""
wait_log "$n" 'git repository nothing to commit others=\["\.gitignore"\]'
wait_alerts "$n" 2
"$ui" alert | grep -qF '.gitignore' || fail "the alert does not name the .gitignore file"
"$ui" alert | grep -qF "$(T 'No Leyline file is in the history')" || fail "the alert has not its title"
"$ui" snapshot "workspace-$lang-nothing-to-commit" --window | tail -n 2 || true
"$ui" alert-press 0
[ -d "$test_dir/ignored/.git" ] || fail "git init did not run"
tgit -C "$test_dir/ignored" rev-parse -q --verify HEAD >/dev/null && fail "something was committed"
if tail -n +"$((n + 1))" "$log" | grep -q "workspace first commit"; then fail "a first commit was made"; fi

echo "== 8a. an address that is refused says why"
n=$(lines)
post workspace-command join >/dev/null
wait_alerts "$n" 1
"$ui" alert-field "git@[2001:db8::1]:ws.git"
"$ui" alert-press 0
wait_alerts "$n" 2
shown="$("$ui" alert)"
printf '%s\n' "$shown" | grep -qF "$(T 'Leyline cannot use this address')" || fail "the refused address has no title"
printf '%s\n' "$shown" | grep -qF "2001:db8" || fail "the refusal does not name the address"
"$ui" snapshot "workspace-$lang-address-refused" --window | tail -n 2 || true
"$ui" alert-press 0
wait_alerts "$n" 3
"$ui" alert-field "ssh://ann:Secret1@example.com/ws.git"
"$ui" alert-press 0
wait_alerts "$n" 4
shown="$("$ui" alert)"
printf '%s\n' "$shown" | grep -qF "$(T 'Leyline cannot use this address')" || fail "the password refusal has no title"
printf '%s\n' "$shown" | grep -qE 'password|hasł' || fail "the refusal does not say that the URL holds a password"
printf '%s\n' "$shown" | grep -qF 'Secret1' && fail "the refusal shows the password"
tail -n +"$((n + 1))" "$log" | grep -qF 'Secret1' && fail "the bridge's log holds the password"
"$ui" snapshot "workspace-$lang-password-refused" --window | tail -n 2 || true
"$ui" alert-press 0
wait_alerts "$n" 5
"$ui" alert-press 1
sleep 1
"$ui" alert | grep -q "alert none" || fail "the address question stayed open after Cancel"

echo "== 8. a clone from a remote"
post git-key-next "$test_dir/lab.pub" >/dev/null
n=$(lines)
post workspace-command join >/dev/null
wait_alerts "$n" 1
"$ui" snapshot "workspace-$lang-join" --window | tail -n 2 || true
"$ui" alert-field "$team_url"
"$ui" alert-press 0
wait_log "$n" "remote url shown host=example.com"
wait_alerts "$n" 2
"$ui" snapshot "workspace-$lang-clone-confirm" --window | tail -n 2 || true
"$ui" alert-press 1
# The app logs the clone's folder with symbolic links resolved (/private/var).
wait_log "$n" 'clone started path=".*/Leyline/team"'
wait_log "$n" "clone done branch=trunk"
wait_log "$n" "clone key bound=true"
wait_log "$n" 'workspace opened .* file=false writable=true git=true'
[ -f "$leyline/team/spaces/lab/space.yml" ] || fail "the clone has no files"
[ "$(tgit -C "$leyline/team" config --local remote.origin.url)" = "$team_url" ] || fail "the clone has no remote"
[ "$(tgit -C "$leyline/team" config --local branch.trunk.merge)" = refs/heads/trunk ] || fail "the clone has no upstream"
[ -z "$(tgit -C "$leyline/team" status --porcelain)" ] || fail "the clone has changes"
# The key chosen for the clone is found by the workspace as it opened, also
# behind the link $TMPDIR (issue #125).
i=0
while ! post git-refresh | grep -qF "key=SHA256:"; do
  i=$((i + 1))
  [ $i -lt 30 ] || fail "the joined workspace has no key: $(post git-refresh)"
  sleep 0.3
done
"$ui" snapshot "workspace-$lang-cloned" | tail -n 2

echo "== 8b. Join a Team over HTTPS: the token, then the clone"
n=$(lines)
post workspace-command join >/dev/null
wait_alerts "$n" 1
"$ui" alert-field "https://example.com/team/secure.git"
"$ui" alert-press 0
wait_alerts "$n" 2
"$ui" alert-press 1
wait_log "$n" "git token step shown host=example.com kept=false"
wait_alerts "$n" 3
"$ui" snapshot "workspace-$lang-token" --window | tail -n 2 || true
"$ui" alert-field "$token-old" >/dev/null
"$ui" alert >"$test_dir/token-alert.txt"
grep -qF "$token" "$test_dir/token-alert.txt" && fail "the bridge reads the token from the alert"
"$ui" snapshot "workspace-$lang-token-typed" --window | tail -n 2 || true
"$ui" alert-press 0
wait_log "$n" "git token saved host=example.com"
# The server refuses it: Replace Token…, the new one, and one more try.
wait_log "$n" "git token refused"
wait_alerts "$n" 4
"$ui" snapshot "workspace-$lang-token-refused" --window | tail -n 2 || true
"$ui" alert-press 0
wait_log "$n" "git token step shown host=example.com kept=true replacing=true"
wait_alerts "$n" 5
"$ui" alert-field "$token" >/dev/null
"$ui" alert-press 0
wait_log "$n" "clone done branch=main"
wait_log "$n" 'workspace opened .* file=false writable=true git=true'
[ "$(cat "$test_dir/https-answer")" = "$token" ] || fail "git did not get the token"
[ ! -s "$test_dir/https-other" ] || fail "another host got an answer"
[ "$(tgit -C "$leyline/secure" config --local remote.origin.url)" = "https://example.com/team/secure.git" ] ||
  fail "the HTTPS clone has no remote"
grep -rqF "$token" "$leyline/secure" && fail "the clone holds the token"
grep -qF "$token" "$log" && fail "the bridge's log holds the token"
# The server refuses the token now: the fetch by itself shows no window, only
# the line says that it stopped and why.
: >"$test_dir/https-refuse"
sleep 2
n=$(lines)
post git-sync >/dev/null
wait_log "$n" "git sync done .*paused=true"
# git-sync returns at once while the app's own fetch runs (syncing=true in the
# log), and that fetch redraws the line only when it has ended.
refused="$(T 'The server did not accept the token for %@.' example.com | sed 's/\.$//')"
i=0
until "$ui" ax tree 60 | grep -qF "$refused"; do
  i=$((i + 1))
  [ $i -lt 50 ] || fail "the line does not say that the server refused the token"
  sleep 0.2
done
"$ui" alert | grep -q "alert none" || fail "the fetch by itself opened a window: $("$ui" alert)"
"$ui" snapshot "workspace-$lang-token-line" --window | tail -n 2 || true
rm "$test_dir/https-refuse"

echo "== 9. a clone with a symbolic link is refused"
post git-key-next "$test_dir/lab.pub" >/dev/null
n=$(lines)
post workspace-command join >/dev/null
wait_alerts "$n" 1
"$ui" alert-field "$linked_url"
"$ui" alert-press 0
wait_alerts "$n" 2
"$ui" alert-press 1
wait_log "$n" 'clone refused problem=symbolicLink path="docs/link"'
wait_log "$n" "clone discarded trashed=true"
wait_alerts "$n" 3
"$ui" snapshot "workspace-$lang-clone-refused" --window | tail -n 2 || true
"$ui" alert-press 0
[ ! -e "$leyline/linked" ] || fail "the refused clone's folder is still there"

echo "== 10. a .leyline file"
n=$(lines)
"$ui" new-workspace >/dev/null
wait_log "$n" "new workspace sheet shown"
"$ui" ax press newWorkspace.more >/dev/null
"$ui" ax press newWorkspace.kind.file >/dev/null
"$ui" alert-field "Lab" >/dev/null
"$ui" ax press newWorkspace.continue >/dev/null
wait_log "$n" "new workspace kind chosen kind=file"
wait_log "$n" "new workspace panel shown"
"$ui" new-workspace-choose "$test_dir/created" "Lab.leyline" >/dev/null
wait_log "$n" "workspace file created path=\"$test_dir/created/Lab.leyline\""
wait_log "$n" 'workspace opened name="Lab" problems="[^"]*" file=true writable=true'

echo "== 11. Rename Workspace…"
n=$(lines)
post workspace-command rename | grep -q "enabled=true" || fail "Rename Workspace… is dimmed for the file"
wait_alerts "$n" 1
"$ui" alert-field "Lab renamed"
"$ui" alert-press 0
wait_log "$n" 'workspace renamed name="Lab renamed"'
unzip -p "$test_dir/created/Lab.leyline" leyline.yml | grep -qx "name: Lab renamed" || fail "the file was not renamed"
"$ui" close-workspace >/dev/null
n=$(lines)
"$ui" open-folder "$leyline/team" >/dev/null
wait_log "$n" "workspace opened"
team_id="$(sed -n 's/^id: //p' "$leyline/team/leyline.yml")"
menu="$("$ui" object-menu "$team_id")"
for item in 'Rename Workspace…' 'Close Workspace' 'Remove Workspace…'; do
  printf '%s\n' "$menu" | grep -qF "\"$(T "$item")\"" || fail "the workspace row's menu has no $item"
done
n=$(lines)
"$ui" object-menu-run "$team_id" "$(T 'Rename Workspace…')" >/dev/null
wait_alerts "$n" 1
"$ui" alert-field "Team renamed"
"$ui" alert-press 0
wait_log "$n" 'workspace renamed name="Team renamed"'
wait_alerts "$n" 2
post git-author "Bo" "bo@example.com" >/dev/null
"$ui" alert-press 0 >/dev/null
wait_log "$n" 'git auto commit [0-9a-f]* paths=\["leyline.yml"\]'
[ -d "$leyline/team" ] || fail "the folder was renamed"

echo "== 12a. Remove Workspace… of a git workspace without a remote"
# Move to Trash would take the only copy: the alert says so and never
# promises a copy on a remote (the walk's B2).
n=$(lines)
"$ui" open-folder "$leyline/Home lab" >/dev/null
wait_log "$n" 'workspace opened name="Home lab"'
n=$(lines)
post workspace-command remove >/dev/null
wait_alerts "$n" 1
"$ui" alert >"$test_dir/remove-alert.txt"
grep -qF "$(T 'This workspace has no server, so this folder holds the only copy. Move to Trash removes it.')" "$test_dir/remove-alert.txt" ||
  fail "the alert does not say that the folder holds the only copy: $(cat "$test_dir/remove-alert.txt")"
grep -qF "$(T 'The copy on the server stays.')" "$test_dir/remove-alert.txt" && fail "the alert promises a copy on a remote that is not there"
"$ui" snapshot "workspace-$lang-remove-no-remote" --window | tail -n 2 || true
"$ui" alert-press 0
wait_log "$n" "workspace remove cancelled"

echo "== 12. Remove Workspace…"
n=$(lines)
"$ui" open-folder "$test_dir/trash-me" >/dev/null
wait_log "$n" 'workspace opened name="Trash me"'
wait_alerts "$n" 1
"$ui" alert-press 1
wait_log "$n" "git repository not now"
n=$(lines)
post workspace-command remove >/dev/null
wait_alerts "$n" 1
"$ui" snapshot "workspace-$lang-remove" --window | tail -n 2 || true
"$ui" alert-press 2
wait_log "$n" "workspace forgotten"
wait_log "$n" 'workspace trashed=true'
[ ! -e "$test_dir/trash-me" ] || fail "Move to Trash left the folder"
n=$(lines)
"$ui" open-folder "$leyline/team" >/dev/null
wait_log "$n" "workspace opened"
n=$(lines)
"$ui" object-menu-run "$team_id" "$(T 'Remove Workspace…')" >/dev/null
wait_alerts "$n" 1
"$ui" alert >"$test_dir/remove-alert.txt"
grep -qF "$(T 'The copy on the server stays.')" "$test_dir/remove-alert.txt" || fail "a workspace with a remote does not say that the remote keeps its copy"
"$ui" snapshot "workspace-$lang-remove-git" --window | tail -n 2 || true
"$ui" alert-press 1
wait_log "$n" "workspace forgotten"
[ -d "$leyline/team" ] || fail "Forget removed the folder"
"$ui" state | grep -qF '"Team renamed"' && fail "the forgotten workspace is still open"

echo "== 12b. a second copy of an open workspace is refused"
# Not run yet: the screen was locked when this step was written (the walk's
# decision of 2026-12-15, issue #90).
n=$(lines)
"$ui" open-folder "$leyline/Home lab" >/dev/null
wait_log "$n" 'workspace opened name="Home lab"'
rm -rf "$test_dir/Home lab clone"
cp -R "$leyline/Home lab" "$test_dir/Home lab clone"
n=$(lines)
"$ui" open-folder "$test_dir/Home lab clone" >/dev/null
wait_alerts "$n" 1
wait_log "$n" "workspace already open path="
"$ui" alert >"$test_dir/open-twice-alert.txt"
grep -qF "$(T '“%@” is already open' 'Home lab')" "$test_dir/open-twice-alert.txt" || fail "the alert does not say that the workspace is open: $(cat "$test_dir/open-twice-alert.txt")"
grep -qF "$leyline/Home lab" "$test_dir/open-twice-alert.txt" || fail "the alert does not name the folder it is open from"
grep -qF "$test_dir/Home lab clone" "$test_dir/open-twice-alert.txt" || fail "the alert does not name the copy that stays"
"$ui" snapshot "workspace-$lang-open-twice" --window | tail -n 2 || true
# Cancel (the last button) changes nothing.
"$ui" alert-press 1 >/dev/null
[ -f "$test_dir/Home lab clone/leyline.yml" ] || fail "the refused copy lost its leyline.yml"
[ "$("$ui" state | grep -cF '"Home lab"')" -le 1 ] || fail "the copy opened beside the first"
# Show selects the open one.
n=$(lines)
"$ui" open-folder "$test_dir/Home lab clone" >/dev/null
wait_alerts "$n" 1
"$ui" alert-press 0 >/dev/null
wait_log "$n" 'workspace already open shown name="Home lab"'
[ -d "$test_dir/Home lab clone" ] || fail "Show removed the copy"

echo "== 13. the second Open Example opens the same copy"
n=$(lines)
"$ui" open-example >/dev/null
wait_log "$n" "example copy found path=\"$docs/Leyline Example\""
[ ! -e "$docs/Leyline Example 2" ] || fail "a second copy was made"
# A folder of that name that is not the copy is left alone.
mv "$docs/Leyline Example" "$docs/moved"
mkdir "$docs/Leyline Example"
printf 'mine\n' >"$docs/Leyline Example/notes.txt"
"$ui" close-workspace >/dev/null
n=$(lines)
"$ui" open-example >/dev/null
wait_log "$n" "example copied path=\"$docs/Leyline Example 2\""
[ "$(cat "$docs/Leyline Example/notes.txt")" = mine ] || fail "the other folder changed"
[ "$(ls -A "$docs/Leyline Example")" = notes.txt ] || fail "something was added to the other folder"

[ "$(digest "$example")" = "$bundle_before" ] || fail "the example in the app bundle changed"
echo "the example in the app bundle is unchanged ($bundle_before)"

"$ui" quit >/dev/null 2>&1 || stop_app
echo "PASS: ui-workspace ($lang)"
