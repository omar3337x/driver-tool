@echo off
setlocal
title PC Care - build exe
set "SCRIPT=%~dp0PCCare.ps1"
if not exist "%SCRIPT%" goto noscript
echo.
echo Building PCCare.exe. This needs an internet connection the first time,
echo because it downloads the ps2exe module from the Microsoft PowerShell Gallery.
echo.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT%" -Mode Build
set "RC=%errorlevel%"
echo.
if "%RC%"=="0" echo Build finished. PCCare.exe is next to these files.
if not "%RC%"=="0" echo Build did not finish - the reason is in the lines above.
echo.
pause
exit /b 0
:noscript
echo.
echo PCCare.ps1 is missing next to this file.
echo.
pause
exit /b 1
