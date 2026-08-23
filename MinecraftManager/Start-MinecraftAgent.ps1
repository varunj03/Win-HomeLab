#requires -Version 5.1
<#
.SYNOPSIS
    Runs the Minecraft Server Manager's background agent, which lets other
    devices on your Tailnet control this Minecraft server remotely.

.DESCRIPTION
    This is meant to run continuously on the SERVER machine (the PC actually
    hosting Minecraft) - typically as a scheduled task at logon/startup. It
    is NOT the interactive GUI; run MinecraftManagerGUI.ps1 for that.

    Requires Administrator (it creates/maintains a firewall rule and starts
    the java/bedrock_server process).
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot

function Test-IsAdministrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

if (-not (Test-IsAdministrator)) {
    Write-Host 'The agent needs Administrator privileges (for the firewall rule and server process). Relaunching elevated...' -ForegroundColor Yellow
    Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile','-ExecutionPolicy','Bypass','-File', "`"$PSCommandPath`"") -Verb RunAs
    exit
}

. (Join-Path $root 'Modules\Auth.ps1')
. (Join-Path $root 'Modules\ServerControl.ps1')
. (Join-Path $root 'Modules\PublicAccess.ps1')
. (Join-Path $root 'Modules\Monitor.ps1')
. (Join-Path $root 'Modules\PlayerManagement.ps1')
. (Join-Path $root 'Modules\Agent.ps1')

Write-Host 'Starting Minecraft Server Manager Agent (Ctrl+C to stop)...' -ForegroundColor Cyan
Start-MinecraftManagerAgent
