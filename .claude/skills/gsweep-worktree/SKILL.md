---
name: gsweep-worktree
description: Create, open, and remove git worktrees with gsweep so they live in the gsweep worktree folder (<repo>.worktrees/<branch> or the .gsweep dir) instead of .claude/worktrees. Use when a task needs a separate checkout, a new feature branch, parallel agents that each need an isolated worktree, or repo cleanup of merged branches and stale worktrees. Do not use EnterWorktree or git worktree add directly.
---

# gsweep worktrees

Manage worktrees with `gsweep`. Never use `EnterWorktree`, `claude --worktree`, a bare `git worktree add`, or subagent `isolation: "worktree"`. Those place the checkout in `.claude/worktrees` and skip gsweep's file copy, dependency install, and audit log.

## Invoking gsweep

Try `gsweep` first. If it is not a known command, the Bash tool did not source the profile. Run the script directly:

```sh
bash ~/.gsweep/gsweep.sh <args>
```

If gsweep was installed elsewhere, ask the user for the `gsweep.sh` path. A standalone run cannot change the shell directory.

## Create or open

Run from a checkout or worktree of the target repo. `.gsweep` and the local files to copy are read from the directory you run it in, so prefer the main checkout:

```sh
gsweep new <branch> --no-claude [--from <base>] [--no-install]
```

- Always pass `--no-claude`. Without it gsweep starts an interactive Claude inside the Bash tool and blocks.
- Never pass `--danger`.
- Existing local or remote branch: checked out, `--from` ignored.
- Existing worktree: reused, copy and install skipped.
- Branch already checked out in another worktree (including the main checkout): `git worktree add` fails and gsweep returns 1. Do not retry or force. Use that worktree or pick another branch.
- `install` and `post` lines in `.gsweep` run through the shell with no prompt. Read `.gsweep` in any repo Claude did not write before running, or pass `--no-install`.
- New branch: created from `origin/<default>`, or `--from`, or `base` in `.gsweep`. No upstream until `git push -u`.

## Locate

| Condition | Path |
|---|---|
| default | `<main checkout parent>/<repo>.worktrees/<branch>` |
| `dir:` set in `.gsweep` | `<dir>/<branch>`, relative `dir` resolves against the main checkout |

Slashes in `<branch>` become `-` in the folder name. Confirm with `git worktree list --porcelain`.

## Work inside a worktree

1. Bash `cd` does not persist across calls. Use absolute paths or `git -C <worktree>` for every command.
2. Read and Edit tools take absolute paths under the worktree. Do not edit the original checkout.
3. Report the absolute worktree path to the user.

## Multiple agents

One worktree and one branch per agent. Never share a worktree between agents.

1. Orchestrator creates each worktree before spawning: `gsweep new <branch> --no-claude`. Run these sequentially. Parallel runs race on `git fetch` and the worktree registry.
2. Orchestrator passes each subagent its absolute worktree path and branch in the prompt. State that the agent must work only under that path and use `git -C <path>`.
3. Subagent commits on its branch. Push with `git push -u origin <branch>` when the work is to be reviewed or merged.
4. When an agent finishes and its work is pushed or merged, the orchestrator removes the worktree (see below). Create new worktrees as new work is assigned.
5. Branch names must be unique per agent, for example `<task>-<agent-purpose>`.

## Remove a finished worktree

Use when a specific agent's work is done. Verify first, then remove:

```sh
git -C <worktree> status --porcelain          # must be empty
git -C <worktree> log origin/<branch>..<branch> --oneline   # must be empty; an error means the branch was never pushed
git worktree remove <worktree>                # no --force
git branch -d <branch>                        # use -D only after confirming the work is merged or pushed
```

- Non-empty status, unpushed commits, or a `log` error (branch never pushed): stop. Commit or push first, or ask the user before discarding.
- Remove from the main checkout or another worktree, never from inside the one being removed.
- If the user wants the branch kept, skip `git branch -d`.

## Repo cleanup

`gsweep` with no arguments, run in the main checkout:

1. Fetches and prunes, stashes local changes, pulls the default branch with `--ff-only`.
2. Removes the worktrees of local branches whose upstream is `[gone]` (no `--force`, dirty or locked worktrees are skipped), then deletes those branches with `git branch -D`.
3. Restores the original branch and stash.

Before running it:

- Confirm no agent is active in a worktree whose branch was merged and deleted on the remote. gsweep deletes the branch even if it has unpushed commits, and removes the worktree if it is clean.
- Run it in the main checkout, not inside a worktree that may be removed.
- Branches without an upstream are never touched. Remove those with the per-worktree steps above.
- A failed fast-forward leaves gsweep on the default branch with changes in the stash. Switch back to the original branch, then run `git stash pop` (the stash is shared by all worktrees), and report it.

Report the summary line and any skipped branches. Every action is appended to `~/.gsweep.log` (or `GSWEEP_LOG`).
