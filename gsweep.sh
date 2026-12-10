#!/usr/bin/env bash
# gsweep: update the default branch and clean up stale local branches and worktrees.

_gsweep_log() {
  printf '%s | %s | %-5s | %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$repo" "$1" "$2" >> "$log_path"
}

_gsweep_step() {
  local color=${3:-36}
  if [ -t 1 ]; then
    printf '\033[%sm%s %s\033[0m\n' "$color" "$1" "$2"
  else
    printf '%s %s\n' "$1" "$2"
  fi
}

_gsweep_conf() {
  [ -f "$1" ] || return 0
  awk -v k="$2" '
    /^[[:space:]]*(#|$)/ { next }
    {
      i = index($0, ":")
      if (i == 0) next
      key = substr($0, 1, i - 1)
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", key)
      if (key != k) next
      val = substr($0, i + 1)
      sub(/^[[:space:]]+/, "", val)
      sub(/[[:space:]]+$/, "", val)
      print val
    }' "$1"
}

_gsweep_default_copy() {
  cat <<'EOT'
.env
.env.*
.envrc
.dev.vars
.dev.vars.*
.npmrc
.yarnrc.yml
appsettings.*.json
local.settings.json
secrets.json
terraform.tfvars
*.auto.tfvars
mise.local.toml
.mise.local.toml
docker-compose.override.yml
config/master.key
config/credentials/*.key
.claude/settings.local.json
CLAUDE.local.md
EOT
}

_gsweep_has() {
  printf '%s\n' "$1" | grep -Fxq "$2"
}

_gsweep_default_install() {
  local dir=$1 root_files
  root_files=$(ls -A "$dir")

  if _gsweep_has "$root_files" pnpm-lock.yaml; then echo "pnpm install"
  elif _gsweep_has "$root_files" bun.lock || _gsweep_has "$root_files" bun.lockb; then echo "bun install"
  elif _gsweep_has "$root_files" yarn.lock; then echo "yarn install"
  elif _gsweep_has "$root_files" package-lock.json; then echo "npm ci"
  elif _gsweep_has "$root_files" package.json; then echo "npm install"
  fi
  _gsweep_has "$root_files" uv.lock && echo "uv sync"
  _gsweep_has "$root_files" poetry.lock && echo "poetry install"
  _gsweep_has "$root_files" Pipfile.lock && echo "pipenv install"
  _gsweep_has "$root_files" go.mod && echo "go mod download"
  _gsweep_has "$root_files" Cargo.toml && echo "cargo fetch"
  _gsweep_has "$root_files" Gemfile && echo "bundle install"
  _gsweep_has "$root_files" composer.json && echo "composer install"
  _gsweep_has "$root_files" mix.exs && echo "mix deps.get"
  _gsweep_has "$root_files" pubspec.yaml && echo "dart pub get"

  local dotnet
  dotnet=$(printf '%s\n' "$root_files" | grep -E '\.(sln|slnx)$' | head -n1)
  [ -n "$dotnet" ] || dotnet=$(printf '%s\n' "$root_files" | grep -E '\.(csproj|fsproj)$' | head -n1)
  [ -z "$dotnet" ] || echo "dotnet restore $dotnet"
  return 0
}

_gsweep_copy_env() {
  local src=$1 dst=$2 cfg=$3 patterns files f name p copied=0
  local specs=()
  patterns=$(_gsweep_conf "$cfg" copy)
  [ -n "$patterns" ] || patterns=$(_gsweep_default_copy)

  while IFS= read -r p; do
    [ -n "$p" ] || continue
    specs+=("$p")
    case $p in */*) ;; *) specs+=("*/$p") ;; esac
  done <<EOT
