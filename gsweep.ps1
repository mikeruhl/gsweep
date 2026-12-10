function Write-GsweepLog($level, $message) {
  "{0:yyyy-MM-dd HH:mm:ss} | {1} | {2,-5} | {3}" -f (Get-Date), $repo, $level, $message |
    Add-Content -LiteralPath $logPath
}

function Write-GsweepStep($icon, $message, $color = 'Cyan') {
  Write-Host "$icon $message" -ForegroundColor $color
}

function Get-GsweepConf($path, $key) {
  if (-not (Test-Path -LiteralPath $path)) { return @() }
  @(foreach ($line in Get-Content -LiteralPath $path) {
    if ($line -match '^\s*(#|$)') { continue }
    $i = $line.IndexOf(':')
    if ($i -lt 0) { continue }
    if ($line.Substring(0, $i).Trim() -eq $key) { $line.Substring($i + 1).Trim() }
  })
}

function Get-GsweepDefaultCopy {
  @(
    '.env', '.env.*', '.envrc', '.dev.vars', '.dev.vars.*', '.npmrc', '.yarnrc.yml',
    'appsettings.*.json', 'local.settings.json', 'secrets.json', 'terraform.tfvars', '*.auto.tfvars',
    'mise.local.toml', '.mise.local.toml', 'docker-compose.override.yml',
    'config/master.key', 'config/credentials/*.key',
    '.claude/settings.local.json', 'CLAUDE.local.md'
  )
}

function Get-GsweepDefaultInstall($dir) {
  $names = @(Get-ChildItem -LiteralPath $dir -Force -File | ForEach-Object Name)
  $has = { param($n) $names -contains $n }
  $cmds = @()
  if (& $has 'pnpm-lock.yaml') { $cmds += 'pnpm install' }
  elseif ((& $has 'bun.lock') -or (& $has 'bun.lockb')) { $cmds += 'bun install' }
  elseif (& $has 'yarn.lock') { $cmds += 'yarn install' }
  elseif (& $has 'package-lock.json') { $cmds += 'npm ci' }
  elseif (& $has 'package.json') { $cmds += 'npm install' }
  if (& $has 'uv.lock') { $cmds += 'uv sync' }
  if (& $has 'poetry.lock') { $cmds += 'poetry install' }
  if (& $has 'Pipfile.lock') { $cmds += 'pipenv install' }
  if (& $has 'go.mod') { $cmds += 'go mod download' }
  if (& $has 'Cargo.toml') { $cmds += 'cargo fetch' }
  if (& $has 'Gemfile') { $cmds += 'bundle install' }
  if (& $has 'composer.json') { $cmds += 'composer install' }
  if (& $has 'mix.exs') { $cmds += 'mix deps.get' }
  if (& $has 'pubspec.yaml') { $cmds += 'dart pub get' }
  $dotnet = $names | Where-Object { $_ -match '\.(sln|slnx)$' } | Select-Object -First 1
  if (-not $dotnet) { $dotnet = $names | Where-Object { $_ -match '\.(csproj|fsproj)$' } | Select-Object -First 1 }
  if ($dotnet) { $cmds += "dotnet restore $dotnet" }
  $cmds
}

function Copy-GsweepEnvFiles($src, $dst, $cfg) {
  $patterns = @(Get-GsweepConf $cfg 'copy')
  if ($patterns.Count -eq 0) { $patterns = Get-GsweepDefaultCopy }

  $specs = @(foreach ($p in $patterns) {
    $p
    if (-not $p.Contains('/')) { "*/$p" }
  })

  $files = @(
    git -C $src -c core.quotepath=off ls-files --others --ignored --exclude-standard -- $specs
    git -C $src -c core.quotepath=off ls-files --others --exclude-standard -- $specs
  ) | Where-Object { $_ } | Sort-Object -Unique

  $copied = 0
  foreach ($f in $files) {
    $name = $f.Substring($f.LastIndexOf('/') + 1)
    foreach ($p in $patterns) {
      $target = if ($p.Contains('/')) { $f } else { $name }
      if ($target -notlike $p) { continue }
      $destPath = Join-Path $dst $f
      New-Item -ItemType Directory -Force -Path (Split-Path $destPath) | Out-Null
      Copy-Item -LiteralPath (Join-Path $src $f) -Destination $destPath -Force
      Write-GsweepLog 'COPY' "copied '$f'"
      $copied++
      break
    }
  }
  if ($copied -gt 0) { Write-GsweepStep '📋' "Copied $copied local file(s)" 'Yellow' }
}

