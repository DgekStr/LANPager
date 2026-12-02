@echo off
rem ==========================================================
rem  RemoteMsg - test message to PC 192.168.0.3
rem  Double click          = send default test message
rem  Custom text:          test-to-192.168.0.3.bat "Your text"
rem  Extra args go to the  test-to-192.168.0.3.ps1 script
rem  (example: -Port 8765 -Secret MySecret123)
rem ==========================================================
setlocal
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0test-to-192.168.0.3.ps1" %*
echo.
pause
endlocal
