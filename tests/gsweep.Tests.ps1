BeforeAll {
  . "$PSScriptRoot/../gsweep.ps1"

  $env:GIT_AUTHOR_NAME = 't'; $env:GIT_AUTHOR_EMAIL = 't@example.com'
  $env:GIT_COMMITTER_NAME = 't'; $env:GIT_COMMITTER_EMAIL = 't@example.com'

  function Invoke-Git {
    git @args 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "git $args failed" }
  }

  function Initialize-Repo($default) {
    $script:Origin = Join-Path $script:Root 'origin.git'
    $script:Work = Join-Path $script:Root 'work'
    $script:Default = $default
    Invoke-Git init -q --bare -b $default $script:Origin
    Invoke-Git clone -q $script:Origin $script:Work
    Set-Location $script:Work
    Invoke-Git checkout -q -b $default
    Invoke-Git commit -q --allow-empty -m init
    Invoke-Git push -q -u origin $default
  }

  function New-PushedBranch($name) {
    Invoke-Git switch -q -c $name
    Invoke-Git commit -q --allow-empty -m $name
    Invoke-Git push -q -u origin $name
    Invoke-Git switch -q $script:Default
  }

  function New-LocalBranch($name) {
    Invoke-Git switch -q -c $name
    Invoke-Git commit -q --allow-empty -m $name
    Invoke-Git switch -q $script:Default
  }

  function Remove-RemoteBranch($name) { Invoke-Git push -q origin --delete $name }

  function Test-Branch($name) {
    git show-ref --verify --quiet "refs/heads/$name"
    $LASTEXITCODE -eq 0
  }

  function Get-CurrentBranch { git branch --show-current }
}

