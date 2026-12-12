@echo off
chcp 65001 >nul
setlocal
powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0..\DeskPort.ps1" -Mode Menu
if errorlevel 1 pause
