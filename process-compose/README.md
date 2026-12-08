# process-compose desktop

[process-compose](https://github.com/F1bonacc1/process-compose) starts the
Windows desktop at logon and keeps it running: komorebi, yasb, AutoHotkey and
Flow Launcher, plus LibreHardwareMonitor and CrystalDiskInfo for yasb. It
also follows apps that replace their own process when they reload, restart
or update. It replaced [wpm](https://github.com/LGUG2Z/wpm) in December 2026,
after these problems went unanswered upstream: wpm only health-checks a unit
once, `stop` restarts `Restart = "Always"` units, and it has no graceful
shutdown.

| File | Purpose |
| --- | --- |
| `process-compose.yaml` | The six apps, their probes, stop commands and start order. |
| `start-app.ps1` | Starts an app (directly, or through a scheduled task) unless it's already running. |
| `check-app.ps1` | Readiness and liveness probe: is the app running, and with `-Hang`, are its windows responding? |
| `stop-app.ps1` | Stops an app gracefully, then by force; logs to `%LOCALAPPDATA%\process-compose\shutdown.log`. |
| `app-common.ps1` | Shared by the three scripts: finds an app by process name and, optionally, window. |
| `exit-ahk.ahk` | Asks the main AutoHotkey script to exit, as its tray menu's Exit does. |
| `install-tasks.ps1` | The scheduled tasks: `process-compose` at logon, and the elevated app and stop tasks. |

## How it works

Every app is an `is_daemon` process:

- `command` runs `start-app.ps1`. It starts the app and returns, or, if the
  app is already running, takes it over without starting a second copy.
- The probes run `check-app.ps1`, which finds the app **by process name**,
  never by PID. When yasb or Flow Launcher reloads by starting a new process
  and exiting the old one, the probe just sees the new one.
- `shutdown.command` runs `stop-app.ps1`.

Because nothing tracks a PID, process-compose can be killed and restarted
without touching the apps: the new instance takes them over where they are.

`availability.restart: always` brings an app back when its liveness probe
fails three times in a row (about 30 s, long enough to ride out a reload).
`pc process stop <name>` keeps an app stopped until `pc process start <name>`.

### Hangs

yasb's probe also checks that its visible windows respond. A window counts as
hung if Windows already reports it "Not Responding" (`IsHungAppWindow`), or if
it doesn't answer a `WM_NULL` message within 2 seconds. The second check is
needed because Windows only flags a frozen window once messages pile up, and
a frozen bar nobody touches can go unflagged for minutes. The check skips the
first 45 s after yasb starts.

When a liveness probe fails, process-compose runs `command` again but not
`shutdown.command`, so a frozen app would just be adopted again. That's why
yasb's `command` also has `-Hang`: `start-app.ps1` kills a hung yasb before
starting a new one.

### Elevation

process-compose runs unelevated, and so does everything it starts directly.
An elevated yasb or Flow Launcher would break drag and drop, and everything
launched from Flow would run as admin. komorebi (to manage admin windows),
LibreHardwareMonitor (sensors) and CrystalDiskInfo (SMART data) need admin,
so each has an elevated scheduled task with no trigger, and `start-app.ps1
-Task` runs it with `schtasks /Run`, which needs no UAC prompt.

An unelevated process can't kill or send window messages to an elevated one
(Access denied, UIPI), so those apps need their own way to stop:

| App | Stop |
| --- | --- |
| komorebi | `komorebic stop`, then `komorebic restore-windows` |
| LibreHardwareMonitor, CrystalDiskInfo | `schtasks /Run` of an elevated `<name>-stop` task that runs `taskkill`. The task's action is a fixed System32 command, so it can't be pointed at other code. |
| AutoHotkey | `exit-ahk.ahk`, run on the UIA build (below) |

AutoHotkey runs on the UIA build (`AutoHotkey64_UIA.exe`) so its hotkeys work
while an admin window has focus. It isn't elevated, but it gets the same
protection. `exit-ahk.ahk` runs on the UIA build too, which UIPI lets through,
and posts the script's tray Exit command, so `OnExit` handlers run.
`AutoHotkey64_UIA.exe` only starts through ShellExecute, which `stop-app.ps1`
falls back to.

The UIA build also hides its command line from unelevated processes, so the
main script is identified by its hidden window, `<script path> -
AutoHotkey v<version>` (`-WindowClass AutoHotkey -WindowTitlePrefix ...`).
That also tells it apart from other AutoHotkey scripts.

yasb stops with `yasbc stop`, Flow Launcher with `WM_CLOSE` to its hidden
main window (it saves its settings and exits). Any stop command that doesn't
return in time is abandoned and the app is killed, so a frozen yasb can't
stall a shutdown.

### Start order

AutoHotkey starts first, then komorebi, LibreHardwareMonitor and
CrystalDiskInfo, and yasb once those three are ready. Flow Launcher doesn't
wait for anything. `pc down` stops them in reverse.

If LibreHardwareMonitor or CrystalDiskInfo fails to start, yasb waits for it.
Fix the app, then `pc process start yasb`.

## Shell

Commands and probes run as `powershell.exe -NoProfile "<command>"`
(`shell:` in the YAML). The Windows default, `cmd /C`, broke paths with
spaces: process-compose escapes quotes as `\"`, which cmd doesn't
understand. pwsh doesn't work either. process-compose passes the shell
exactly one argument, and pwsh treats a bare string as a script file, so
there's no way to give it `-NoProfile`; with my profile loaded, every probe
took about 5 s. Windows PowerShell 5.1 runs a bare string as a command, so
`-NoProfile` is all it needs, and a probe takes about 0.3 s.

process-compose expands `$VAR` everywhere in the YAML, so write a PowerShell
`$` as `$$`, and keep logic in the `.ps1` files. The scripts depend on an
execution policy that allows local scripts (RemoteSigned).

## Using it

`pc` (`~/.local/bin/pc.cmd`, plus `pc` for Git Bash) is `process-compose`
with the port and API token filled in:

```powershell
pc process list -o wide     # status and health
pc process restart yasb
pc process stop flowlauncher
pc attach                   # the TUI
pc down                     # stop everything
Start-ScheduledTask process-compose   # start everything again
```

On Windows there's no Unix-socket option, so the API listens on
`localhost:8099` and requires the token in
`%LOCALAPPDATA%\process-compose\api.token`.

Logs are in `%LOCALAPPDATA%\process-compose\`: `server.log` (process-compose
itself), `<app>.log` (each start command), `process-compose.log` and
`shutdown.log`.

## Install

Install process-compose (`scoop install extras/process-compose`), then run
`install-tasks.ps1` from an elevated shell (`-Start` also starts
process-compose now). It creates the API token if needed and registers:

- `process-compose`: runs at logon, hidden (`conhost --headless`) and **not**
  elevated.
- `komorebi`, `librehardwaremonitor`, `crystaldiskinfo`: elevated, with no
  trigger. Only process-compose starts them.
- `librehardwaremonitor-stop`, `crystaldiskinfo-stop`: elevated, with no
  trigger; they kill those apps.

All tasks run at priority 4. Task Scheduler's default of 7 runs the task, and
every process it starts, at BelowNormal priority.

Turn off each app's own autostart, so it doesn't start before its
dependencies: yasb's `Run` entry, Flow Launcher's "Start Flow Launcher on
system startup", LibreHardwareMonitor's "Run On Windows Startup" and
CrystalDiskInfo's Function > Startup. An app that starts on its own anyway is
just taken over.

To add an app, copy a process in `process-compose.yaml`, give `start-app.ps1`
its process name and `-Exe` (or `-Task`), and point the probe and stop
command at the same process name.
