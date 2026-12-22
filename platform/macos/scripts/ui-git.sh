#!/bin/sh
# Drives the Debug app through a git workspace (ADR 0025), on a copy of the
# example workspace in .build/ui/git-test with a local bare remote, and
# checks the repository on disk. Nothing reaches a network: the remote is
# an ssh:// URL on example.com that a stand-in ssh script answers by running
# git's own server programs on the bare repository, as in the core's
# two-person test. The chosen git is a wrapper that says it is 2.54.0, so
# the warning about GHSA-vp2w-7xxj-jvxr shows before each operation.
#
#   1. the Sync menu has its words; the sync details window shows the program, the warning as text, the branch
#      and the remote, with no key bound;
#   2. the commit sheet checks Leyline's note and not another file, asks
#      for the author once, and commits only the note, as that author;
#   3. a fetch asks for the remote's key, then its host key with the
#      fingerprint, and fetches;
#   4. the push sheet shows the host, the URL without credentials, the
#      branch, the commit and the file; a first push asks a second time;
#   5. the person's description of who reads the remote is on the sheet;
#      Cancel pushes nothing;
#   6. a pull with an uncommitted change is refused with Add to History…;
#   7. a send when the server has new changes checks first and offers only
#      Get Changes, with no push sheet; a conflict opens the merge sheet,
#      with a choice (before, yours, from others) and a file that is not
#      Leyline's in the old view; Finish does nothing until both are done,
#      then commits the merge, which is sent;
#   8. another merge is stopped after its confirmation: HEAD is as before,
#      and no merge waits;
#   9. Cancel stops a fetch that hangs;
#  10. a changed host key is a hard stop with only OK and both
#      fingerprints, and the old key stays;
#  11. a broken link to a note that git recorded as renamed offers the new
#      note, marked as from git (#54);
#  12. a config key outside the allow list turns git operations off, with
#      the key and the file named; an HTTPS remote takes a token in a secure
#      field, given to its host only, kept, replaced and removed;
#  13. Settings › Git shows the path, the version and the warning;
#  14. (ADR 0029, a second run with a fresh local state) with the git that
#      says 2.54.0 nothing is fetched by itself, and the sidebar's line says
#      so with Get Changes;
#  15. with a git that says 2.57.0 the fetch by itself stops with no key
#      chosen, then at an unknown host key, and the line says "Fetch by
#      hand"; a fetch by hand from the line resumes it; a refused key stops
#      it again;
#  16. the first save asks for the author, in a sheet of the main window;
#      Cancel keeps the save and the line says there is no author yet; a
#      second save (another note) asks nothing; Set Author… gives it and each
#      save is one commit of its note only, with the one-line message;
#  17. deleting an object and Undo are two more commits, each of its files;
#  18. the line says "N commits not sent"; Send… fetches first and opens the
#      push sheet; Cancel pushes nothing;
#  18a. to a branch that the server does not have yet, the sheet lists every
#      file of every commit;
#  19. another person's commit is fast-forwarded by itself;
#  19a. a procedure save is one commit, "Add procedure …", of its file;
#  19b. a commit that fails (index.lock) says "Saved, not committed"; after a
#      restart the file shows as "1 file not committed" with Commit…, which
#      commits it from the sheet and nothing before the click;
#  20. a diverged branch shows Get Changes, which opens the merge sheet
#      with its choice in a long note: the added lines are marked and said,
#      unchanged lines are folded and Show All unfolds them; nothing was
#      merged before the click, and nothing is chosen until the person
#      chooses;
#  21. the same in Polish: the line and the message of a save;
#  22. the bridge's log has no commit message.
#
# Steps 14 to 21 save window frames of the line (light by default;
# LEYLINE_UI_GIT_APPEARANCE=dark for dark) and check that no other sidebar
# row moves when the line changes state.
#
# Needs a logged-in session (scripts/check-ui-env.sh), the Debug app
# (run.sh --debug --build-only), git and ssh-keygen. It never opens a real
# workspace, ~/.ssh or a keychain: logins use a store in memory.
set -eu
# Steps 14 to 20 run in this language (the first 13 steps are English).
lang="${1:-en}"
case "$lang" in en | pl) ;; *) echo "usage: ui-git.sh [en|pl]" >&2; exit 2 ;; esac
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
rack="spaces/lab/locations/rack.yml"
rack_id="eeeeeeee-0000-4000-8000-000000000011"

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

# Posts one git action and does not wait for its answer: the merge window's
# Finish and Abort answer only after the person has answered their alert.
fire() {
  id="git-$(date +%s)-$$-$(od -An -N4 -tx4 /dev/urandom | tr -d ' ')"
  "$tool" post "$app" "$channel" "id=$id" "action=$1" >/dev/null
}

# Waits for an alert with this title, then presses button n.
answer() {
  wait_log "$1" "alert shown title=\"$2\""
  sleep 0.3
  "$ui" alert-press "$3" >/dev/null
}

# The old-git warning before an operation: Continue Anyway.
go_on() { answer "$1" "This git lacks a security fix" 1; }

# The state is read again for up to 5 s: a refresh follows the log line that
# ends an operation.
# A refresh that is already reading drops a new one, so ask again until the
# status shows what the files on disk have.
refresh_has() {
  i=0
  while [ $i -lt 30 ]; do
    post git-refresh | grep -qF -- "$1" && return 0
    sleep 0.3
    i=$((i + 1))
  done
  fail "the git status lacks '$1': $(post git-state)"
}
state_has() {
  i=0
  while [ $i -lt 50 ]; do
    if post git-state | grep -qF -- "$1"; then return 0; fi
    sleep 0.1
    i=$((i + 1))
  done
  fail "the git state lacks '$1': $(post git-state)"
}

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
# Commits that an earlier run left waiting would come back for the new copy.
defaults delete com.example.leyline.debug LeylineSavesNotCommitted >/dev/null 2>&1 || true
mkdir -p "$test_dir/state"
trap cleanup EXIT

