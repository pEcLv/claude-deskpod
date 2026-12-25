@echo off
chcp 65001 >nul
echo Select update target:
echo   [1] Update Claude Code CLI and Claude Desktop inside running container
echo   [2] Rebuild DeskPod Docker image
echo.
set /p CHOICE="Enter choice [1]: "
if "%CHOICE%"=="2" (
    powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0deskpod.ps1" build --no-cache
) else (
    powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0deskpod.ps1" update-claude default
)
echo.
pause
