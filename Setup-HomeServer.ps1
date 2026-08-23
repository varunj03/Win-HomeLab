#requires -Version 5.1
<#
.SYNOPSIS
    Home Server Setup Wizard - converts a Windows 10/11 Pro PC into a secure
    home server (SMB shares, Tailscale, Remote Desktop, firewall hardening,
    Wake-on-LAN, power settings, dedicated admin account, Minecraft prep).

.DESCRIPTION
    Modular, interactive, idempotent PowerShell wizard. Every step is
    optional, is explained before it runs, and requires explicit
    confirmation. Reversible changes are appended to a generated rollback
    script. A Markdown summary report and a JSON configuration file (for
    future reruns) are produced at the end.

.NOTES
    - Must be run as Administrator (it will attempt to relaunch itself
      elevated if it is not).
    - Designed for Windows 10 Pro / Windows 11 Pro.
    - Minimizes third-party dependencies: only Tailscale's own installer is
      downloaded, and only if you ask for it.

.EXAMPLE
    .\Setup-HomeServer.ps1
    Runs the full interactive wizard.
#>

[CmdletBinding()]
param(
    # Skips the elevation relaunch check - used internally, not intended for normal use.
    [switch] $SkipElevationCheck
)

$ErrorActionPreference = 'Stop'
$ScriptRoot = $PSScriptRoot

# ----------------------------------------------------------------------------
# Load Common.ps1 first (it has no dependencies) so Assert-Administrator and
# logging are available immediately, then dot-source every other module.
# ----------------------------------------------------------------------------
. (Join-Path $ScriptRoot 'Modules\Common.ps1')

if (-not $SkipElevationCheck) {
    Assert-Administrator -ScriptPath $PSCommandPath
}

$moduleFiles = @(
    'Configuration.ps1',
    'Identity.ps1',
    'SMB.ps1',
    'RemoteDesktop.ps1',
    'Firewall.ps1',
    'Tailscale.ps1',
    'WakeOnLan.ps1',
    'Power.ps1',
    'Minecraft.ps1',
    'Accounts.ps1',
    'Services.ps1',
    'Validation.ps1',
    'Report.ps1'
)
foreach ($m in $moduleFiles) {
    . (Join-Path $ScriptRoot "Modules\$m")
}

function Test-WindowsCompatibility {
    <# Confirms this is Windows 10/11 Pro (or better) - warns otherwise but does not block. #>
    $os = Get-CimInstance -ClassName Win32_OperatingSystem
    Write-Log -Message "Detected OS: $($os.Caption) (Build $($os.BuildNumber))"
    if ($os.Caption -notmatch 'Windows (10|11)') {
        Write-Log -Message 'This wizard is designed for Windows 10/11. Proceeding anyway, but some features may not work.' -Level 'WARN'
    }
    if ($os.Caption -notmatch 'Pro|Enterprise|Education') {
        Write-Log -Message 'Some features (e.g. Remote Desktop host) require Windows Pro/Enterprise/Education. Home editions may not support all steps.' -Level 'WARN'
    }
}

function Show-Banner {
    Write-Host ''
    Write-Host '#############################################################' -ForegroundColor Magenta
    Write-Host '#          HOME SERVER SETUP WIZARD  -  Windows            #' -ForegroundColor Magenta
    Write-Host '#  Converts this PC into a secure, always-on home server   #' -ForegroundColor Magenta
    Write-Host '#############################################################' -ForegroundColor Magenta
    Write-Host ''
    Write-Host 'Every step below is optional, explained before it runs, and' -ForegroundColor Gray
    Write-Host 'requires your confirmation. Nothing happens without your OK.' -ForegroundColor Gray
    Write-Host ''
}

function Main {
    Show-Banner
    Write-Log -Message '=== Home Server Setup Wizard started ==='
    Test-WindowsCompatibility
    Initialize-Rollback

    $config = Get-WizardConfiguration
    Save-Config -Config $config

    # Order matters: identity/accounts first, then network-facing services,
    # then firewall (which needs to know what was enabled), then Tailscale,
    # then everything else that depends on connectivity/power state.
    Set-ServerIdentity            -Config $config
    Set-AccountsConfiguration     -Config $config
    Set-SmbConfiguration          -Config $config
    Set-RemoteDesktopConfiguration -Config $config
    Set-TailscaleConfiguration    -Config $config
    Set-MinecraftConfiguration    -Config $config
    Set-FirewallConfiguration     -Config $config
    Set-WakeOnLanConfiguration    -Config $config
    Set-PowerConfiguration        -Config $config
    Set-ServicesConfiguration     -Config $config

    $validationResults = Invoke-SetupValidation -Config $config
    $reportPath = New-SetupSummaryReport -Config $config -ValidationResults $validationResults

    Write-Host ''
    Write-Host '=====================================================================' -ForegroundColor Green
    Write-Host '  Setup complete.' -ForegroundColor Green
    Write-Host "  Summary report : $reportPath" -ForegroundColor Green
    Write-Host "  Log file       : $Script:LogFile" -ForegroundColor Green
    Write-Host "  Rollback script: $Script:RollbackFile" -ForegroundColor Green
    Write-Host "  Configuration  : $Script:ConfigFile" -ForegroundColor Green
    Write-Host '=====================================================================' -ForegroundColor Green

    if (Get-Content -LiteralPath $Script:RollbackFile -Raw | Select-String -Pattern '# --- Undo:' -Quiet) {
        Write-Host "`nIf you need to undo these changes later, run the rollback script above as Administrator." -ForegroundColor Yellow
    }

    Write-Log -Message '=== Home Server Setup Wizard finished ==='
}

Main
