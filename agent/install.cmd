@echo off
rem ============================================================
rem  LANPager 1.0b2 - agent installer
rem  Double click. The script requests administrator rights (UAC)
rem  itself. Arguments are passed to install.ps1, for example:
rem      install.cmd -Secret "MySecret123"
rem      install.cmd -Secret "MySecret123" -RemoteAddress 192.168.1.0/24
rem ============================================================
setlocal
set "PS1=%~dp0install.ps1"
if not exist "%PS1%" (
    echo ERROR: install.ps1 not found next to this file.
    pause
    exit /b 1
)
powershell -NoProfile -ExecutionPolicy Bypass -File "%PS1%" %*
set "RC=%ERRORLEVEL%"
echo.
if "%RC%"=="0" (echo Done.) else (echo FAILED: exit code %RC%.)
pause
exit /b %RC%