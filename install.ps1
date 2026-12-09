#requires -Version 5.1
<#
.SYNOPSIS
    Install/update the Copilot and Claude Code wrappers into both PowerShell profiles.
.DESCRIPTION
    Idempotently inserts the marker-delimited blocks from
    assets/copilot-autopilot.ps1 and assets/claude-autopilot.ps1 (CLI wrappers), plus
    assets/editor-autopilot.ps1 (the VS Code / Antigravity / fork configurator)
    into the PowerShell 7 and Windows PowerShell 5.1 profiles. If a block already
    exists (between its markers) it is replaced; otherwise it is appended.
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

# Each asset ships its own marker-delimited block. Install them all.
$assets = @(
    [pscustomobject]@{ File = 'copilot-autopilot.ps1'; Begin = '# >>> copilot-autopilot-default >>>'; End = '# <<< copilot-autopilot-default <<<' }
    [pscustomobject]@{ File = 'claude-autopilot.ps1'; Begin = '# >>> claude-autopilot-default >>>'; End = '# <<< claude-autopilot-default <<<' }
    [pscustomobject]@{ File = 'editor-autopilot.ps1';  Begin = '# >>> copilot-autopilot-editors >>>'; End = '# <<< copilot-autopilot-editors <<<' }
)

# Both profile locations under Documents (works whether or not the profile exists yet).
$docs = [Environment]::GetFolderPath('MyDocuments')
$targets = @(
    (Join-Path $docs 'PowerShell\Microsoft.PowerShell_profile.ps1'),
    (Join-Path $docs 'WindowsPowerShell\Microsoft.PowerShell_profile.ps1')
)

foreach ($profilePath in $targets) {
    $dir = Split-Path -Parent $profilePath
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }

    $existing = if (Test-Path $profilePath) { Get-Content -LiteralPath $profilePath -Raw } else { '' }

    foreach ($asset in $assets) {
        $assetPath = Join-Path $PSScriptRoot ('assets\' + $asset.File)
        if (-not (Test-Path $assetPath)) { throw "Missing asset: $assetPath" }
        $block = (Get-Content -LiteralPath $assetPath -Raw).TrimEnd()

        $pattern = [regex]::Escape($asset.Begin) + '.*?' + [regex]::Escape($asset.End)
        if ([regex]::IsMatch($existing, $pattern, 'Singleline')) {
            # Script-block replacement so backslashes/`$` in the block stay literal.
            $existing = [regex]::Replace($existing, $pattern, { param($m) $block }, 'Singleline')
            Write-Host "Updated $($asset.File) block in $profilePath" -ForegroundColor Yellow
        }
        else {
            $sep = if ([string]::IsNullOrWhiteSpace($existing)) { '' } else { "`r`n`r`n" }
            $existing = $existing.TrimEnd() + $sep + $block + "`r`n"
            Write-Host "Appended $($asset.File) block to $profilePath" -ForegroundColor Green
        }
    }

    Set-Content -LiteralPath $profilePath -Value $existing -Encoding UTF8
}

# The checkpoint engine ships as a standalone tool so it is callable from any
# shell - including the non-profile subshells the Copilot CLI itself spawns.
$toolsBin = Join-Path $env:USERPROFILE '.copilot-autopilot\tools'
if (-not (Test-Path $toolsBin)) { New-Item -ItemType Directory -Path $toolsBin -Force | Out-Null }
$cpSource = Join-Path $PSScriptRoot 'assets\autopilot-checkpoint.ps1'
if (-not (Test-Path $cpSource)) { throw "Missing asset: $cpSource" }
Copy-Item -LiteralPath $cpSource -Destination (Join-Path $toolsBin 'autopilot-checkpoint.ps1') -Force
$cpLauncher = Join-Path $toolsBin 'autopilot-checkpoint.cmd'
Set-Content -LiteralPath $cpLauncher -Encoding ASCII -Value @"
@echo off
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0autopilot-checkpoint.ps1" %*
"@
Write-Host "Installed autopilot-checkpoint into $toolsBin" -ForegroundColor Green

# The guardrail engine + its PATH shims. The shims dir is deliberately NOT put
# on PATH here: the wrapper prepends it only while a `copilot` run is in flight,
# so interactive commands are never intercepted.
$guardSource = Join-Path $PSScriptRoot 'assets\autopilot-guard.ps1'
if (-not (Test-Path $guardSource)) { throw "Missing asset: $guardSource" }
Copy-Item -LiteralPath $guardSource -Destination (Join-Path $toolsBin 'autopilot-guard.ps1') -Force
Set-Content -LiteralPath (Join-Path $toolsBin 'autopilot-guard.cmd') -Encoding ASCII -Value @"
@echo off
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0autopilot-guard.ps1" %*
"@

$shimsDir = Join-Path $env:USERPROFILE '.copilot-autopilot\shims'
if (-not (Test-Path $shimsDir)) { New-Item -ItemType Directory -Path $shimsDir -Force | Out-Null }

# Resolve the real binaries once, so the shim never has to search PATH at
# runtime. Our own dirs are excluded: the installer may itself run inside an
# autopilot session, and baking a shim path into a shim would recurse forever.
$ourDirs = @($shimsDir, $toolsBin)
$realGit = @(Get-Command git.exe -All -ErrorAction SilentlyContinue |
             Select-Object -ExpandProperty Source |
             Where-Object { $_ -like '*.exe' -and (Split-Path -Parent $_) -notin $ourDirs }) |
           Select-Object -First 1
if (-not $realGit) { $realGit = 'git.exe' }

# Git for Windows ships a real POSIX rm; use it for the pass-through path.
$realRm = @(Get-Command rm.exe -All -ErrorAction SilentlyContinue |
            Select-Object -ExpandProperty Source |
            Where-Object { $_ -like '*.exe' -and (Split-Path -Parent $_) -notin $ourDirs }) |
          Select-Object -First 1
if (-not $realRm) {
    $guess = Join-Path (Split-Path -Parent (Split-Path -Parent $realGit)) 'usr\bin\rm.exe'
    if (Test-Path $guess) { $realRm = $guess }
}
if (-not $realRm) { $realRm = '' }

foreach ($shim in @('git.cmd', 'rm.cmd')) {
    $tmpl = Join-Path $PSScriptRoot ('assets\shims\' + $shim + '.tmpl')
    if (-not (Test-Path $tmpl)) { throw "Missing asset: $tmpl" }
    $body = (Get-Content -LiteralPath $tmpl -Raw).Replace('@@REAL_GIT@@', $realGit).Replace('@@REAL_RM@@', $realRm)
    Set-Content -LiteralPath (Join-Path $shimsDir $shim) -Value $body -Encoding ASCII
}
Write-Host "Installed guardrail shims (git, rm) into $shimsDir" -ForegroundColor Green

Write-Host "`nDone. Reload with:  . `$PROFILE" -ForegroundColor Cyan
Write-Host "CLI wrappers: copilot / claude (trusted environments only; --no-auto disables injection)" -ForegroundColor Cyan
Write-Host "Then configure editors with:  Set-EditorAutopilot" -ForegroundColor Cyan
Write-Host "Recovery points:  autopilot-checkpoint list  /  Restore-AutopilotCheckpoint -DryRun" -ForegroundColor Cyan
Write-Host "Guardrail:        Get-AutopilotGuardStatus  /  Get-AutopilotPending" -ForegroundColor Cyan
