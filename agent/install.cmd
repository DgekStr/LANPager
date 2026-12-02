@echo off
rem ==========================================================
rem  RemoteMsg agent - install with automatic elevation (UAC)
rem  Double click. Extra arguments go to install.ps1, e.g.:
rem    install.cmd -Secret MySecret123
rem ==========================================================
setlocal
powershell -NoProfile -ExecutionPolicy Bypass -Command "Start-Process powershell -Verb RunAs -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -NoExit -File \"\"{0}\"\" {1}') -f '%~dp0install.ps1' '%*'"
endlocal