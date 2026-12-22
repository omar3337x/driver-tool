@echo off
setlocal
title Driver Tool
set "SCRIPT=%~dp0DriverTool.ps1"
if not exist "%SCRIPT%" goto noscript
start "" /min powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -STA -File "%SCRIPT%" -Mode Launch
exit /b 0
:noscript
echo.
echo DriverTool.ps1 is missing next to this file.
echo Keep DriverTool.ps1 in the same folder as this file.
echo.
pause
exit /b 1
