@echo off
rem LANPager monitor uninstaller (current user, no administrator rights required)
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
if "%RC%"=="0" (echo LANPager removed.) else if "%RC%"=="3" (echo Cancelled - nothing changed.) else (echo FAILED: exit code %RC%.)
pause
exit /b %RC%