function Invoke-GsweepSetup($wt, $cfg) {
  $cmds = @(Get-GsweepConf $cfg 'install')
  if ($cmds.Count -eq 0) { $cmds = @(Get-GsweepDefaultInstall $wt) }
  $cmds += @(Get-GsweepConf $cfg 'post')

  foreach ($cmd in $cmds) {
    $tool = ($cmd -split '\s+', 2)[0]
    if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) {
      Write-GsweepStep '⚠️ ' "Skipped '$cmd': $tool not found" 'Red'
      Write-GsweepLog 'SKIP' "'$cmd' skipped, $tool not found"
      continue
    }
    Write-GsweepStep '🔧' $cmd 'Yellow'
    $global:LASTEXITCODE = 0
    $ok = $true
    Push-Location -LiteralPath $wt
    try { Invoke-Expression $cmd } catch { $ok = $false } finally { Pop-Location }
    if ($ok -and $LASTEXITCODE -eq 0) {
      Write-GsweepLog 'SETUP' "ran '$cmd'"
    } else {
      Write-GsweepStep '⚠️ ' "Failed: $cmd" 'Red'
      Write-GsweepLog 'ERROR' "'$cmd' failed"
    }
  }
}

function Resolve-GsweepBase($base) {
  git show-ref --verify --quiet "refs/remotes/origin/$base"
  if ($LASTEXITCODE -eq 0) { return "origin/$base" }
  git show-ref --verify --quiet "refs/heads/$base"
  if ($LASTEXITCODE -eq 0) { return $base }
  git rev-parse --verify --quiet "$base^{commit}" | Out-Null
  if ($LASTEXITCODE -eq 0) { return $base }
}

function Get-GsweepDefaultBranch {
  $ref = git symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>$null
  if ($LASTEXITCODE -eq 0 -and $ref) { return $ref -replace '^origin/', '' }
  foreach ($b in 'main', 'master') {
    git show-ref --verify --quiet "refs/heads/$b"
    if ($LASTEXITCODE -eq 0) { return $b }
    git show-ref --verify --quiet "refs/remotes/origin/$b"
    if ($LASTEXITCODE -eq 0) { return $b }
  }
  'master'
}