# The remote, this computer's workspace and another person's clone. A note
# that links to router01.md, and router01.md renamed by git, for step 11.
g "$test_dir" init -q --bare -b main "$remote"
mkdir -p "$ws"
cp -R "$fixture/." "$ws/"
# The note is made long above its first paragraph, so that a change in it is
# below what a box of the merge sheet shows without folding.
{
  sed -n '1,2p' "$fixture/$note"
  i=1
  while [ $i -le 30 ]; do
    echo "- Tape $i goes to the safe on the first working day of the month."
    i=$((i + 1))
  done
  echo
  sed -n '3,$p' "$fixture/$note"
} >"$ws/$note"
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
# refuses the key while the file denied exists, hangs while the file slow
# exists, and otherwise runs git's server program.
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
if [ -f '$test_dir/denied' ]; then
  echo 'lab@example.com: Permission denied (publickey).' >&2
  exit 255
fi
while [ -f '$test_dir/slow' ]; do sleep 1; done
PATH='$exec_path':/usr/bin:/bin
export PATH
exec /bin/sh -c "\$1"
EOF
chmod 755 "$test_dir/fake-ssh"

# The chosen git: says 2.54.0, which lacks the fix, and runs the real one.
# Over HTTPS nothing reaches a network: the server takes one token, the one
# in https-good, and serves the local bare repository for it.
cat >"$test_dir/git" <<EOF
#!/bin/sh
if [ "\$1" = --version ]; then echo 'git version 2.54.0'; exit 0; fi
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
  if [ "\$(cat '$test_dir/https-answer')" != "\$(cat '$test_dir/https-good')" ]; then
    echo "fatal: Authentication failed for '\$url/'" >&2
    exit 128
  fi
  n=\$#
  while [ \$n -gt 0 ]; do
    a="\$1"
    shift
    [ "\$a" = "\$url" ] && a='$test_dir/remote.git'
    set -- "\$@" "\$a"
    n=\$((n - 1))
  done
  GIT_ALLOW_PROTOCOL=file exec '$git' "\$@"
fi
exec '$git' "\$@"
EOF
chmod 755 "$test_dir/git"

"$ui" launch -AppleLanguages "(en)" --logins-state "$no_logins" --git-program "$test_dir/git" \
  --git-ssh-program "$test_dir/fake-ssh" --git-state-dir "$test_dir/state" --open "$ws"

echo "== 1. the Sync menu and the details window"
post git-menu | grep -qF "git menu Sync: Send… | Get Changes | Check for Changes | Add to History… | Sync Details" \
  || fail "the Sync menu has other words: $(post git-menu)"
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
"$ui" alert | grep -qF 'window="git.window"' || fail "the commit sheet is not listed"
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
answer "$n" "Send to example.com for the first time?" 1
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
# The other person changes a line of the note and pushes.
g "$other" pull -q --no-rebase origin main
sed -i '' 's/14 daily/30 daily/' "$other/$note"
g "$other" commit -q -am "Theirs"
g "$other" push -q origin HEAD:main
sed -i '' 's/14 daily/7 daily/' "$ws/$note"
n=$(lines)
post git-pull >/dev/null
go_on "$n"
answer "$n" "Add your changes to the history first" 0
wait_log "$n" "git commit sheet shown"
n=$(lines)
post git-commit-confirm >/dev/null
go_on "$n"
wait_log "$n" "git committed"

