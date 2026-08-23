#requires -Version 5.1
<#
    Minecraft.ps1
    -------------
    Prepares the machine to host a Minecraft server: creates the service
    folder layout, an optional startup script, an optional scheduled task,
    and prints router port-forwarding guidance when public hosting is
    requested. Firewall rules themselves are created in Firewall.ps1 - this
    module focuses on the file/service/task scaffolding, and hands off the
    resulting folder to the separate Minecraft Server Manager.
#>

function New-MinecraftServiceFolder {
    param([Parameter(Mandatory)] $Config)

    $mcRoot = Join-Path $Script:WizardRoot 'MinecraftServer'
    $folders = @('server', 'backups', 'logs')
    foreach ($f in $folders) {
        $p = Join-Path $mcRoot $f
        if (-not (Test-Path -LiteralPath $p)) { New-Item -ItemType Directory -Path $p -Force | Out-Null }
    }

    $infoFile = Join-Path $mcRoot 'server-info.json'
    [PSCustomObject]@{
        Edition   = $Config.MinecraftEdition
        Port      = $Config.MinecraftPort
        Public    = $Config.MinecraftPublic
        ServerJar = if ($Config.MinecraftEdition -eq 'Java') { 'server.jar (place your Paper/Purpur/Vanilla jar here)' } else { 'bedrock_server.exe (place the Bedrock dedicated server here)' }
        CreatedAt = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
    } | ConvertTo-Json | Set-Content -LiteralPath $infoFile -Encoding UTF8

    Add-RollbackAction -Description 'Remove Minecraft service folder (backups/world data are left untouched if you moved them elsewhere)' `
        -Command "Write-Warning 'Minecraft folder not auto-deleted to protect world data: $mcRoot'"

    Write-Log -Message "Minecraft service folder ready at '$mcRoot'. Place your server jar / bedrock_server.exe in the 'server' subfolder."
    return $mcRoot
}

function New-MinecraftStartupScript {
    param([Parameter(Mandatory)] [string] $McRoot, [Parameter(Mandatory)] $Config)

    $startScript = Join-Path $McRoot 'server\start.bat'
    if ($Config.MinecraftEdition -eq 'Java') {
        @"
@echo off
REM Starts the Minecraft Java server with a conservative memory allocation.
REM Adjust -Xmx / -Xms below to match your available RAM.
cd /d "%~dp0"
java -Xmx4G -Xms1G -jar server.jar nogui
pause
"@ | Set-Content -LiteralPath $startScript -Encoding ASCII
    }
    else {
        @"
@echo off
cd /d "%~dp0"
bedrock_server.exe
pause
"@ | Set-Content -LiteralPath $startScript -Encoding ASCII
    }
    Write-Log -Message "Startup script created at '$startScript'. This is also what the Minecraft Server Manager launcher calls."
    return $startScript
}

function New-MinecraftScheduledTask {
    param([Parameter(Mandatory)] [string] $StartScript)

    Invoke-SafeAction -Name 'Create Minecraft auto-start scheduled task' -Action {
        $taskName = 'HomeServerWizard - Minecraft Server'
        Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue

        $action = New-ScheduledTaskAction -Execute $StartScript
        $trigger = New-ScheduledTaskTrigger -AtStartup
        $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
        $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable

        Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Force | Out-Null
        Add-RollbackAction -Description "Remove scheduled task '$taskName'" `
            -Command "Unregister-ScheduledTask -TaskName '$taskName' -Confirm:`$false -ErrorAction SilentlyContinue"
        Write-Log -Message "Scheduled task '$taskName' created - the server will start automatically at boot. It is disabled by default; enable it from Task Scheduler or the Minecraft Server Manager once your server jar is in place."

        # Disabled by default until the admin has actually placed a server jar - avoids a broken auto-start.
        Disable-ScheduledTask -TaskName $taskName | Out-Null
    }
}

function Show-PortForwardingGuidance {
    param([Parameter(Mandatory)] $Config)

    Write-Host ''
    Write-Host '=== Router Port Forwarding Guidance (public Minecraft hosting) ===' -ForegroundColor Yellow
    Write-Host "You asked for the Minecraft server to be reachable from the public internet." -ForegroundColor Yellow
    Write-Host "To finish that, log in to your router's admin page and forward ONLY this port:" -ForegroundColor Yellow
    Write-Host ("  Port: {0}  Protocol: {1}  -> internal IP of this PC, same port." -f $Config.MinecraftPort, (if ($Config.MinecraftEdition -eq 'Bedrock') { 'UDP' } else { 'TCP' })) -ForegroundColor Green
    Write-Host 'Do NOT forward any other ports (RDP, SMB, SSH, Jellyfin, Navidrome must stay off the public internet).' -ForegroundColor Red
    Write-Host 'Consider a static/reserved DHCP lease for this PC so the forwarding rule keeps working.' -ForegroundColor Yellow
    Write-Host '=====================================================================' -ForegroundColor Yellow
}

function Set-MinecraftConfiguration {
    param([Parameter(Mandatory)] $Config)

    if (-not $Config.HostMinecraft) {
        Write-Log -Message 'Minecraft hosting was not selected, skipping.'
        Add-StepResult -Name 'Minecraft Preparation' -Status 'Skipped'
        return
    }

    $explanation = @"
This step will:
  - Create a 'MinecraftServer' folder structure (server / backups / logs).
  - Write a start.bat launcher for a $($Config.MinecraftEdition) server on port $($Config.MinecraftPort).
  - Optionally register a (disabled-by-default) scheduled task to auto-start it at boot.
  - Firewall rules for this port were handled in the Firewall step.
$(if ($Config.MinecraftPublic) { "  - Show router port-forwarding guidance since you asked for public hosting." })
You will still need to download/place the actual Minecraft server files yourself,
and manage the running server day-to-day with the Minecraft Server Manager.
"@
    if (-not (Confirm-Step -Title 'Prepare Minecraft Server' -Explanation $explanation)) { return }

    $mcRoot = New-MinecraftServiceFolder -Config $Config
    $startScript = New-MinecraftStartupScript -McRoot $mcRoot -Config $Config

    if (Read-YesNo -Question 'Create a scheduled task to auto-start the Minecraft server at boot (disabled until you enable it)?' -DefaultYes $true) {
        New-MinecraftScheduledTask -StartScript $startScript
    }

    if ($Config.MinecraftPublic) {
        Show-PortForwardingGuidance -Config $Config
        Write-Log -Message 'Only the configured Minecraft port should ever be exposed publicly. All other services remain private.' -Level 'WARN'
    }
}
