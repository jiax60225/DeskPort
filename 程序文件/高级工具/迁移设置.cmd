@echo off
setlocal
chcp 65001 >nul
title DeskPort - Settings
powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0..\DeskPort.ps1" -Mode Settings
if errorlevel 1 pause
