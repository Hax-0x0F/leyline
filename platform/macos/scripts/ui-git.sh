#!/bin/sh
# Drives the Debug app through a git workspace (ADR 0025), on a copy of the
# example workspace in .build/ui/git-test with a local bare remote, and
# checks the repository on disk. Nothing reaches a network: the remote is
# an ssh:// URL on example.com that a stand-in ssh script answers by running
# git's own server programs on the bare repository, as in the core's
# two-person test. The chosen git is a wrapper that says it is 2.54.0, so
# the warning about GHSA-vp2w-7xxj-jvxr shows before each operation.
#
#   1. the git window shows the program, the warning as text, the branch
#      and the remote, with no key bound;
#   2. the commit sheet checks Leyline's note and not another file, asks
#      for the author once, and commits only the note, as that author;
#   3. a fetch asks for the remote's key, then its host key with the
#      fingerprint, and fetches;
#   4. the push sheet shows the host, the URL without credentials, the
#      branch, the commit and the file; a first push asks a second time;
#   5. the person's description of who reads the remote is on the sheet;
#      Cancel pushes nothing;
#   6. a pull with an uncommitted change is refused with Commit…;
#   7. a push that the remote refuses offers only Pull; the pull stops at a
#      merge conflict, with the base, this computer's and the remote's
#      text; Finish is refused while it is unmerged; both sides are kept,
#      saved and finished as a merge commit, which is pushed;
#   8. another conflict is aborted after its confirmation: HEAD is as
#      before, and no merge waits;
#   9. Cancel stops a fetch that hangs;
#  10. a changed host key is a hard stop with only OK and both
#      fingerprints, and the old key stays;
#  11. a broken link to a note that git recorded as renamed offers the new
#      note, marked as from git (#54);
#  12. a config key outside the allow list turns git operations off, with
#      the key and the file named; an HTTPS remote gets the "not yet"
#      reason;
#  13. Settings › Git shows the path, the version and the warning;
#  14. the bridge's log has no commit message.
#
# Needs a logged-in session (scripts/check-ui-env.sh), the Debug app
# (run.sh --debug --build-only), git and ssh-keygen. It never opens a real
# workspace, ~/.ssh or a keychain: logins use a store in memory.
set -eu
here="$(cd "$(dirname "$0")/.." && pwd -P)"
ui="$here/scripts/ui.sh"
out="$here/.build/ui"
log="$out/bridge.log"
app="$here/.build/Leyline Debug.app"
tool="$out/uitool"
channel="$(printf '%s' "$here" | shasum -a 256 | cut -c1-12)"
test_dir="$out/git-test"
ws="$test_dir/workspace"
other="$test_dir/other"
remote="$test_dir/remote.git"
fixture="$here/fixtures/example-workspace"
no_logins="$test_dir/no-logins-state.json"
note="spaces/lab/notes/backups.md"
message_marker="Loop message 7f3c"

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

lines() { wc -l <"$log" | tr -d ' '; }

# Waits until the app's log has a line that matches, after the line count
# given, for up to 20 s.
wait_log() {
  from="$1"
  pattern="$2"
  i=0
  while [ $i -lt 200 ]; do
    if tail -n +"$((from + 1))" "$log" | grep -q -- "$pattern"; then return 0; fi
    sleep 0.1
    i=$((i + 1))
  done
  fail "no log line matching '$pattern'"
}

# Posts one git action to this checkout's Debug app and prints its answer.
post() {
  action="$1"
  shift
  # The first value is `value`, the second `value2`.
  if [ $# -ge 1 ]; then set -- "value=$1" ${2+"value2=$2"}; fi
  id="git-$(date +%s)-$$-$(od -An -N4 -tx4 /dev/urandom | tr -d ' ')"
  start=$(lines)
  "$tool" post "$app" "$channel" "id=$id" "action=$action" "$@"
  i=0
  while [ $i -lt 200 ]; do
    answer="$(tail -n +"$((start + 1))" "$log" | grep -- "req=$id " | sed 's/^[^ ]* req=[^ ]* //' || true)"
    if [ -n "$answer" ]; then
      printf '%s\n' "$answer"
      case "$answer" in error*) fail "$action: $answer" ;; esac
      return 0
    fi
    sleep 0.1
    i=$((i + 1))
  done
  fail "$action: no answer"
}