echo "== 7. changes waiting, a merge sheet with a choice, and Finish"
# The note's line differs since step 6. Both sides also add a file that is
# not Leyline's, differently.
printf 'from others\n' >"$other/tool.txt"
g "$other" add -A
g "$other" commit -q -m "Theirs, a file"
g "$other" push -q origin HEAD:main
printf 'from here\n' >"$ws/tool.txt"
g "$ws" add tool.txt
g "$ws" commit -q -m "Ours, a file"
remote_before="$(g "$remote" rev-parse main)"
n=$(lines)
post git-push >/dev/null
go_on "$n"
# ADR 0029: Send… checks first, so the other person's change is seen before
# the sheet and the offer is Get Changes, not a refused send.
wait_log "$n" 'alert shown title="Changes from others are waiting" buttons=\["Get Changes", "Cancel"\]'
if tail -n +"$((n + 1))" "$log" | grep -q "git push sheet shown"; then fail "a push sheet was shown with changes waiting"; fi
[ "$(g "$remote" rev-parse main)" = "$remote_before" ] || fail "the send changed the server"
sleep 0.3
n=$(lines)
"$ui" alert-press 0 >/dev/null
go_on "$n"
wait_log "$n" "git pulled conflicts"
wait_log "$n" "git merge preview"
state_has "merging=true"
# The conflict waits for the person: it is no error of the workspace. The
# two files that are not Leyline's stay as warnings. The sidebar's rows say
# the counts; the toolbar button's AX label does not.
rows="$("$ui" ax tree 60 | grep 'AXCell label=' || true)"
row="$(printf '%s\n' "$rows" | grep 'label="Example workspace,' || true)"
printf 'workspace row while the merge waits: %s\n' "$row"
printf '%s\n' "$row" | grep -q "warnings" || fail "the workspace row does not count the two other files"
if printf '%s\n' "$rows" | grep -q "[0-9] error"; then fail "the sidebar counts the conflict as an error"; fi
"$ui" snapshot git-merge-waiting >/dev/null
merge_state() { post git-merge-state; }
merge_state | grep -qF 'open=1 byHand=["tool.txt"]' || fail "not one choice and one file by hand: $(merge_state)"
merge_state | grep -qF 'canFinish=false' || fail "Finish is open before any choice"
"$ui" ax tree 60 | grep -q "Combine Changes in" || fail "the merge sheet is not shown"
"$ui" ax tree 60 | grep -q "Keep from others" || fail "the sheet has no choice"
head_before="$(g "$ws" rev-parse HEAD)"
n=$(lines)
fire git-merge-finish
wait_log "$n" "git merge step done git-merge-finish"
[ "$(g "$ws" rev-parse HEAD)" = "$head_before" ] || fail "Finish went through without a choice"
# The file that is not Leyline's, in the old view of the same sheet.
n=$(lines)
fire git-merge-by-hand
wait_log "$n" "git merge by hand files=\[\"tool.txt\"\]"
post git-merge-side ours | grep -qF 'from here' || fail "this computer's version is wrong"
post git-merge-side theirs | grep -qF 'from others' || fail "the version from others is wrong"
"$ui" snapshot git-merge-by-hand >/dev/null
post git-merge-choose 0 both >/dev/null
n=$(lines)
post git-merge-save >/dev/null
wait_log "$n" "git resolution saved path=tool.txt"
wait_log "$n" "git merge preview"
merge_state | grep -qF 'view=plan' || fail "the sheet did not come back: $(merge_state)"
choice="$(merge_state | sed -n 's/.*choices=\["\([0-9]*\):.*/\1/p')"
[ -n "$choice" ] || fail "no choice id: $(merge_state)"
# One number changed in a long line of a long note.
"$ui" snapshot git-merge-word >/dev/null
n=$(lines)
post git-merge-pick "$choice" theirs >/dev/null
wait_log "$n" "git merge preview .*canFinish=true"
"$ui" snapshot git-merge >/dev/null
n=$(lines)
fire git-merge-finish
go_on "$n"
wait_log "$n" "git merge finished"
grep -q '30 daily' "$ws/$note" || fail "the chosen line is gone"
grep -q 'from here' "$ws/tool.txt" || fail "this computer's line of the file by hand is gone"
grep -q 'from others' "$ws/tool.txt" || fail "the other line of the file by hand is gone"
if grep -q '^<<<<<<<' "$ws/$note" "$ws/tool.txt"; then fail "markers were committed"; fi
[ "$(g "$ws" rev-list --parents -n 1 HEAD | wc -w | tr -d ' ')" = 3 ] || fail "HEAD is not a merge commit"
n=$(lines)
post git-push >/dev/null
go_on "$n"
wait_log "$n" "git push sheet shown"
post git-push-confirm >/dev/null
wait_log "$n" "git pushed"
[ "$(g "$remote" rev-parse main)" = "$(g "$ws" rev-parse HEAD)" ] || fail "the merge was not sent"

echo "== 8. stop a merge"
g "$other" pull -q --no-rebase origin main
sed -i '' 's/30 daily/31 daily/' "$other/$note"
g "$other" commit -q -am "Theirs again"
g "$other" push -q origin HEAD:main
sed -i '' 's/30 daily/32 daily/' "$ws/$note"
refresh_has "$note:modified:leyline"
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
wait_log "$n" "git merge preview"
# Another program changes a file of the merge: the sheet names it, Finish
# stays closed, and Stop combining says that the change goes too.
cp "$ws/$note" "$test_dir/note.left"
printf 'fixed by hand\n' >>"$ws/$note"
choice="$(merge_state | sed -n 's/.*choices=\["\([0-9]*\):.*/\1/p')"
n=$(lines)
post git-merge-pick "$choice" mine >/dev/null
wait_log "$n" "git merge preview .*canFinish=false view=plan edited=\[\"$note\"\]"
"$ui" ax tree 60 | grep -q "git.merge.edited" || fail "the sheet does not name the changed file"
"$ui" snapshot git-merge-edited >/dev/null
cp "$test_dir/note.left" "$ws/$note"
n=$(lines)
"$ui" ax press git.merge.checkAgain >/dev/null
wait_log "$n" "git merge preview .*canFinish=true view=plan edited=\[\]"
printf 'fixed by hand\n' >>"$ws/$note"
n=$(lines)
fire git-merge-abort
wait_log "$n" 'alert shown title="Stop combining?" buttons=\["Cancel", "Stop Combining"\]'
sleep 0.3
"$ui" alert | grep -q "$note" || fail "the question does not say that the change is lost"
"$ui" alert-press 1 >/dev/null
go_on "$n"
wait_log "$n" "git merge aborted"
[ "$(g "$ws" rev-parse HEAD)" = "$head_before" ] || fail "Stop changed HEAD"
[ ! -f "$ws/.git/MERGE_HEAD" ] || fail "a merge still waits"
state_has "merging=false"

