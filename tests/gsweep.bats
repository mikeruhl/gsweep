#!/usr/bin/env bats

setup() {
  GSWEEP_SH="$BATS_TEST_DIRNAME/../gsweep.sh"
  export GSWEEP_LOG="$BATS_TEST_TMPDIR/gsweep.log"
  export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com
  export GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
  ORIGIN="$BATS_TEST_TMPDIR/origin.git"
  WORK="$BATS_TEST_TMPDIR/work"
  init_repo main
}

init_repo() {
  DEFAULT=$1
  git init -q --bare -b "$DEFAULT" "$ORIGIN"
  git clone -q "$ORIGIN" "$WORK" 2>/dev/null
  cd "$WORK"
  git checkout -q -b "$DEFAULT"
  git commit -q --allow-empty -m init
  git push -q -u origin "$DEFAULT"
}

pushed_branch() {
  git switch -q -c "$1"
  git commit -q --allow-empty -m "$1"
  git push -q -u origin "$1"
  git switch -q "$DEFAULT"
}

local_branch() {
  git switch -q -c "$1"
  git commit -q --allow-empty -m "$1"
  git switch -q "$DEFAULT"
}

remote_delete() {
  git push -q origin --delete "$1"
}

branch_exists() {
  git show-ref --verify --quiet "refs/heads/$1"
}

@test "deletes a branch whose upstream is gone" {
  pushed_branch feat
  remote_delete feat
  run bash "$GSWEEP_SH"
  [ "$status" -eq 0 ]
  run branch_exists feat
  [ "$status" -ne 0 ]
}

@test "keeps a branch that still has a live upstream" {
  pushed_branch feat
  run bash "$GSWEEP_SH"
  [ "$status" -eq 0 ]
  branch_exists feat
}

@test "keeps a branch that has no upstream" {
  local_branch deploy/orphan
  run bash "$GSWEEP_SH"
  [ "$status" -eq 0 ]
  branch_exists deploy/orphan
}

@test "removes the worktree of a gone branch, then the branch" {
  pushed_branch feat
  git worktree add -q "$BATS_TEST_TMPDIR/wt" feat
  remote_delete feat
  run bash "$GSWEEP_SH"
  [ "$status" -eq 0 ]
  [[ "$output" != *"not found"* ]]
  [ ! -d "$BATS_TEST_TMPDIR/wt" ]
  run branch_exists feat
  [ "$status" -ne 0 ]
}

@test "falls back to master when main does not exist" {
  rm -rf "$ORIGIN" "$WORK"
  init_repo master
  pushed_branch feat
  remote_delete feat
  run bash "$GSWEEP_SH"
  [ "$status" -eq 0 ]
  [ "$(git branch --show-current)" = master ]
  run branch_exists feat
  [ "$status" -ne 0 ]
}

@test "stays on the default branch from a detached HEAD" {
  pushed_branch feat
  remote_delete feat
  git checkout -q --detach
  run bash "$GSWEEP_SH"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Was on a detached HEAD"* ]]
  [ "$(git branch --show-current)" = main ]
  run branch_exists feat
  [ "$status" -ne 0 ]
}

@test "aborts before deleting anything when the pull is not a fast-forward" {
  pushed_branch feat
  remote_delete feat
  git commit -q --allow-empty -m local-only
  git clone -q "$ORIGIN" "$BATS_TEST_TMPDIR/other" 2>/dev/null
  git -C "$BATS_TEST_TMPDIR/other" commit -q --allow-empty -m remote-only
  git -C "$BATS_TEST_TMPDIR/other" push -q origin main
  run bash "$GSWEEP_SH"
  [ "$status" -ne 0 ]
  [[ "$output" == *"Pull failed"* ]]
  branch_exists feat
}

@test "returns to the branch it started on" {
  pushed_branch feat
  pushed_branch stale
  remote_delete stale
  git switch -q feat
  run bash "$GSWEEP_SH"
  [ "$status" -eq 0 ]
  [ "$(git branch --show-current)" = feat ]
  ! branch_exists stale
}

@test "writes audit entries with the deleted SHA" {
  pushed_branch feat
  sha=$(git rev-parse --short feat)
  git worktree add -q "$BATS_TEST_TMPDIR/wt" feat
  remote_delete feat
  run bash "$GSWEEP_SH"
  [ "$status" -eq 0 ]
  grep -q "BRNCH | deleted 'feat' (was $sha)" "$GSWEEP_LOG"
  grep -q "WORKT | removed" "$GSWEEP_LOG"
  grep -q "DONE  | 1 branch(es), 1 worktree(s) removed, 0 skipped" "$GSWEEP_LOG"
}

