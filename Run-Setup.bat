@echo off
REM ============================================================================
REM  Run-Setup.bat
REM  Convenience double-click launcher for the Home Server Setup Wizard.
REM  Just calls the PowerShell script with a bypassed execution policy for
REM  this single process (does not change your system-wide policy).
REM  The script itself will detect if it needs Administrator rights and will
REM  relaunch itself elevated (you will see a UAC prompt) - that is expected.
REM ============================================================================
setlocal
set "SCRIPT_DIR=%~dp0"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT_DIR%Setup-HomeServer.ps1" %*
if %ERRORLEVEL% neq 0 (
    echo.
    echo Setup wizard exited with an error ^(code %ERRORLEVEL%^). See the log in the Logs folder for details.
    pause
)
endlocal
