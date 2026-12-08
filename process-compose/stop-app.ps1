<#
.SYNOPSIS
    Stops a desktop app gracefully, then by force after a timeout.

.DESCRIPTION
    Used as `shutdown.command`:

      1. Ask the app to quit: run -CloseCommand if given; otherwise post
         WM_CLOSE to its windows matching -WindowClass / -WindowTitlePrefix,
         or, with neither, call CloseMainWindow (visible main window only).
      2. Wait up to -TimeoutSec for those processes to exit.
      3. Kill what is left. This fails (Access denied) for elevated and
         UIAccess apps, and UIPI blocks window messages to them too, so
         such apps need a -CloseCommand that can reach them.
      4. Run -AfterCommand, if given, whether or not the app was running.

    Only the processes Get-App matched are touched (see app-common.ps1), so
    other AutoHotkey scripts survive stopping the primary one.

    Keep -TimeoutSec, plus 5s with -AfterCommand, below the process's
    shutdown.timeout_seconds.
    process-compose doesn't capture shutdown-command output, so every step
    is also appended to %LOCALAPPDATA%\process-compose\shutdown.log.
#>
param(
    [Parameter(Mandatory)] [string] $ProcessName,
    [string] $WindowClass = '',
    [string] $WindowTitlePrefix = '',
    # Command and arguments that ask the app to quit: 'yasbc.exe', 'stop'.
    [string[]] $CloseCommand = @(),
    # Command and arguments to run afterwards: 'komorebic.exe', 'restore-windows'.
    [string[]] $AfterCommand = @(),
    [int] $TimeoutSec = 5
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'app-common.ps1')

$stopLog = Join-Path $env:LOCALAPPDATA 'process-compose\shutdown.log'
# ordered_shutdown stops independent apps in parallel: take turns writing.
$stopLogLock = [Threading.Mutex]::new($false, 'Local\process-compose-shutdown-log')
function Write-StopLog([string] $Message) {
    $line = '{0:yy-MM-dd HH:mm:ss.fff} {1}: {2}' -f (Get-Date), $ProcessName, $Message
    $owned = $false
    try {
        try { $owned = $stopLogLock.WaitOne(2000) } catch [Threading.AbandonedMutexException] { $owned = $true }
        Add-Content -LiteralPath $stopLog -Value $line
    } catch {
        # Never let logging stop the stop.
    } finally {
        if ($owned) { $stopLogLock.ReleaseMutex() }
    }
    Write-Output $line
}

