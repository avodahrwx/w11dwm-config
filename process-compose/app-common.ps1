<#
.SYNOPSIS
    Shared by check-app.ps1, start-app.ps1 and stop-app.ps1 (dot-sourced).

.DESCRIPTION
    Get-App finds a desktop app the way all three scripts agree on: by
    process name, never by PID, so apps that reload or update themselves by
    replacing their process are still found. With -WindowClass and/or
    -WindowTitlePrefix, only processes that own a matching top-level window
    count. That tells one AutoHotkey script from another without reading
    command lines.

    The window helper is C#. Compiling it with Add-Type costs about a second
    and probes run every few seconds, so it is compiled once and cached as a
    DLL named by a hash of its source.
#>

$AppWindowSource = @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;

public static class PcAppWindows {
    public class Info {
        public IntPtr Handle; public int ProcessId; public string Class; public string Title;
        public bool Visible; public bool Hung;
    }

    delegate bool EnumProc(IntPtr hWnd, IntPtr lParam);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc proc, IntPtr lParam);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr hWnd, StringBuilder name, int max);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr hWnd, StringBuilder text, int max);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr hWnd);
    [DllImport("user32.dll")] static extern bool IsHungAppWindow(IntPtr hWnd);
    [DllImport("user32.dll", SetLastError = true)] static extern bool PostMessage(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam);

    // Top-level windows owned by the given PIDs.
    public static List<Info> ForProcesses(int[] pids) {
        var set = new HashSet<int>(pids);
        var found = new List<Info>();
        EnumWindows((hWnd, _) => {
            uint pid;
            GetWindowThreadProcessId(hWnd, out pid);
            if (set.Contains((int)pid)) {
                var cls = new StringBuilder(256);
                GetClassName(hWnd, cls, cls.Capacity);
                var title = new StringBuilder(1024);
                GetWindowText(hWnd, title, title.Capacity);
                found.Add(new Info {
                    Handle = hWnd, ProcessId = (int)pid, Class = cls.ToString(), Title = title.ToString(),
                    Visible = IsWindowVisible(hWnd), Hung = IsHungAppWindow(hWnd)
                });
            }
            return true;
        }, IntPtr.Zero);
        return found;
    }

    [DllImport("user32.dll", SetLastError = true)] static extern IntPtr SendMessageTimeout(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam, uint flags, uint timeoutMs, out IntPtr result);

    // Sends WM_NULL and waits up to timeoutMs for the window's thread to
    // handle it. IsHungAppWindow alone misses a frozen app with nothing
    // queued (Windows only calls a window hung once messages pile up);
    // this asks directly. SMTO_ABORTIFHUNG (2) returns at once for a window
    // Windows already considers hung.
    public static bool Responds(IntPtr hWnd, uint timeoutMs) {
        IntPtr result;
        return SendMessageTimeout(hWnd, 0, IntPtr.Zero, IntPtr.Zero, 2, timeoutMs, out result) != IntPtr.Zero;
    }

    // Posts WM_CLOSE. Returns 0 on success, else the Win32 error (5 means
    // UIPI refused: the window belongs to a process of higher integrity).
    public static int Close(IntPtr hWnd) {
        return PostMessage(hWnd, 0x0010, IntPtr.Zero, IntPtr.Zero) ? 0 : Marshal.GetLastWin32Error();
    }
}
'@

function Import-AppWindowHelper {
    if ('PcAppWindows' -as [type]) { return }
    $sha = [Security.Cryptography.SHA256]::Create()
    $hash = -join ($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($AppWindowSource))[0..7] | ForEach-Object { $_.ToString('x2') })
    $cache = Join-Path $env:LOCALAPPDATA 'process-compose'
    $dll = Join-Path $cache "PcAppWindows-$hash.dll"
    if (-not (Test-Path -LiteralPath $dll)) {
        # Probes run in parallel: compile to a private name, then move it
        # into place. If another probe won the race, load our own copy.
        New-Item -ItemType Directory -Force -Path $cache | Out-Null
        $mine = Join-Path $cache "PcAppWindows-$hash-$PID.dll"
        Add-Type -TypeDefinition $AppWindowSource -OutputAssembly $mine
        try { Move-Item -LiteralPath $mine -Destination $dll -ErrorAction Stop }
        catch { Add-Type -Path $mine; return }
    }
    Add-Type -Path $dll
}

<#
    Returns the app's hung visible windows (none: responsive). A window is
    hung if Windows says so or it doesn't handle WM_NULL within
    $ResponseTimeoutMs. Windows on one thread answer together, so this stops
    at the first that doesn't. Processes younger than $StartupGraceSec are
    never judged (startup, reload). $App must come from Get-App -WithWindows.
#>
function Get-HungWindow($App, [int] $StartupGraceSec, [int] $ResponseTimeoutMs) {
    $young = @($App.Processes | Where-Object {
        try { ((Get-Date) - $_.StartTime).TotalSeconds -lt $StartupGraceSec } catch { $false }
    })
    if ($young.Count -gt 0) { return }
    $visible = @($App.Windows | Where-Object Visible)
    $hung = @($visible | Where-Object Hung)
    if ($hung.Count -eq 0) {
        $hung = @($visible | Where-Object { -not [PcAppWindows]::Responds($_.Handle, $ResponseTimeoutMs) } | Select-Object -First 1)
    }
    $hung
}

<#
    Returns { Processes; Windows }: the app's processes and, when window
    matching or -WithWindows asks for them, their top-level windows. With
    window matching, Windows holds only the matching windows.
#>
function Get-App {
    param(
        [Parameter(Mandatory)] [string] $ProcessName,
        [string] $WindowClass = '',
        [string] $WindowTitlePrefix = '',
        [switch] $WithWindows
    )
    $procs = @(Get-Process -Name $ProcessName -ErrorAction SilentlyContinue)
    $matching = [bool] ($WindowClass -or $WindowTitlePrefix)
    $windows = @()
    if ($procs.Count -gt 0 -and ($matching -or $WithWindows)) {
        Import-AppWindowHelper
        $windows = @([PcAppWindows]::ForProcesses([int[]] $procs.Id))
    }
    if ($matching) {
        $windows = @($windows | Where-Object {
            ((-not $WindowClass) -or $_.Class -eq $WindowClass) -and
            ((-not $WindowTitlePrefix) -or $_.Title.StartsWith($WindowTitlePrefix, [StringComparison]::OrdinalIgnoreCase))
        })
        $owners = @($windows | ForEach-Object ProcessId)
        $procs = @($procs | Where-Object { $owners -contains $_.Id })
    }
    [pscustomobject]@{ Processes = $procs; Windows = $windows }
}

# Describes the app for log lines: "AutoHotkey64_UIA with window 'C:\…'".
function Format-AppName([string] $ProcessName, [string] $WindowClass, [string] $WindowTitlePrefix) {
    $what = $ProcessName
    if ($WindowTitlePrefix) { $what += " with window '$WindowTitlePrefix*'" }
    elseif ($WindowClass) { $what += " with a $WindowClass window" }
    $what
}
