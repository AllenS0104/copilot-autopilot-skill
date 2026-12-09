<#
.SYNOPSIS
    Recovery points for unattended Copilot autopilot runs (Windows/PowerShell).

.DESCRIPTION
    Takes cheap, non-invasive snapshots of a working directory so a bad
    autopilot run can be rolled back.

    A snapshot is written as a real git commit object, but it NEVER touches the
    branch, HEAD, the index or the working tree:

      * inside a git repo  -> the commit is stored under refs/autopilot/cp-<id>
                              of that same repo (objects are de-duplicated, so a
                              checkpoint of an unchanged tree costs ~nothing).
                              refs/autopilot/* is not pushed by `git push`.
      * outside a git repo -> a shadow repo under
                              ~/.copilot-autopilot/checkpoints/shadow/ is used,
                              with a built-in exclude list (node_modules, .venv,
                              build output, ...) so the user's directory stays
                              pristine.

    Metadata lives in ~/.copilot-autopilot/checkpoints/index.tsv (tab separated,
    grep-friendly, no JSON dependency).

    LIMITS: a checkpoint only covers files. It cannot undo pushed commits,
    database migrations, deleted cloud resources or any other network side
    effect. Prevention (deny-listing destructive commands) still matters more
    than recovery.

.EXAMPLE
    autopilot-checkpoint new -Label "before auth refactor"
    autopilot-checkpoint list
    autopilot-checkpoint diff 20260803-150000-a1b2
    autopilot-checkpoint restore 20260803-150000-a1b2 -DryRun
    autopilot-checkpoint restore 20260803-150000-a1b2 -Clean
    autopilot-checkpoint prune -Keep 50 -Days 14
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ValidateSet('new', 'list', 'show', 'diff', 'restore', 'prune', 'auto-prune', 'help')]
    [string]$Command = 'help',

    [Parameter(Position = 1)][string]$Id,
    [string]$Label = '',
    [string]$Path = '.',
    [int]$Keep = 50,
    [int]$Days = 14,
    [switch]$Clean,
    [switch]$DryRun,
    [switch]$All,
    [switch]$Quiet
)

$ErrorActionPreference = 'Stop'

$script:Home_       = if ($env:USERPROFILE) { $env:USERPROFILE } else { $HOME }
$script:CpRoot      = Join-Path $script:Home_ '.copilot-autopilot\checkpoints'
$script:CpIndex     = Join-Path $script:CpRoot 'index.tsv'
$script:CpShadow    = Join-Path $script:CpRoot 'shadow'
$script:CpExcludes  = Join-Path $script:CpRoot 'excludes.txt'
$script:CpSkipDir   = Join-Path $script:CpRoot 'skipped'
$script:CpPruneStamp = Join-Path $script:CpRoot 'last-prune.txt'
$script:AutoLog     = Join-Path $script:Home_ '.copilot-autopilot\autopilot.log'

# Identity for the snapshot commits; keeps `git commit-tree` working even when
# the user has no global user.email configured.
$env:GIT_AUTHOR_NAME     = 'copilot-autopilot'
$env:GIT_AUTHOR_EMAIL    = 'autopilot@localhost'
$env:GIT_COMMITTER_NAME  = 'copilot-autopilot'
$env:GIT_COMMITTER_EMAIL = 'autopilot@localhost'

# Always talk to the real git binary: the guardrail puts a `git` shim on PATH
# during autopilot runs, and routing through it would both cost a process and
# mangle arguments such as `<sha>^{commit}`.
$script:GitExe = $null
function Get-RealGitExe {
    if ($script:GitExe) { return $script:GitExe }
    if ($env:COPILOT_GUARD_REAL_GIT -and (Test-Path $env:COPILOT_GUARD_REAL_GIT)) {
        $script:GitExe = $env:COPILOT_GUARD_REAL_GIT
        return $script:GitExe
    }
    $hit = @(Get-Command git.exe -All -ErrorAction SilentlyContinue |
             Select-Object -ExpandProperty Source |
             Where-Object { $_ -like '*.exe' })
    $script:GitExe = if ($hit.Count -gt 0) { $hit[0] } else { 'git.exe' }
    return $script:GitExe
}
$env:COPILOT_GUARD_BYPASS = '1'

function Write-Log {
    param([string]$Message)
    try {
        $line = ('{0}  {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message)
        Add-Content -LiteralPath $script:AutoLog -Value $line -Encoding UTF8
    } catch { }
}

function Say {
    param([string]$Message, [string]$Color = 'Gray')
    if (-not $Quiet) { Write-Host $Message -ForegroundColor $Color }
}

function Initialize-CpHome {
    foreach ($d in @($script:CpRoot, $script:CpShadow, $script:CpSkipDir)) {
        if (-not (Test-Path $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
    }
    if (-not (Test-Path $script:CpExcludes)) {
        @(
            '# Paths never captured by a shadow-repo checkpoint.'
            'node_modules/'
            '.venv/'
            'venv/'
            '__pycache__/'
            '.mypy_cache/'
            '.pytest_cache/'
            '.gradle/'
            'target/'
            'dist/'
            'build/'
            'bin/'
            'obj/'
            '.next/'
            '.nuxt/'
            '.terraform/'
            '*.log'
            '*.tmp'
            '.DS_Store'
        ) | Set-Content -LiteralPath $script:CpExcludes -Encoding UTF8
    }
}

# --- git plumbing -------------------------------------------------------------

function Invoke-Git {
    param(
        [Parameter(Mandatory)][string]$GitDir,
        [Parameter(Mandatory)][string]$WorkTree,
        [Parameter(Mandatory)][string[]]$Arguments,
        [string]$IndexFile
    )
    $prevIndex = $env:GIT_INDEX_FILE
    $ErrorActionPreference = 'Continue'   # git stderr must not become terminating
    if ($IndexFile) { $env:GIT_INDEX_FILE = $IndexFile } else { Remove-Item Env:GIT_INDEX_FILE -ErrorAction SilentlyContinue }
    Push-Location -LiteralPath $WorkTree
    try {
        $full = @('--no-pager', "--git-dir=$GitDir", "--work-tree=$WorkTree") + $Arguments
        $out = & (Get-RealGitExe) @full 2>&1
        $script:GitExit = $LASTEXITCODE
        return ($out | Out-String).TrimEnd()
    }
    finally {
        Pop-Location
        if ($prevIndex) { $env:GIT_INDEX_FILE = $prevIndex }
        else { Remove-Item Env:GIT_INDEX_FILE -ErrorAction SilentlyContinue }
    }
}

# Decide where a given directory's checkpoints live.
function Resolve-CpContext {
    param([string]$TargetPath)

    # Native git writes to stderr in perfectly normal situations (e.g. "not a
    # git repository" when deciding on shadow mode); with 'Stop' that would be
    # turned into a terminating error under Windows PowerShell 5.1.
    $ErrorActionPreference = 'Continue'

    $full = (Resolve-Path -LiteralPath $TargetPath).ProviderPath
    Push-Location -LiteralPath $full
    try {
        $top = (& (Get-RealGitExe) rev-parse --show-toplevel 2>$null)
        $ok  = ($LASTEXITCODE -eq 0)
        $gd  = if ($ok) { (& (Get-RealGitExe) rev-parse --absolute-git-dir 2>$null) } else { $null }
        $br  = if ($ok) { (& (Get-RealGitExe) rev-parse --abbrev-ref HEAD 2>$null) } else { $null }
        $hd  = if ($ok) { (& (Get-RealGitExe) rev-parse --short HEAD 2>$null) } else { $null }
    }
    finally { Pop-Location }

    if ($ok -and $top) {
        $root = ($top -replace '/', '\')
        return [pscustomobject]@{
            Mode = 'repo'; Root = $root; GitDir = ($gd -replace '/', '\')
            Branch = $br; Head = $hd
        }
    }

    # Shadow repo keyed by a stable hash of the absolute path.
    $sha = [System.Security.Cryptography.SHA1]::Create()
    $bytes = [Text.Encoding]::UTF8.GetBytes($full.ToLowerInvariant())
    $key = ([BitConverter]::ToString($sha.ComputeHash($bytes)) -replace '-', '').Substring(0, 12).ToLowerInvariant()
    $sha.Dispose()

    $gitDir = Join-Path $script:CpShadow ("$key.git")
    if (-not (Test-Path $gitDir)) {
        & (Get-RealGitExe) init --bare --quiet -- "$gitDir" | Out-Null
        Set-Content -LiteralPath (Join-Path $gitDir 'autopilot-source.txt') -Value $full -Encoding UTF8
    }
    & (Get-RealGitExe) --git-dir="$gitDir" config core.excludesFile "$script:CpExcludes" | Out-Null
    return [pscustomobject]@{ Mode = 'shadow'; Root = $full; GitDir = $gitDir; Branch = ''; Head = '' }
}

# --- index (TSV: id, created, mode, root, branch, head, commit, label) --------

function Read-CpIndex {
    if (-not (Test-Path $script:CpIndex)) { return @() }
    $rows = @()
    foreach ($line in (Get-Content -LiteralPath $script:CpIndex -ErrorAction SilentlyContinue)) {
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        $f = $line -split "`t"
        if ($f.Count -lt 8) { continue }
        $rows += [pscustomobject]@{
            Id = $f[0]; Created = $f[1]; Mode = $f[2]; Root = $f[3]
            Branch = $f[4]; Head = $f[5]; Commit = $f[6]; Label = $f[7]
        }
    }
    return $rows
}

function Write-CpIndex {
    param([object[]]$Rows)
    $lines = @($Rows | ForEach-Object {
        ($_.Id, $_.Created, $_.Mode, $_.Root, $_.Branch, $_.Head, $_.Commit, $_.Label) -join "`t"
    })
    Set-Content -LiteralPath $script:CpIndex -Value $lines -Encoding UTF8
}

function Add-CpIndexRow {
    param([object]$Row)
    $line = ($Row.Id, $Row.Created, $Row.Mode, $Row.Root, $Row.Branch, $Row.Head, $Row.Commit, $Row.Label) -join "`t"
    Add-Content -LiteralPath $script:CpIndex -Value $line -Encoding UTF8
}

# Windows paths reach the index as `C:\x` (PowerShell) or `C:/x` (Git Bash);
# compare them separator- and case-insensitively so both shells see the same
# checkpoints for the same directory.
function ConvertTo-CpRootKey {
    param([string]$Root)
    if (-not $Root) { return '' }
    return ($Root -replace '/', '\').TrimEnd('\').ToLowerInvariant()
}

function Get-CpEntry {
    param([string]$WantedId, [string]$Root)
    $rows = Read-CpIndex
    if ($Root) {
        $key = ConvertTo-CpRootKey $Root
        $rows = @($rows | Where-Object { (ConvertTo-CpRootKey $_.Root) -eq $key })
    }
    if (-not $WantedId) { return ($rows | Select-Object -Last 1) }
    $hit = @($rows | Where-Object { $_.Id -eq $WantedId })
    if ($hit.Count -eq 0) { $hit = @($rows | Where-Object { $_.Id -like "$WantedId*" }) }
    if ($hit.Count -eq 0) { throw "No checkpoint matches id '$WantedId'." }
    return $hit[-1]
}

# --- commands -----------------------------------------------------------------

# Per-file size cap for snapshots. $env:COPILOT_CHECKPOINT_MAX_MB = 0 disables it.
function Get-CpMaxMb {
    $v = $env:COPILOT_CHECKPOINT_MAX_MB
    if ([string]::IsNullOrWhiteSpace($v)) { return 50 }
    $n = 0
    if ([int]::TryParse($v, [ref]$n) -and $n -ge 0) { return $n }
    return 50
}

function Get-OversizedPaths {
    param($Ctx)

    $maxMb = Get-CpMaxMb
    if ($maxMb -le 0) { return @() }
    $limit = [int64]$maxMb * 1MB

    # Only new / modified files can add objects; everything else is de-duplicated.
    $listed = Invoke-Git -GitDir $Ctx.GitDir -WorkTree $Ctx.Root -Arguments @('ls-files', '-o', '-m', '--exclude-standard', '--', '.')
    if ($script:GitExit -ne 0) { return @() }

    $out = @()
    foreach ($rel in ($listed -split "`r?`n")) {
        if (-not $rel) { continue }
        $abs = Join-Path $Ctx.Root ($rel -replace '/', '\')
        try {
            $fi = Get-Item -LiteralPath $abs -Force -ErrorAction Stop
            if (-not $fi.PSIsContainer -and $fi.Length -gt $limit) { $out += $rel }
        }
        catch { }
    }
    return $out
}

function Get-SkippedPaths {
    param([string]$Id)
    $f = Join-Path $script:CpSkipDir "$Id.txt"
    if (-not (Test-Path $f)) { return @() }
    return @(Get-Content -LiteralPath $f -ErrorAction SilentlyContinue | Where-Object { $_ })
}

function New-Checkpoint {
    param([string]$CpLabel = $Label)

    Initialize-CpHome
    $ctx = Resolve-CpContext -TargetPath $Path

    $id  = '{0}-{1}' -f (Get-Date -Format 'yyyyMMdd-HHmmss'), ([guid]::NewGuid().ToString('n').Substring(0, 4))
    $ref = "refs/autopilot/cp-$id"
    $safeLabel = ($CpLabel -replace "[`t`r`n]", ' ').Trim()

    $tmpIndex = Join-Path ([IO.Path]::GetTempPath()) ("autopilot-cp-$id.index")
    try {
        # Seed the temp index from HEAD (fast path), then stage the whole tree.
        Invoke-Git -GitDir $ctx.GitDir -WorkTree $ctx.Root -IndexFile $tmpIndex -Arguments @('read-tree', 'HEAD') | Out-Null

        # Oversized files are skipped: only files that are new or modified can
        # cost disk space (unchanged blobs are de-duplicated), so that is the
        # only set worth measuring.
        $skip = @(Get-OversizedPaths -Ctx $ctx | Where-Object { $_ -is [string] -and $_ })
        $addArgs = @('add', '-A', '--', '.')
        foreach ($p in $skip) { $addArgs += ":(exclude)$p" }
        Invoke-Git -GitDir $ctx.GitDir -WorkTree $ctx.Root -IndexFile $tmpIndex -Arguments $addArgs | Out-Null
        if ($script:GitExit -ne 0) { Say "checkpoint: some paths could not be staged (continuing)." 'DarkYellow' }

        if ($skip.Count -gt 0) {
            # Drop them from the tree entirely, and remember that we did: at
            # restore time they must be excluded from the pathspec, otherwise
            # `git restore --source` would delete files we never captured.
            $rmArgs = @('update-index', '--force-remove', '--') + $skip
            Invoke-Git -GitDir $ctx.GitDir -WorkTree $ctx.Root -IndexFile $tmpIndex -Arguments $rmArgs | Out-Null
            Set-Content -LiteralPath (Join-Path $script:CpSkipDir "$id.txt") -Value $skip -Encoding UTF8 -ErrorAction SilentlyContinue
            Say ("checkpoint: skipped {0} file(s) over {1} MB (not captured, left untouched by restore): {2}" -f `
                    $skip.Count, (Get-CpMaxMb), (($skip | Select-Object -First 3) -join ', ')) 'DarkYellow'
        }

        $tree = Invoke-Git -GitDir $ctx.GitDir -WorkTree $ctx.Root -IndexFile $tmpIndex -Arguments @('write-tree')
        if ($script:GitExit -ne 0 -or -not $tree) { throw "git write-tree failed: $tree" }

        # Parent chain: previous checkpoint for this root, else HEAD.
        $parent = $null
        $prev = @(Read-CpIndex | Where-Object { (ConvertTo-CpRootKey $_.Root) -eq (ConvertTo-CpRootKey $ctx.Root) }) | Select-Object -Last 1
        if ($prev) {
            Invoke-Git -GitDir $ctx.GitDir -WorkTree $ctx.Root -Arguments @('cat-file', '-e', ($prev.Commit + '^{commit}')) | Out-Null
            if ($script:GitExit -eq 0) { $parent = $prev.Commit }
        }
        if (-not $parent -and $ctx.Mode -eq 'repo') {
            $h = Invoke-Git -GitDir $ctx.GitDir -WorkTree $ctx.Root -Arguments @('rev-parse', '--verify', '-q', 'HEAD')
            if ($script:GitExit -eq 0) { $parent = $h }
        }

        $msg = if ($safeLabel) { "autopilot checkpoint $id - $safeLabel" } else { "autopilot checkpoint $id" }
        $ctArgs = @('commit-tree', $tree)
        if ($parent) { $ctArgs += @('-p', $parent) }
        $ctArgs += @('-m', $msg)
        $commit = Invoke-Git -GitDir $ctx.GitDir -WorkTree $ctx.Root -Arguments $ctArgs
        if ($script:GitExit -ne 0 -or -not $commit) { throw "git commit-tree failed: $commit" }

        Invoke-Git -GitDir $ctx.GitDir -WorkTree $ctx.Root -Arguments @('update-ref', $ref, $commit) | Out-Null

        $row = [pscustomobject]@{
            Id = $id; Created = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'); Mode = $ctx.Mode
            Root = $ctx.Root; Branch = $ctx.Branch; Head = $ctx.Head; Commit = $commit; Label = $safeLabel
        }
        Add-CpIndexRow -Row $row
        Write-Log ("checkpoint| {0} {1} {2} {3}" -f $id, $ctx.Mode, $ctx.Root, $safeLabel)
        Say ("checkpoint {0}  [{1}]  {2}{3}" -f $id, $ctx.Mode, $ctx.Root, $(if ($safeLabel) { "  ($safeLabel)" } else { '' })) 'Green'
        return $id
    }
    finally {
        Remove-Item -LiteralPath $tmpIndex -Force -ErrorAction SilentlyContinue
    }
}

function Get-CheckpointList {
    $rows = Read-CpIndex
    if (-not $All) {
        $ctx = Resolve-CpContext -TargetPath $Path
        $rows = @($rows | Where-Object { (ConvertTo-CpRootKey $_.Root) -eq (ConvertTo-CpRootKey $ctx.Root) })
    }
    if ($rows.Count -eq 0) { Say 'No checkpoints yet.' 'DarkGray'; return }
    $rows | Select-Object Id, Created, Mode, Branch, Head, Label, Root | Format-Table -AutoSize
}

function Show-Checkpoint {
    $ctx = Resolve-CpContext -TargetPath $Path
    $e = Get-CpEntry -WantedId $Id -Root $ctx.Root
    Write-Host ("id      : {0}" -f $e.Id)
    Write-Host ("created : {0}" -f $e.Created)
    Write-Host ("mode    : {0}" -f $e.Mode)
    Write-Host ("root    : {0}" -f $e.Root)
    Write-Host ("branch  : {0} @ {1}" -f $e.Branch, $e.Head)
    Write-Host ("commit  : {0}" -f $e.Commit)
    Write-Host ("label   : {0}" -f $e.Label)
    Write-Host ''
    Invoke-Git -GitDir $ctx.GitDir -WorkTree $ctx.Root -Arguments @('show', '--stat', '--oneline', $e.Commit)
}

function Show-CheckpointDiff {
    $ctx = Resolve-CpContext -TargetPath $Path
    $e = Get-CpEntry -WantedId $Id -Root $ctx.Root
    $tmpIndex = Join-Path ([IO.Path]::GetTempPath()) ("autopilot-cp-diff.index")
    try {
        # Diff the checkpoint against the CURRENT working tree, using a throwaway
        # index so the user's staged state is untouched.
        Invoke-Git -GitDir $ctx.GitDir -WorkTree $ctx.Root -IndexFile $tmpIndex -Arguments @('read-tree', $e.Commit) | Out-Null
        # Oversized files were never captured: staging them here would write the
        # very objects the checkpoint avoided, and show them as "added".
        $dArgs = @('add', '-A', '--', '.')
        foreach ($p in (Get-SkippedPaths -Id $e.Id | Where-Object { $_ -is [string] -and $_ })) { $dArgs += ":(exclude)$p" }
        foreach ($p in (Get-OversizedPaths -Ctx $ctx | Where-Object { $_ -is [string] -and $_ })) { $dArgs += ":(exclude)$p" }
        Invoke-Git -GitDir $ctx.GitDir -WorkTree $ctx.Root -IndexFile $tmpIndex -Arguments $dArgs | Out-Null
        $tree = Invoke-Git -GitDir $ctx.GitDir -WorkTree $ctx.Root -IndexFile $tmpIndex -Arguments @('write-tree')
        $out = Invoke-Git -GitDir $ctx.GitDir -WorkTree $ctx.Root -Arguments @('diff', '--stat', $e.Commit, $tree)
        if ([string]::IsNullOrWhiteSpace($out)) { Say "No differences since checkpoint $($e.Id)." 'DarkGray' }
        else { Write-Host ("Changes since checkpoint {0}:" -f $e.Id) -ForegroundColor Cyan; Write-Host $out }
    }
    finally { Remove-Item -LiteralPath $tmpIndex -Force -ErrorAction SilentlyContinue }
}

function Restore-Checkpoint {
    $ctx = Resolve-CpContext -TargetPath $Path
    $e = Get-CpEntry -WantedId $Id -Root $ctx.Root

    # Files that exist now but not in the checkpoint (i.e. created since).
    $inCp = @{}
    foreach ($p in (Invoke-Git -GitDir $ctx.GitDir -WorkTree $ctx.Root -Arguments @('ls-tree', '-r', '--name-only', $e.Commit)) -split "`r?`n") {
        if ($p) { $inCp[$p] = $true }
    }
    $now = @((Invoke-Git -GitDir $ctx.GitDir -WorkTree $ctx.Root -Arguments @('ls-files', '-co', '--exclude-standard')) -split "`r?`n" | Where-Object { $_ })
    $skippedAtCapture = @{}
    foreach ($p in (Get-SkippedPaths -Id $e.Id)) { $skippedAtCapture[$p] = $true }
    $extra = @($now | Where-Object { -not $inCp.ContainsKey($_) -and -not $skippedAtCapture.ContainsKey($_) })

    if ($DryRun) {
        Say ("DRY RUN - would restore working tree of {0} to checkpoint {1}" -f $ctx.Root, $e.Id) 'Cyan'
        Show-CheckpointDiff
        if ($extra.Count -gt 0) {
            Say ("`nCreated since the checkpoint ({0} file(s)){1}:" -f $extra.Count, $(if ($Clean) { ' - would be DELETED by -Clean' } else { ' - would be kept' })) 'Yellow'
            $extra | Select-Object -First 50 | ForEach-Object { Write-Host "  $_" }
            if ($extra.Count -gt 50) { Write-Host ("  ... and {0} more" -f ($extra.Count - 50)) }
        }
        return
    }

    # A safety checkpoint of the *current* state, so a restore is itself undoable.
    $safetyId = New-Checkpoint -CpLabel "pre-restore of $($e.Id)"

    # Files skipped at capture time (too large) were never in the tree; without
    # excluding them `git restore --source` would DELETE them from the worktree.
    $skipped = @(Get-SkippedPaths -Id $e.Id | Where-Object { $_ -is [string] -and $_ })
    $spec = @('--', '.') + ($skipped | ForEach-Object { ":(exclude)$_" })

    $out = Invoke-Git -GitDir $ctx.GitDir -WorkTree $ctx.Root -Arguments (@('restore', '--source', $e.Commit, '--worktree') + $spec)
    if ($script:GitExit -ne 0) {
        # Older git without `restore`.
        $out = Invoke-Git -GitDir $ctx.GitDir -WorkTree $ctx.Root -Arguments (@('checkout', $e.Commit) + $spec)
        if ($script:GitExit -ne 0) { throw "restore failed: $out" }
    }
    if ($skipped.Count -gt 0) {
        Say ("Left {0} oversized file(s) untouched (never captured): {1}" -f $skipped.Count, (($skipped | Select-Object -First 3) -join ', ')) 'DarkYellow'
    }
    if ($Clean -and $extra.Count -gt 0) {
        foreach ($rel in $extra) {
            $abs = Join-Path $ctx.Root ($rel -replace '/', '\')
            Remove-Item -LiteralPath $abs -Force -Recurse -ErrorAction SilentlyContinue
        }
        Say ("Deleted {0} file(s) created after the checkpoint." -f $extra.Count) 'Yellow'
    }
    elseif ($extra.Count -gt 0) {
        Say ("Kept {0} file(s) created after the checkpoint (use -Clean to delete them)." -f $extra.Count) 'DarkYellow'
    }

    Write-Log ("restore   | {0} -> {1} (safety {2})" -f $ctx.Root, $e.Id, $safetyId)
    Say ("Restored {0} to checkpoint {1}. Undo with: autopilot-checkpoint restore {2}" -f $ctx.Root, $e.Id, $safetyId) 'Green'
}

function Remove-OldCheckpoints {
    $rows = Read-CpIndex
    if ($rows.Count -eq 0) {
        Say 'No checkpoints to prune.' 'DarkGray'
        Set-Content -LiteralPath $script:CpPruneStamp -Value (Get-Date -Format 'o') -Encoding UTF8 -ErrorAction SilentlyContinue
        return
    }

    $shadowDirs = @{}
    $cutoff = (Get-Date).AddDays(-$Days)
    $keepRows = @()
    $dropRows = @()
    foreach ($group in ($rows | Group-Object Root)) {
        $ordered = @($group.Group)
        $recent = @($ordered | Select-Object -Last $Keep)
        foreach ($r in $ordered) {
            $isRecent = $recent -contains $r
            $ts = [datetime]::MinValue
            [void][datetime]::TryParse($r.Created, [ref]$ts)
            if ($isRecent -and $ts -ge $cutoff) { $keepRows += $r } else { $dropRows += $r }
        }
    }

    foreach ($r in $dropRows) {
        try {
            $ctx = if (Test-Path $r.Root) { Resolve-CpContext -TargetPath $r.Root } else { $null }
            if ($ctx) {
                Invoke-Git -GitDir $ctx.GitDir -WorkTree $ctx.Root -Arguments @('update-ref', '-d', ("refs/autopilot/cp-" + $r.Id)) | Out-Null
                if ($ctx.Mode -eq 'shadow') { $shadowDirs[$ctx.GitDir] = $true }
            }
            Remove-Item -LiteralPath (Join-Path $script:CpSkipDir ($r.Id + '.txt')) -Force -ErrorAction SilentlyContinue
        } catch { }
    }
    Write-CpIndex -Rows ($rows | Where-Object { $keepRows -contains $_ })

    # Deleting the ref only makes the objects unreachable. Shadow repos are ours,
    # so reclaim them now; inside a user repo we leave that to their own `git gc`.
    foreach ($d in $shadowDirs.Keys) {
        try { & (Get-RealGitExe) --git-dir="$d" gc --prune=now --quiet 2>$null | Out-Null } catch { }
    }

    Write-Log ("prune     | removed {0}, kept {1}" -f $dropRows.Count, $keepRows.Count)
    Say ("Pruned {0} checkpoint(s); {1} kept." -f $dropRows.Count, $keepRows.Count) 'Green'
    Set-Content -LiteralPath $script:CpPruneStamp -Value (Get-Date -Format 'o') -Encoding UTF8 -ErrorAction SilentlyContinue
}

# Called by the wrapper: prune at most once a day, quietly, never fatally.
function Invoke-AutoPrune {
    try {
        if (Test-Path $script:CpPruneStamp) {
            $last = [datetime]::MinValue
            if ([datetime]::TryParse((Get-Content -LiteralPath $script:CpPruneStamp -Raw -ErrorAction SilentlyContinue), [ref]$last)) {
                if ((Get-Date) -lt $last.AddDays(1)) { return }
            }
        }
        $script:Quiet = $true
        Remove-OldCheckpoints
    }
    catch { }
}

function Show-Help {
@'
autopilot-checkpoint - recovery points for unattended Copilot autopilot runs

  new     [-Label "..."] [-Path DIR]          create a checkpoint (cheap, non-invasive)
  list    [-All] [-Path DIR]                  list checkpoints (default: this directory)
  show    <id> [-Path DIR]                    metadata + stat of one checkpoint
  diff    [<id>] [-Path DIR]                  what changed since a checkpoint
  restore <id> [-DryRun] [-Clean]             roll the working tree back
  prune   [-Keep 50] [-Days 14]               drop old checkpoints (frees git objects)

Notes
  * Snapshots are git commit objects under refs/autopilot/* (or a shadow repo
    outside git). HEAD, the branch and the index are never modified.
  * `restore` first takes a safety checkpoint, so a restore is itself undoable.
  * Ignored files (.gitignore) are NOT captured.
  * Unchanged files cost nothing (git de-duplicates); files larger than
    $env:COPILOT_CHECKPOINT_MAX_MB (default 50, 0 = no limit) are skipped.
  * The wrapper prunes automatically once a day (-Keep 50 -Days 14).
  * Files only. It cannot undo pushed commits, DB migrations or cloud changes.
'@ | Write-Host
}

switch ($Command) {
    'new'     { $newId = New-Checkpoint; if ($Quiet) { Write-Output $newId } }
    'list'    { Get-CheckpointList }
    'show'    { Show-Checkpoint }
    'diff'    { Show-CheckpointDiff }
    'restore' { Restore-Checkpoint }
    'prune'   { Remove-OldCheckpoints }
    'auto-prune' { Invoke-AutoPrune }
    default   { Show-Help }
}
