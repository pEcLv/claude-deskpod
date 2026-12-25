@echo off
chcp 65001 >nul
set "INST=%~1"
if "%INST%"=="" set "INST=default"
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0deskpod.ps1" shortcut "%INST%"
echo.
pause
