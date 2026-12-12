@echo off
setlocal
chcp 65001 >nul
title DeskPort - Import
powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0..\DeskPort.ps1" -Mode Import -Gui
set "deskport_result=%errorlevel%"
if not "%deskport_result%"=="0" echo Restore failed. See details above.
pause
exit /b %deskport_result%
