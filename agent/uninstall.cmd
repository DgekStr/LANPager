@echo off
rem ============================================================
rem  LANPager 1.0b2 - agent uninstaller
rem  Double click: requests administrator rights (UAC) and removes
rem  the agent: process, startup shortcut, firewall rule, files.
rem  Arguments are passed to uninstall.ps1, for example:
rem      uninstall.cmd -KeepFiles      (keep C:\ProgramData\RemoteMsg)
rem      uninstall.cmd -Force          (no confirmation)
rem ============================================================
setlocal
set "PS1=%~dp0uninstall.ps1"
if not exist "%PS1%" (
    echo ERROR: uninstall.ps1 not found next to this file.
    pause
    exit /b 1
)
net session >nul 2>&1
if errorlevel 1 (
    echo Requesting administrator rights...
    powershell -NoProfile -ExecutionPolicy Bypass -Command "Start-Process -FilePath '%~f0' -Verb RunAs -ArgumentList '%*'"
    exit /b 0
)
echo ============================================================
echo   LANPager - agent removal
echo ============================================================
powershell -NoProfile -ExecutionPolicy Bypass -File "%PS1%" %*
set "RC=%ERRORLEVEL%"
echo.
if not "%RC%"=="0" (echo FAILED: exit code %RC%.) else (echo Done.)
pause
exit /b %RC%
