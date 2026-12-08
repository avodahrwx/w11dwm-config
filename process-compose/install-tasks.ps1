# Registers the scheduled tasks behind the process-compose desktop:
#
#   process-compose
#             runs at logon as the current user, NOT elevated: apps it
#             starts directly (yasb, Flow Launcher, AutoHotkey) inherit its
#             token, and an elevated yasb/Flow Launcher would break drag and
#             drop and launch everything as admin. conhost --headless keeps
#             its console window hidden.
#   komorebi, librehardwaremonitor, crystaldiskinfo
#             elevated, with no trigger. start-app.ps1 -Task runs them with
#             `schtasks /Run`, which needs no UAC prompt, so they get admin
#             rights while process-compose stays unelevated. komorebi needs
#             them to manage admin windows, LibreHardwareMonitor and
#             CrystalDiskInfo to read sensors and SMART data. Turn off each
#             app's own "start with Windows" option, which registers a
#             logon task of its own.
#   librehardwaremonitor-stop, crystaldiskinfo-stop
#             elevated, with no trigger: kill those apps, which the
#             unelevated process-compose can't (see Register-StopTask).
#
# It also removes the tasks of the wpm setup this replaced (wpmd,
# wpm-librehardwaremonitor, wpm-crystaldiskinfo). That doesn't stop a
# running wpmd.
#
# All run at priority 4 (normal). The task default of 7 makes the process,
# and every child it starts, run at BelowNormal.
#
# Run elevated (registering a Highest task needs it). Safe to re-run; it
# replaces the existing tasks. Pass -Start to launch process-compose now.

#Requires -RunAsAdministrator

param(
    # scoop's `current` junction survives updates, and running the exe
    # directly skips the scoop shim's extra process.
    [string]$ProcessComposeExe = "$HOME\.local\share\scoop\apps\process-compose\current\process-compose.exe",
    [string]$ConfigFile = "$HOME\.config\process-compose\process-compose.yaml",
    [string]$Port = '8099',
    [string]$KomorebicExe = "$env:ProgramFiles\komorebi\bin\komorebic-no-console.exe",
    [string]$KomorebiConfig = "$HOME\.config\komorebi\komorebi.json",
    [string]$LhmExe = (Get-Command LibreHardwareMonitor.exe -ErrorAction SilentlyContinue).Source,
    [string]$CrystalDiskInfoExe = "$env:ProgramFiles\CrystalDiskInfo\DiskInfo64.exe",
    [switch]$Start
)

$ErrorActionPreference = 'Stop'

if (-not $LhmExe) { throw "LibreHardwareMonitor.exe not on PATH; pass -LhmExe" }
foreach ($file in $ProcessComposeExe, $ConfigFile, $KomorebicExe, $LhmExe, $CrystalDiskInfoExe) {
    if (-not (Test-Path $file)) { throw "$file not found; pass its path as a parameter" }
}

