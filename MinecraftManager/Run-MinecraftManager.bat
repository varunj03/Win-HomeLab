@echo off
REM ============================================================================
REM  Run-MinecraftManager.bat
REM  Convenience double-click launcher for the Minecraft Server Manager GUI.
REM ============================================================================
setlocal
set "SCRIPT_DIR=%~dp0"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT_DIR%Start-MinecraftManager.ps1" %*
endlocal
