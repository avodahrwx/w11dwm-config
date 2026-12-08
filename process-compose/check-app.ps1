<#
.SYNOPSIS
    Liveness/readiness probe for a desktop app, found by process name.

.DESCRIPTION
    Exit codes:
      0  running (and, with -Hang, no visible window is "Not Responding")
      1  not running
      2  hung: a visible top-level window fails IsHungAppWindow or
         doesn't handle WM_NULL within -ResponseTimeoutMs

    Run through `powershell.exe -NoProfile "<command>"`, as process-compose
    does, any failure exits 1: -Command reports success or failure, not the
    script's code. The output line says which case it was.

    A failing liveness probe makes process-compose run `command` again, not
    `shutdown.command`, so start-app.ps1 -Hang must get rid of a hung app.

    The app is found by process name, never by PID, so an app that reloads
    or updates itself by replacing its process still passes. With
    -WindowClass / -WindowTitlePrefix, only processes owning a matching
    window count (see app-common.ps1). process-compose supplies the
    interval, timeout and failure count; this script checks once.
#>
param(
    # Process name without .exe, as Get-Process shows it.
    [Parameter(Mandatory)] [string] $ProcessName,
    [string] $WindowClass = '',
    [string] $WindowTitlePrefix = '',
    # Also fail if a visible window of the app is hung.
    [switch] $Hang,
    # Skip the hang check for processes younger than this (startup, reload).
    [int] $StartupGraceSec = 45,
    # How long a visible window may take to handle WM_NULL before it counts as hung.
    [int] $ResponseTimeoutMs = 2000
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'app-common.ps1')

$app = Get-App -ProcessName $ProcessName -WindowClass $WindowClass -WindowTitlePrefix $WindowTitlePrefix -WithWindows:$Hang
$name = Format-AppName $ProcessName $WindowClass $WindowTitlePrefix
if ($app.Processes.Count -eq 0) {
    Write-Output "$name not running"
    exit 1
}
if (-not $Hang) { exit 0 }

# Keep the probe's timeout_seconds above -ResponseTimeoutMs.
$hung = @(Get-HungWindow $app $StartupGraceSec $ResponseTimeoutMs)
if ($hung.Count -gt 0) {
    Write-Output "$name hung: '$($hung[0].Title)' window not responding"
    exit 2
}
exit 0
