#requires -Version 5.1
<#
.SYNOPSIS
    Entry point for the Minecraft Server Manager - launches the GUI.

.DESCRIPTION
    Double-click this file (or run it from PowerShell) to open the Minecraft
    Server Manager. It manages the LOCAL server by default; use the
    Settings tab inside the GUI to connect to a remote server over Tailscale
    instead.

    If you prefer a background remote-control agent (so OTHER devices can
    manage this server over Tailscale even when the GUI is closed), enable
    "Enable remote management on boot" in the Settings tab, or run
    Start-MinecraftAgent.ps1 directly.
#>
[CmdletBinding()]
param()

$Root = $PSScriptRoot
& (Join-Path $Root 'MinecraftManagerGUI.ps1')
