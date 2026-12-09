# >>> copilot-autopilot-default >>>
# Make the GitHub Copilot CLI start in autopilot mode by default, so shell/tool
# commands run automatically without stopping for a "Do you want to run this
# command?" confirmation each time.
#
# Note: the CLI has no "5s countdown then Yes" feature; autopilot is the native
# mechanism that auto-approves and keeps going. Injection is skipped for
# subcommands, help/version, and when a mode or prompt is already specified.
#
# Enhancements:
#   1. Escape valve   -> `copilot --no-auto ...` or env COPILOT_NO_AUTOPILOT=1
#                        temporarily disables autopilot injection.
#   2. Profile sync   -> this identical block lives in both the PowerShell 7
#                        and Windows PowerShell 5.1 profiles.
#   3. Execution log  -> every invocation is timestamped to autopilot.log.
#   4. Tool forge     -> a self-created tools dir is put on PATH, and
#                        New-AutopilotTool lets autopilot invent a missing tool
#                        on the fly when web search yields no ready solution.
#   5. Recovery points-> before every autopilot run a cheap, non-invasive
#                        checkpoint of the working directory is taken, so a bad
#                        unattended run can be rolled back
#                        (New-/Get-/Restore-/Remove-AutopilotCheckpoint).
#   6. Guardrail      -> irreversible commands are DIVERTED (never blocked) via
#                        PATH shims that are active only during a run, so an
#                        unattended session keeps making progress.

# --- Shared autopilot home (same for both PowerShell editions) -----------------
$script:CopilotAutopilotHome = Join-Path $env:USERPROFILE '.copilot-autopilot'
$script:CopilotToolsBin      = Join-Path $script:CopilotAutopilotHome 'tools'
$script:CopilotLog           = Join-Path $script:CopilotAutopilotHome 'autopilot.log'
$script:CopilotManifest      = Join-Path $script:CopilotToolsBin 'manifest.json'
$script:CopilotCheckpoint    = Join-Path $script:CopilotToolsBin 'autopilot-checkpoint.ps1'
$script:CopilotGuard        = Join-Path $script:CopilotToolsBin 'autopilot-guard.ps1'
$script:CopilotShims        = Join-Path $script:CopilotAutopilotHome 'shims'
$script:CopilotPending      = Join-Path $script:CopilotAutopilotHome 'pending-approval.tsv'

if (-not (Test-Path $script:CopilotToolsBin)) {
    New-Item -ItemType Directory -Path $script:CopilotToolsBin -Force | Out-Null
}

# Put self-created tools on PATH so a bare `toolname` resolves in any shell.
if ($env:PATH -notlike "*$script:CopilotToolsBin*") {
    $env:PATH = "$script:CopilotToolsBin;$env:PATH"
}

