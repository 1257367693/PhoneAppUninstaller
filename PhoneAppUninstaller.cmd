@echo off
setlocal
set "PS1=%~dp0PhoneAppUninstaller.ps1"
if not exist "%PS1%" (
    echo PhoneAppUninstaller.ps1 not found next to this file.
    pause
    exit /b 1
)
start "" powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File "%PS1%"
exit /b 0
