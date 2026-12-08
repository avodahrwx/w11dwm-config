; Asks a running AutoHotkey script to exit, as its tray menu's Exit would
; (OnExit handlers run). Used by stop-app.ps1 -CloseCommand for the primary
; script, which runs on the UIA build: UIPI blocks window messages to it
; from process-compose's unelevated PowerShell, but not from another UIA
; process, so run this with AutoHotkey64_UIA.exe.
;
; Usage: AutoHotkey64_UIA.exe exit-ahk.ahk "<script path> - AutoHotkey"
; The argument is matched against the start of the script's hidden main
; window title. Exit code 0: asked it to exit; 1: no such script; 2: usage.
; Errors and warnings go to stdout/stderr, never to a dialog. Run through
; ShellExecute (stop-app.ps1 has to, for the UIA build) there is no console,
; so they are lost, but nothing pops up either.

#Requires AutoHotkey v2.0
#ErrorStdOut
#Warn All, StdOut
#NoTrayIcon
#SingleInstance Off
OnError(LogToConsole)

LogToConsole(err, mode) {
    try FileAppend Format("{1}: {2} ({3}:{4}) {5}`n", Type(err), err.Message, err.File, err.Line, err.Extra), "**"
    return 1  ; handled: no dialog
}

if A_Args.Length != 1
    ExitApp 2
DetectHiddenWindows true
SetTitleMatchMode 1
target := A_Args[1] " ahk_class AutoHotkey"
if !WinExist(target)
    ExitApp 1
PostMessage 0x0111, 65307, , , target   ; WM_COMMAND, ID_TRAY_EXIT
ExitApp 0