# The API listens on localhost:$Port. On Windows there's no Unix socket
# option, so a token keeps other local users and programs out. pc.cmd reads
# the same file.
$stateDir = Join-Path $env:LOCALAPPDATA 'process-compose'
$tokenFile = Join-Path $stateDir 'api.token'
New-Item -ItemType Directory -Force -Path $stateDir | Out-Null
if (-not (Test-Path $tokenFile)) {
    $bytes = [byte[]]::new(32)
    [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
    [IO.File]::WriteAllText($tokenFile, (-join ($bytes | ForEach-Object { $_.ToString('x2') })))
}

$user = "$env:USERDOMAIN\$env:USERNAME"

function New-Settings {
    New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
        -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew -Priority 4
}

$pcArgs = "--headless `"$ProcessComposeExe`" up -t=false -f `"$ConfigFile`" -p $Port " +
    "--token-file `"$tokenFile`" -L `"$stateDir\server.log`""
Register-ScheduledTask -TaskName 'process-compose' -Force `
    -Description 'process-compose: starts and supervises the desktop apps (~/.config/process-compose)' `
    -Action (New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\conhost.exe" -Argument $pcArgs) `
    -Trigger (New-ScheduledTaskTrigger -AtLogOn -User $user) `
    -Principal (New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited) `
    -Settings (New-Settings) |
    Select-Object TaskName, State

# An elevated task must not run anything a normal user can change: that
# would hand admin rights to whoever can write the exe or drop a DLL next to
# it. The exes come from PATH by default, so check the exe and its folder
# (also the working directory) and refuse any that grant write access to
# anyone but SYSTEM, Administrators and TrustedInstaller. This runs
# elevated, so a test write would succeed; read the ACLs instead.
function Assert-AdminOnly([string]$Path) {
    $trusted = 'S-1-5-18', 'S-1-5-32-544', 'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464'
    # WriteData, AppendData, WriteExtendedAttributes, WriteAttributes, Delete,
    # ChangePermissions, TakeOwnership. Not Modify/FullControl as flags: they
    # include the read bits every Users ACE has.
    # Plus GENERIC_ALL and GENERIC_WRITE.
    $writeBits = 0x2 -bor 0x4 -bor 0x10 -bor 0x100 -bor 0x10000 -bor 0x40000 -bor 0x80000 -bor 0x10000000 -bor 0x40000000
    foreach ($item in (Get-Item -LiteralPath $Path), (Get-Item -LiteralPath (Split-Path $Path))) {
        $acl = Get-Acl -LiteralPath $item.FullName
        $owner = ([Security.Principal.NTAccount]$acl.Owner).Translate([Security.Principal.SecurityIdentifier]).Value
        if ($trusted -notcontains $owner) { throw "Refusing elevated task: $($item.FullName) is owned by $($acl.Owner)" }
        foreach ($ace in $acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier])) {
            if ($ace.AccessControlType -ne 'Allow' -or $trusted -contains $ace.IdentityReference.Value) { continue }
            # Inherit-only entries apply to children, not to this item.
            if ($ace.PropagationFlags -band [Security.AccessControl.PropagationFlags]::InheritOnly) { continue }
            # CREATOR OWNER only applies to new children, which inherit an owner we've just checked.
            if ($ace.IdentityReference.Value -eq 'S-1-3-0') { continue }
            if (([int] $ace.FileSystemRights) -band $writeBits) {
                $who = try { $ace.IdentityReference.Translate([Security.Principal.NTAccount]).Value } catch { $ace.IdentityReference.Value }
                throw "Refusing elevated task: $who can write $($item.FullName). Install it under Program Files or pass an admin-only path."
            }
        }
    }
}

function Register-ElevatedTask([string]$Name, [string]$Description, [string]$Exe, [string]$Arguments) {
    Assert-AdminOnly $Exe
    $action = if ($Arguments) {
        New-ScheduledTaskAction -Execute $Exe -Argument $Arguments -WorkingDirectory (Split-Path $Exe)
    } else {
        New-ScheduledTaskAction -Execute $Exe -WorkingDirectory (Split-Path $Exe)
    }
    Register-ScheduledTask -TaskName $Name -Force -Description $Description -Action $action `
        -Principal (New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Highest) `
        -Settings (New-Settings) |
        Select-Object TaskName, State
}

Register-ElevatedTask 'komorebi' `
    'komorebi, elevated; started by process-compose, not at logon' `
    $KomorebicExe "start --config `"$KomorebiConfig`""

Register-ElevatedTask 'librehardwaremonitor' `
    'LibreHardwareMonitor, elevated; started by process-compose, not at logon' `
    $LhmExe ''

Register-ElevatedTask 'crystaldiskinfo' `
    'CrystalDiskInfo, elevated; started by process-compose, not at logon' `
    $CrystalDiskInfoExe '/Startup'

# Stopping: the same user's unelevated processes can't kill or message
# elevated ones (Access denied, UIPI), so each elevated app without a stop
# command of its own (komorebi has `komorebic stop`) gets a no-trigger
# elevated task that kills it. stop-app.ps1 runs it with `schtasks /Run`.
# The action is taskkill.exe with fixed arguments: nothing in it lives in a
# user-writable folder, so the task can't be repurposed to run other code
# elevated.
function Register-StopTask([string]$Name, [string]$ImageName) {
    Register-ScheduledTask -TaskName "$Name-stop" -Force `
        -Description "Kills the elevated $ImageName; run by process-compose's stop-app.ps1" `
        -Action (New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\taskkill.exe" -Argument "/IM $ImageName /F") `
        -Principal (New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Highest) `
        -Settings (New-Settings) |
        Select-Object TaskName, State
}

Register-StopTask 'librehardwaremonitor' 'LibreHardwareMonitor.exe'
Register-StopTask 'crystaldiskinfo' 'DiskInfo64.exe'

foreach ($old in 'wpmd', 'wpm-librehardwaremonitor', 'wpm-crystaldiskinfo') {
    if (Get-ScheduledTask -TaskName $old -ErrorAction SilentlyContinue) {
        Unregister-ScheduledTask -TaskName $old -Confirm:$false
        Write-Host "removed old task $old"
    }
}

if ($Start -and -not (Get-Process process-compose -ErrorAction SilentlyContinue)) {
    Start-ScheduledTask -TaskName 'process-compose'
}