# Waits for an alert with this title, then presses button n.
answer() {
  wait_log "$1" "alert shown title=\"$2\""
  sleep 0.3
  "$ui" alert-press "$3" >/dev/null
}

# The old-git warning before an operation: Continue Anyway.
go_on() { answer "$1" "This git lacks a security fix" 1; }

state_has() { post git-state | grep -qF -- "$1" || fail "the git state lacks '$1'"; }

g() { (cd "$1" && shift && env -i PATH=/usr/bin:/bin GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null \
  GIT_AUTHOR_NAME=Other GIT_AUTHOR_EMAIL=other@example.com GIT_COMMITTER_NAME=Other \
  GIT_COMMITTER_EMAIL=other@example.com "$git" "$@"); }

stop_app() {
  if [ -x "$tool" ] && pid="$("$tool" pid "$app")"; then
    kill "-${1:-TERM}" "$pid"
    sleep 1
  fi
}

cleanup() {
  "$ui" quit >/dev/null 2>&1 || stop_app
  rm -rf "$test_dir"
}

git="$(command -v git)" || fail "git is not installed"
command -v ssh-keygen >/dev/null || fail "ssh-keygen is not installed"
"$ui" quit >/dev/null 2>&1 || true
sleep 1
stop_app
rm -rf "$test_dir"
mkdir -p "$test_dir/state"
trap cleanup EXIT

# The remote, this computer's workspace and another person's clone. A note
# that links to router01.md, and router01.md renamed by git, for step 11.
g "$test_dir" init -q --bare -b main "$remote"
mkdir -p "$ws"
cp -R "$fixture/." "$ws/"
printf '# Linking\n\nSee [the router](router01.md).\n' >"$ws/spaces/lab/notes/linking.md"
g "$ws" init -q -b main
g "$ws" add -A
g "$ws" commit -q -m "Example"
g "$ws" mv spaces/lab/notes/router01.md spaces/lab/notes/router-main.md
g "$ws" commit -q -m "Rename the router's note"
g "$ws" remote add origin "$remote"
g "$ws" push -q -u origin main
g "$test_dir" clone -q "$remote" "$other"
url="ssh://example.com$remote"
g "$ws" remote set-url origin "$url"

# Synthetic keys made for the run: two host keys and the remote's key.
ssh-keygen -q -t ed25519 -N '' -C '' -f "$test_dir/host1" >/dev/null
ssh-keygen -q -t ed25519 -N '' -C '' -f "$test_dir/host2" >/dev/null
ssh-keygen -q -t ed25519 -N '' -C 'lab@example.com' -f "$test_dir/lab" >/dev/null
host_line() { printf 'example.com %s\n' "$(cut -d' ' -f1,2 "$test_dir/$1.pub")"; }
host_line host1 >"$test_dir/hostkey"
fp1="$(ssh-keygen -lf "$test_dir/host1.pub" | cut -d' ' -f2)"
fp2="$(ssh-keygen -lf "$test_dir/host2.pub" | cut -d' ' -f2)"

# The stand-in ssh: answers the core's probe with the host key in the file
# hostkey, refuses a key it does not find in Leyline's known hosts file,
# hangs while the file slow exists, and otherwise runs git's server program.
exec_path="$("$git" --exec-path)"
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
while [ -f '$test_dir/slow' ]; do sleep 1; done
PATH='$exec_path':/usr/bin:/bin
export PATH
exec /bin/sh -c "\$1"
EOF
chmod 755 "$test_dir/fake-ssh"

# The chosen git: says 2.54.0, which lacks the fix, and runs the real one.
cat >"$test_dir/git" <<EOF
#!/bin/sh
if [ "\$1" = --version ]; then echo 'git version 2.54.0'; exit 0; fi
exec '$git' "\$@"
EOF
chmod 755 "$test_dir/git"