@test "stashes uncommitted and untracked changes and restores them" {
  pushed_branch feat
  git switch -q feat
  echo tracked > tracked.txt
  git add tracked.txt
  git commit -q -m tracked
  git push -q
  echo modified >> tracked.txt
  echo fresh > untracked.txt
  run bash "$GSWEEP_SH"
  [ "$status" -eq 0 ]
  [ "$(git branch --show-current)" = feat ]
  grep -q modified tracked.txt
  [ -f untracked.txt ]
  [ -z "$(git stash list)" ]
  grep -q "STASH | stashed local changes" "$GSWEEP_LOG"
  grep -q "STASH | restored stashed changes" "$GSWEEP_LOG"
}

@test "leaves changes in the stash when the pull is not a fast-forward" {
  git commit -q --allow-empty -m local-only
  git clone -q "$ORIGIN" "$BATS_TEST_TMPDIR/other" 2>/dev/null
  git -C "$BATS_TEST_TMPDIR/other" commit -q --allow-empty -m remote-only
  git -C "$BATS_TEST_TMPDIR/other" push -q origin main
  echo fresh > untracked.txt
  run bash "$GSWEEP_SH"
  [ "$status" -ne 0 ]
  [[ "$output" == *"git stash pop"* ]]
  [ -n "$(git stash list)" ]
}

@test "does not stash when the tree is clean" {
  run bash "$GSWEEP_SH"
  [ "$status" -eq 0 ]
  [ -z "$(git stash list)" ]
  ! grep -q STASH "$GSWEEP_LOG"
}

setup_claude_stub() {
  export GSWEEP_CLAUDE="$BATS_TEST_TMPDIR/claude-stub"
  printf '#!/bin/sh\npwd > "%s/claude.pwd"\necho "$*" > "%s/claude.args"\n' "$BATS_TEST_TMPDIR" "$BATS_TEST_TMPDIR" > "$GSWEEP_CLAUDE"
  chmod +x "$GSWEEP_CLAUDE"
}

WT_ROOT() { echo "$BATS_TEST_TMPDIR/work.worktrees"; }

@test "gsweep with no arguments still runs the update" {
  pushed_branch feat
  remote_delete feat
  run bash "$GSWEEP_SH"
  [ "$status" -eq 0 ]
  run branch_exists feat
  [ "$status" -ne 0 ]
}

@test "new creates a worktree branched off main without tracking" {
  git commit -q --allow-empty -m second
  git push -q
  run bash "$GSWEEP_SH" new feat --no-claude
  [ "$status" -eq 0 ]
  [ -d "$(WT_ROOT)/feat" ]
  [ "$(git rev-parse feat)" = "$(git rev-parse origin/main)" ]
  [ -z "$(git config --get branch.feat.merge)" ]
}

@test "new branches off master when main does not exist" {
  rm -rf "$ORIGIN" "$WORK"
  init_repo master
  run bash "$GSWEEP_SH" new feat --no-claude
  [ "$status" -eq 0 ]
  [ "$(git rev-parse feat)" = "$(git rev-parse origin/master)" ]
}

@test "new branches off the base given with --from" {
  pushed_branch develop
  git switch -q develop
  git commit -q --allow-empty -m dev-only
  git push -q
  git switch -q main
  run bash "$GSWEEP_SH" new feat --from develop --no-claude
  [ "$status" -eq 0 ]
  [ "$(git rev-parse feat)" = "$(git rev-parse origin/develop)" ]
}

@test "new reads the base from .gsweep" {
  pushed_branch develop
  printf 'base: develop\n' > .gsweep
  run bash "$GSWEEP_SH" new feat --no-claude
  [ "$status" -eq 0 ]
  [ "$(git rev-parse feat)" = "$(git rev-parse origin/develop)" ]
}

@test "new fails when the base does not exist" {
  run bash "$GSWEEP_SH" new feat --from nope --no-claude
  [ "$status" -ne 0 ]
  run branch_exists feat
  [ "$status" -ne 0 ]
}

@test "new fetches so the base is current" {
  git clone -q "$ORIGIN" "$BATS_TEST_TMPDIR/other" 2>/dev/null
  git -C "$BATS_TEST_TMPDIR/other" commit -q --allow-empty -m upstream
  git -C "$BATS_TEST_TMPDIR/other" push -q origin main
  run bash "$GSWEEP_SH" new feat --no-claude
  [ "$status" -eq 0 ]
  [ "$(git rev-parse feat)" = "$(git -C "$BATS_TEST_TMPDIR/other" rev-parse HEAD)" ]
}

@test "new checks out an existing remote branch with tracking" {
  pushed_branch feat
  git branch -q -D feat
  run bash "$GSWEEP_SH" new feat --no-claude
  [ "$status" -eq 0 ]
  [ "$(git -C "$(WT_ROOT)/feat" rev-parse --abbrev-ref feat@{upstream})" = origin/feat ]
}