echo "== 9. cancel a fetch that hangs"
touch "$test_dir/slow"
n=$(lines)
post git-fetch >/dev/null
go_on "$n"
wait_log "$n" "git run fetch"
sleep 1
"$ui" ax tree 40 | grep -q "Checking for changes" || fail "no progress is shown"
post git-cancel >/dev/null
wait_log "$n" "git failed Cancelled"
answer "$n" "Leyline could not check for changes" 0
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
tail -n +"$((n + 1))" "$log" | grep -qF "(renamed, as the history shows)" || fail "the suggestion is not marked as from git"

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
wait_log "$n" 'alert shown title="Sync is off for this workspace"'
"$ui" alert | grep -q "filter.evil.clean" || fail "the alert does not name the key"
"$ui" alert-press 0 >/dev/null
g "$ws" config --unset filter.evil.clean
echo "== 12a. an HTTPS remote: the token, kept, replaced and removed"
token="synthetic-https-token-9f3b"
printf '%s\n' "$token-new" >"$test_dir/https-good"
g "$ws" remote set-url origin "https://example.com/lab.git"
post git-refresh >/dev/null
sleep 1
state_has "availability=ready"
n=$(lines)
post git-fetch >/dev/null
go_on "$n"
wait_log "$n" 'alert shown title="Access token for example.com"'
"$ui" ax tree 40 | grep -q "gitToken.field" || fail "no secure field for the token"
"$ui" alert-field "$token" >/dev/null
"$ui" alert | grep -qF "$token" && fail "the bridge reads the token from the alert"
"$ui" snapshot git-token --window >/dev/null
"$ui" alert-press 0 >/dev/null
wait_log "$n" "git token saved host=example.com"
# The fetch runs again with the token; the server refuses it, and the alert
# offers to replace it. Cancel stops there.
wait_log "$n" "alert shown title=\"The server did not accept the token for example.com\" buttons=\[\"Replace Token…\", \"Cancel\"\]"
[ "$(cat "$test_dir/https-answer")" = "$token" ] || fail "git did not get the token"
[ ! -s "$test_dir/https-other" ] || fail "another host got an answer"
sleep 0.3
"$ui" snapshot git-token-refused --window >/dev/null
"$ui" alert-press 1 >/dev/null
sleep 0.5
# Replace Token…, the right one, and the fetch runs once more and works.
n=$(lines)
post git-fetch >/dev/null
go_on "$n"
answer "$n" "The server did not accept the token for example.com" 0
wait_log "$n" "git token step shown host=example.com kept=true replacing=true"
sleep 0.3
"$ui" alert-field "$token-new" >/dev/null
"$ui" alert-press 0 >/dev/null
wait_log "$n" "git token saved host=example.com"
wait_log "$n" "git fetched"
[ "$(cat "$test_dir/https-answer")" = "$token-new" ] || fail "git did not get the new token"
# The git window's button for the key leads to the kept token.
n=$(lines)
"$ui" ax press git.key.choose >/dev/null
wait_log "$n" "git token step shown host=example.com kept=true"
sleep 0.3
"$ui" ax tree 40 | grep -q "Saved for example.com" || fail "the kept token is not said"
"$ui" snapshot git-token-kept --window >/dev/null
"$ui" ax press gitToken.replace >/dev/null
wait_log "$n" "git token replace chosen"
"$ui" alert-field "$token-2" >/dev/null
"$ui" alert-press 0 >/dev/null
wait_log "$n" "git token saved host=example.com"
sleep 0.5
n=$(lines)
"$ui" ax press git.key.choose >/dev/null
wait_log "$n" "git token step shown host=example.com kept=true"
sleep 0.3
"$ui" ax press gitToken.remove >/dev/null
"$ui" alert-press 0 >/dev/null
wait_log "$n" "git token removed host=example.com"
sleep 0.5
n=$(lines)
"$ui" ax press git.key.choose >/dev/null
wait_log "$n" "git token step shown host=example.com kept=false"
sleep 0.3
"$ui" alert-press 1 >/dev/null
wait_log "$n" "git token step cancelled"
grep -qF "$token" "$log" && fail "the bridge's log holds the token"
grep -rqF "$token" "$ws/.git" && fail "the repository holds the token"
g "$ws" remote set-url origin "$url"

echo "== 13. Settings › Git"
"$ui" settings-open >/dev/null
"$ui" settings-pane git >/dev/null
sleep 1
"$ui" ax tree 40 | grep -q "git version 2.54.0" || fail "Settings does not show the version"
"$ui" ax tree 40 | grep -q "GHSA-vp2w-7xxj-jvxr" || fail "Settings does not show the warning"
"$ui" snapshot git-settings >/dev/null
"$ui" settings-close >/dev/null