"$ui" launch -AppleLanguages "(en)" --logins-state "$no_logins" --git-program "$test_dir/git" \
  --git-ssh-program "$test_dir/fake-ssh" --git-state-dir "$test_dir/state" --open "$ws"

echo "== 1. the git window"
n=$(lines)
post git-window >/dev/null
wait_log "$n" "git status branch=main"
state_has "availability=ready"
state_has "lacksFix=true"
state_has "key=-"
state_has "host=example.com"
"$ui" ax tree 40 | grep -q "GHSA-vp2w-7xxj-jvxr" || fail "the git window does not show the warning as text"
"$ui" snapshot git-window >/dev/null

echo "== 2. commit"
printf '\nA line from this computer.\n' >>"$ws/$note"
printf 'not a Leyline file\n' >"$ws/scratch.txt"
post git-refresh >/dev/null
n=$(lines)
post git-commit >/dev/null
wait_log "$n" "git commit sheet shown"
post git-commit-state | grep -qF "\"$note:on:leyline\"" || fail "the note is not checked"
post git-commit-state | grep -qF '"scratch.txt:off:other"' || fail "the other file is checked"
post git-commit-state | grep -qF "needsAuthor=true" || fail "the author is not asked"
"$ui" alert | grep -q "window=git.window" || fail "the commit sheet is not listed"
"$ui" snapshot git-commit >/dev/null
post git-commit-message "$message_marker" >/dev/null
post git-commit-author "Alice" "alice@example.com" >/dev/null
n=$(lines)
post git-commit-confirm >/dev/null
go_on "$n"
wait_log "$n" "git committed"
[ "$(g "$ws" log -1 --format='%an <%ae>')" = "Alice <alice@example.com>" ] || fail "the commit has another author"
[ "$(g "$ws" show --name-only --format= HEAD)" = "$note" ] || fail "the commit has other files"
g "$ws" status --porcelain | grep -q "scratch.txt" || fail "the other file was touched"

echo "== 3. fetch: the key, then the host key"
n=$(lines)
post git-fetch >/dev/null
go_on "$n"
post git-key-next "$test_dir/lab.pub" >/dev/null
answer "$n" "Choose the key for $url" 0
wait_log "$n" 'alert shown title="Trust the host key of example.com?"'
"$ui" alert | grep -qF "$fp1" || fail "the host key alert does not show the fingerprint"
"$ui" snapshot git-host-key >/dev/null
"$ui" alert-press 1 >/dev/null
wait_log "$n" "git fetched"
state_has "key=SHA256:"
grep -qF "$(cut -d' ' -f3 "$test_dir/hostkey")" "$test_dir/state/known_hosts" || fail "the host key was not kept"

echo "== 4. push with a second confirmation"
n=$(lines)
post git-push >/dev/null
go_on "$n"
wait_log "$n" "git push sheet shown"
post git-push-state | grep -qF "host=example.com url=$url remote=origin branch=main commits=1 files=[\"$note\"] pushedBefore=false" \
  || fail "the push sheet lacks a fact"
"$ui" ax tree 40 | grep -q "Host: example.com" || fail "the host is not on the sheet"
"$ui" ax tree 40 | grep -q "Everyone who can read this repository" || fail "the sentence about readers is missing"
"$ui" snapshot git-push >/dev/null
post git-push-confirm >/dev/null
answer "$n" "Push to example.com for the first time?" 1
wait_log "$n" "git pushed"
[ "$(g "$remote" rev-parse main)" = "$(g "$ws" rev-parse HEAD)" ] || fail "the remote did not get the commit"

echo "== 5. the description of readers; Cancel pushes nothing"
post git-audience "The lab team and the backup server" >/dev/null
sleep 1
printf 'Second line.\n' >>"$ws/$note"
post git-refresh >/dev/null
n=$(lines)
post git-commit >/dev/null
wait_log "$n" "git commit sheet shown"
post git-commit-confirm >/dev/null
go_on "$n"
wait_log "$n" "git committed"
before="$(g "$remote" rev-parse main)"
n=$(lines)
post git-push >/dev/null
go_on "$n"
wait_log "$n" "git push sheet shown"
post git-push-state | grep -qF "pushedBefore=true audience=true" || fail "the description is not on the sheet"
"$ui" ax tree 40 | grep -q "The lab team and the backup server" || fail "the description is not shown"
post git-push-cancel >/dev/null
wait_log "$n" "git push cancelled"
[ "$(g "$remote" rev-parse main)" = "$before" ] || fail "Cancel pushed"