@test "new replaces slashes in the directory name" {
  run bash "$GSWEEP_SH" new feature/login --no-claude
  [ "$status" -eq 0 ]
  [ -d "$(WT_ROOT)/feature-login" ]
  branch_exists feature/login
}

@test "new honors dir from .gsweep" {
  printf 'dir: .trees\n' > .gsweep
  run bash "$GSWEEP_SH" new feat --no-claude
  [ "$status" -eq 0 ]
  [ -d "$WORK/.trees/feat" ]
}

@test "new copies ignored env files and nested ones" {
  printf '.env\n.env.*\n.gsweep\n' > .gitignore
  git add .gitignore
  git commit -q -m ignore
  git push -q
  mkdir -p packages/a
  echo root > .env
  echo nested > packages/a/.env.local
  echo noise > other.txt
  run bash "$GSWEEP_SH" new feat --no-claude
  [ "$status" -eq 0 ]
  [ "$(cat "$(WT_ROOT)/feat/.env")" = root ]
  [ "$(cat "$(WT_ROOT)/feat/packages/a/.env.local")" = nested ]
  [ ! -e "$(WT_ROOT)/feat/other.txt" ]
}

@test "new copy lines in .gsweep replace the defaults" {
  printf '.env\nsecrets/*.key\n' > .gitignore
  mkdir secrets
  echo k > secrets/a.key
  echo e > .env
  printf 'copy: secrets/*.key\n' > .gsweep
  git add .gitignore
  git commit -q -m ignore
  git push -q
  run bash "$GSWEEP_SH" new feat --no-claude
  [ "$status" -eq 0 ]
  [ -f "$(WT_ROOT)/feat/secrets/a.key" ]
  [ ! -e "$(WT_ROOT)/feat/.env" ]
}

@test "new runs install and post lines from .gsweep in the worktree" {
  printf 'install: pwd > installed.txt\npost: echo done > post.txt\n' > .gsweep
  git add .gsweep
  git commit -q -m cfg
  git push -q
  run bash "$GSWEEP_SH" new feat --no-claude
  [ "$status" -eq 0 ]
  [ -f "$(WT_ROOT)/feat/installed.txt" ]
  [ -f "$(WT_ROOT)/feat/post.txt" ]
}

@test "new detects the package manager from the lockfile" {
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  printf '#!/bin/sh\npwd > "%s/pnpm.pwd"\n' "$BATS_TEST_TMPDIR" > "$BATS_TEST_TMPDIR/bin/pnpm"
  chmod +x "$BATS_TEST_TMPDIR/bin/pnpm"
  echo '{}' > package.json
  : > pnpm-lock.yaml
  git add .
  git commit -q -m pkg
  git push -q
  PATH="$BATS_TEST_TMPDIR/bin:$PATH" run bash "$GSWEEP_SH" new feat --no-claude
  [ "$status" -eq 0 ]
  [ -f "$BATS_TEST_TMPDIR/pnpm.pwd" ]
  grep -q "feat" "$BATS_TEST_TMPDIR/pnpm.pwd"
}

@test "new skips install with --no-install" {
  printf 'install: touch installed.txt\n' > .gsweep
  git add .gsweep
  git commit -q -m cfg
  git push -q
  run bash "$GSWEEP_SH" new feat --no-claude --no-install
  [ "$status" -eq 0 ]
  [ ! -e "$(WT_ROOT)/feat/installed.txt" ]
}

@test "new continues when an install command fails" {
  printf 'install: false\npost: touch after.txt\n' > .gsweep
  git add .gsweep
  git commit -q -m cfg
  git push -q
  run bash "$GSWEEP_SH" new feat --no-claude
  [ "$status" -eq 0 ]
  [ -f "$(WT_ROOT)/feat/after.txt" ]
  grep -q "ERROR | 'false' failed" "$GSWEEP_LOG"
}

@test "new launches claude from inside the worktree" {
  setup_claude_stub
  run bash "$GSWEEP_SH" new feat
  [ "$status" -eq 0 ]
  grep -q "work.worktrees/feat" "$BATS_TEST_TMPDIR/claude.pwd"
  [ "$(cat "$BATS_TEST_TMPDIR/claude.args")" = "" ]
}

@test "new --danger launches claude skipping permissions" {
  setup_claude_stub
  run bash "$GSWEEP_SH" new feat --danger
  [ "$status" -eq 0 ]
  [ "$(cat "$BATS_TEST_TMPDIR/claude.args")" = "--dangerously-skip-permissions" ]
}

@test "new --danger logs the launch" {
  setup_claude_stub
  run bash "$GSWEEP_SH" new feat --danger
  [ "$status" -eq 0 ]
  grep -q "DANGR | launched .* with --dangerously-skip-permissions" "$GSWEEP_LOG"
}