function Write-CopilotAutopilotLog {
    param([Parameter(Mandatory)][string]$Message)
    try {
        $line = ('{0}  {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message)
        Add-Content -LiteralPath $script:CopilotLog -Value $line -Encoding UTF8
    }
    catch { }  # never let logging break the command
}

# Manifest helpers: always read/write a JSON array, robust to 0/1 entries.
function Read-CopilotToolManifest {
    if (-not (Test-Path $script:CopilotManifest)) { return @() }
    $raw = Get-Content -LiteralPath $script:CopilotManifest -Raw -ErrorAction SilentlyContinue
    if ([string]::IsNullOrWhiteSpace($raw)) { return @() }
    try { return @($raw | ConvertFrom-Json) } catch { return @() }
}

function Write-CopilotToolManifest {
    param([object[]]$Tools)
    $Tools = @($Tools)
    $json = if ($Tools.Count -eq 0) { '[]' } else { ConvertTo-Json -InputObject $Tools -Depth 5 }
    Set-Content -LiteralPath $script:CopilotManifest -Value $json -Encoding UTF8
}

function copilot {
    $shim = Join-Path $env:APPDATA 'npm\copilot.cmd'
    $skip = @(
        'billing', 'commands', 'config', 'permissions', 'providers', 'help',
        '--autopilot', '--plan', '--mode', '--interactive', '-i',
        '-p', '--prompt', '--acp', '--help', '-h', '--version', '-V',
        '--yolo', '--allow-all'
    )

    # Enhancement 1: escape valve. Strip our own --no-auto flag before forwarding.
    $forwarded = @()
    $forceNoAuto = $false
    foreach ($a in $args) {
        if ($a -eq '--no-auto') { $forceNoAuto = $true; continue }
        $forwarded += $a
    }

    $inject = $true
    if ($forceNoAuto) {
        $inject = $false
    }
    elseif ($env:COPILOT_NO_AUTOPILOT -and $env:COPILOT_NO_AUTOPILOT -notin @('0', 'false', 'False')) {
        $inject = $false
    }
    else {
        foreach ($a in $forwarded) {
            if ($skip -contains $a) { $inject = $false; break }
        }
    }

    if ($inject) {
        $cpId = New-AutopilotRunCheckpoint -Prompt ($forwarded -join ' ')
        $suffix = if ($cpId) { " [checkpoint $cpId]" } else { '' }
        Write-CopilotAutopilotLog ("autopilot | copilot {0}{1}" -f ($forwarded -join ' '), $suffix)

        # Enable the guardrail shims for the duration of this run only.
        $prevPath = $env:PATH
        $prevActive = $env:COPILOT_AUTOPILOT_ACTIVE
        $script:GuardBefore = Get-AutopilotGuardCount
        try {
            if (Test-Path $script:CopilotShims) { $env:PATH = "$script:CopilotShims;$env:PATH" }
            $env:COPILOT_AUTOPILOT_ACTIVE = '1'
            & $shim --autopilot @forwarded
        }
        finally {
            $env:PATH = $prevPath
            if ($prevActive) { $env:COPILOT_AUTOPILOT_ACTIVE = $prevActive }
            else { Remove-Item Env:COPILOT_AUTOPILOT_ACTIVE -ErrorAction SilentlyContinue }
            Show-AutopilotGuardSummary
        }
    }
    else {
        Write-CopilotAutopilotLog ("manual    | copilot {0}" -f ($forwarded -join ' '))
        & $shim @forwarded
    }
}

# --- Enhancement 5: recovery points -------------------------------------------
# Autopilot runs unattended, so "it went wrong" is discovered after the fact.
# Every autopilot invocation first takes a checkpoint of the current directory:
# a git commit object stored under refs/autopilot/* (or in a shadow repo outside
# git) that never touches HEAD, the branch, the index or the working tree.
#
# Control with $env:COPILOT_AUTOPILOT_CHECKPOINT:
#   git (default) - checkpoint only when the current directory is a git repo
#   all           - also snapshot non-git directories (honours an exclude list)
#   off / 0       - never checkpoint automatically
function New-AutopilotRunCheckpoint {
    param([string]$Prompt = '')

    $mode = if ($env:COPILOT_AUTOPILOT_CHECKPOINT) { $env:COPILOT_AUTOPILOT_CHECKPOINT.ToLower() } else { 'git' }
    if ($mode -in @('off', '0', 'false', 'no')) { return $null }
    if (-not (Test-Path $script:CopilotCheckpoint)) { return $null }
    if (-not (Get-Command git -ErrorAction SilentlyContinue)) { return $null }

    try {
        & git rev-parse --is-inside-work-tree 2>$null | Out-Null
        $inRepo = ($LASTEXITCODE -eq 0)
        if (-not $inRepo -and $mode -ne 'all') { return $null }

        $label = $Prompt.Trim()
        if ($label.Length -gt 60) { $label = $label.Substring(0, 60) + '...' }
        $cpId = & $script:CopilotCheckpoint new -Label ("run: " + $label) -Quiet

        # Housekeeping: at most one prune a day, so unattended runs cannot grow
        # the checkpoint store without bound. Never allowed to fail the run.
        try { & $script:CopilotCheckpoint auto-prune | Out-Null } catch { }

        return $cpId
    }
    catch {
        # A failed checkpoint must never block the run.
        Write-CopilotAutopilotLog ("checkpoint| skipped: {0}" -f $_.Exception.Message)
        return $null
    }
}

function Get-AutopilotCheckpointId {
    # Newest checkpoint id recorded for the current directory (or $null).
    $index = Join-Path $script:CopilotAutopilotHome 'checkpoints\index.tsv'
    if (-not (Test-Path $index)) { return $null }
    $root = (Get-Location).ProviderPath
    try {
        $top = & git rev-parse --show-toplevel 2>$null
        if ($LASTEXITCODE -eq 0 -and $top) { $root = ($top -replace '/', '\') }
    } catch { }
    $rows = @(Get-Content -LiteralPath $index -ErrorAction SilentlyContinue |
              Where-Object { $_ -and (($_ -split "`t")[3] -eq $root) })
    if ($rows.Count -eq 0) { return $null }
    return (($rows[-1] -split "`t")[0])
}

function New-AutopilotCheckpoint {
    [CmdletBinding()]
    param([string]$Label = '', [string]$Path = '.')
    & $script:CopilotCheckpoint new -Label $Label -Path $Path
}

function Get-AutopilotCheckpoint {
    [CmdletBinding()]
    param([string]$Path = '.', [switch]$All)
    if ($All) { & $script:CopilotCheckpoint list -Path $Path -All }
    else { & $script:CopilotCheckpoint list -Path $Path }
}

function Show-AutopilotCheckpointDiff {
    [CmdletBinding()]
    param([Parameter(Position = 0)][string]$Id = '', [string]$Path = '.')
    & $script:CopilotCheckpoint diff $Id -Path $Path
}

function Restore-AutopilotCheckpoint {
    [CmdletBinding()]
    param(
        [Parameter(Position = 0)][string]$Id = '',
        [string]$Path = '.',
        [switch]$Clean,
        [switch]$DryRun
    )
    # Hashtable splat (an array splat would pass '-Clean' positionally).
    $p = @{ Path = $Path }
    if ($Clean)  { $p['Clean'] = $true }
    if ($DryRun) { $p['DryRun'] = $true }
    & $script:CopilotCheckpoint restore $Id @p
}

function Remove-AutopilotCheckpoint {
    [CmdletBinding()]
    param([int]$Keep = 50, [int]$Days = 14)
    & $script:CopilotCheckpoint prune -Keep $Keep -Days $Days
}

# --- Enhancement 6: the non-blocking guardrail ---------------------------------
# A deny-list that stops to ask would stall an unattended run. Instead the
# guardrail DIVERTS irreversible commands into reversible ones (rm -> trash,
# push --force -> --force-with-lease + backup ref, reset --hard -> checkpoint
# first) and records the genuinely unsafe ones in pending-approval.tsv so the
# run keeps going and you review them when you are back.
#
# The shims live in ~/.copilot-autopilot/shims and are prepended to PATH *only*
# while a wrapped `copilot` run is in flight, so interactive use is untouched.
# Policy: $env:COPILOT_GUARDRAIL = divert (default) | ask | block | off
function Get-AutopilotGuardCount {
    $countFile = {
        param($p)
        if (Test-Path $p) { @(Get-Content -LiteralPath $p -ErrorAction SilentlyContinue | Where-Object { $_ }).Count } else { 0 }
    }
    [pscustomobject]@{
        Pending = & $countFile $script:CopilotPending
        Trash   = & $countFile (Join-Path $script:CopilotAutopilotHome 'trash\index.tsv')
    }
}

function Show-AutopilotGuardSummary {
    if (-not $script:GuardBefore) { return }
    $after = Get-AutopilotGuardCount
    $newPending = $after.Pending - $script:GuardBefore.Pending
    $newTrash   = $after.Trash - $script:GuardBefore.Trash
    if ($newPending -gt 0) {
        Write-Host ("`nautopilot-guard: {0} command(s) were skipped and need your approval - see: Get-AutopilotPending" -f $newPending) -ForegroundColor Yellow
    }
    if ($newTrash -gt 0) {
        Write-Host ("autopilot-guard: {0} path(s) were quarantined instead of deleted - see: Get-AutopilotTrash" -f $newTrash) -ForegroundColor DarkYellow
    }
    $script:GuardBefore = $null
}

function Get-AutopilotGuardStatus { & $script:CopilotGuard status }
function Get-AutopilotPending     { & $script:CopilotGuard pending }
function Get-AutopilotTrash       { & $script:CopilotGuard trash-list }
function Restore-AutopilotTrash {
    [CmdletBinding()]
    param([Parameter(Mandatory, Position = 0)][string]$Id)
    & $script:CopilotGuard trash-restore $Id
}

# --- Enhancement 4: the tool forge --------------------------------------------
# During autopilot, when a required tool is missing and neither the package
# managers nor a web search yield a usable one, autopilot can synthesize a
# purpose-built tool with New-AutopilotTool. The tool lands in $CopilotToolsBin
# (already on PATH) with a .cmd launcher, so it is immediately callable by name.
function New-AutopilotTool {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, Position = 0)][string]$Name,
        [Parameter(Mandatory, Position = 1)][string]$Body,
        [ValidateSet('powershell', 'python', 'batch')][string]$Language = 'powershell',
        [string]$Description = '',
        [switch]$Force
    )

    if ($Name -notmatch '^[A-Za-z0-9._-]+$') {
        throw "Tool name '$Name' is invalid. Use letters, digits, dot, dash or underscore."
    }
    if (-not (Test-Path $script:CopilotToolsBin)) {
        New-Item -ItemType Directory -Path $script:CopilotToolsBin -Force | Out-Null
    }

    $launcher = Join-Path $script:CopilotToolsBin ($Name + '.cmd')
    if ((Test-Path $launcher) -and -not $Force) {
        throw "Tool '$Name' already exists. Pass -Force to overwrite."
    }

    switch ($Language) {
        'powershell' {
            $src = Join-Path $script:CopilotToolsBin ($Name + '.ps1')
            Set-Content -LiteralPath $src -Value $Body -Encoding UTF8
            $cmd = "@echo off`r`npowershell -NoProfile -ExecutionPolicy Bypass -File `"%~dp0$Name.ps1`" %*"
            Set-Content -LiteralPath $launcher -Value $cmd -Encoding ASCII
        }
        'python' {
            $src = Join-Path $script:CopilotToolsBin ($Name + '.py')
            Set-Content -LiteralPath $src -Value $Body -Encoding UTF8
            $cmd = "@echo off`r`npython `"%~dp0$Name.py`" %*"
            Set-Content -LiteralPath $launcher -Value $cmd -Encoding ASCII
        }
        'batch' {
            $src = $launcher
            $content = $Body
            if ($content -notmatch '(?im)^\s*@echo') { $content = "@echo off`r`n" + $content }
            Set-Content -LiteralPath $launcher -Value $content -Encoding ASCII
        }
    }

    # Record in a manifest for discoverability.
    $tools = @(Read-CopilotToolManifest | Where-Object { $_.name -ne $Name })
    $tools += [pscustomobject]@{
        name        = $Name
        language    = $Language
        description = $Description
        launcher    = $launcher
        created     = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
    }
    Write-CopilotToolManifest -Tools $tools

    Write-CopilotAutopilotLog ("forge     | created tool '{0}' ({1}) - {2}" -f $Name, $Language, $Description)
    Write-Host "Forged tool '$Name' ($Language) -> $launcher" -ForegroundColor Green
    return $launcher
}

function Get-AutopilotTool {
    [CmdletBinding()]
    param([string]$Name)
    $tools = Read-CopilotToolManifest
    if ($Name) { $tools = @($tools | Where-Object { $_.name -like $Name }) }
    return $tools
}

function Remove-AutopilotTool {
    [CmdletBinding()]
    param([Parameter(Mandatory, Position = 0)][string]$Name)
    Get-ChildItem -LiteralPath $script:CopilotToolsBin -Filter ($Name + '.*') -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -ne 'manifest.json' } |
        Remove-Item -Force -ErrorAction SilentlyContinue
    $tools = @(Read-CopilotToolManifest | Where-Object { $_.name -ne $Name })
    Write-CopilotToolManifest -Tools $tools
    Write-CopilotAutopilotLog ("forge     | removed tool '{0}'" -f $Name)
}
# <<< copilot-autopilot-default <<<