# ---- ADR 0029: commits by themselves and the fetch by itself -----------
# A second run on a clone of the remote, with a fresh local state: no author,
# no key bound and no known host yet.
"$ui" quit >/dev/null 2>&1 || stop_app
sleep 1
ws2="$test_dir/workspace2"
state2="$test_dir/state2"
mkdir -p "$state2"
g "$test_dir" clone -q "$remote" "$ws2"
g "$ws2" remote set-url origin "$url"
cat >"$test_dir/git-fixed" <<EOF
#!/bin/sh
if [ "\$1" = --version ]; then echo 'git version 2.57.0'; exit 0; fi
exec '$git' "\$@"
EOF
chmod 755 "$test_dir/git-fixed"
rm -f "$test_dir/slow" "$test_dir/denied"
host_line host1 >"$test_dir/hostkey"
appearance="${LEYLINE_UI_GIT_APPEARANCE:-light}"
launch2() {
  "$ui" launch -AppleLanguages "($2)" --logins-state "$no_logins" --git-program "$1" \
    --git-ssh-program "$test_dir/fake-ssh" --git-state-dir "$state2" --appearance "$appearance" --open "$ws2"
}
# A frame of the Debug app's own windows, named for this run's appearance.
shot() { "$ui" snapshot "$1-$appearance${2:+-$2}" --window >/dev/null; }
# The line changes state and the rows below must stay where they were: the
# frames of every sidebar row are kept at the first call and compared at each
# later one (the line's row has one height in every state).
layout_check() {
  "$ui" sidebar-layout start "$1" | sed -n 's/^.*LAYOUT //p' | python3 -I -c '
import json, sys
snap = json.loads(sys.stdin.read())
for e in snap["elements"]:
    if e["id"].startswith("row "):
        print(e["id"], *e["frame"])
' >"$out/rows-now"
  [ -s "$out/rows-now" ] || fail "no sidebar rows in the layout snapshot ($1)"
  if [ -f "$out/rows-first" ]; then
    cmp -s "$out/rows-first" "$out/rows-now" || fail "a sidebar row moved when the line changed ($1): $(diff "$out/rows-first" "$out/rows-now" | head -6)"
  else
    cp "$out/rows-now" "$out/rows-first"
  fi
}
text="$here/scripts/xc_text.py"
t() { python3 -I "$text" "$lang" "$@"; }
# The plural texts of the line, by hand: the helper reads single strings.
not_sent() {
  if [ "$lang" = pl ]; then
    case "$1" in 1) echo "1 zmiana niewysłana" ;; 2 | 3 | 4) echo "$1 zmiany niewysłane" ;; *) echo "$1 zmian niewysłanych" ;; esac
  else
    if [ "$1" = 1 ]; then echo "1 change not sent"; else echo "$1 changes not sent"; fi
  fi
}
files_not_committed() {
  if [ "$lang" = pl ]; then
    case "$1" in 1) echo "1 plik poza historią" ;; 2 | 3 | 4) echo "$1 pliki poza historią" ;; *) echo "$1 plików poza historią" ;; esac
  else
    if [ "$1" = 1 ]; then echo "1 file not in history"; else echo "$1 files not in history"; fi
  fi
}
line_has() { post git-line | grep -qF -- "$1" || fail "the git line lacks '$1': $(post git-line)"; }
tree_has() {
  i=0
  while [ $i -lt 50 ]; do
    if "$ui" sidebar-tree | grep -qF -- "$1"; then return 0; fi
    sleep 0.1
    i=$((i + 1))
  done
  fail "the sidebar lacks '$1': $("$ui" sidebar-tree)"
}
wait_line() {
  i=0
  while [ $i -lt 200 ]; do
    if post git-line | grep -qF -- "$1"; then return 0; fi
    sleep 0.1
    i=$((i + 1))
  done
  fail "the git line never had '$1': $(post git-line)"
}
# The second window of the loop is the main window: sheets and alerts of the
# line's buttons belong to it.

rm -f "$out/rows-first"
echo "== 14. a git that lacks the fix: nothing is fetched by itself"
launch2 "$test_dir/git" "$lang"
wait_line "state=oldGit action=get"
tree_has "$(t 'Update git to get changes')"
post git-sync >/dev/null
if tail -n 40 "$log" | grep -q "git auto sync"; then fail "a fetch by itself ran with a git that lacks the fix"; fi
detail="$(t 'Leyline does not get changes by itself because this git lacks a security fix; install a current git.')"
"$ui" ax tree 60 | grep -qF "${detail%.}" || fail "the line's explanation is not in the tree: $("$ui" ax tree 60 | grep -i 'git\|sidebar' | cut -c1-300)"
layout_check old-git
shot git-line-old-git
"$ui" quit >/dev/null 2>&1 || stop_app
sleep 1

echo "== 15. the fetch by itself stops where only a person can answer"
# The logins of a loop live in memory, so nothing survives a restart: the
# stops are reached in one run, each from a state that a fetch by hand ended.
launch2 "$test_dir/git-fixed" "$lang"
wait_line "state=stopped action=check"
tree_has "$(t 'No key chosen')"
post git-auto | grep -qF "paused=true" || fail "the fetch by itself is not paused"
layout_check no-key
shot git-line-no-key
# Paused: git-sync runs nothing.
n=$(lines)
post git-sync >/dev/null
if tail -n +"$((n + 1))" "$log" | grep -q "git auto sync"; then fail "a paused fetch by itself ran"; fi
# Check… in the line: the key, then the host key question, then the pause ends.
n=$(lines)
post git-key-next "$test_dir/lab.pub" >/dev/null
"$ui" ax press sidebar.gitline.action >/dev/null
answer "$n" "$(t 'Choose the key for %@' "$url")" 0
wait_log "$n" "alert shown title=\"$(t 'Trust the host key of %@?' example.com)\""
"$ui" alert-press 1 >/dev/null
wait_log "$n" "git fetched"
wait_line "state=synced"
post git-auto | grep -qF "paused=false" || fail "the pause did not end after a fetch by hand"
tree_has "$(t 'Up to date, checked %@' --prefix)"
layout_check synced
shot git-line-synced
# A host key that is not known any more stops it, and says so.
rm -f "$state2/known_hosts"
n=$(lines)
post git-sync >/dev/null
wait_line "state=stopped action=check"
tree_has "$(t 'Host key unknown')"
post git-auto | grep -qF "paused=true" || fail "the fetch by itself is not paused at an unknown host key"
layout_check host-key
shot git-line-host-key
n=$(lines)
post git-line-click check >/dev/null
wait_log "$n" "alert shown title=\"$(t 'Trust the host key of %@?' example.com)\""
"$ui" alert-press 1 >/dev/null
wait_line "state=synced"
# A key the remote refuses stops it again, and says so.
touch "$test_dir/denied"
post git-sync >/dev/null
wait_line "state=stopped action=check"
tree_has "$(t 'Key not accepted')"
layout_check key-refused
shot git-line-key-refused
rm -f "$test_dir/denied"
post git-line-click check >/dev/null
wait_line "state=synced"