echo "== 6. a pull with an uncommitted change"
# The other person changes the note's heading and pushes.
g "$other" pull -q --no-rebase origin main
sed -i '' 's/^# Backups/# Backups (theirs)/' "$other/$note"
g "$other" commit -q -am "Theirs"
g "$other" push -q origin HEAD:main
sed -i '' 's/^# Backups/# Backups (ours)/' "$ws/$note"
n=$(lines)
post git-pull >/dev/null
go_on "$n"
answer "$n" "Commit your changes first" 0
wait_log "$n" "git commit sheet shown"
n=$(lines)
post git-commit-confirm >/dev/null
go_on "$n"
wait_log "$n" "git committed"

echo "== 7. a rejected push, a pull with a conflict, and Finish"
remote_before="$(g "$remote" rev-parse main)"
n=$(lines)
post git-push >/dev/null
go_on "$n"
wait_log "$n" "git push sheet shown"
post git-push-confirm >/dev/null
wait_log "$n" 'alert shown title="The remote refused the push" buttons=\["Pull", "Cancel"\]'
[ "$(g "$remote" rev-parse main)" = "$remote_before" ] || fail "the rejected push changed the remote"
sleep 0.3
n=$(lines)
"$ui" alert-press 0 >/dev/null
go_on "$n"
wait_log "$n" "git pulled conflicts"
wait_log "$n" "git merge files=\[\"$note\"\]"
state_has "merging=true"
post git-merge-side base | grep -qF '# Backups\n' || fail "the base is not the common version"
post git-merge-side ours | grep -qF '# Backups (ours)' || fail "this computer's version is wrong"
post git-merge-side theirs | grep -qF '# Backups (theirs)' || fail "the remote's version is wrong"
"$ui" snapshot git-merge >/dev/null
n=$(lines)
post git-merge-finish >/dev/null
go_on "$n"
answer "$n" "The merge cannot finish yet" 0
post git-merge-choose 0 both >/dev/null
post git-merge-state | grep -qF "markers=false" || fail "markers remain after choosing"
n=$(lines)
post git-merge-save >/dev/null
wait_log "$n" "git resolution saved path=$note"
n=$(lines)
post git-merge-finish >/dev/null
go_on "$n"
wait_log "$n" "git merge finished"
grep -q '^# Backups (ours)' "$ws/$note" || fail "this computer's line is gone"
grep -q '^# Backups (theirs)' "$ws/$note" || fail "the remote's line is gone"
if grep -q '^<<<<<<<' "$ws/$note"; then fail "markers were committed"; fi
[ "$(g "$ws" rev-list --parents -n 1 HEAD | wc -w | tr -d ' ')" = 3 ] || fail "HEAD is not a merge commit"
n=$(lines)
post git-push >/dev/null
go_on "$n"
wait_log "$n" "git push sheet shown"
post git-push-confirm >/dev/null
wait_log "$n" "git pushed"
[ "$(g "$remote" rev-parse main)" = "$(g "$ws" rev-parse HEAD)" ] || fail "the merge was not pushed"

echo "== 8. abort a merge"
g "$other" pull -q --no-rebase origin main
sed -i '' 's/^# Backups (theirs)/# Backups (theirs again)/' "$other/$note"
g "$other" commit -q -am "Theirs again"
g "$other" push -q origin HEAD:main
sed -i '' 's/^# Backups (theirs)/# Backups (ours again)/' "$ws/$note"
post git-refresh >/dev/null
n=$(lines)
post git-commit >/dev/null
wait_log "$n" "git commit sheet shown"
post git-commit-confirm >/dev/null
go_on "$n"
wait_log "$n" "git committed"
head_before="$(g "$ws" rev-parse HEAD)"
n=$(lines)
post git-pull >/dev/null
go_on "$n"
wait_log "$n" "git merge files="
n=$(lines)
post git-merge-abort >/dev/null
wait_log "$n" 'alert shown title="Abort the merge?" buttons=\["Cancel", "Abort Merge"\]'
sleep 0.3
"$ui" alert-press 1 >/dev/null
go_on "$n"
wait_log "$n" "git merge aborted"
[ "$(g "$ws" rev-parse HEAD)" = "$head_before" ] || fail "Abort changed HEAD"
[ ! -f "$ws/.git/MERGE_HEAD" ] || fail "a merge still waits"
state_has "merging=false"

