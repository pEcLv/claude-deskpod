@echo off
chcp 65001 >nul
echo DeskPod hostrun (Optional SSH Bridge to Windows Host)
echo   [1] Enable and configure hostrun
echo   [2] Disable hostrun (restore full isolation)
echo.
set /p CHOICE="Enter choice [1]: "
if "%CHOICE%"=="2" (
    powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0deskpod.ps1" hostrun-disable default
) else (
    powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0deskpod.ps1" hostrun-enable default
)
echo.
pause