function Invoke-GsweepNew($arguments) {
  $logPath = if ($env:GSWEEP_LOG) { $env:GSWEEP_LOG } else { Join-Path $HOME '.gsweep.log' }
  $repo = git rev-parse --show-toplevel 2>$null
  if (-not $repo) { Write-Error 'Not inside a git repository.'; return }

  $branch = $null; $from = $null; $runClaude = $true; $danger = $false; $runInstall = $true
  for ($i = 0; $i -lt $arguments.Count; $i++) {
    $arg = $arguments[$i]
    switch -CaseSensitive ($arg) {
      '--from' {
        if ($i + 1 -ge $arguments.Count) { Write-Error '--from needs a branch.'; return }
        $from = $arguments[++$i]
      }
      '--no-claude' { $runClaude = $false }
      '--danger' { $danger = $true }
      '--no-install' { $runInstall = $false }
      default {
        if ($arg.StartsWith('-')) { Write-Error "Unknown option: $arg"; return }
        if ($branch) { Write-Error "Unexpected argument: $arg"; return }
        $branch = $arg
      }
    }
  }
  if (-not $branch) { Write-Error 'Usage: gsweep new <branch> [--from <base>] [--no-claude] [--danger] [--no-install]'; return }
  if ($danger -and -not $runClaude) { Write-Error '--danger cannot be used with --no-claude.'; return }
  git check-ref-format --branch $branch *>$null
  if ($LASTEXITCODE -ne 0) { Write-Error "Invalid branch name: $branch"; return }

  $cfg = Join-Path $repo '.gsweep'
  $mainRoot = (git worktree list --porcelain | Select-Object -First 1) -replace '^worktree ', ''
  $wtRoot = Get-GsweepConf $cfg 'dir' | Select-Object -First 1
  if (-not $wtRoot) {
    $wtRoot = "$(Split-Path $mainRoot -Parent)/$(Split-Path $mainRoot -Leaf).worktrees"
  } elseif (-not [System.IO.Path]::IsPathRooted($wtRoot)) {
    $wtRoot = "$mainRoot/$wtRoot"
    New-Item -ItemType Directory -Force -Path $wtRoot | Out-Null
    $wtRoot = (Resolve-Path -LiteralPath $wtRoot).ProviderPath
  }
  $wt = "$wtRoot/$($branch -replace '/', '-')" -replace '\\', '/'

  Write-GsweepLog 'START' "gsweep new '$branch'"

  Write-GsweepStep '📡' 'Fetching and pruning remotes'
  git fetch --prune
  if ($LASTEXITCODE -eq 0) {
    Write-GsweepLog 'INFO' 'fetch --prune ok'
  } else {
    Write-GsweepStep '⚠️ ' 'Fetch failed. Using local refs.' 'Red'
    Write-GsweepLog 'ERROR' 'fetch failed'
  }

  $known = @(git worktree list --porcelain) -contains "worktree $wt"
  if ($known) {
    Write-GsweepStep '🌳' "Worktree already exists: $wt" 'Yellow'
  } else {
    if (Test-Path -LiteralPath $wt) {
      Write-Error "Path exists and is not a worktree: $wt"
      Write-GsweepLog 'ERROR' "path exists: $wt"
      return
    }

    git show-ref --verify --quiet "refs/heads/$branch"
    $localExists = $LASTEXITCODE -eq 0
    git show-ref --verify --quiet "refs/remotes/origin/$branch"
    $remoteExists = $LASTEXITCODE -eq 0

    if ($localExists) {
      if ($from) { Write-GsweepStep '⚠️ ' "Branch '$branch' exists. Ignoring --from." 'Red' }
      Write-GsweepStep '🌿' "Adding worktree for existing branch $branch" 'Green'
      git worktree add --quiet $wt $branch
      $ref = $branch
    } elseif ($remoteExists) {
      if ($from) { Write-GsweepStep '⚠️ ' "Branch '$branch' exists on origin. Ignoring --from." 'Red' }
      Write-GsweepStep '🌿' "Adding worktree tracking origin/$branch" 'Green'
      git worktree add --quiet --track -b $branch $wt "origin/$branch"
      $ref = "origin/$branch"
    } else {
      $base = if ($from) { $from } else { Get-GsweepConf $cfg 'base' | Select-Object -First 1 }
      if (-not $base) { $base = Get-GsweepDefaultBranch }
      $ref = Resolve-GsweepBase $base
      if (-not $ref) {
        Write-Error "Base '$base' not found."
        Write-GsweepLog 'ERROR' "base '$base' not found"
        return
      }
      Write-GsweepStep '🌿' "Creating $branch from $ref" 'Green'
      git worktree add --quiet --no-track -b $branch $wt $ref
    }
    if ($LASTEXITCODE -ne 0) { Write-GsweepLog 'ERROR' 'worktree add failed'; return }
    Write-GsweepLog 'WORKT' "created '$wt' for '$branch' from $ref"

    Copy-GsweepEnvFiles $repo $wt $cfg
    if ($runInstall) { Invoke-GsweepSetup $wt $cfg }
  }

  Set-Location -LiteralPath $wt
  Write-GsweepLog 'DONE' "ready at '$wt'"
  Write-GsweepStep '🏁' "Ready: $wt" 'Magenta'

  if (-not $runClaude) { return }
  $claudeCmd = if ($env:GSWEEP_CLAUDE) { $env:GSWEEP_CLAUDE } else { 'claude' }
  if (-not (Get-Command $claudeCmd -ErrorAction SilentlyContinue)) {
    Write-GsweepStep '⚠️ ' "$claudeCmd not found. Staying in the worktree." 'Red'
    return
  }
  if ($danger) {
    $claudeArgs = @('--dangerously-skip-permissions')
    Write-GsweepLog 'DANGR' "launched '$claudeCmd' with --dangerously-skip-permissions in '$wt'"
    Write-GsweepStep '🚀' "Starting $claudeCmd $claudeArgs" 'Red'
  } else {
    $claudeArgs = @()
    Write-GsweepStep '🚀' "Starting $claudeCmd"
  }
  & $claudeCmd @claudeArgs
}