# Runs a command, logging its output, and gives up on it after $WaitSec:
# `yasbc stop` waits on yasb, so a hung yasb would block it forever, and
# process-compose would kill this script before it got to the kill step.
function Invoke-StopCommand([string] $What, [string[]] $Command, [int] $WaitSec) {
    # Keep $rest an array: `$exe, $rest = $Command` leaves a lone argument as
    # a string, and splatting a string passes it one character at a time.
    $exe = $Command[0]
    $rest = @($Command | Select-Object -Skip 1)
    # ProcessStartInfo takes one argument string: quote what has spaces.
    $argLine = ($rest | ForEach-Object { if ($_ -match '\s') { '"' + $_ + '"' } else { $_ } }) -join ' '
    Write-StopLog "${What}: $($Command -join ' ')"

    $psi = [Diagnostics.ProcessStartInfo]::new($exe, $argLine)
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    try {
        $readers = @()
        $shellExecuted = $false
        try {
            $p = [Diagnostics.Process]::Start($psi)
            # Read asynchronously so a chatty command can't fill its pipe and block.
            $readers = $p.StandardOutput.ReadToEndAsync(), $p.StandardError.ReadToEndAsync()
        } catch {
            # ERROR_ELEVATION_REQUIRED (740): the exe's manifest asks for
            # uiAccess (AutoHotkey64_UIA.exe) or admin. CreateProcess
            # refuses it; ShellExecute runs it, without its output.
            # PowerShell wraps exceptions from .NET methods: unwrap first.
            $ex = $_.Exception
            if ($ex -is [Management.Automation.MethodInvocationException]) { $ex = $ex.InnerException }
            if (-not ($ex -is [ComponentModel.Win32Exception] -and $ex.NativeErrorCode -eq 740)) { throw }
            Write-StopLog '  needs uiAccess/elevation: running it through ShellExecute (no output)'
            $psi = [Diagnostics.ProcessStartInfo]::new($exe, $argLine)
            $psi.UseShellExecute = $true
            $p = [Diagnostics.Process]::Start($psi)
            $shellExecuted = $true
        }
        if ($shellExecuted) {
            # The handle ShellExecute returns for a uiAccess launch never
            # signals, so watch the PID instead; the exit code is lost.
            $until = (Get-Date).AddSeconds($WaitSec)
            while ((Get-Process -Id $p.Id -ErrorAction SilentlyContinue) -and (Get-Date) -lt $until) {
                Start-Sleep -Milliseconds 100
            }
            $done = -not (Get-Process -Id $p.Id -ErrorAction SilentlyContinue)
            if ($done) { Write-StopLog '  done (exit code unknown)' }
        } else {
            $done = $p.WaitForExit([Math]::Max(0, $WaitSec) * 1000)
            if ($done) {
                foreach ($r in $readers) {
                    $r.Result -split "`r?`n" | Where-Object { $_ } | ForEach-Object { Write-StopLog "  $_" }
                }
                if ($p.ExitCode) { Write-StopLog "  exit code $($p.ExitCode)" }
            }
        }
        if (-not $done) {
            Write-StopLog "  no answer after ${WaitSec}s; abandoning it"
            try { $p.Kill() } catch {}
        }
    } catch {
        Write-StopLog "  failed: $_"
    }
}

function Get-Alive([int[]] $Ids) {
    @(Get-Process -Id $Ids -ErrorAction SilentlyContinue)
}

function Stop-App {
    $app = Get-App -ProcessName $ProcessName -WindowClass $WindowClass -WindowTitlePrefix $WindowTitlePrefix
    # Not @($app.Processes.Id): with no processes that is @($null), PID 0.
    $ids = [int[]] @($app.Processes | ForEach-Object Id)
    if ($ids.Count -eq 0) {
        Write-StopLog 'not running'
        return
    }

    # One deadline covers the close command and the wait for exit, so the
    # whole stop stays under -TimeoutSec plus the kill.
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    if ($CloseCommand) {
        Invoke-StopCommand 'asking it to quit' $CloseCommand ([int] ($deadline - (Get-Date)).TotalSeconds)
    } elseif ($app.Windows.Count -gt 0) {
        Write-StopLog "posting WM_CLOSE to $($app.Windows.Count) window(s)"
        foreach ($w in $app.Windows) {
            $err = [PcAppWindows]::Close($w.Handle)
            if ($err) { Write-StopLog "  refused (Win32 error $err) by pid $($w.ProcessId) '$($w.Title)'" }
        }
    } else {
        Write-StopLog 'sending WM_CLOSE to the main window'
        foreach ($p in $app.Processes) {
            if (-not $p.CloseMainWindow()) { Write-StopLog "  pid $($p.Id) has no visible main window" }
        }
    }

    while ((Get-Date) -lt $deadline) {
        if ((Get-Alive $ids).Count -eq 0) {
            Write-StopLog 'exited'
            return
        }
        Start-Sleep -Milliseconds 250
    }

    $left = Get-Alive $ids
    Write-StopLog "still running after ${TimeoutSec}s; killing pid $($left.Id -join ', ')"
    foreach ($p in $left) {
        try { $p | Stop-Process -Force } catch { Write-StopLog "  kill failed: $_" }
    }
}

Stop-App
if ($AfterCommand) { Invoke-StopCommand 'then' $AfterCommand 5 }
