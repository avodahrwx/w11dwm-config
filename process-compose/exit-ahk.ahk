; Asks a running AutoHotkey script to exit, as its tray menu's Exit would
; (OnExit handlers run). Used by stop-app.ps1 -CloseCommand for the primary
; script, which runs on the UIA build: UIPI blocks window messages to it
; from process-compose's unelevated PowerShell, but not from another UIA
; process, so run this with AutoHotkey64_UIA.exe.
;
; Usage: AutoHotkey64_UIA.exe exit-ahk.ahk "<script path> - AutoHotkey"
; The argument is matched against the start of the script's hidden main
; window title. Exit code 0: asked it to exit; 1: no such script; 2: usage.
; It prints nothing: run through ShellExecute (stop-app.ps1 has to, for the
; UIA build) there is no stdout, and writing to it raises an error dialog.

#Requires AutoHotkey v2.0
#NoTrayIcon
#SingleInstance Off

if A_Args.Length != 1
    ExitApp 2
DetectHiddenWindows true
SetTitleMatchMode 1
target := A_Args[1] " ahk_class AutoHotkey"
if !WinExist(target)
    ExitApp 1
PostMessage 0x0111, 65307, , , target   ; WM_COMMAND, ID_TRAY_EXIT
ExitApp 0
