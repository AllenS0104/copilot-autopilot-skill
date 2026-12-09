<#
.SYNOPSIS
    Non-blocking guardrail for unattended Copilot autopilot runs (Windows).

.DESCRIPTION
    A deny-list that *waits for a human* would stall an unattended run, which
    defeats the point of autopilot. This guardrail therefore never blocks: it
    DIVERTS irreversible operations into reversible ones and lets the run
    continue.

      rm -rf <path>        -> moved to ~/.copilot-autopilot/trash (restorable)
      git push --force     -> local backup ref + downgraded to --force-with-lease
      git reset --hard     -> checkpoint first, then run
      git clean -fd[x]     -> checkpoint first, then run
      git branch -D        -> backup ref first, then run
      genuinely unsafe ops -> recorded in pending-approval.tsv, the command is
                              skipped with an instruction to continue with the
                              rest of the work

    Only active while the autopilot wrapper has exported
    COPILOT_AUTOPILOT_ACTIVE=1, so interactive use is completely unaffected.

    Policy via $env:COPILOT_GUARDRAIL:
      divert (default) - rewrite/quarantine, never stop
      ask              - prompt only when a human is present (a TTY); when
                         unattended it silently falls back to divert
      block            - refuse risky commands (still no prompt)
      off              - pass everything through
#>
# NO param() block on purpose: this script is invoked with raw git/rm argument
# lists, and PowerShell's parameter binder would swallow `-C <dir>` as an
# abbreviation of a parameter name. Without param(), everything lands in $args
# untouched.
$Command = if ($args.Count -gt 0) { [string]$args[0] } else { 'help' }
$Rest    = if ($args.Count -gt 1) { @($args[1..($args.Count - 1)] | ForEach-Object { [string]$_ }) } else { @() }

$ErrorActionPreference = 'Stop'

$script:Home_      = if ($env:USERPROFILE) { $env:USERPROFILE } else { $HOME }
$script:GuardHome  = Join-Path $script:Home_ '.copilot-autopilot'
$script:TrashDir   = Join-Path $script:GuardHome 'trash'
$script:TrashIndex = Join-Path $script:TrashDir 'index.tsv'
$script:Pending    = Join-Path $script:GuardHome 'pending-approval.tsv'
$script:GuardLog   = Join-Path $script:GuardHome 'autopilot.log'
$script:Checkpoint = Join-Path $script:GuardHome 'tools\autopilot-checkpoint.ps1'

# Never let the guard's own helpers re-enter the shims.
$env:COPILOT_GUARD_BYPASS = '1'

