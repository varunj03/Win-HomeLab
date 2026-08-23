#requires -Version 5.1
<#
    Tailscale.ps1
    -------------
    Downloads and silently installs Tailscale (if requested), launches the
    login flow, verifies connectivity, and reports the Tailnet IP, device
    name and MagicDNS status.
#>

function Install-TailscaleClient {
    Invoke-SafeAction -Name 'Install Tailscale' -Action {
        $installerUrl = 'https://pkgs.tailscale.com/stable/tailscale-setup-latest.exe'
        $installerPath = Join-Path $env:TEMP 'tailscale-setup-latest.exe'

        Write-Log -Message "Downloading Tailscale installer from $installerUrl"
        Invoke-WebRequest -Uri $installerUrl -OutFile $installerPath -UseBasicParsing -ErrorAction Stop

        Write-Log -Message 'Running silent installation.'
        $proc = Start-Process -FilePath $installerPath -ArgumentList '/quiet' -Wait -PassThru
        if ($proc.ExitCode -ne 0) {
            throw "Tailscale installer exited with code $($proc.ExitCode)."
        }

        Remove-Item -LiteralPath $installerPath -Force -ErrorAction SilentlyContinue
        Add-RollbackAction -Description 'Uninstall Tailscale (manual step)' `
            -Command "Write-Warning 'Tailscale must be uninstalled manually via Settings > Apps, or by running the Tailscale uninstaller.'"
        Write-Log -Message 'Tailscale installed successfully.' -Level 'SUCCESS'
    }
}

function Start-TailscaleLogin {
    <# Launches the interactive Tailscale login flow (opens the browser for auth). #>
    Invoke-SafeAction -Name 'Launch Tailscale login' -Action {
        $tailscaleExe = Get-TailscaleExecutablePath
        if (-not $tailscaleExe) { throw 'Tailscale executable not found after installation.' }

        Write-Log -Message 'Launching Tailscale login - a browser window will open for authentication.'
        Start-Process -FilePath $tailscaleExe -ArgumentList 'up' -Wait:$false
        Write-Host 'Please complete the Tailscale login in your browser, then return here.' -ForegroundColor Yellow
        Read-Host 'Press Enter once you have finished logging in to Tailscale'
    }
}

function Get-TailscaleExecutablePath {
    $candidates = @(
        (Join-Path $env:ProgramFiles 'Tailscale\tailscale.exe'),
        (Join-Path ${env:ProgramFiles(x86)} 'Tailscale\tailscale.exe')
    )
    foreach ($c in $candidates) {
        if ($c -and (Test-Path -LiteralPath $c)) { return $c }
    }
    if (Test-CommandExists -Name 'tailscale') { return 'tailscale' }
    return $null
}

function Get-TailscaleStatusInfo {
    <#
        Returns a hashtable describing the current Tailscale connection:
        Connected, IPv4, DeviceName, MagicDNSEnabled.
    #>
    $result = @{ Connected = $false; IPv4 = $null; DeviceName = $null; MagicDNSEnabled = $false }
    $exe = Get-TailscaleExecutablePath
    if (-not $exe) { return $result }

    try {
        $statusJson = & $exe status --json 2>$null
        if ($statusJson) {
            $status = $statusJson | ConvertFrom-Json
            $result.Connected = ($status.BackendState -eq 'Running')
            $result.DeviceName = $status.Self.HostName
            if ($status.Self.TailscaleIPs -and $status.Self.TailscaleIPs.Count -gt 0) {
                $result.IPv4 = $status.Self.TailscaleIPs[0]
            }
            $result.MagicDNSEnabled = [bool]$status.CurrentTailnet.MagicDNSEnabled
        }
    }
    catch {
        Write-Log -Message "Could not read Tailscale status: $($_.Exception.Message)" -Level 'WARN'
    }
    return $result
}

function Set-TailscaleConfiguration {
    param([Parameter(Mandatory)] $Config)

    if (-not $Config.UseTailscale) {
        Write-Log -Message 'Tailscale was not selected, skipping.'
        Add-StepResult -Name 'Tailscale' -Status 'Skipped'
        return
    }

    if ($Config.InstallTailscale -and -not $Config.TailscaleAlreadyInstalled) {
        $explanation = @"
This step will:
  - Download the latest official Tailscale installer from pkgs.tailscale.com.
  - Install it silently (no prompts).
  - Launch the login flow so you can connect this PC to your Tailnet.
"@
        if (-not (Confirm-Step -Title 'Install Tailscale' -Explanation $explanation)) { return }
        Install-TailscaleClient
        Start-TailscaleLogin
    }
    elseif ($Config.TailscaleAlreadyInstalled) {
        Write-Log -Message 'Using the already-installed Tailscale client.'
        $exe = Get-TailscaleExecutablePath
        if (-not $exe) {
            Write-Log -Message 'Tailscale was reported as already installed but its executable could not be found.' -Level 'WARN'
        }
    }

    if ($Config.EnableMagicDNS) {
        Write-Host ''
        Write-Host 'MagicDNS is configured from the Tailscale admin console (login.tailscale.com/admin/dns), not locally on this PC.' -ForegroundColor Yellow
        Write-Host 'Please enable it there if you have not already done so.' -ForegroundColor Yellow
    }

    Invoke-SafeAction -Name 'Verify Tailscale connection' -Action {
        Start-Sleep -Seconds 2
        $status = Get-TailscaleStatusInfo
        if ($status.Connected) {
            Write-Log -Message "Tailscale connected. Device name: $($status.DeviceName), Tailnet IP: $($status.IPv4)" -Level 'SUCCESS'
            Write-Host "`nTailscale is connected:" -ForegroundColor Green
            Write-Host "  Device name : $($status.DeviceName)" -ForegroundColor Green
            Write-Host "  Tailnet IP  : $($status.IPv4)" -ForegroundColor Green
            Write-Host "  MagicDNS    : $(if ($status.MagicDNSEnabled) { 'Enabled' } else { 'Disabled/Unknown' })" -ForegroundColor Green
        }
        else {
            Write-Log -Message 'Tailscale does not appear to be connected yet. You may need to finish logging in manually (run "tailscale up").' -Level 'WARN'
        }
    }
}
