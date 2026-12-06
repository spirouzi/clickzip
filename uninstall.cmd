@echo off
set "POPZIP_UNINSTALL=%~dp0uninstall.ps1"
cd /d "%TEMP%"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%POPZIP_UNINSTALL%"
if errorlevel 1 (
    echo.
    echo Uninstall failed. See the message above.
)
echo.
pause