$patterns
EOT

  files=$({
    git -C "$src" -c core.quotepath=off ls-files --others --ignored --exclude-standard -- "${specs[@]}"
    git -C "$src" -c core.quotepath=off ls-files --others --exclude-standard -- "${specs[@]}"
  } | sort -u)

  while IFS= read -r f; do
    [ -n "$f" ] || continue
    name=${f##*/}
    while IFS= read -r p; do
      [ -n "$p" ] || continue
      case $p in
        */*) [[ $f == $p ]] || continue ;;
        *) [[ $name == $p ]] || continue ;;
      esac
      mkdir -p "$dst/$(dirname "$f")"
      cp -p "$src/$f" "$dst/$f"
      _gsweep_log COPY "copied '$f'"
      copied=$((copied + 1))
      break
    done <<EOT
$patterns
EOT
  done <<EOT
$files
EOT

  if [ "$copied" -gt 0 ]; then _gsweep_step "📋" "Copied $copied local file(s)" 33; fi
}

_gsweep_run_setup() {
  local wt=$1 cfg=$2 cmds posts cmd tool configured=0
  cmds=$(_gsweep_conf "$cfg" install)
  if [ -n "$cmds" ]; then configured=1; else cmds=$(_gsweep_default_install "$wt"); fi
  posts=$(_gsweep_conf "$cfg" post)
  [ -z "$posts" ] || cmds=$(printf '%s\n%s' "$cmds" "$posts")

  while IFS= read -r cmd; do
    [ -n "$cmd" ] || continue
    tool=${cmd%% *}
    if ! command -v "$tool" >/dev/null 2>&1; then
      _gsweep_step "⚠️ " "Skipped '$cmd': $tool not found" 31
      _gsweep_log SKIP "'$cmd' skipped, $tool not found"
      continue
    fi
    _gsweep_step "🔧" "$cmd" 33
    if ( cd "$wt" && eval "$cmd" ); then
      _gsweep_log SETUP "ran '$cmd'"
    else
      _gsweep_step "⚠️ " "Failed: $cmd" 31
      _gsweep_log ERROR "'$cmd' failed"
    fi
  done <<EOT
$cmds
EOT
  return 0
}

_gsweep_resolve_base() {
  local base=$1
  if git show-ref --verify --quiet "refs/remotes/origin/$base"; then echo "origin/$base"
  elif git show-ref --verify --quiet "refs/heads/$base"; then echo "$base"
  elif git rev-parse --verify --quiet "$base^{commit}" >/dev/null; then echo "$base"
  else return 1
  fi
}

_gsweep_default_branch() {
  local ref b
  ref=$(git symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null)
  if [ -n "$ref" ]; then echo "${ref#origin/}"; return 0; fi
  for b in main master; do
    if git show-ref --verify --quiet "refs/heads/$b" || git show-ref --verify --quiet "refs/remotes/origin/$b"; then
      echo "$b"
      return 0
    fi
  done
  echo master
}

_gsweep_restore() {
  [ "$1" -eq 1 ] || return 0
  if git stash pop --quiet; then
    _gsweep_step "📦" "Restored stashed changes" 33
    _gsweep_log STASH "restored stashed changes"
  else
    _gsweep_step "⚠️ " "Stash pop failed. Changes remain in the stash. Resolve with: git stash pop" 31
    _gsweep_log ERROR "stash pop failed, changes remain in stash"
  fi
}

_gsweep_new() {
  local log_path="${GSWEEP_LOG:-$HOME/.gsweep.log}"
  local repo main_root cfg branch="" from="" run_claude=1 danger=0 run_install=1
  local base ref wt_root wt dir_name claude_cmd

  repo=$(git rev-parse --show-toplevel 2>/dev/null) || { echo "Not inside a git repository." >&2; return 1; }

  while [ $# -gt 0 ]; do
    case $1 in
      --from) [ $# -ge 2 ] || { echo "--from needs a branch." >&2; return 1; }; from=$2; shift 2 ;;
      --no-claude) run_claude=0; shift ;;
      --danger) danger=1; shift ;;
      --no-install) run_install=0; shift ;;
      -*) echo "Unknown option: $1" >&2; return 1 ;;
      *)
        [ -z "$branch" ] || { echo "Unexpected argument: $1" >&2; return 1; }
        branch=$1; shift ;;
    esac
  done
  [ -n "$branch" ] || { echo "Usage: gsweep new <branch> [--from <base>] [--no-claude] [--danger] [--no-install]" >&2; return 1; }
  [ "$run_claude" -eq 1 ] || [ "$danger" -eq 0 ] || { echo "--danger cannot be used with --no-claude." >&2; return 1; }
  git check-ref-format --branch "$branch" >/dev/null 2>&1 || { echo "Invalid branch name: $branch" >&2; return 1; }

  cfg="$repo/.gsweep"
  main_root=$(git worktree list --porcelain | awk 'NR == 1 { sub(/^worktree /, ""); print; exit }')
  wt_root=$(_gsweep_conf "$cfg" dir | head -n1)
  case $wt_root in
    "") wt_root="$(dirname "$main_root")/$(basename "$main_root").worktrees" ;;
    /*|[A-Za-z]:*) ;;
    *)
      wt_root="$main_root/$wt_root"
      mkdir -p "$wt_root" && wt_root=$(cd "$wt_root" && { pwd -W 2>/dev/null || pwd -P; })
      ;;
  esac
  dir_name=${branch//\//-}
  wt="$wt_root/$dir_name"

  _gsweep_log START "gsweep new '$branch'"

  _gsweep_step "📡" "Fetching and pruning remotes"
  if git fetch --prune; then
    _gsweep_log INFO "fetch --prune ok"
  else
    _gsweep_step "⚠️ " "Fetch failed. Using local refs." 31
    _gsweep_log ERROR "fetch failed"
  fi

  if git worktree list --porcelain | grep -Fxq "worktree $wt"; then
    _gsweep_step "🌳" "Worktree already exists: $wt" 33
  else
    if [ -e "$wt" ]; then
      echo "Path exists and is not a worktree: $wt" >&2
      _gsweep_log ERROR "path exists: $wt"
      return 1
    fi

    if git show-ref --verify --quiet "refs/heads/$branch"; then
      [ -z "$from" ] || _gsweep_step "⚠️ " "Branch '$branch' exists. Ignoring --from." 31
      _gsweep_step "🌿" "Adding worktree for existing branch $branch" 32
      git worktree add --quiet "$wt" "$branch" || { _gsweep_log ERROR "worktree add failed"; return 1; }
      ref="$branch"
    elif git show-ref --verify --quiet "refs/remotes/origin/$branch"; then
      [ -z "$from" ] || _gsweep_step "⚠️ " "Branch '$branch' exists on origin. Ignoring --from." 31
      _gsweep_step "🌿" "Adding worktree tracking origin/$branch" 32
      git worktree add --quiet --track -b "$branch" "$wt" "origin/$branch" || { _gsweep_log ERROR "worktree add failed"; return 1; }
      ref="origin/$branch"
    else
      base=${from:-$(_gsweep_conf "$cfg" base | head -n1)}
      [ -n "$base" ] || base=$(_gsweep_default_branch)
      ref=$(_gsweep_resolve_base "$base") || { echo "Base '$base' not found." >&2; _gsweep_log ERROR "base '$base' not found"; return 1; }
      _gsweep_step "🌿" "Creating $branch from $ref" 32
      git worktree add --quiet --no-track -b "$branch" "$wt" "$ref" || { _gsweep_log ERROR "worktree add failed"; return 1; }
    fi
    _gsweep_log WORKT "created '$wt' for '$branch' from $ref"

    _gsweep_copy_env "$repo" "$wt" "$cfg"
    [ "$run_install" -eq 0 ] || _gsweep_run_setup "$wt" "$cfg"
  fi

  cd "$wt" || return 1
  _gsweep_log DONE "ready at '$wt'"
  _gsweep_step "🏁" "Ready: $wt" 35

  [ "$run_claude" -eq 1 ] || return 0
  claude_cmd=${GSWEEP_CLAUDE:-claude}
  if ! command -v "$claude_cmd" >/dev/null 2>&1; then
    _gsweep_step "⚠️ " "$claude_cmd not found. Staying in the worktree." 31
    return 0
  fi
  set --
  if [ "$danger" -eq 1 ]; then
    set -- --dangerously-skip-permissions
    _gsweep_log DANGR "launched '$claude_cmd' with --dangerously-skip-permissions in '$wt'"
    _gsweep_step "🚀" "Starting $claude_cmd $1" 31
  else
    _gsweep_step "🚀" "Starting $claude_cmd" 36
  fi
  "$claude_cmd" "$@"
}

_gsweep_update() {
  local log_path="${GSWEEP_LOG:-$HOME/.gsweep.log}"
  local repo start cur default
  local branches=0 worktrees=0 skipped=0 stashed=0

  repo=$(git rev-parse --show-toplevel 2>/dev/null) || { echo "Not inside a git repository." >&2; return 1; }
  start=$SECONDS

  _gsweep_log START "gsweep invoked"
  cur=$(git branch --show-current 2>/dev/null)

  default=$(_gsweep_default_branch)

  _gsweep_step "📡" "Fetching and pruning remotes"
  git fetch --prune || { _gsweep_log ERROR "fetch failed"; return 1; }
  _gsweep_log INFO "fetch --prune ok"

  if [ -n "$(git status --porcelain)" ]; then
    _gsweep_step "📦" "Stashing local changes" 33
    if git stash push --include-untracked --quiet -m "gsweep autostash"; then
      stashed=1
      _gsweep_log STASH "stashed local changes"
    else
      _gsweep_log ERROR "stash failed"
      return 1
    fi
  fi

  if git show-ref --verify --quiet "refs/heads/$default"; then
    git switch "$default" || { _gsweep_log ERROR "switch to $default failed"; _gsweep_restore "$stashed"; return 1; }
  else
    git switch -c "$default" --track "origin/$default" || { _gsweep_log ERROR "create $default failed"; _gsweep_restore "$stashed"; return 1; }
  fi
  _gsweep_log INFO "on $default (started on '$cur')"

  _gsweep_step "⬇️ " "Pulling $default"
  if ! git pull --ff-only; then
    echo "Pull failed (non-ff). Try: git fetch; git rebase origin/$default"
    [ "$stashed" -eq 1 ] && echo "Local changes are in the stash. Restore with: git stash pop"
    _gsweep_log ERROR "pull --ff-only failed on $default"
    return 1
  fi
  _gsweep_log INFO "pull --ff-only ok"

  local stale
  stale=$(git for-each-ref --format='%(refname:short)|%(upstream:track)|%(worktreepath)' refs/heads |
    awk -F'|' '$2 == "[gone]"')

  local total=0
  if [ -n "$stale" ]; then total=$(printf '%s\n' "$stale" | wc -l | tr -d ' '); fi

  if [ "$total" -eq 0 ]; then
    _gsweep_step "✨" "No stale branches. Already tidy." 32
  else
    _gsweep_step "🧹" "Sweeping $total stale branch(es)"
  fi

  local i=0 name worktree sha t0
  while IFS='|' read -r name _ worktree; do
    [ -z "$name" ] && continue
    i=$((i + 1))

    if [ -n "$worktree" ]; then
      _gsweep_step "🌳" "[$i/$total] Removing worktree $worktree" 33
      t0=$SECONDS
      if ! git worktree remove "$worktree" 2>/dev/null; then
        if [ -e "$worktree" ]; then
          _gsweep_step "🔒" "Skipped '$name': $worktree has uncommitted changes or is locked" 31
          _gsweep_log SKIP "branch '$name' worktree '$worktree' dirty or locked"
          skipped=$((skipped + 1))
          continue
        fi
        git worktree prune
      fi
      _gsweep_log WORKT "removed '$worktree' in $((SECONDS - t0))s"
      worktrees=$((worktrees + 1))
    fi

    sha=$(git rev-parse --short "$name")
    if git branch -D "$name" >/dev/null; then
      _gsweep_step "🗑️ " "[$i/$total] Deleted branch $name (was $sha)" 32
      _gsweep_log BRNCH "deleted '$name' (was $sha)"
      branches=$((branches + 1))
    else
      _gsweep_log ERROR "branch -D '$name' failed"
      skipped=$((skipped + 1))
    fi
  done <<EOT
$stale
EOT

  if [ -z "$cur" ]; then
    echo "Was on a detached HEAD. Staying on '$default'."
  elif git show-ref --verify --quiet "refs/heads/$cur"; then
    git switch "$cur" >/dev/null
  else
    echo "Branch '$cur' was removed. Staying on '$default'."
  fi
  _gsweep_restore "$stashed"

  local summary="$branches branch(es), $worktrees worktree(s) removed, $skipped skipped in $((SECONDS - start))s"
  _gsweep_log DONE "$summary"
  _gsweep_step "🏁" "$summary" 35
}


gsweep() {
  case "${1:-}" in
    "") _gsweep_update ;;
    new) shift; _gsweep_new "$@" ;;
    *) echo "Usage: gsweep | gsweep new <branch> [--from <base>] [--no-claude] [--danger] [--no-install]" >&2; return 1 ;;
  esac
}

if [ "${BASH_SOURCE[0]:-$0}" = "$0" ]; then
  gsweep "$@"
fi
