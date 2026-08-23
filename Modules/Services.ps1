#requires -Version 5.1
<#
    Services.ps1
    ------------
    Configures automatic startup for the services a home server depends on,
    optionally installs OpenSSH Server, and can create scheduled maintenance
    tasks (log cleanup, update checks).
#>

function Set-ServiceAutoStart {
    param(
        [Parameter(Mandatory)] [string] $ServiceName,
        [Parameter(Mandatory)] [string] $FriendlyName
    )
    $svc = Get-Service -Name $ServiceName -ErrorAction SilentlyContinue
    if (-not $svc) {
        Write-Log -Message "Service '$ServiceName' ($FriendlyName) was not found on this system, skipping." -Level 'WARN'
        return
    }
    Invoke-SafeAction -Name "Set '$FriendlyName' to start automatically" -Action {
        $prevStartType = (Get-Service -Name $ServiceName).StartType
        Set-Service -Name $ServiceName -StartupType Automatic -ErrorAction Stop
        if ($svc.Status -ne 'Running') {
            Start-Service -Name $ServiceName -ErrorAction SilentlyContinue
        }
        Add-RollbackAction -Description "Restore previous startup type for '$FriendlyName'" `
            -Command "Set-Service -Name '$ServiceName' -StartupType $prevStartType -ErrorAction SilentlyContinue"
        Write-Log -Message "'$FriendlyName' ($ServiceName) set to Automatic startup."
    }
}

function Install-OpenSshServerFeature {
    Invoke-SafeAction -Name 'Install OpenSSH Server' -Action {
        $capability = Get-WindowsCapability -Online -Name 'OpenSSH.Server*' -ErrorAction SilentlyContinue
        if ($capability -and $capability.State -eq 'Installed') {
            Write-Log -Message 'OpenSSH Server is already installed.'
        }
        else {
            Add-WindowsCapability -Online -Name 'OpenSSH.Server~~~~0.0.1.0' -ErrorAction Stop | Out-Null
            Add-RollbackAction -Description 'Uninstall OpenSSH Server capability' `
                -Command "Remove-WindowsCapability -Online -Name 'OpenSSH.Server~~~~0.0.1.0' -ErrorAction SilentlyContinue"
            Write-Log -Message 'OpenSSH Server feature installed.'
        }

        Set-Service -Name 'sshd' -StartupType Automatic -ErrorAction SilentlyContinue
        Start-Service -Name 'sshd' -ErrorAction SilentlyContinue

        # Open the firewall for SSH the same way as other services - Tailscale-scoped when available.
        $tsRange = Get-TailscaleIPv4Range
        $remote = if (Test-CommandExists -Name 'tailscale') { @($tsRange) } else { @('192.168.0.0/16','10.0.0.0/8','172.16.0.0/12') }
        if (Get-Command -Name 'New-ScopedFirewallRule' -ErrorAction SilentlyContinue) {
            New-ScopedFirewallRule -Name 'SSH' -Description 'OpenSSH Server' -Protocol TCP -Port 22 -RemoteAddress $remote
        }
    }
}

function New-MaintenanceScheduledTasks {
    Invoke-SafeAction -Name 'Create scheduled maintenance tasks' -Action {
        $logCleanupScript = Join-Path $Script:WizardRoot 'Scripts\Clear-OldLogs.ps1'
        $scriptsDir = Split-Path -Parent $logCleanupScript
        if (-not (Test-Path -LiteralPath $scriptsDir)) { New-Item -ItemType Directory -Path $scriptsDir -Force | Out-Null }

        @'
# Deletes Home Server Setup Wizard log files older than 30 days.
$logFolder = Join-Path (Split-Path -Parent $PSScriptRoot) "Logs"
Get-ChildItem -Path $logFolder -Filter "*.log" -ErrorAction SilentlyContinue |
    Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-30) } |
    Remove-Item -Force -ErrorAction SilentlyContinue
'@ | Set-Content -LiteralPath $logCleanupScript -Encoding UTF8

        $taskName = 'HomeServerWizard - Weekly Log Cleanup'
        Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue

        $action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$logCleanupScript`""
        $trigger = New-ScheduledTaskTrigger -Weekly -DaysOfWeek Sunday -At 3am
        $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
        Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Principal $principal -Force | Out-Null

        Add-RollbackAction -Description "Remove scheduled task '$taskName'" `
            -Command "Unregister-ScheduledTask -TaskName '$taskName' -Confirm:`$false -ErrorAction SilentlyContinue"
        Write-Log -Message "Scheduled task '$taskName' created (runs Sundays at 3 AM)."
    }
}

function Set-ServicesConfiguration {
    param([Parameter(Mandatory)] $Config)

    if ($Config.ConfigureServiceStartup) {
        $explanation = 'This step sets the relevant background services (Tailscale, Server/SMB, and Remote Registry if present) to start automatically with Windows, so the server keeps working after a reboot.'
        if (Confirm-Step -Title 'Configure Service Auto-Start' -Explanation $explanation) {
            if ($Config.UseTailscale) { Set-ServiceAutoStart -ServiceName 'Tailscale' -FriendlyName 'Tailscale' }
            if ($Config.ConfigureSMB) { Set-ServiceAutoStart -ServiceName 'LanmanServer' -FriendlyName 'Server (SMB)' }
            Set-ServiceAutoStart -ServiceName 'RemoteRegistry' -FriendlyName 'Remote Registry'
        }
    }
    else {
        Add-StepResult -Name 'Service Auto-Start' -Status 'Skipped'
    }

    if ($Config.InstallOpenSSH) {
        $explanation = 'This step installs the Windows OpenSSH Server optional feature, starts the sshd service, and opens a Tailscale-scoped (or LAN-scoped) firewall rule for port 22.'
        if (Confirm-Step -Title 'Install OpenSSH Server' -Explanation $explanation) {
            Install-OpenSshServerFeature
        }
    }
    else {
        Add-StepResult -Name 'OpenSSH Server' -Status 'Skipped'
    }

    if ($Config.CreateMaintenanceTasks) {
        $explanation = 'This step creates a weekly scheduled task that deletes wizard log files older than 30 days. No other system files are touched.'
        if (Confirm-Step -Title 'Create Maintenance Scheduled Tasks' -Explanation $explanation) {
            New-MaintenanceScheduledTasks
        }
    }
    else {
        Add-StepResult -Name 'Maintenance Scheduled Tasks' -Status 'Skipped'
    }
}
