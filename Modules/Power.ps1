#requires -Version 5.1
<#
    Power.ps1
    ---------
    Configures power settings so the machine behaves like an always-on
    server: lid-close behaviour on AC (laptops), sleep, hibernate, Fast
    Startup, and Windows Update active hours.
#>

function Set-LidCloseActionOnAC {
    <# 0 = Do Nothing, 1 = Sleep, 2 = Hibernate, 3 = Shut down #>
    Invoke-SafeAction -Name 'Set lid-close action (AC power) to Do Nothing' -Action {
        $prev = (powercfg /q SCHEME_CURRENT SUB_BUTTONS LIDACTION | Select-String 'Current AC Power Setting Index:\s+(0x[0-9a-f]+)').Matches.Groups[1].Value
        powercfg /setacvalueindex SCHEME_CURRENT SUB_BUTTONS LIDACTION 0
        powercfg /setactive SCHEME_CURRENT
        if ($prev) {
            Add-RollbackAction -Description 'Restore previous lid-close action on AC power' `
                -Command "powercfg /setacvalueindex SCHEME_CURRENT SUB_BUTTONS LIDACTION $prev; powercfg /setactive SCHEME_CURRENT"
        }
        Write-Log -Message 'Lid close on AC power now does nothing (server keeps running with the lid closed).'
    }
}

function Disable-SleepMode {
    Invoke-SafeAction -Name 'Disable sleep mode' -Action {
        powercfg /change standby-timeout-ac 0
        powercfg /change standby-timeout-dc 0
        Add-RollbackAction -Description 'Restore default sleep timeout (30 minutes on AC)' `
            -Command 'powercfg /change standby-timeout-ac 30'
        Write-Log -Message 'Sleep timeout disabled on AC power.'
    }
}

function Disable-HibernateMode {
    Invoke-SafeAction -Name 'Disable Hibernate' -Action {
        powercfg /hibernate off
        Add-RollbackAction -Description 'Re-enable Hibernate' -Command 'powercfg /hibernate on'
        Write-Log -Message 'Hibernate disabled.'
    }
}

function Disable-FastStartupFeature {
    Invoke-SafeAction -Name 'Disable Fast Startup' -Action {
        $path = 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power'
        $prev = (Get-ItemProperty -Path $path -Name 'HiberbootEnabled' -ErrorAction SilentlyContinue).HiberbootEnabled
        Set-ItemProperty -Path $path -Name 'HiberbootEnabled' -Value 0 -Force
        Add-RollbackAction -Description 'Re-enable Fast Startup' `
            -Command "Set-ItemProperty -Path '$path' -Name 'HiberbootEnabled' -Value $(if ($null -eq $prev) {1} else {$prev}) -Force"
        Write-Log -Message 'Fast Startup disabled (recommended for servers, avoids inconsistent shutdown state).'
    }
}

function Set-WindowsUpdateActiveHours {
    param([Parameter(Mandatory)] [int] $StartHour, [Parameter(Mandatory)] [int] $EndHour)
    Invoke-SafeAction -Name "Set Windows Update active hours ($StartHour:00 - $EndHour:00)" -Action {
        $path = 'HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings'
        if (-not (Test-Path -LiteralPath $path)) { New-Item -Path $path -Force | Out-Null }
        $prevStart = (Get-ItemProperty -Path $path -Name 'ActiveHoursStart' -ErrorAction SilentlyContinue).ActiveHoursStart
        $prevEnd   = (Get-ItemProperty -Path $path -Name 'ActiveHoursEnd' -ErrorAction SilentlyContinue).ActiveHoursEnd

        Set-ItemProperty -Path $path -Name 'ActiveHoursStart' -Value $StartHour -Force
        Set-ItemProperty -Path $path -Name 'ActiveHoursEnd' -Value $EndHour -Force
        Set-ItemProperty -Path $path -Name 'IsActiveHoursEnabled' -Value 1 -Force

        Add-RollbackAction -Description 'Restore previous Windows Update active hours' -Command @"
Set-ItemProperty -Path '$path' -Name 'ActiveHoursStart' -Value $(if ($null -eq $prevStart) {8} else {$prevStart}) -Force
Set-ItemProperty -Path '$path' -Name 'ActiveHoursEnd' -Value $(if ($null -eq $prevEnd) {17} else {$prevEnd}) -Force
"@
        Write-Log -Message "Windows Update active hours set to $StartHour:00 - $EndHour:00, reducing the chance of a forced reboot during that window."
    }
}

function Set-PowerConfiguration {
    param([Parameter(Mandatory)] $Config)

    $actions = @()
    if ($Config.MachineType -eq 'Laptop' -and $Config.LidCloseDoNothingOnAC) { $actions += 'Lid close on AC = Do Nothing' }
    if ($Config.DisableSleep) { $actions += 'Disable sleep' }
    if ($Config.DisableHibernate) { $actions += 'Disable Hibernate' }
    if ($Config.DisableFastStartup) { $actions += 'Disable Fast Startup' }
    if ($Config.ConfigureActiveHours) { $actions += "Set Windows Update active hours ($($Config.ActiveHoursStart):00-$($Config.ActiveHoursEnd):00)" }

    if ($actions.Count -eq 0) {
        Write-Log -Message 'No power configuration changes were selected, skipping.'
        Add-StepResult -Name 'Power Configuration' -Status 'Skipped'
        return
    }

    $explanation = "This step will apply the following power settings so the machine behaves reliably as an always-on server:`n" + (($actions | ForEach-Object { "  - $_" }) -join "`n")
    if (-not (Confirm-Step -Title 'Configure Power Settings' -Explanation $explanation)) { return }

    if ($Config.MachineType -eq 'Laptop' -and $Config.LidCloseDoNothingOnAC) { Set-LidCloseActionOnAC }
    if ($Config.DisableSleep) { Disable-SleepMode }
    if ($Config.DisableHibernate) { Disable-HibernateMode }
    if ($Config.DisableFastStartup) { Disable-FastStartupFeature }
    if ($Config.ConfigureActiveHours) { Set-WindowsUpdateActiveHours -StartHour $Config.ActiveHoursStart -EndHour $Config.ActiveHoursEnd }
}
