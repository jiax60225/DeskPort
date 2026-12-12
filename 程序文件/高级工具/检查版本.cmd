@echo off
chcp 65001 >nul
title Check DeskPort version
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0..\Check-DeskPort.ps1" -ScriptPath "%~dp0..\DeskPort.ps1"
echo.
pause
