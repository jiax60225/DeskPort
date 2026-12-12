@echo off
setlocal
chcp 65001 >nul
title DeskPort - Export
powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "%~dp0..\DeskPort.ps1" -Mode Export
set "deskport_result=%errorlevel%"
if not "%deskport_result%"=="0" echo Backup failed. See details above.
pause
exit /b %deskport_result%