@test "new --danger applies when reopening an existing worktree" {
  setup_claude_stub
  bash "$GSWEEP_SH" new feat --no-claude
  run bash "$GSWEEP_SH" new feat --danger
  [ "$status" -eq 0 ]
  [ "$(cat "$BATS_TEST_TMPDIR/claude.args")" = "--dangerously-skip-permissions" ]
}

@test "new rejects --danger with --no-claude" {
  setup_claude_stub
  run bash "$GSWEEP_SH" new feat --no-claude --danger
  [ "$status" -ne 0 ]
  [ ! -e "$BATS_TEST_TMPDIR/claude.args" ]
  run branch_exists feat
  [ "$status" -ne 0 ]
}

@test "new rejects -danger and --DANGER" {
  run bash "$GSWEEP_SH" new feat -danger
  [ "$status" -ne 0 ]
  run bash "$GSWEEP_SH" new feat --DANGER
  [ "$status" -ne 0 ]
}

@test "new reuses an existing worktree without reinstalling" {
  setup_claude_stub
  printf 'post: echo x >> count.txt\n' > .gsweep
  git add .gsweep
  git commit -q -m cfg
  git push -q
  bash "$GSWEEP_SH" new feat --no-claude
  run bash "$GSWEEP_SH" new feat
  [ "$status" -eq 0 ]
  [ "$(wc -l < "$(WT_ROOT)/feat/count.txt" | tr -d ' ')" = 1 ]
  [ -f "$BATS_TEST_TMPDIR/claude.pwd" ]
}

@test "new run from inside a worktree places the new one beside the main checkout" {
  bash "$GSWEEP_SH" new one --no-claude
  cd "$(WT_ROOT)/one"
  run bash "$GSWEEP_SH" new two --no-claude
  [ "$status" -eq 0 ]
  [ -d "$(WT_ROOT)/two" ]
}

@test "new rejects a missing branch name and unknown options" {
  run bash "$GSWEEP_SH" new
  [ "$status" -ne 0 ]
  run bash "$GSWEEP_SH" new feat --bogus
  [ "$status" -ne 0 ]
}

@test "new logs the worktree creation" {
  run bash "$GSWEEP_SH" new feat --no-claude
  [ "$status" -eq 0 ]
  grep -q "WORKT | created .*feat' for 'feat' from origin/main" "$GSWEEP_LOG"
}

@test "gsweep fails outside a git repository" {
  mkdir "$BATS_TEST_TMPDIR/nogit"
  cd "$BATS_TEST_TMPDIR/nogit"
  GIT_CEILING_DIRECTORIES="$BATS_TEST_TMPDIR" run bash "$GSWEEP_SH"
  [ "$status" -ne 0 ]
  [[ "$output" == *"Not inside a git repository"* ]]
}

@test "stays on the default branch when the starting branch was deleted" {
  pushed_branch stale
  git switch -q stale
  remote_delete stale
  run bash "$GSWEEP_SH"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Branch 'stale' was removed"* ]]
  [ "$(git branch --show-current)" = main ]
  ! branch_exists stale
}

@test "keeps a gone branch whose worktree has uncommitted files" {
  pushed_branch feat
  git worktree add -q "$BATS_TEST_TMPDIR/wt" feat
  remote_delete feat
  echo precious > "$BATS_TEST_TMPDIR/wt/notes.txt"
  run bash "$GSWEEP_SH"
  [ "$status" -eq 0 ]
  [ -f "$BATS_TEST_TMPDIR/wt/notes.txt" ]
  branch_exists feat
  grep -q "SKIP" "$GSWEEP_LOG"
}

@test "new branches off the default branch named by origin HEAD" {
  pushed_branch develop
  git -C "$ORIGIN" symbolic-ref HEAD refs/heads/develop
  git remote set-head origin -a >/dev/null
  run bash "$GSWEEP_SH" new feat --no-claude
  [ "$status" -eq 0 ]
  [ "$(git rev-parse feat)" = "$(git rev-parse origin/develop)" ]
}

@test "new reuses an existing worktree when dir in .gsweep is relative" {
  printf 'dir: ../trees\n' > .gsweep
  run bash "$GSWEEP_SH" new feat --no-claude
  [ "$status" -eq 0 ]
  [ -d "$BATS_TEST_TMPDIR/trees/feat" ]
  run bash "$GSWEEP_SH" new feat --no-claude
  [ "$status" -eq 0 ]
  [[ "$output" == *"Worktree already exists"* ]]
}

@test "new copies files from a fully ignored directory" {
  printf 'config/credentials/\n' > .gitignore
  git add .gitignore
  git commit -q -m ignore
  git push -q
  mkdir -p config/credentials
  echo key > config/credentials/prod.key
  run bash "$GSWEEP_SH" new feat --no-claude
  [ "$status" -eq 0 ]
  [ "$(cat "$(WT_ROOT)/feat/config/credentials/prod.key")" = key ]
}
