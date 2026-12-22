@echo off
setlocal
title Driver Tool - build exe
set "SCRIPT=%~dp0DriverTool.ps1"
if not exist "%SCRIPT%" goto noscript
echo.
echo Building DriverTool.exe. This needs an internet connection the first time,
echo because it downloads the ps2exe module from the Microsoft PowerShell Gallery.
echo.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT%" -Mode Build
set "RC=%errorlevel%"
echo.
if "%RC%"=="0" echo Build finished. DriverTool.exe is next to these files.
if not "%RC%"=="0" echo Build did not finish - the reason is in the lines above.
echo.
pause
exit /b 0
:noscript
echo.
echo DriverTool.ps1 is missing next to this file.
echo.
pause
exit /b 1
