# What starts at logon

One scheduled task, `process-compose`, runs at logon, hidden and not elevated. It
starts everything else and keeps it running; see
[../process-compose/README.md](../process-compose/README.md).

| Tool | How it starts | Elevated? |
| --- | --- | --- |
| AutoHotkey | process-compose runs `AutoHotkey64_UIA.exe "%USERPROFILE%\.config\AutoHotKey\autohotkey.ahk"` | No (UIA build) |
| komorebi | process-compose runs the `komorebi` task (no trigger), which runs `komorebic-no-console.exe start --config %USERPROFILE%\.config\komorebi\komorebi.json` | Yes |
| LibreHardwareMonitor | process-compose runs the `librehardwaremonitor` task (no trigger) | Yes |
| CrystalDiskInfo | process-compose runs the `crystaldiskinfo` task (no trigger), with `/Startup` | Yes |
| yasb | process-compose, once komorebi, LibreHardwareMonitor and CrystalDiskInfo are up | No |
| Flow Launcher | process-compose, through the Squirrel stub in `%LOCALAPPDATA%\FlowLauncher` | No |

`../process-compose/install-tasks.ps1` registers all the tasks.

## Notes

- **Why komorebi is elevated:** a non-elevated window manager can't move or resize
  elevated windows (Task Manager, regedit, installers). A scheduled task with
  `RunLevel Highest` and no trigger lets process-compose start it elevated without a
  UAC prompt.
- **Why AutoHotkey uses the `_UIA` build:** `AutoHotkey64_UIA.exe` has UI Access. Its
  hotkeys keep working while an elevated window has focus, but it doesn't run the
  whole script as admin.
- **Why process-compose is *not* elevated:** it starts yasb and Flow Launcher, and an
  elevated yasb breaks drag and drop with normal windows, while everything launched
  from an elevated Flow Launcher would run as admin.
- **Environment:** `KOMOREBI_CONFIG_HOME` = `%USERPROFILE%\.config\komorebi` (user
  variable). `komorebi.json` uses it to find `applications.json`.
- komorebi's own bar and whkd are disabled. yasb is the bar (`run_ahk: false`,
  `run_whkd: false` in the yasb komorebi config), and AutoHotkey handles all the key
  bindings.

## Setup on a new machine

```powershell
[Environment]::SetEnvironmentVariable('KOMOREBI_CONFIG_HOME', "$HOME\.config\komorebi", 'User')
scoop install extras/process-compose
./process-compose/install-tasks.ps1 -Start     # run from an elevated shell
```

Turn off the apps' own autostart so they start in order: yasb's `Run` registry entry,
Flow Launcher's "Start on system startup", the AutoHotkey script's **Run at startup**
tray option, and the "start with Windows" options in LibreHardwareMonitor and
CrystalDiskInfo.
