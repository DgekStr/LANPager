@echo off
rem ============================================================
rem  LANPager - agent for Windows 7 (PowerShell 2.0, IE8+)
rem  Double click: requests admin rights (UAC), installs the Win7
rem  agent, creates firewall rule and startup shortcut.
rem      install-win7.cmd -Secret "MySecret123" -FullScreen -Lock 30
rem      install-win7.cmd -Uninstall
rem ============================================================
setlocal
set "PS1=%~dp0install-win7.ps1"
if not exist "%PS1%" (
    echo ERROR: install-win7.ps1 not found next to this file.
    pause
    exit /b 1
)
powershell -NoProfile -ExecutionPolicy Bypass -File "%PS1%" %*
set "RC=%ERRORLEVEL%"
echo.
if "%RC%"=="0" (echo Done.) else (echo FAILED: exit code %RC%.)
pause
exit /b %RC%