echo "== 16. the first save asks for the author"
"$ui" open document "$note" >/dev/null
"$ui" edit >/dev/null
"$ui" editor-append "

A line saved in the app.
" >/dev/null
n=$(lines)
"$ui" save >/dev/null
wait_log "$n" "alert shown title=\"$(t 'Who is the author of your changes?')\""
sleep 0.3
# A save's question is a sheet of the main window, not an alert of the app.
"$ui" alert | grep -qF 'window="main.window"' || fail "the author question is not a sheet of the main window: $("$ui" alert)"
# It says that the change is saved already, and what Cancel leaves.
"$ui" alert | grep -qF "$(t 'Your change is saved; it goes into the history once you set an author, so Cancel only leaves it waiting. Everyone who gets your changes sees the name and address, which Leyline keeps for this workspace on this computer.')" || fail "the question does not say that the change is saved: $("$ui" alert)"
shot git-author-question
"$ui" alert-press 1 >/dev/null
wait_log "$n" "git auto queued"
wait_line "state=needsAuthor action=setAuthor"
tree_has "$(t 'No author yet')"
[ "$(g "$ws2" rev-list --count origin/main..HEAD)" = 0 ] || fail "a commit was made without an author"
grep -q "A line saved in the app." "$ws2/$note" || fail "Cancel lost the save"
post git-auto | grep -qF "queued=1 waitingForAuthor=true" || fail "the save is not waiting"
layout_check needs-author
shot git-line-needs-author
# A second save, of another note, while the first waits: no second question.
readme="spaces/lab/notes/README.md"
"$ui" open document "$readme" >/dev/null
"$ui" edit >/dev/null
"$ui" editor-append "

A second line saved in the app.
" >/dev/null
n=$(lines)
"$ui" save >/dev/null
wait_log "$n" "git auto queued"
sleep 1.5
if tail -n +"$((n + 1))" "$log" | grep -q "alert shown"; then fail "a second save asked for the author again"; fi
post git-auto | grep -qF "queued=2 waitingForAuthor=true" || fail "the second save is not waiting: $(post git-auto)"
# Set Author… on the line.
n=$(lines)
post git-line-click setAuthor >/dev/null
wait_log "$n" "alert shown title=\"$(t 'Who is the author of your changes?')\""
post git-author "Alice" "alice@example.com" >/dev/null
sleep 0.3
"$ui" alert-press 0 >/dev/null
wait_log "$n" "git auto commit"
wait_line "state=notSent:2 action=send"
[ "$(g "$ws2" rev-list --count origin/main..HEAD)" = 2 ] || fail "the two saves are not two commits"
[ "$(g "$ws2" show --name-only --format= HEAD~1)" = "$note" ] || fail "the first commit has other files than the note"
[ "$(g "$ws2" show --name-only --format= HEAD)" = "$readme" ] || fail "the second commit has other files than its note"
[ "$(g "$ws2" log -1 --format='%an <%ae>')" = "Alice <alice@example.com>" ] || fail "the commit has another author"
g "$ws2" log -1 --format=%B | grep -qE "^$(t 'Change note %@' --prefix) .+" || fail "the message is not 'Change note …'"
[ "$(g "$ws2" log -1 --format=%B | grep -c .)" = 1 ] || fail "the message has more than one line"
tree_has "$(not_sent 2)"
layout_check not-sent
shot git-line-not-sent

echo "== 17. a deletion and its Undo are commits"
n=$(lines)
"$ui" object-menu-run "$rack_id" "$(t 'Delete Location…')" >/dev/null
wait_log "$n" "alert shown title=\"$(t 'Delete the location “%@”?' Rack)\""
"$ui" alert-press 1 >/dev/null
wait_log "$n" "git auto commit"
g "$ws2" log -1 --format=%B | grep -qF "$(t 'Delete location %@' --prefix)" || fail "the deletion's message is wrong: $(g "$ws2" log -1 --format=%B)"
g "$ws2" show --name-only --format= HEAD | grep -qxF "$rack" || fail "the deletion's commit lacks the location's file"
n=$(lines)
"$ui" undo >/dev/null
wait_log "$n" "git auto commit"
g "$ws2" log -1 --format=%B | grep -qF "$(t 'Restore location %@' --prefix)" || fail "Undo's message is wrong: $(g "$ws2" log -1 --format=%B)"
[ "$(g "$ws2" rev-list --count origin/main..HEAD)" = 4 ] || fail "the four saves are not four commits"
diff "$fixture/$rack" "$ws2/$rack" >/dev/null || fail "the location is not as it was after Undo"

echo "== 18. Send… fetches first, then the push sheet"
wait_line "state=notSent:4 action=send"
tree_has "$(not_sent 4)"
n=$(lines)
post git-line-click send >/dev/null
wait_log "$n" "git run fetch"
wait_log "$n" "git push sheet shown"
post git-push-state | grep -qF "commits=4" || fail "the push sheet does not list the four commits"
before="$(g "$remote" rev-parse main)"
post git-push-cancel >/dev/null
wait_log "$n" "git push cancelled"
[ "$(g "$remote" rev-parse main)" = "$before" ] || fail "Cancel pushed"
n=$(lines)
post git-line-click send >/dev/null
wait_log "$n" "git push sheet shown"
post git-push-confirm >/dev/null
answer "$n" "$(t 'Send to %@ for the first time?' example.com)" 1
wait_log "$n" "git pushed"
wait_line "state=synced"

