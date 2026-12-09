# >>> claude-autopilot-default >>>
# Loaded after copilot-autopilot.ps1 to reuse logging, checkpoints and guardrails.
function claude {
    $forwarded = @()
    $inject = $true
    $explicitBypass = $false
    foreach ($a in $args) {
        if ($a -ceq '--no-auto') { $inject = $false; continue }
        $forwarded += $a
    }

    if ($env:CLAUDE_NO_AUTOPILOT -and $env:CLAUDE_NO_AUTOPILOT -notin @('0', 'false')) {
        $inject = $false
    }
    if ($forwarded.Count -gt 0 -and $forwarded[0] -cin @(
        'auth', 'mcp', 'plugin', 'plugins', 'install', 'update', 'upgrade',
        'doctor', 'setup-token', 'help', 'agents', 'attach', 'auto-mode',
        'daemon', 'gateway', 'import', 'logs', 'purge', 'remote-control', 'rc',
        'respawn', 'rm', 'self-hosted-runner', 'stop', 'kill', 'ultrareview'
    )) { $inject = $false }

    for ($i = 0; $i -lt $forwarded.Count; $i++) {
        $a = $forwarded[$i]
        if ($a -ceq '--') { break }
        if ($a -cmatch '^(--help|-h|--version|-v|-V|--dangerously-skip-permissions|--allow-dangerously-skip-permissions|--permission-mode|--allowedTools|--allowed-tools|--disallowedTools|--disallowed-tools|--tools)(=|$)') {
            $inject = $false
        }
        if ($a -ceq '--dangerously-skip-permissions' -or
            $a -ceq '--permission-mode=bypassPermissions' -or
            ($a -ceq '--permission-mode' -and $i + 1 -lt $forwarded.Count -and
             $forwarded[$i + 1] -ceq 'bypassPermissions')) {
            $explicitBypass = $true
        }
    }

    # Exclude this function and aliases; support native and npm installations.
    $binary = Get-Command claude -CommandType Application,ExternalScript -ErrorAction Stop |
        Select-Object -First 1
    $autoRun = $inject -or $explicitBypass
    if (-not $autoRun) {
        Write-CopilotAutopilotLog ("manual    | claude {0}" -f ($forwarded -join ' '))
        & $binary.Source @forwarded
        $code = $LASTEXITCODE
        $global:LASTEXITCODE = $code
        return
    }

    $cpId = New-AutopilotRunCheckpoint -Prompt ($forwarded -join ' ')
    $suffix = if ($cpId) { " [checkpoint $cpId]" } else { '' }
    Write-CopilotAutopilotLog ("autopilot | claude {0}{1}" -f ($forwarded -join ' '), $suffix)
    if ($inject) { $forwarded = @('--dangerously-skip-permissions') + $forwarded }

    $prevPath = $env:PATH
    $prevActive = $env:COPILOT_AUTOPILOT_ACTIVE
    $prevGuard = $script:GuardBefore
    $script:GuardBefore = Get-AutopilotGuardCount
    $code = $null
    try {
        if (Test-Path $script:CopilotShims) { $env:PATH = "$script:CopilotShims;$env:PATH" }
        $env:COPILOT_AUTOPILOT_ACTIVE = '1'
        & $binary.Source @forwarded
        $code = $LASTEXITCODE
    }
    finally {
        $env:PATH = $prevPath
        if ($null -ne $prevActive) { $env:COPILOT_AUTOPILOT_ACTIVE = $prevActive }
        else { Remove-Item Env:COPILOT_AUTOPILOT_ACTIVE -ErrorAction SilentlyContinue }
        try {
            Show-AutopilotGuardSummary 6>&1 |
                ForEach-Object { [Console]::Error.WriteLine([string]$_) }
        }
        finally {
            $script:GuardBefore = $prevGuard
            if ($null -ne $code) { $global:LASTEXITCODE = $code }
        }
    }
}
# <<< claude-autopilot-default <<<
