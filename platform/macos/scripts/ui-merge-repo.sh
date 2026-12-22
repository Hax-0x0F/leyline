#!/bin/sh
# Makes a synthetic workspace folder a git repository in which a merge waits:
#
#   ui-merge-repo.sh <workspace folder>
#
# The conflict is in a file that is not Leyline's (tool.txt), so every note
# and object stays readable. The remote is an address that is never reached:
# it only gives the branch an upstream. The person's git config is not read.
set -eu
cd "$1"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=Test GIT_AUTHOR_EMAIL=test@example.com
export GIT_COMMITTER_NAME=Test GIT_COMMITTER_EMAIL=test@example.com
git init -q -b main
printf 'base\n' >tool.txt
git add -A
git commit -qm base
git checkout -qb other
printf 'theirs\n' >tool.txt
git commit -qam theirs
git checkout -q main
printf 'ours\n' >tool.txt
git commit -qam ours
git config remote.origin.url ssh://git@example.com/leyline/test.git
git config remote.origin.fetch '+refs/heads/*:refs/remotes/origin/*'
git config branch.main.remote origin
git config branch.main.merge refs/heads/main
git update-ref refs/remotes/origin/main other
if git merge -q other >/dev/null 2>&1; then
  echo "ui-merge-repo.sh: the merge did not stop at a conflict" >&2
  exit 1
fi
