@echo off
rem LANPager Monitor installer for Windows 7 (PowerShell 2.0; current user)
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
if "%RC%"=="0" (echo LANPager Monitor installed; user autostart is configured.) else (echo FAILED: exit code %RC%.)
pause
exit /b %RC%