function Invoke-GsweepUpdate {
  $logPath = if ($env:GSWEEP_LOG) { $env:GSWEEP_LOG } else { Join-Path $HOME '.gsweep.log' }
  $repo = git rev-parse --show-toplevel 2>$null
  if (-not $repo) { Write-Error 'Not inside a git repository.'; return }
  $clock = [System.Diagnostics.Stopwatch]::StartNew()
  $stats = @{ Branches = 0; Worktrees = 0; Skipped = 0 }
  $stashed = $false

  Write-GsweepLog 'START' "gsweep invoked"
  $cur = git branch --show-current 2>$null

  $default = Get-GsweepDefaultBranch

  Write-GsweepStep '📡' 'Fetching and pruning remotes'
  git fetch --prune; if ($LASTEXITCODE -ne 0) { Write-GsweepLog 'ERROR' 'fetch failed'; return }
  Write-GsweepLog 'INFO' 'fetch --prune ok'

  if (git status --porcelain) {
    Write-GsweepStep '📦' 'Stashing local changes' 'Yellow'
    git stash push --include-untracked --quiet -m 'gsweep autostash'
    if ($LASTEXITCODE -ne 0) { Write-GsweepLog 'ERROR' 'stash failed'; return }
    $stashed = $true
    Write-GsweepLog 'STASH' 'stashed local changes'
  }

  function Restore-GsweepStash {
    if (-not $stashed) { return }
    git stash pop --quiet
    if ($LASTEXITCODE -eq 0) {
      Write-GsweepStep '📦' 'Restored stashed changes' 'Yellow'
      Write-GsweepLog 'STASH' 'restored stashed changes'
    } else {
      Write-GsweepStep '⚠️ ' 'Stash pop failed. Changes remain in the stash. Resolve with: git stash pop' 'Red'
      Write-GsweepLog 'ERROR' 'stash pop failed, changes remain in stash'
    }
  }

  git show-ref --verify --quiet "refs/heads/$default"
  if ($LASTEXITCODE -eq 0) {
    git switch $default; if ($LASTEXITCODE -ne 0) { Write-GsweepLog 'ERROR' "switch to $default failed"; Restore-GsweepStash; return }
  } else {
    git switch -c $default --track "origin/$default"; if ($LASTEXITCODE -ne 0) { Write-GsweepLog 'ERROR' "create $default failed"; Restore-GsweepStash; return }
  }
  Write-GsweepLog 'INFO' "on $default (started on '$cur')"

  Write-GsweepStep '⬇️ ' "Pulling $default"
  git pull --ff-only; if ($LASTEXITCODE -ne 0) {
    Write-Host "Pull failed (non-ff). Try: git fetch; git rebase origin/$default"
    if ($stashed) { Write-Host 'Local changes are in the stash. Restore with: git stash pop' }
    Write-GsweepLog 'ERROR' "pull --ff-only failed on $default"
    return
  }
  Write-GsweepLog 'INFO' "pull --ff-only ok"

  $stale = @(git for-each-ref --format='%(refname:short)|%(upstream:track)|%(worktreepath)' refs/heads | ForEach-Object {
    $name, $track, $worktree = $_ -split '\|', 3
    if ($track -eq '[gone]') { [pscustomobject]@{ Name = $name; Worktree = $worktree } }
  })

  if ($stale.Count -eq 0) {
    Write-GsweepStep '✨' 'No stale branches. Already tidy.' 'Green'
  } else {
    Write-GsweepStep '🧹' "Sweeping $($stale.Count) stale branch(es)"
  }

  for ($i = 0; $i -lt $stale.Count; $i++) {
    $item = $stale[$i]
    $name = $item.Name
    $worktree = $item.Worktree
    $progress = @{ Activity = "gsweep cleanup ($($i + 1) of $($stale.Count))"; PercentComplete = [int](($i / $stale.Count) * 100) }

    if ($worktree) {
      Write-Progress @progress -Status "Removing worktree $worktree"
      Write-GsweepStep '🌳' "Removing worktree $worktree" 'Yellow'
      $step = [System.Diagnostics.Stopwatch]::StartNew()
      git worktree remove $worktree 2>$null
      if ($LASTEXITCODE -ne 0) {
        if (Test-Path -LiteralPath $worktree) {
          Write-GsweepStep '🔒' "Skipped '$name': $worktree has uncommitted changes or is locked" 'Red'
          Write-GsweepLog 'SKIP' "branch '$name' worktree '$worktree' dirty or locked"
          $stats.Skipped++
          continue
        }
        git worktree prune
      }
      $step.Stop()
      Write-GsweepLog 'WORKT' "removed '$worktree' in $([math]::Round($step.Elapsed.TotalSeconds, 1))s"
      $stats.Worktrees++
    }

    Write-Progress @progress -Status "Deleting branch $name"
    $sha = git rev-parse --short $name
    git branch -D $name | Out-Null
    if ($LASTEXITCODE -eq 0) {
      Write-GsweepStep '🗑️ ' "Deleted branch $name (was $sha)" 'Green'
      Write-GsweepLog 'BRNCH' "deleted '$name' (was $sha)"
      $stats.Branches++
    } else {
      Write-GsweepLog 'ERROR' "branch -D '$name' failed"
      $stats.Skipped++
    }
  }
  Write-Progress -Activity 'gsweep cleanup' -Completed

  if (-not $cur) {
    Write-Host "Was on a detached HEAD. Staying on '$default'."
  } else {
    git show-ref --verify --quiet "refs/heads/$cur"
    if ($LASTEXITCODE -eq 0) {
      git switch $cur | Out-Null
    } else {
      Write-Host "Branch '$cur' was removed. Staying on '$default'."
    }
  }
  Restore-GsweepStash

  $summary = "$($stats.Branches) branch(es), $($stats.Worktrees) worktree(s) removed, $($stats.Skipped) skipped in $([math]::Round($clock.Elapsed.TotalSeconds, 1))s"
  Write-GsweepLog 'DONE' $summary
  Write-GsweepStep '🏁' $summary 'Magenta'
}

function gsweep {
  if ($args.Count -eq 0) { Invoke-GsweepUpdate; return }
  if ($args[0] -ceq 'new') { Invoke-GsweepNew @($args | Select-Object -Skip 1); return }
  Write-Error 'Usage: gsweep | gsweep new <branch> [--from <base>] [--no-claude] [--danger] [--no-install]'
}
