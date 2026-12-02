@echo off
rem ============================================================
rem  LANPager 1.0b2 - agent uninstaller
rem  Double click. The script requests administrator rights (UAC)
rem  itself and asks for confirmation.
rem      uninstall.cmd -Force       (no confirmation)
rem      uninstall.cmd -KeepFiles   (keep C:\ProgramData\RemoteMsg)
rem ============================================================
setlocal
set "PS1=%~dp0uninstall.ps1"
if not exist "%PS1%" (
    echo ERROR: uninstall.ps1 not found next to this file.
    pause
    exit /b 1
)
powershell -NoProfile -ExecutionPolicy Bypass -File "%PS1%" %*
set "RC=%ERRORLEVEL%"
echo.
if "%RC%"=="0" (echo Done.) else if "%RC%"=="3" (echo Cancelled - nothing changed.) else (echo FAILED: exit code %RC%.)
pause
exit /b %RC%