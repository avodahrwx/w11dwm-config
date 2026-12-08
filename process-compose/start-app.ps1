<#
.SYNOPSIS
    Starts a desktop app detached, unless it is already running, and exits.

.DESCRIPTION
    Used as the `command` of an `is_daemon` process: process-compose runs
    this, it returns, and the liveness probe (check-app.ps1) watches the app
    by name from then on. An app that is already running is adopted as is,
    so restarting process-compose never starts a second copy.

    Give -Exe to start the app directly (it runs unelevated, like
    process-compose), or -Task to run a scheduled task instead. Elevated
    apps use a task with no trigger, registered by install-tasks.ps1:
    `schtasks /Run` starts it elevated without a UAC prompt.

    -WindowClass / -WindowTitlePrefix decide what counts as "already
    running"; see app-common.ps1.

    With -Hang, a running app is adopted only if it responds; a hung one is
    killed and started again. Pass the same -Hang options as the liveness
    probe: when that probe fails, process-compose runs this `command` again
    without running `shutdown.command` first, so this is what restarts a
    hung app. Killing works for unelevated apps only.
#>
[CmdletBinding(DefaultParameterSetName = 'Exe')]
param(
    [Parameter(Mandatory)] [string] $ProcessName,
    [Parameter(Mandatory, ParameterSetName = 'Exe')] [string] $Exe,
    [Parameter(ParameterSetName = 'Exe')] [string[]] $ArgumentList = @(),
    [Parameter(ParameterSetName = 'Exe')] [string] $WorkingDirectory = '',
    [Parameter(Mandatory, ParameterSetName = 'Task')] [string] $Task,
    [string] $WindowClass = '',
    [string] $WindowTitlePrefix = '',
    [switch] $Hang,
    [int] $StartupGraceSec = 45,
    [int] $ResponseTimeoutMs = 2000
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'app-common.ps1')

$name = Format-AppName $ProcessName $WindowClass $WindowTitlePrefix
$app = Get-App -ProcessName $ProcessName -WindowClass $WindowClass -WindowTitlePrefix $WindowTitlePrefix -WithWindows:$Hang
$running = $app.Processes
if ($running.Count -gt 0) {
    $hung = if ($Hang) { @(Get-HungWindow $app $StartupGraceSec $ResponseTimeoutMs) } else { @() }
    if ($hung.Count -eq 0) {
        Write-Output "$name already running (pid $($running.Id -join ', ')); adopting it"
        exit 0
    }
    Write-Output "$name is hung ('$($hung[0].Title)' window not responding); killing pid $($running.Id -join ', ')"
    $running | Stop-Process -Force
    $ids = [int[]] @($running.Id)
    $deadline = (Get-Date).AddSeconds(10)
    while (@(Get-Process -Id $ids -ErrorAction SilentlyContinue).Count -gt 0) {
        if ((Get-Date) -gt $deadline) { throw "$name still running 10s after the kill" }
        Start-Sleep -Milliseconds 250
    }
}

if ($Task) {
    $out = & schtasks.exe /Run /TN $Task 2>&1
    if ($LASTEXITCODE) { throw "schtasks /Run /TN $Task failed ($LASTEXITCODE): $out" }
    Write-Output "started $name via scheduled task '$Task'"
    exit 0
}

if (-not (Test-Path -LiteralPath $Exe)) { throw "Executable not found: $Exe" }
if (-not $WorkingDirectory) { $WorkingDirectory = Split-Path -Parent $Exe }

$params = @{ FilePath = $Exe; WorkingDirectory = $WorkingDirectory; PassThru = $true }
if ($ArgumentList) { $params.ArgumentList = $ArgumentList }
$p = Start-Process @params
Write-Output "started $name (pid $($p.Id))"