Describe 'gsweep' {
  BeforeEach {
    $ErrorActionPreference = 'Continue'
    $script:StartLocation = Get-Location
    $script:Root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $script:Root | Out-Null
    $env:GSWEEP_LOG = Join-Path $script:Root 'gsweep.log'
    Initialize-Repo 'main'
  }

  AfterEach {
    Set-Location $script:StartLocation
  }

  It 'deletes a branch whose upstream is gone' {
    New-PushedBranch 'feat'
    Remove-RemoteBranch 'feat'
    gsweep *>&1 | Out-Null
    Test-Branch 'feat' | Should -BeFalse
  }

  It 'keeps a branch that still has a live upstream' {
    New-PushedBranch 'feat'
    gsweep *>&1 | Out-Null
    Test-Branch 'feat' | Should -BeTrue
  }

  It 'keeps a branch that has no upstream' {
    New-LocalBranch 'deploy/orphan'
    gsweep *>&1 | Out-Null
    Test-Branch 'deploy/orphan' | Should -BeTrue
  }

  It 'removes the worktree of a gone branch, then the branch' {
    New-PushedBranch 'feat'
    $wt = Join-Path $script:Root 'wt'
    Invoke-Git worktree add -q $wt feat
    Remove-RemoteBranch 'feat'
    $out = gsweep *>&1 | Out-String
    $out | Should -Not -Match 'not found'
    Test-Path $wt | Should -BeFalse
    Test-Branch 'feat' | Should -BeFalse
  }

  It 'falls back to master when main does not exist' {
    Set-Location $script:Root
    Remove-Item -Recurse -Force $script:Origin, $script:Work
    Initialize-Repo 'master'
    New-PushedBranch 'feat'
    Remove-RemoteBranch 'feat'
    gsweep *>&1 | Out-Null
    Get-CurrentBranch | Should -Be 'master'
    Test-Branch 'feat' | Should -BeFalse
  }

  It 'stays on the default branch from a detached HEAD' {
    New-PushedBranch 'feat'
    Remove-RemoteBranch 'feat'
    Invoke-Git checkout -q --detach
    $out = gsweep *>&1 | Out-String
    $out | Should -Match 'Was on a detached HEAD'
    Get-CurrentBranch | Should -Be 'main'
    Test-Branch 'feat' | Should -BeFalse
  }

  It 'aborts before deleting anything when the pull is not a fast-forward' {
    New-PushedBranch 'feat'
    Remove-RemoteBranch 'feat'
    Invoke-Git commit -q --allow-empty -m local-only
    $other = Join-Path $script:Root 'other'
    Invoke-Git clone -q $script:Origin $other
    Invoke-Git -C $other commit -q --allow-empty -m remote-only
    Invoke-Git -C $other push -q origin main
    $out = gsweep *>&1 | Out-String
    $out | Should -Match 'Pull failed'
    Test-Branch 'feat' | Should -BeTrue
  }

  It 'returns to the branch it started on' {
    New-PushedBranch 'feat'
    New-PushedBranch 'stale'
    Remove-RemoteBranch 'stale'
    Invoke-Git switch -q feat
    gsweep *>&1 | Out-Null
    Get-CurrentBranch | Should -Be 'feat'
    Test-Branch 'stale' | Should -BeFalse
  }

  It 'writes audit entries with the deleted SHA' {
    New-PushedBranch 'feat'
    $sha = git rev-parse --short feat
    Invoke-Git worktree add -q (Join-Path $script:Root 'wt') feat
    Remove-RemoteBranch 'feat'
    gsweep *>&1 | Out-Null
    $log = Get-Content $env:GSWEEP_LOG -Raw
    $log | Should -Match "BRNCH \| deleted 'feat' \(was $sha\)"
    $log | Should -Match 'WORKT \| removed'
    $log | Should -Match 'DONE  \| 1 branch\(es\), 1 worktree\(s\) removed, 0 skipped'
  }
  It 'stashes uncommitted and untracked changes and restores them' {
    New-PushedBranch 'feat'
    Invoke-Git switch -q feat
    Set-Content tracked.txt 'tracked'
    Invoke-Git add tracked.txt
    Invoke-Git commit -q -m tracked
    Invoke-Git push -q
    Add-Content tracked.txt 'modified'
    Set-Content untracked.txt 'fresh'
    gsweep *>&1 | Out-Null
    Get-CurrentBranch | Should -Be 'feat'
    Get-Content tracked.txt -Raw | Should -Match 'modified'
    Test-Path untracked.txt | Should -BeTrue
    git stash list | Should -BeNullOrEmpty
    $log = Get-Content $env:GSWEEP_LOG -Raw
    $log | Should -Match 'STASH \| stashed local changes'
    $log | Should -Match 'STASH \| restored stashed changes'
  }

  It 'leaves changes in the stash when the pull is not a fast-forward' {
    Invoke-Git commit -q --allow-empty -m local-only
    $other = Join-Path $script:Root 'other'
    Invoke-Git clone -q $script:Origin $other
    Invoke-Git -C $other commit -q --allow-empty -m remote-only
    Invoke-Git -C $other push -q origin main
    Set-Content untracked.txt 'fresh'
    $out = gsweep *>&1 | Out-String
    $out | Should -Match 'git stash pop'
    git stash list | Should -Not -BeNullOrEmpty
  }

  It 'does not stash when the tree is clean' {
    gsweep *>&1 | Out-Null
    git stash list | Should -BeNullOrEmpty
    Get-Content $env:GSWEEP_LOG -Raw | Should -Not -Match 'STASH'
  }

  It 'fails outside a git repository' {
    $nogit = Join-Path $script:Root 'nogit'
    New-Item -ItemType Directory $nogit | Out-Null
    Set-Location $nogit
    $env:GIT_CEILING_DIRECTORIES = $script:Root
    try { $out = gsweep 2>&1 | Out-String } finally { Remove-Item Env:GIT_CEILING_DIRECTORIES }
    $out | Should -Match 'Not inside a git repository'
  }

  It 'stays on the default branch when the starting branch was deleted' {
    New-PushedBranch 'stale'
    Invoke-Git switch -q stale
    Remove-RemoteBranch 'stale'
    $out = gsweep *>&1 | Out-String
    $out | Should -Match "Branch 'stale' was removed"
    Get-CurrentBranch | Should -Be 'main'
    Test-Branch 'stale' | Should -BeFalse
  }

  It 'keeps a gone branch whose worktree has uncommitted files' {
    New-PushedBranch 'feat'
    $wt = Join-Path $script:Root 'wt'
    Invoke-Git worktree add -q $wt feat
    Remove-RemoteBranch 'feat'
    Set-Content (Join-Path $wt 'notes.txt') 'precious'
    gsweep *>&1 | Out-Null
    Test-Path (Join-Path $wt 'notes.txt') | Should -BeTrue
    Test-Branch 'feat' | Should -BeTrue
    Get-Content $env:GSWEEP_LOG -Raw | Should -Match 'SKIP'
  }


  Context 'new' {
    BeforeAll {
      function Get-Worktree($name) { Join-Path $script:Root "work.worktrees/$name" }
      function Get-Rev($ref, $in = '.') { git -C $in rev-parse $ref }
      function Save-Config($text) {
        Set-Content -LiteralPath (Join-Path $script:Work '.gsweep') -Value $text
        Invoke-Git add .gsweep
        Invoke-Git commit -q -m cfg
        Invoke-Git push -q
      }
    }

    It 'still runs the update when called with no arguments' {
      New-PushedBranch 'feat'
      Remove-RemoteBranch 'feat'
      gsweep *>&1 | Out-Null
      Test-Branch 'feat' | Should -BeFalse
    }

    It 'creates a worktree branched off main without tracking' {
      Invoke-Git commit -q --allow-empty -m second
      Invoke-Git push -q
      gsweep new feat --no-claude *>&1 | Out-Null
      Test-Path (Get-Worktree 'feat') | Should -BeTrue
      Get-Rev 'feat' | Should -Be (Get-Rev 'origin/main')
      git config --get branch.feat.merge | Should -BeNullOrEmpty
    }

    It 'changes into the worktree' {
      gsweep new feat --no-claude *>&1 | Out-Null
      (Get-Location).Path.Replace('\', '/') | Should -Be ((Get-Worktree 'feat') -replace '\\', '/')
    }

    It 'branches off master when main does not exist' {
      Set-Location $script:StartLocation
      Remove-Item -Recurse -Force $script:Origin, $script:Work
      Initialize-Repo 'master'
      gsweep new feat --no-claude *>&1 | Out-Null
      Get-Rev 'feat' | Should -Be (Get-Rev 'origin/master')
    }

    It 'branches off the base given with --from' {
      New-PushedBranch 'develop'
      Invoke-Git switch -q develop
      Invoke-Git commit -q --allow-empty -m dev-only
      Invoke-Git push -q
      Invoke-Git switch -q main
      gsweep new feat --from develop --no-claude *>&1 | Out-Null
      Get-Rev 'feat' | Should -Be (Get-Rev 'origin/develop')
    }

    It 'reads the base from .gsweep' {
      New-PushedBranch 'develop'
      Set-Content .gsweep 'base: develop'
      gsweep new feat --no-claude *>&1 | Out-Null
      Get-Rev 'feat' | Should -Be (Get-Rev 'origin/develop')
    }

    It 'fails when the base does not exist' {
      gsweep new feat --from nope --no-claude *>&1 | Out-Null
      Test-Branch 'feat' | Should -BeFalse
    }

    It 'checks out an existing remote branch with tracking' {
      New-PushedBranch 'feat'
      Invoke-Git branch -q -D feat
      gsweep new feat --no-claude *>&1 | Out-Null
      git -C (Get-Worktree 'feat') rev-parse --abbrev-ref 'feat@{upstream}' | Should -Be 'origin/feat'
    }

    It 'replaces slashes in the directory name' {
      gsweep new feature/login --no-claude *>&1 | Out-Null
      Test-Path (Get-Worktree 'feature-login') | Should -BeTrue
      Test-Branch 'feature/login' | Should -BeTrue
    }

    It 'honors dir from .gsweep' {
      Set-Content .gsweep 'dir: .trees'
      gsweep new feat --no-claude *>&1 | Out-Null
      Test-Path (Join-Path $script:Work '.trees/feat') | Should -BeTrue
    }

    It 'copies ignored env files including nested ones' {
      Set-Content .gitignore ".env`n.env.*"
      Invoke-Git add .gitignore
      Invoke-Git commit -q -m ignore
      Invoke-Git push -q
      New-Item -ItemType Directory packages/a | Out-Null
      Set-Content .env 'root'
      Set-Content packages/a/.env.local 'nested'
      Set-Content other.txt 'noise'
      gsweep new feat --no-claude *>&1 | Out-Null
      (Get-Content (Join-Path (Get-Worktree 'feat') '.env')) | Should -Be 'root'
      (Get-Content (Join-Path (Get-Worktree 'feat') 'packages/a/.env.local')) | Should -Be 'nested'
      Test-Path (Join-Path (Get-Worktree 'feat') 'other.txt') | Should -BeFalse
    }

    It 'replaces the default copy list with copy lines from .gsweep' {
      Set-Content .gitignore ".env`nsecrets/*.key"
      New-Item -ItemType Directory secrets | Out-Null
      Set-Content secrets/a.key 'k'
      Set-Content .env 'e'
      Set-Content .gsweep 'copy: secrets/*.key'
      Invoke-Git add .gitignore
      Invoke-Git commit -q -m ignore
      Invoke-Git push -q
      gsweep new feat --no-claude *>&1 | Out-Null
      Test-Path (Join-Path (Get-Worktree 'feat') 'secrets/a.key') | Should -BeTrue
      Test-Path (Join-Path (Get-Worktree 'feat') '.env') | Should -BeFalse
    }

    It 'runs install and post lines from .gsweep in the worktree' {
      Save-Config "install: Set-Content installed.txt (Get-Location).Path`npost: Set-Content post.txt done"
      gsweep new feat --no-claude *>&1 | Out-Null
      Test-Path (Join-Path (Get-Worktree 'feat') 'installed.txt') | Should -BeTrue
      Test-Path (Join-Path (Get-Worktree 'feat') 'post.txt') | Should -BeTrue
    }

    It 'detects the package manager from the lockfile' {
      $bin = Join-Path $script:Root 'bin'
      New-Item -ItemType Directory $bin | Out-Null
      $out = Join-Path $script:Root 'pnpm.cwd'
      Set-Content (Join-Path $bin 'pnpm.cmd') "@echo %CD%> `"$out`""
      Set-Content package.json '{}'
      New-Item -ItemType File pnpm-lock.yaml | Out-Null
      Invoke-Git add .
      Invoke-Git commit -q -m pkg
      Invoke-Git push -q
      $oldPath = $env:PATH
      $env:PATH = "$bin$([IO.Path]::PathSeparator)$oldPath"
      try { gsweep new feat --no-claude *>&1 | Out-Null } finally { $env:PATH = $oldPath }
      Get-Content $out | Should -Match 'feat$'
    }

    It 'skips install with --no-install' {
      Save-Config 'install: Set-Content installed.txt x'
      gsweep new feat --no-claude --no-install *>&1 | Out-Null
      Test-Path (Join-Path (Get-Worktree 'feat') 'installed.txt') | Should -BeFalse
    }

    It 'continues when an install command fails' {
      Save-Config "install: git nonexistent-subcommand`npost: Set-Content after.txt x"
      gsweep new feat --no-claude *>&1 | Out-Null
      Test-Path (Join-Path (Get-Worktree 'feat') 'after.txt') | Should -BeTrue
      Get-Content $env:GSWEEP_LOG -Raw | Should -Match "ERROR \| 'git nonexistent-subcommand' failed"
    }

    It 'launches claude from inside the worktree' {
      $out = Join-Path $script:Root 'claude.cwd'
      $stub = Join-Path $script:Root 'claude-stub.cmd'
      Set-Content $stub "@echo %CD%> `"$out`""
      $env:GSWEEP_CLAUDE = $stub
      try { gsweep new feat *>&1 | Out-Null } finally { Remove-Item Env:GSWEEP_CLAUDE }
      Get-Content $out | Should -Match 'work\.worktrees.feat$'
    }

    It 'launches claude with <Expected> for <Flags>' -ForEach @(
      @{ Flags = @(); Expected = '[]' }
      @{ Flags = @('--danger'); Expected = '[--dangerously-skip-permissions]' }
    ) {
      $out = Join-Path $script:Root 'claude.args'
      $stub = Join-Path $script:Root 'claude-stub.cmd'
      Set-Content $stub "@echo [%*]> `"$out`""
      $env:GSWEEP_CLAUDE = $stub
      try { gsweep new feat @Flags *>&1 | Out-Null } finally { Remove-Item Env:GSWEEP_CLAUDE }
      (Get-Content $out -Raw) -replace '[\x00\s]' | Should -Be $Expected
    }

    It 'logs a --danger launch' {
      $stub = Join-Path $script:Root 'claude-stub.cmd'
      Set-Content $stub '@exit /b 0'
      $env:GSWEEP_CLAUDE = $stub
      try { gsweep new feat --danger *>&1 | Out-Null } finally { Remove-Item Env:GSWEEP_CLAUDE }
      Get-Content $env:GSWEEP_LOG -Raw | Should -Match 'DANGR \| launched .* with --dangerously-skip-permissions'
    }

    It 'rejects --danger with --no-claude' {
      (gsweep new feat --no-claude --danger 2>&1 | Out-String) | Should -Match 'cannot be used with --no-claude'
      Test-Branch 'feat' | Should -BeFalse
    }

    It 'reuses an existing worktree without reinstalling' {
      Save-Config 'post: Add-Content count.txt x'
      gsweep new feat --no-claude *>&1 | Out-Null
      Set-Location $script:Work
      gsweep new feat --no-claude *>&1 | Out-Null
      @(Get-Content (Join-Path (Get-Worktree 'feat') 'count.txt')).Count | Should -Be 1
    }

    It 'places a new worktree beside the main checkout when run from a worktree' {
      gsweep new one --no-claude *>&1 | Out-Null
      gsweep new two --no-claude *>&1 | Out-Null
      Test-Path (Get-Worktree 'two') | Should -BeTrue
    }

    It 'rejects a missing branch name and unknown options' {
      (gsweep new 2>&1 | Out-String) | Should -Match 'Usage'
      (gsweep new feat --bogus 2>&1 | Out-String) | Should -Match 'Unknown option'
      (gsweep new feat -danger 2>&1 | Out-String) | Should -Match 'Unknown option'
      (gsweep new feat --DANGER 2>&1 | Out-String) | Should -Match 'Unknown option'
      Test-Branch 'feat' | Should -BeFalse
    }

    It 'logs the worktree creation' {
      gsweep new feat --no-claude *>&1 | Out-Null
      Get-Content $env:GSWEEP_LOG -Raw | Should -Match "WORKT \| created .*feat' for 'feat' from origin/main"
    }

    It 'branches off the default branch named by origin HEAD' {
      New-PushedBranch 'develop'
      Invoke-Git -C $script:Origin symbolic-ref HEAD refs/heads/develop
      Invoke-Git remote set-head origin -a
      gsweep new feat --no-claude *>&1 | Out-Null
      Get-Rev 'feat' | Should -Be (Get-Rev 'origin/develop')
    }

    It 'reuses an existing worktree when dir in .gsweep is relative' {
      Set-Content .gsweep 'dir: ../trees'
      gsweep new feat --no-claude *>&1 | Out-Null
      Test-Path (Join-Path $script:Root 'trees/feat') | Should -BeTrue
      Set-Location $script:Work
      $out = gsweep new feat --no-claude *>&1 | Out-String
      $out | Should -Match 'Worktree already exists'
    }

    It 'copies files from a fully ignored directory' {
      Set-Content .gitignore 'config/credentials/'
      Invoke-Git add .gitignore
      Invoke-Git commit -q -m ignore
      Invoke-Git push -q
      New-Item -ItemType Directory config/credentials -Force | Out-Null
      Set-Content config/credentials/prod.key 'key'
      gsweep new feat --no-claude *>&1 | Out-Null
      Get-Content (Join-Path (Get-Worktree 'feat') 'config/credentials/prod.key') | Should -Be 'key'
    }
  }
}

