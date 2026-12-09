@echo off
rem LANPager monitor installer (current user, no administrator rights required)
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
if "%RC%"=="0" (echo LANPager installed. Autostart is enabled for this Windows user.) else (echo FAILED: exit code %RC%.)
pause
exit /b %RC%