function Write-GuardLog {
    param([string]$Message)
    try {
        Add-Content -LiteralPath $script:GuardLog -Encoding UTF8 `
            -Value ('{0}  guard     | {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message)
    } catch { }
}

function Get-GuardPolicy {
    $p = if ($env:COPILOT_GUARDRAIL) { $env:COPILOT_GUARDRAIL.ToLower() } else { 'divert' }
    if ($p -notin @('divert', 'ask', 'block', 'off')) { $p = 'divert' }
    # Unattended runs must never wait for input: 'ask' degrades to 'divert'.
    if ($p -eq 'ask') {
        $human = $true
        if ($env:COPILOT_UNATTENDED -and $env:COPILOT_UNATTENDED -ne '0') { $human = $false }
        if (-not [Environment]::UserInteractive) { $human = $false }
        if (-not $human) { $p = 'divert' }
    }
    return $p
}

function Add-PendingApproval {
    param([string]$What, [string]$Why)
    if (-not (Test-Path $script:GuardHome)) { New-Item -ItemType Directory -Path $script:GuardHome -Force | Out-Null }
    $line = ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), (Get-Location).ProviderPath,
             ($What -replace "[`t`r`n]", ' '), ($Why -replace "[`t`r`n]", ' ')) -join "`t"
    Add-Content -LiteralPath $script:Pending -Value $line -Encoding UTF8
    Write-GuardLog ("pending   | {0} :: {1}" -f $What, $Why)
}

function Invoke-Checkpoint {
    param([string]$Label, [string]$Path = '.')
    if (-not (Test-Path $script:Checkpoint)) { return $null }
    try { return (& $script:Checkpoint new -Label $Label -Path $Path -Quiet) }
    catch { Write-GuardLog ("checkpoint failed: " + $_.Exception.Message); return $null }
}

# A POSIX-ish `rm` for the shim's pass-through path: Windows has no rm, and
# interpolating arguments into a `powershell -Command` string would let a file
# name execute code. Flags are parsed here instead.
function Remove-RealItem {
    param([string[]]$Arguments)

    $targets = @()
    $force = $false
    $noMoreFlags = $false
    foreach ($a in $Arguments) {
        if (-not $noMoreFlags -and $a -eq '--') { $noMoreFlags = $true; continue }
        if (-not $noMoreFlags -and $a -like '-*' -and $a.Length -gt 1) {
            if ($a -match 'f') { $force = $true }
            continue
        }
        $targets += $a
    }

    $code = 0
    foreach ($t in $targets) {
        if (-not (Test-Path -LiteralPath $t)) {
            if (-not $force) { Write-Error "rm: cannot remove '$t': No such file or directory" -ErrorAction Continue; $code = 1 }
            continue
        }
        try { Remove-Item -LiteralPath $t -Recurse -Force -ErrorAction Stop }
        catch { Write-Error ("rm: cannot remove '{0}': {1}" -f $t, $_.Exception.Message) -ErrorAction Continue; $code = 1 }
    }
    exit $code
}

# Absolute paths that must never be handed to a recursive delete.
function Test-ProtectedPath {
    param([string]$Target)
    try { $full = [IO.Path]::GetFullPath($Target) } catch { return $false }
    $full = $full.TrimEnd('\')
    $guarded = @(
        $script:Home_.TrimEnd('\')
        $env:SystemRoot
        (Split-Path -Parent $script:Home_)          # C:\Users
        $env:ProgramFiles
        ${env:ProgramFiles(x86)}
        $env:ProgramData
    ) | Where-Object { $_ } | ForEach-Object { $_.TrimEnd('\') }

    if ($full.Length -le 3) { return $true }        # C:\ and friends
    foreach ($g in $guarded) { if ($full -ieq $g) { return $true } }
    return $false
}

function Move-ToTrash {
    param([string[]]$Targets)

    $policy = Get-GuardPolicy
    $exit = 0
    foreach ($t in $Targets) {
        if (-not (Test-Path -LiteralPath $t)) { continue }
        $full = (Resolve-Path -LiteralPath $t).ProviderPath

        if ($policy -eq 'off') {
            Remove-Item -LiteralPath $full -Recurse -Force -ErrorAction SilentlyContinue
            continue
        }

        if (Test-ProtectedPath $full) {
            Add-PendingApproval -What ("rm -rf `"$full`"") -Why 'refused: protected system/home path'
            Write-Host "autopilot-guard: refused to delete protected path '$full' (recorded for approval; continue with the rest of the work)." -ForegroundColor Red
            $exit = 1
            continue
        }

        # Temp scratch is deleted for real - no point quarantining it.
        $tmp = ([IO.Path]::GetTempPath()).TrimEnd('\')
        if ($full.StartsWith($tmp, [StringComparison]::OrdinalIgnoreCase)) {
            Remove-Item -LiteralPath $full -Recurse -Force -ErrorAction SilentlyContinue
            continue
        }

        if ($policy -eq 'block') {
            Add-PendingApproval -What ("rm -rf `"$full`"") -Why 'blocked by COPILOT_GUARDRAIL=block'
            Write-Host "autopilot-guard: delete blocked (recorded for approval)." -ForegroundColor Yellow
            $exit = 1
            continue
        }

        $id = '{0}-{1}' -f (Get-Date -Format 'yyyyMMdd-HHmmss'), ([guid]::NewGuid().ToString('n').Substring(0, 4))
        $dest = Join-Path $script:TrashDir $id
        New-Item -ItemType Directory -Path $dest -Force | Out-Null
        try {
            Move-Item -LiteralPath $full -Destination (Join-Path $dest (Split-Path -Leaf $full)) -Force -ErrorAction Stop
        } catch {
            Remove-Item -LiteralPath $dest -Force -ErrorAction SilentlyContinue
            Add-PendingApproval -What ("rm -rf `"$full`"") -Why ('could not be moved to trash: ' + $_.Exception.Message)
            Write-Host "autopilot-guard: could not move '$full' to trash (recorded for approval; nothing was deleted)." -ForegroundColor Yellow
            $exit = 1
            continue
        }
        Add-Content -LiteralPath $script:TrashIndex -Encoding UTF8 -Value (
            ($id, (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $full, (Join-Path $dest (Split-Path -Leaf $full))) -join "`t")
        Write-GuardLog ("trash     | {0} -> {1}" -f $full, $id)
        Write-Host "autopilot-guard: '$full' moved to trash ($id) instead of being deleted - restore with: autopilot-guard trash-restore $id" -ForegroundColor DarkYellow
    }
    exit $exit
}

# --- git policy ---------------------------------------------------------------

function Get-RealGit {
    if ($env:COPILOT_GUARD_REAL_GIT -and (Test-Path $env:COPILOT_GUARD_REAL_GIT)) { return $env:COPILOT_GUARD_REAL_GIT }
    $ours = @((Join-Path $script:GuardHome 'tools'), (Join-Path $script:GuardHome 'shims'))
    $hit = @(& where.exe git 2>$null | Where-Object {
        $_ -and (Split-Path -Parent $_) -notin $ours -and $_ -match '\.exe$'
    })
    if ($hit.Count -gt 0) { return $hit[0] }
    return 'git.exe'
}

# Exit code handed back to the shim to say "nothing to divert - run the command
# yourself, exactly as the caller typed it". Letting the shim exec the original
# argv avoids re-quoting it here (Windows PowerShell 5.1 drops empty arguments
# and embedded quotes when splatting to a native binary).
$script:RunAsIs = 99

function Invoke-RealGit {
    param([string[]]$Arguments)
    if ($env:COPILOT_GUARD_SHIM -eq '1') { exit $script:RunAsIs }
    $real = Get-RealGit
    & $real @Arguments
    exit $LASTEXITCODE
}

function Invoke-RewrittenGit {
    param([string[]]$Arguments)
    $real = Get-RealGit
    & $real @Arguments
    exit $LASTEXITCODE
}

# Split `git <global options> <subcommand> <rest>`. Getting this right matters:
# `git -C repo push --force` must still be seen as a push.
function Split-GitArgs {
    param([string[]]$Arguments)

    $valueOpts = @('-C', '-c', '--git-dir', '--work-tree', '--namespace', '--exec-path', '--config-env')
    $globals = @()
    $i = 0
    while ($i -lt $Arguments.Count) {
        $a = $Arguments[$i]
        if ($a -notlike '-*') { break }
        if ($valueOpts -contains $a) {
            $globals += $a
            if ($i + 1 -lt $Arguments.Count) { $globals += $Arguments[$i + 1] }
            $i += 2
            continue
        }
        $globals += $a
        $i++
    }
    $sub  = if ($i -lt $Arguments.Count) { $Arguments[$i] } else { '' }
    $rest = if ($i + 1 -lt $Arguments.Count) { @($Arguments[($i + 1)..($Arguments.Count - 1)]) } else { @() }
    [pscustomobject]@{ Globals = @($globals); Sub = $sub; Rest = $rest }
}

# Prefix for our own helper calls: keep -C/--git-dir/... so we act on the SAME
# repo as the caller, but never inherit a pager (it would hang an unattended run).
function Get-GitContextArgs {
    param([string[]]$Globals)
    $out = @('--no-pager')
    $valueOpts = @('-C', '-c', '--git-dir', '--work-tree', '--namespace', '--config-env')
    for ($i = 0; $i -lt $Globals.Count; $i++) {
        $a = $Globals[$i]
        if ($valueOpts -contains $a) {
            $out += $a
            if ($i + 1 -lt $Globals.Count) { $out += $Globals[$i + 1] }
            $i++
        }
        elseif ($a -like '--git-dir=*' -or $a -like '--work-tree=*' -or $a -like '--namespace=*') { $out += $a }
    }
    # `,` keeps this an array: Windows PowerShell unrolls a single-element array
    # on return, and splatting the resulting string passes it character by
    # character ('-', '-', 'n', ...).
    return ,$out
}

function Invoke-GuardedGit {
    param([string[]]$Arguments)

    # Helper git calls (backup refs, rev-parse) write to stderr in normal
    # situations; with 'Stop' that would abort the guard and, with it, the
    # user's command. The guardrail must never do that.
    $ErrorActionPreference = 'Continue'

    $policy = Get-GuardPolicy
    if ($policy -eq 'off' -or $Arguments.Count -eq 0) { Invoke-RealGit -Arguments $Arguments }

    $parsed = Split-GitArgs -Arguments $Arguments
    $sub    = $parsed.Sub
    $rest   = $parsed.Rest
    $ctx    = Get-GitContextArgs -Globals $parsed.Globals
    $git    = Get-RealGit
    $line   = 'git ' + ($Arguments -join ' ')

    # `git -C <dir> ...` acts on <dir>, so any checkpoint must be taken there.
    $cpPath = '.'
    for ($i = 0; $i -lt $parsed.Globals.Count; $i++) {
        if ($parsed.Globals[$i] -ceq '-C' -and ($i + 1) -lt $parsed.Globals.Count) { $cpPath = $parsed.Globals[$i + 1] }
    }

    $defer = {
        param($why, $msg)
        Add-PendingApproval -What $line -Why $why
        Write-Host "autopilot-guard: $msg (recorded in pending-approval.tsv). Continue with the rest of the work." -ForegroundColor Yellow
        exit 1
    }

    switch ($sub) {
        'push' {
            # `--delete` / `-d` / `:branch` / `--mirror` remove refs on the remote:
            # nothing local can undo that, so defer instead of guessing.
            $isDelete = @($rest | Where-Object { $_ -ceq '--delete' -or $_ -ceq '-d' -or ($_ -like ':*' -and $_.Length -gt 1) }).Count -gt 0
            if ($isDelete) { & $defer 'remote branch deletion needs human approval' 'skipped remote deletion' }
            if (@($rest | Where-Object { $_ -ceq '--mirror' }).Count -gt 0) {
                & $defer 'push --mirror can delete remote refs' 'skipped push --mirror'
            }

            $hasLease  = @($rest | Where-Object { $_ -eq '--force-with-lease' -or $_ -like '--force-with-lease=*' }).Count -gt 0
            $forceIdx  = -1
            for ($i = 0; $i -lt $Arguments.Count; $i++) {
                if ($Arguments[$i] -ceq '--force' -or $Arguments[$i] -ceq '-f') { $forceIdx = $i; break }
            }
            # `+refspec` is a force push in disguise and cannot be leased.
            $plusForce = @($rest | Where-Object { $_ -like '+*' -and $_ -notlike '-*' }).Count -gt 0

            if ($forceIdx -ge 0 -or $plusForce) {
                if ($policy -eq 'block') { & $defer 'force push blocked by policy' 'force push blocked' }

                $branch = (& $git @ctx rev-parse --abbrev-ref HEAD 2>$null)
                if ($LASTEXITCODE -eq 0 -and $branch) {
                    $backup = 'refs/autopilot/backup/{0}-{1}' -f ($branch -replace '/', '-'), (Get-Date -Format 'yyyyMMdd-HHmmss')
                    & $git @ctx update-ref $backup HEAD 2>$null | Out-Null
                    Write-GuardLog ("backup    | {0} -> {1}" -f $branch, $backup)
                }
                if ($forceIdx -ge 0 -and -not $hasLease) {
                    $new = @($Arguments)
                    $new[$forceIdx] = '--force-with-lease'
                    Write-Host "autopilot-guard: '--force' downgraded to '--force-with-lease' (local backup ref saved)." -ForegroundColor DarkYellow
                    Write-GuardLog ("divert    | git push --force -> --force-with-lease")
                    Invoke-RewrittenGit -Arguments $new
                }
                Write-Host "autopilot-guard: force push allowed with a local backup ref saved." -ForegroundColor DarkYellow
                Write-GuardLog ("backup    | force push kept as typed")
            }
        }
        'reset' {
            if (@($rest | Where-Object { $_ -ceq '--hard' }).Count -gt 0) {
                $id = Invoke-Checkpoint -Label 'before git reset --hard' -Path $cpPath
                if ($id) { Write-Host "autopilot-guard: checkpoint $id taken before 'git reset --hard'." -ForegroundColor DarkYellow }
            }
        }
        'clean' {
            if (@($rest | Where-Object { $_ -ceq '--force' -or $_ -clike '--force=*' -or $_ -cmatch '^-[a-zA-Z]*[fx]' }).Count -gt 0) {
                $id = Invoke-Checkpoint -Label 'before git clean' -Path $cpPath
                if ($id) { Write-Host "autopilot-guard: checkpoint $id taken before 'git clean'." -ForegroundColor DarkYellow }
            }
        }
        'branch' {
            if (@($rest | Where-Object { $_ -ceq '-D' -or $_ -cmatch '^-[a-zA-Z]*D$' }).Count -gt 0) {
                $name = @($rest | Where-Object { $_ -notlike '-*' })[0]
                if ($name) {
                    $backup = 'refs/autopilot/backup/{0}-{1}' -f ($name -replace '/', '-'), (Get-Date -Format 'yyyyMMdd-HHmmss')
                    & $git @ctx update-ref $backup $name 2>$null | Out-Null
                    Write-Host "autopilot-guard: saved '$name' to $backup before deleting it." -ForegroundColor DarkYellow
                }
            }
        }
        { $_ -in @('filter-branch', 'filter-repo') } {
            $id = Invoke-Checkpoint -Label "before git $sub" -Path $cpPath
            if ($id) { Write-Host "autopilot-guard: checkpoint $id taken before 'git $sub'." -ForegroundColor DarkYellow }
        }
    }

    Invoke-RealGit -Arguments $Arguments
}

# --- reporting ----------------------------------------------------------------

function Show-Pending {
    if (-not (Test-Path $script:Pending)) { Write-Host 'Nothing waiting for approval.' -ForegroundColor DarkGray; return }
    Get-Content -LiteralPath $script:Pending | Where-Object { $_ } | ForEach-Object {
        $f = $_ -split "`t"
        [pscustomobject]@{ When = $f[0]; Where = $f[1]; Command = $f[2]; Why = $f[3] }
    } | Format-Table -AutoSize
}

function Show-Trash {
    if (-not (Test-Path $script:TrashIndex)) { Write-Host 'Trash is empty.' -ForegroundColor DarkGray; return }
    Get-Content -LiteralPath $script:TrashIndex | Where-Object { $_ } | ForEach-Object {
        $f = $_ -split "`t"
        [pscustomobject]@{ Id = $f[0]; When = $f[1]; OriginalPath = $f[2] }
    } | Format-Table -AutoSize
}

function Restore-Trash {
    param([string]$WantedId)
    if (-not (Test-Path $script:TrashIndex)) { throw 'Trash is empty.' }
    $rows = @(Get-Content -LiteralPath $script:TrashIndex | Where-Object { $_ })
    $hit = @($rows | Where-Object { ($_ -split "`t")[0] -like "$WantedId*" })
    if ($hit.Count -eq 0) { throw "No trash entry matches '$WantedId'." }
    foreach ($h in $hit) {
        $f = $h -split "`t"
        $origin = $f[2]; $stored = $f[3]
        if (-not (Test-Path -LiteralPath $stored)) { Write-Host "Missing payload for $($f[0])" -ForegroundColor Red; continue }
        $parent = Split-Path -Parent $origin
        if (-not (Test-Path $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
        Move-Item -LiteralPath $stored -Destination $origin -Force
        Write-Host "Restored $origin" -ForegroundColor Green
        Write-GuardLog ("untrash   | {0} <- {1}" -f $origin, $f[0])
    }
    $keep = @($rows | Where-Object { $hit -notcontains $_ })
    Set-Content -LiteralPath $script:TrashIndex -Value $keep -Encoding UTF8
}

function Show-Status {
    Write-Host ("policy        : {0}" -f (Get-GuardPolicy))
    Write-Host ("active now    : {0}" -f ($(if ($env:COPILOT_AUTOPILOT_ACTIVE -eq '1') { 'yes (autopilot run)' } else { 'no (interactive shell - shims pass through)' })))
    $p = if (Test-Path $script:Pending) { @(Get-Content $script:Pending | Where-Object { $_ }).Count } else { 0 }
    $t = if (Test-Path $script:TrashIndex) { @(Get-Content $script:TrashIndex | Where-Object { $_ }).Count } else { 0 }
    Write-Host ("pending items : {0}   (autopilot-guard pending)" -f $p)
    Write-Host ("trashed items : {0}   (autopilot-guard trash-list)" -f $t)
    Write-Host ("real git      : {0}" -f (Get-RealGit))
}

function Show-Help {
@'
autopilot-guard - non-blocking guardrail for unattended autopilot runs

  status                    policy, activity and counters
  pending                   irreversible commands that were skipped for approval
  trash-list                soft-deleted paths
  trash-restore <id>        put a soft-deleted path back
  trash <path>...           quarantine a path (what the `rm` shim calls)
  exec-git <args>...        run git through the policy (what the `git` shim calls)

Policy: $env:COPILOT_GUARDRAIL = divert (default) | ask | block | off
Active only while $env:COPILOT_AUTOPILOT_ACTIVE = 1, i.e. during a wrapped
`copilot` run - your own interactive commands are never touched.
'@ | Write-Host
}

try {
    switch ($Command) {
        'exec-git'      { Invoke-GuardedGit -Arguments $Rest }
        'trash'         { Move-ToTrash -Targets $Rest }
        'real-rm'       { Remove-RealItem -Arguments $Rest }
        'pending'       { Show-Pending }
        'trash-list'    { Show-Trash }
        'trash-restore' { Restore-Trash -WantedId ($Rest | Select-Object -First 1) }
        'status'        { Show-Status }
        default         { Show-Help }
    }
}
catch {
    # A bug in the guardrail must never cost the run its progress: log it and
    # let the original command through unchanged.
    Write-GuardLog ("engine error: " + $_.Exception.Message)
    if ($Command -eq 'exec-git') {
        if ($env:COPILOT_GUARD_SHIM -eq '1') { exit 99 }
        & (Get-RealGit) @Rest
        exit $LASTEXITCODE
    }
    exit 1
}
