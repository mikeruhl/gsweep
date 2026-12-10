# gsweep

Update the default branch and clean up what the remote already deleted.

`gsweep` does the following in the current repository:

1. `git fetch --prune`
2. Stashes uncommitted changes, including untracked files, if any
3. Switches to `main` (or `master`) and runs `git pull --ff-only`
4. Force-deletes local branches whose upstream is `[gone]`
5. Force-removes any worktree those branches are checked out in
6. Switches back to the branch you started on and pops the stash
7. Appends an audit entry for every action to `~/.gsweep.log`

## Warnings

- If the pull is not a fast-forward, gsweep stops and leaves your changes in the stash. Run `git stash pop` to restore them. If the final pop conflicts, the stash is kept.
- Deletion uses `git branch -D` and `git worktree remove --force`. Unpushed commits on a gone branch and uncommitted changes in its worktree are discarded.
- Only branches with a configured upstream whose remote ref was deleted are touched. Branches with no upstream are never deleted. Push with `git push -u` so merged branches become `[gone]`.
- Every deleted branch is logged with its short SHA. Recover with `git branch <name> <sha>` while the commit is still reachable.
- `gsweep new --danger` starts Claude with `--dangerously-skip-permissions`, so it runs tools without asking. Each such launch is logged as `DANGR`.

## gsweep new

Start a feature branch in its own worktree and launch Claude there:

```
gsweep new <branch> [--from <base>] [--no-claude] [--danger] [--no-install]
```

1. `git fetch --prune`
2. Creates `<branch>` in a worktree at `../<repo>.worktrees/<branch>` (slashes in the branch name become `-`)
3. Branches off `origin/main` (or `origin/master`), or `--from <base>`. The new branch has no upstream. `git push -u` sets it.
4. Copies untracked and git-ignored local files, such as `.env`, from the current checkout
5. Installs dependencies
6. `cd`s into the worktree and starts `claude` (set `GSWEEP_CLAUDE` to use another command). `--danger` passes `--dangerously-skip-permissions` to that command, so a custom `GSWEEP_CLAUDE` must accept the flag. `--danger` cannot be combined with `--no-claude`.

An existing local or remote branch is checked out instead of created. Running `gsweep new` for an existing worktree skips steps 4 and 5 and reopens it. Your current checkout is never touched.

### Local files copied by default

Matched by file name at any depth. A pattern with a `/` matches the full path from the repo root.

`.env`, `.env.*`, `.envrc`, `.dev.vars`, `.dev.vars.*`, `.npmrc`, `.yarnrc.yml`, `appsettings.*.json`, `local.settings.json`, `secrets.json`, `terraform.tfvars`, `*.auto.tfvars`, `mise.local.toml`, `.mise.local.toml`, `docker-compose.override.yml`, `config/master.key`, `config/credentials/*.key`, `.claude/settings.local.json`, `CLAUDE.local.md`

Only files that are untracked or git-ignored are copied. Tracked files come with the checkout. Ignored directories such as `node_modules` are not searched.

### Dependencies installed by default

Detected from files in the worktree root. A missing tool is skipped with a warning. A failing command is logged and does not stop the rest.

| File | Command |
|---|---|
| `pnpm-lock.yaml` | `pnpm install` |
| `bun.lock`, `bun.lockb` | `bun install` |
| `yarn.lock` | `yarn install` |
| `package-lock.json` | `npm ci` |
| `package.json` only | `npm install` |
| `uv.lock` | `uv sync` |
| `poetry.lock` | `poetry install` |
| `Pipfile.lock` | `pipenv install` |
| `go.mod` | `go mod download` |
| `Cargo.toml` | `cargo fetch` |
| `Gemfile` | `bundle install` |
| `composer.json` | `composer install` |
| `mix.exs` | `mix deps.get` |
| `pubspec.yaml` | `dart pub get` |
| `*.sln`, `*.slnx`, `*.csproj`, `*.fsproj` | `dotnet restore <file>` |

The JavaScript rows are exclusive, first match wins. The others are independent.

### Per-repo config: `.gsweep`

Commit a `.gsweep` file at the repo root to override the defaults. It is read from the checkout you run `gsweep new` in. One `key: value` per line. Blank lines and lines starting with `#` are ignored.

| Key | Meaning | Repeatable |
|---|---|---|
| `base` | Branch to branch off by default | no |
| `dir` | Worktree parent directory. Relative paths resolve against the main checkout. | no |
| `copy` | File pattern to copy. Any `copy` line replaces the default list. | yes |
| `install` | Command to run in the worktree. Any `install` line replaces auto-detection. | yes |
| `post` | Command to run after install. Added to either source. | yes |

