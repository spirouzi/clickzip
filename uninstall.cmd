@echo off
set "CLICKZIP_UNINSTALL=%~dp0uninstall.ps1"
cd /d "%TEMP%"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%CLICKZIP_UNINSTALL%"
if errorlevel 1 (
    echo.
    echo Uninstall failed. See the message above.
)
echo.
pause
