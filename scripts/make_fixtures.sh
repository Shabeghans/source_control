#!/bin/bash
# Creates a folder of test repositories for GitDeck: make_fixtures.sh <dir>
# ~40 repos at depths 1-4, dirty state, branches, merges, a stash, a worktree, a local bare remote
# (with ahead/behind), a merge conflict, and repos that should be skipped (too deep, node_modules).
set -euo pipefail
ROOT="${1:?usage: make_fixtures.sh <dir>}"
rm -rf "$ROOT"; mkdir -p "$ROOT"; cd "$ROOT"
export GIT_AUTHOR_NAME=Fixture GIT_AUTHOR_EMAIL=f@example.com GIT_COMMITTER_NAME=Fixture GIT_COMMITTER_EMAIL=f@example.com

mk() { # mk <path> [commits]
  mkdir -p "$1"; git -C "$1" init -q -b main
  git -C "$1" config commit.gpgsign false
  for i in $(seq 1 "${2:-3}"); do
    printf 'line %s\n' $(seq 1 30) | sed "s/line $i\$/line $i changed in commit $i/" > "$1/file.txt"
    echo "commit $i" > "$1/notes-$((i % 3)).md"
    git -C "$1" add -A; git -C "$1" commit -qm "Commit $i in $(basename "$1")"
  done
}

# Many plain repos at depth 1-2
for i in $(seq 1 18); do mk "apps/app-$i" $((i % 5 + 1)); done
for i in $(seq 1 10); do mk "libs/lib-$i" 2; done
mk "services/api/core" 4          # depth 3
mk "deep/a/b/c" 2                 # depth 4: hidden at default depth 3
mk "apps/app-1/node_modules/dep" 1  # skipped folder

# Dirty states
echo "new" > apps/app-2/untracked.txt
sed -i '' 's/line 10/LINE TEN edited/' apps/app-2/file.txt
sed -i '' 's/line 25/LINE 25 edited/' apps/app-2/file.txt
git -C apps/app-3 mv notes-1.md renamed-notes.md
echo "staged" >> apps/app-3/file.txt; git -C apps/app-3 add file.txt; echo "and unstaged" >> apps/app-3/file.txt
rm apps/app-4/notes-0.md
mkdir -p "apps/app-5/src/deep/dir"; echo "x" > "apps/app-5/src/deep/dir/new file ü.txt"

# History with branches and a merge
mk "projects/history" 3
(cd projects/history
 git checkout -qb feature/login; for i in 1 2 3; do echo "login $i" >> login.txt; git add -A; git commit -qm "Login step $i"; done
 git checkout -q main; echo "main work" >> file.txt; git commit -qam "Main work"
 git merge -q --no-ff feature/login -m "Merge feature/login"
 git checkout -qb feature/ui; echo ui > ui.txt; git add -A; git commit -qm "UI start"
 git checkout -q main; git tag v1.0
 echo "stash me" >> file.txt; git stash push -qm "WIP on main")

# Remote with ahead/behind
git init -q --bare remotes/shared.git
mk "projects/synced" 2
(cd projects/synced; git remote add origin "$ROOT/remotes/shared.git"; git push -qu origin main)
git clone -q remotes/shared.git projects/other-clone
(cd projects/other-clone; git config commit.gpgsign false; echo "from other" >> file.txt; git commit -qam "Remote change"; git push -q)
(cd projects/synced; git fetch -q; echo "local" > local.txt; git add -A; git commit -qm "Local change")
mk "projects/unpublished" 1
(cd projects/unpublished; git remote add origin "$ROOT/remotes/shared.git"; git checkout -qb new-branch)

# Linked worktree inside the root and one outside it
(cd projects/history; git worktree add -q ../history-wt feature/ui)
(cd projects/history; git worktree add -q -b outside-wt "$ROOT-outside-wt")

# Merge conflict in progress
mk "projects/conflict" 1
(cd projects/conflict
 git checkout -qb other; echo "theirs" > file.txt; git commit -qam "Theirs"
 git checkout -q main; echo "ours" > file.txt; git commit -qam "Ours"
 git merge other >/dev/null 2>&1 || true)

echo "Created fixtures in $ROOT"
find "$ROOT" -name .git -maxdepth 6 | wc -l | xargs echo "repos (incl. skipped):"
