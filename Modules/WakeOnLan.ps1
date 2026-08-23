#requires -Version 5.1
<#
    WakeOnLan.ps1
    -------------
    Detects Wake-on-LAN hardware support, enables it where the adapter and
    driver allow, configures NIC power-management settings, and clearly
    explains the limitations of WoL over the public Internet (it only works
    on the local broadcast domain unless the router/Tailscale subnet router
    is specifically configured to relay a magic packet).
#>

function Get-PrimaryNetworkAdapter {
    <# Picks the physical adapter that is currently Up and not a virtual/loopback/Tailscale adapter. #>
    Get-NetAdapter -Physical | Where-Object { $_.Status -eq 'Up' } | Select-Object -First 1
}

function Test-WakeOnLanSupport {
    param([Parameter(Mandatory)] $Adapter)
    try {
        $caps = Get-NetAdapterPowerManagement -Name $Adapter.Name -ErrorAction Stop
        return [bool]$caps.WakeOnMagicPacket
    }
    catch {
        return $false
    }
}

function Enable-WakeOnLanForAdapter {
    param([Parameter(Mandatory)] $Adapter)

    Invoke-SafeAction -Name "Enable Wake-on-LAN on $($Adapter.Name)" -Action {
        $pm = Get-NetAdapterPowerManagement -Name $Adapter.Name -ErrorAction Stop
        $prevWake = $pm.WakeOnMagicPacket
        $prevArp  = $pm.WakeOnPattern

        try {
            Set-NetAdapterPowerManagement -Name $Adapter.Name -WakeOnMagicPacket Enabled -ErrorAction Stop
        }
        catch {
            Write-Log -Message "Driver reported it does not support enabling Wake-on-Magic-Packet via PowerShell for $($Adapter.Name)." -Level 'WARN'
        }

        Add-RollbackAction -Description "Restore previous Wake-on-LAN setting on $($Adapter.Name)" `
            -Command "Set-NetAdapterPowerManagement -Name '$($Adapter.Name)' -WakeOnMagicPacket $prevWake -ErrorAction SilentlyContinue"

        # Also disable "Allow the computer to turn off this device to save power"
        # via the adapter's device power-management property, since Windows will
        # otherwise power down the NIC and lose WoL capability.
        try {
            $adapterDevice = Get-CimInstance -ClassName Win32_NetworkAdapter -Filter "GUID='$($Adapter.InterfaceGuid)'" -ErrorAction Stop
            if ($adapterDevice) {
                Write-Log -Message "Adapter power-save device setting should also be reviewed in Device Manager > Power Management if the OS-level toggle above did not stick."
            }
        }
        catch { }
    }
}

function Set-WakeOnLanConfiguration {
    param([Parameter(Mandatory)] $Config)

    if (-not $Config.EnableWakeOnLAN) {
        Write-Log -Message 'Wake-on-LAN was not selected, skipping.'
        Add-StepResult -Name 'Wake-on-LAN' -Status 'Skipped'
        return
    }

    $adapter = Get-PrimaryNetworkAdapter
    if (-not $adapter) {
        Write-Log -Message 'No active physical network adapter was found; cannot configure Wake-on-LAN.' -Level 'ERROR'
        Add-StepResult -Name 'Wake-on-LAN' -Status 'Failed' -Details 'No active physical adapter found.'
        return
    }

    $supported = Test-WakeOnLanSupport -Adapter $adapter
    $explanation = @"
This step will attempt to enable Wake-on-LAN on your primary network adapter
('$($adapter.Name)'). Detected driver support for Wake-on-Magic-Packet: $supported.

Important limitation: Wake-on-LAN only works reliably on the SAME local
network segment (it relies on a broadcast/directed Ethernet "magic packet").
It generally does NOT work over the public Internet or over a Tailscale
tunnel unless another always-on device on the same LAN relays the packet for
you. Waking this PC remotely usually requires either:
  - A router or smart-plug that supports remote WoL relay, or
  - Another always-on device on the same LAN acting as a WoL relay.
"@
    if (-not (Confirm-Step -Title 'Configure Wake-on-LAN' -Explanation $explanation)) { return }

    if ($supported) {
        Enable-WakeOnLanForAdapter -Adapter $adapter
    }
    else {
        Write-Log -Message "Adapter '$($adapter.Name)' does not report Wake-on-Magic-Packet support through Windows." -Level 'WARN'
        Write-Host ''
        Write-Host 'Software could not confirm Wake-on-LAN hardware support. Please check:' -ForegroundColor Yellow
        Write-Host '  1. Your motherboard/laptop BIOS/UEFI - look for "Wake on LAN" or "Power On by PCIE/PCI" and enable it.' -ForegroundColor Yellow
        Write-Host '  2. Device Manager > Network adapter > Properties > Power Management tab.' -ForegroundColor Yellow
        Add-StepResult -Name 'Wake-on-LAN' -Status 'Warning' -Details 'Driver did not report WoL support; BIOS/UEFI setting may still be required.'
    }

    # Disable "Allow the OS to turn off this device to save power" via WMI, best-effort.
    Invoke-SafeAction -Name 'Disable power-saving shutdown of network adapter' -Action {
        try {
            $netAdapterCim = Get-CimInstance -ClassName MSPower_DeviceEnable -Namespace root\wmi -ErrorAction Stop |
                Where-Object { $_.InstanceName -like "*$($adapter.PnPDeviceID)*" }
            if ($netAdapterCim) {
                Set-CimInstance -InputObject $netAdapterCim -Property @{ Enable = $false } -ErrorAction Stop
                Write-Log -Message 'Disabled OS power-management shutdown for the network adapter.'
            }
        }
        catch {
            Write-Log -Message 'Could not toggle the WMI power-save property automatically; verify manually in Device Manager if WoL does not work.' -Level 'WARN'
        }
    }

    Write-Host "`nReminder: also verify 'Wake on LAN' / 'Power On by PCIE' is ENABLED in the BIOS/UEFI setup." -ForegroundColor Yellow
}

function Test-WakeOnLanEnabled {
    <# Used by Validation.ps1 #>
    $adapter = Get-PrimaryNetworkAdapter
    if (-not $adapter) { return $false }
    try {
        return [bool](Get-NetAdapterPowerManagement -Name $adapter.Name -ErrorAction Stop).WakeOnMagicPacket
    }
    catch { return $false }
}