echo "== 18a. a first send lists every file that leaves"
# The server has no such branch yet, so every commit of the branch leaves.
g "$ws2" config branch.main.merge refs/heads/first
sent="$(g "$ws2" log --format= --name-only --no-renames HEAD | grep . | LC_ALL=C sort -u)"
n=$(lines)
post git-push >/dev/null
wait_log "$n" "git push sheet shown"
post git-push-state | grep -qF "branch=first commits=$(g "$ws2" rev-list --count HEAD) files=[$(printf '%s\n' "$sent" | sed 's/.*/"&"/' | paste -sd, - | sed 's/,/, /g')]" \
  || fail "the first send does not list every file: $(post git-push-state)"
count="$(printf '%s\n' "$sent" | wc -l | tr -d ' ')"
# A merge with the server's branch is said in words; the commit keeps git's.
g "$ws2" log --format=%s | grep -q "^Merge remote-tracking branch 'refs/remotes/" || fail "no merge to show"
"$ui" ax tree 40 | grep -qF "$(t 'Combined with changes from the server')" || fail "the merge is not said in words"
"$ui" ax tree 40 | grep -q "Merge remote-tracking" && fail "git's words for the merge are on the sheet"
"$ui" ax tree 40 | grep -qF "$(t 'Files they change (%lld)' "$count")" || fail "the sheet's heading lacks $count files"
shot git-first-send
post git-push-cancel >/dev/null
wait_log "$n" "git push cancelled"
g "$ws2" config branch.main.merge refs/heads/main

echo "== 19. another person's commit is fast-forwarded by itself"
g "$other" pull -q --no-rebase origin main
printf '\nFrom the other person.\n' >>"$other/spaces/lab/notes/README.md"
g "$other" commit -q -am "Their note"
g "$other" push -q origin HEAD:main
n=$(lines)
post git-sync >/dev/null
wait_log "$n" "git auto sync fastForward"
[ "$(g "$ws2" rev-parse HEAD)" = "$(g "$remote" rev-parse main)" ] || fail "the branch did not move forward"
grep -q "From the other person." "$ws2/spaces/lab/notes/README.md" || fail "the file did not arrive"
wait_line "state=synced"

echo "== 19a. a procedure save is one commit"
router_file="spaces/lab/resources/router01.yml"
procedure="spaces/lab/procedures/Loop procedure.md"
"$ui" open resource "$router_file" >/dev/null
count_before="$(g "$ws2" rev-list --count HEAD)"
n=$(lines)
"$ui" procedure-new-for "$router_file" >/dev/null
wait_log "$n" "procedure sheet shown path=nil"
"$ui" procedure-set title "Loop procedure" >/dev/null
"$ui" procedure-set owner "Lab" >/dev/null
"$ui" procedure-set effect change >/dev/null
n=$(lines)
"$ui" procedure-save >/dev/null
wait_log "$n" "procedure created path="
wait_log "$n" "git auto commit"
g "$ws2" log -1 --format=%B | grep -qxF "$(t 'Add procedure %@' 'Loop procedure')" || fail "the procedure's message is wrong: $(g "$ws2" log -1 --format=%B)"
[ "$(g "$ws2" show --name-only --format= HEAD)" = "$procedure" ] || fail "the procedure's commit has other files: $(g "$ws2" show --name-only --format= HEAD)"
[ "$(g "$ws2" rev-list --count HEAD)" = "$((count_before + 1))" ] || fail "the procedure's save is not one commit"
"$ui" cancel-edit >/dev/null 2>&1 || true

echo "== 19b. a refused commit stays in the line, also after a restart"
: >"$ws2/.git/index.lock"
"$ui" open document "$note" >/dev/null
"$ui" edit >/dev/null
"$ui" editor-append "
A save that no commit takes.
" >/dev/null
n=$(lines)
"$ui" save >/dev/null
wait_log "$n" "git auto commit failed"
wait_line "state=notCommitted action=details"
tree_has "$(t 'Saved, not in history')"
layout_check not-committed
shot git-line-not-committed
rm -f "$ws2/.git/index.lock"
head_before="$(g "$ws2" rev-parse HEAD)"
"$ui" quit >/dev/null 2>&1 || stop_app
sleep 1
launch2 "$test_dir/git-fixed" "$lang"
wait_line "state=uncommitted:1 action=commit"
tree_has "$(files_not_committed 1)"
[ "$(g "$ws2" rev-parse HEAD)" = "$head_before" ] || fail "a commit was made by itself for a file that no save queued"
layout_check uncommitted
shot git-line-uncommitted
n=$(lines)
post git-line-click commit >/dev/null
wait_log "$n" "git commit sheet shown"
post git-commit-state | grep -qF "\"$note:on:leyline\"" || fail "the file is not checked on the commit sheet"
# The author lived in memory too: the sheet asks for it again.
post git-commit-author "Alice" "alice@example.com" >/dev/null
post git-commit-confirm >/dev/null
wait_log "$n" "git committed"
[ "$(g "$ws2" show --name-only --format= HEAD)" = "$note" ] || fail "the commit has other files"
wait_line "state=notSent:"