`install` and `post` run through the shell in the worktree root, so `cd web && pnpm i` works. Keep commands portable if the team uses both Windows and Unix. Do not put secrets in `.gsweep`. `install` and `post` commands run without a prompt, so read the `.gsweep` of any repo you did not write before running `gsweep new` in it.

```
base: develop
copy: .env
copy: apps/*/.env.local
install: pnpm install
post: pnpm prisma generate
```

### Generate `.gsweep` with Claude

Paste this into Claude Code from the repo root:

```
Inspect this repository and create a .gsweep file at the root for the gsweep tool.
Format: one "key: value" per line. Keys: base, dir, copy, install, post. Lines starting with # are comments.
- base: the branch feature work should start from, if not main or master.
- copy: one line per git-ignored or untracked local file a fresh worktree needs to run the project
  (env files, local settings, API keys, certificates). Check .gitignore and the files that exist on disk.
  Patterns without "/" match the file name at any depth. Patterns with "/" match the path from the repo root.
  Do not list files that are tracked. Never print or copy secret values into .gsweep.
- install: the commands that install dependencies, including every subproject in a monorepo,
  for example "cd web && pnpm install".
- post: anything else needed before work starts, such as code generation or a database migration.
Look at CI config, the README, package scripts and lockfiles to decide. Use commands that run on both
Windows PowerShell 7 and bash. Show me the file and explain each line before saving it.
```

## Requirements

- Git 2.36 or newer (`%(worktreepath)` in `git for-each-ref`)
- Windows: PowerShell 7+
- Unix, Linux, macOS: bash 3.2+ or zsh

## Install on Windows (PowerShell)

```powershell
git clone https://github.com/mikeruhl/gsweep.git $HOME\gsweep
Add-Content $PROFILE '. "$HOME\gsweep\gsweep.ps1"'
. $PROFILE
```

If `$PROFILE` does not exist yet, create it first:

```powershell
New-Item -ItemType File -Force $PROFILE
```

## Install on Linux, macOS, Unix (bash or zsh)

```sh
git clone https://github.com/mikeruhl/gsweep.git ~/.gsweep
echo 'source ~/.gsweep/gsweep.sh' >> ~/.bashrc    # zsh: ~/.zshrc
source ~/.bashrc
```

The shell sources the file from the clone, so `git -C ~/.gsweep pull` updates the command everywhere. That also means every pull runs new, unreviewed code in your shell. Review before updating:

```sh
git -C ~/.gsweep fetch
git -C ~/.gsweep diff HEAD origin/main
git -C ~/.gsweep merge --ff-only origin/main
```

To pin a version instead, check out a commit or tag and update it by hand:

```sh
git -C ~/.gsweep checkout <commit-or-tag>
```

`gsweep.sh` also runs as a standalone script, for example through a symlink on `PATH` (`ln -s ~/.gsweep/gsweep.sh ~/.local/bin/gsweep`). The symlink has the same update behavior as sourcing. A script cannot change the calling shell's directory, so `gsweep new` run this way creates the worktree but stays in the current directory. Source the file for the full behavior.

## Usage

Run inside any git repository:

```sh
gsweep
```

Sample output:

```
📡 Fetching and pruning remotes
⬇️  Pulling main
🧹 Sweeping 2 stale branch(es)
🌳 [1/2] Removing worktree /home/me/repos/app-feature
🗑️  [1/2] Deleted branch feature/login (was a1b2c3d)
🗑️  [2/2] Deleted branch fix/typo (was 9f8e7d6)
🏁 2 branch(es), 1 worktree(s) removed, 0 skipped in 3s
```

## Audit log

Default location: `~/.gsweep.log` (`%USERPROFILE%\.gsweep.log` on Windows). Set the `GSWEEP_LOG` environment variable to change it.

```
2026-12-09 14:02:11 | /home/me/repos/app | BRNCH | deleted 'feature/login' (was a1b2c3d)
```

Levels: `START`, `INFO`, `STASH`, `WORKT`, `BRNCH`, `COPY`, `SETUP`, `SKIP`, `ERROR`, `DONE`. The log is never rotated.

## Update

Review the incoming changes first (see the install section), then fast-forward:

```sh
git -C ~/.gsweep fetch
git -C ~/.gsweep diff HEAD origin/main
git -C ~/.gsweep merge --ff-only origin/main    # Windows: git -C $HOME\gsweep ...
```

## Tests

Integration tests build a throwaway bare origin and clone, run `gsweep`, and assert on repo state.

```sh
bats tests/gsweep.bats                       # bash (bats-core)
```
```powershell
Invoke-Pester -Path tests/gsweep.Tests.ps1   # PowerShell (Pester 5+)
```

CI runs bats on Ubuntu, macOS and Windows, and Pester on Windows.

## License

MIT