echo "== 9. cancel a fetch that hangs"
touch "$test_dir/slow"
n=$(lines)
post git-fetch >/dev/null
go_on "$n"
wait_log "$n" "git run fetch"
sleep 1
"$ui" ax tree 40 | grep -q "Fetching from the remote" || fail "no progress is shown"
post git-cancel >/dev/null
wait_log "$n" "git failed Cancelled"
answer "$n" "The fetch did not finish" 0
rm -f "$test_dir/slow"
state_has "busy=-"

echo "== 10. a changed host key"
host_line host2 >"$test_dir/hostkey"
known_before="$(cat "$test_dir/state/known_hosts")"
n=$(lines)
post git-fetch >/dev/null
go_on "$n"
wait_log "$n" 'alert shown title="The host key of example.com changed" buttons=\["OK"\]'
"$ui" alert | grep -qF "$fp2" || fail "the new fingerprint is not shown"
"$ui" alert | grep -qF "$fp1" || fail "the earlier fingerprint is not shown"
"$ui" snapshot git-host-key-changed >/dev/null
"$ui" alert-press 0 >/dev/null
sleep 1
[ "$(cat "$test_dir/state/known_hosts")" = "$known_before" ] || fail "the stop changed the known hosts file"
host_line host1 >"$test_dir/hostkey"

echo "== 11. a rename git recorded (#54)"
"$ui" open document spaces/lab/notes/linking.md >/dev/null
"$ui" links | grep -q "mark=broken" || fail "the link is not broken"
n=$(lines)
post git-renames 0 >/dev/null
wait_log "$n" 'git renames 0 paths=\["spaces/lab/notes/router-main.md"\] fromGit=spaces/lab/notes/router-main.md'
tail -n +"$((n + 1))" "$log" | grep -qF "(renamed, as git recorded)" || fail "the suggestion is not marked as from git"

echo "== 12. refusals"
g "$ws" config filter.evil.clean cat
n=$(lines)
post git-refresh >/dev/null
wait_log "$n" "git refused ConfigKey"
state_has "availability=refused:ConfigKey"
"$ui" ax tree 40 | grep -q "filter.evil.clean" || fail "the key is not named"
"$ui" ax tree 40 | grep -q ".git/config" || fail "the file is not named"
n=$(lines)
post git-fetch >/dev/null
wait_log "$n" 'alert shown title="Leyline runs no git operations here"'
"$ui" alert | grep -q "filter.evil.clean" || fail "the alert does not name the key"
"$ui" alert-press 0 >/dev/null
g "$ws" config --unset filter.evil.clean
g "$ws" remote set-url origin "https://example.com/lab.git"
post git-refresh >/dev/null
sleep 1
state_has "availability=ready"
"$ui" ax tree 40 | grep -q "cannot reach HTTPS remotes yet" || fail "the HTTPS reason is not shown"
g "$ws" remote set-url origin "$url"

echo "== 13. Settings › Git"
"$ui" settings-open >/dev/null
"$ui" settings-pane git >/dev/null
sleep 1
"$ui" ax tree 40 | grep -q "git version 2.54.0" || fail "Settings does not show the version"
"$ui" ax tree 40 | grep -q "GHSA-vp2w-7xxj-jvxr" || fail "Settings does not show the warning"
"$ui" snapshot git-settings >/dev/null
"$ui" settings-close >/dev/null

echo "== 14. the log"
if grep -qF "$message_marker" "$log"; then fail "the bridge's log has a commit message"; fi

echo "PASS: git workspaces"