echo "== 20. a diverged branch waits for Get Changes"
# The restart of step 19b lost the bound key (the logins of a loop live in
# memory), which stopped the fetch by itself again: a fetch by hand binds the
# key and ends the pause.
n=$(lines)
post git-window >/dev/null
post git-key-next "$test_dir/lab.pub" >/dev/null
post git-fetch >/dev/null
answer "$n" "$(t 'Choose the key for %@' "$url")" 0
wait_log "$n" "git fetched"
"$ui" open document "$note" >/dev/null
"$ui" edit >/dev/null
"$ui" editor-append "
Ours, saved again.
" >/dev/null
n=$(lines)
"$ui" save >/dev/null
wait_log "$n" "git auto commit"
g "$other" pull -q --no-rebase origin main
printf '\nTheirs, on the same note.\n' >>"$other/$note"
# Theirs also changes a word in the middle of the long note.
sed -i '' 's/8 weekly/6 weekly/' "$other/$note"
g "$other" commit -q -am "Theirs again"
g "$other" push -q origin HEAD:main
n=$(lines)
post git-sync >/dev/null
wait_log "$n" "git auto sync diverged"
wait_line "state=diverged action=get"
tree_has "$(t 'Changes from others are waiting')"
layout_check diverged
shot git-line-diverged
[ "$(g "$ws2" rev-list --merges --count HEAD)" = "$(g "$ws2" rev-list --merges --count origin/main)" ] || fail "something was merged before the click"
post git-menu | grep -qF "git menu $(t Sync): $(t 'Send…') | $(t 'Get Changes') | $(t 'Check for Changes')" \
  || fail "the Sync menu has other words: $(post git-menu)"
n=$(lines)
post git-line-click get >/dev/null
wait_log "$n" "git merge preview"
state_has "merging=true"
post git-merge-state | grep -qF 'open=1' || fail "the choice is missing or made by itself: $(post git-merge-state)"
"$ui" ax tree 60 | grep -qF "$(t 'Keep from others')" || fail "the sheet's choice is not in words"
"$ui" ax tree 60 | grep -qF "$(t 'Stop Combining…')" || fail "the sheet has no way to stop"
"$ui" snapshot "git-merge-$lang-$appearance-choice" >/dev/null
choice="$(post git-merge-state | sed -n 's/.*choices=\["\([0-9]*\):.*/\1/p')"
[ -n "$choice" ] || fail "no choice id"
merge_tree="$("$ui" ax tree 60)"
printf '%s\n' "$merge_tree" | grep -qF "$(t 'Added: %@' 'Ours, saved again.')" || fail "the line added here is not said"
printf '%s\n' "$merge_tree" | grep -qF "$(t 'Added: %@' 'Theirs, on the same note.')" || fail "the line added by others is not said"
printf '%s\n' "$merge_tree" | grep -qF "Tape 1 goes" && fail "the unchanged lines are not folded"
n=$(lines)
"$ui" ax press "git.merge.showAll.$choice" >/dev/null
wait_log "$n" "git merge show all $choice true"
sleep 0.5
"$ui" snapshot "git-merge-$lang-$appearance-all" >/dev/null
"$ui" ax tree 60 | grep -qF "$(t 'Show Less')" || fail "Show All has no way back"
n=$(lines)
"$ui" ax press "git.merge.showAll.$choice" >/dev/null
wait_log "$n" "git merge show all $choice false"
n=$(lines)
post git-merge-pick "$choice" mine >/dev/null
wait_log "$n" "git merge preview .*canFinish=true"
"$ui" snapshot "git-merge-$lang-$appearance-ready" >/dev/null
n=$(lines)
fire git-merge-abort
wait_log "$n" "alert shown title=\"$(t 'Stop combining?')\""
sleep 0.3
"$ui" alert-press 1 >/dev/null
wait_log "$n" "git merge aborted"

echo "== 21. the same in Polish"
"$ui" quit >/dev/null 2>&1 || stop_app
sleep 1
launch2 "$test_dir/git-fixed" pl
wait_line "state="
layout_check pl
"$ui" open document "$note" >/dev/null
"$ui" edit >/dev/null
"$ui" editor-append "
Zapis po polsku.
" >/dev/null
n=$(lines)
"$ui" save >/dev/null
# The author lived in memory: the first save asks again, in Polish.
wait_log "$n" "alert shown title="
sleep 0.3
"$ui" alert | grep -qF 'window="main.window"' || fail "the author question is not a sheet of the main window"
shot git-author-question-pl
"$ui" alert-press 1 >/dev/null
wait_line "state=needsAuthor action=setAuthor"
post git-menu | grep -qF "git menu Synchronizacja: Wyślij… | Pobierz zmiany | Sprawdź zmiany | Dodaj do historii… | Szczegóły synchronizacji" \
  || fail "the Sync menu is not in Polish: $(post git-menu)"
tree_has "$(python3 -I "$text" pl 'No author yet')"
layout_check needs-author-pl
shot git-line-needs-author-pl
n=$(lines)
post git-line-click setAuthor >/dev/null
wait_log "$n" "alert shown title="
post git-author "Alice" "alice@example.com" >/dev/null
sleep 0.3
"$ui" alert-press 0 >/dev/null
wait_log "$n" "git auto commit"
g "$ws2" log -1 --format=%B | grep -qE '^Zmień notatkę .+' || fail "the message is not in Polish: $(g "$ws2" log -1 --format=%B)"
"$ui" sidebar-tree | grep -qE "niewysłan|zekają" || fail "the line is not in Polish: $("$ui" sidebar-tree)"
shot git-line-pl

echo "== 22. the log"
if grep -qF "$message_marker" "$log"; then fail "the bridge's log has a commit message"; fi
if grep -qF "Zapis po polsku" "$log" || grep -qF "A line saved in the app" "$log"; then fail "the bridge's log has a note's text"; fi

echo "PASS: git workspaces"
