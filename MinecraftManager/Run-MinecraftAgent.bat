@echo off
REM ============================================================================
REM  Run-MinecraftAgent.bat
REM  Launches the background remote-management agent WITHOUT the GUI, so
REM  other devices can control this Minecraft server over Tailscale even when
REM  nobody is logged into the desktop. Usually you don't run this manually -
REM  the GUI's Settings tab can register it as a scheduled task that starts
REM  automatically at boot. This launcher is provided for manual/testing use.
REM ============================================================================
setlocal
set "SCRIPT_DIR=%~dp0"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT_DIR%Start-MinecraftAgent.ps1" %*
endlocal
