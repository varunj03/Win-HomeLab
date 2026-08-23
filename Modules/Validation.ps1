#requires -Version 5.1
<#
    Validation.ps1
    --------------
    Runs post-setup diagnostics against everything the wizard configured and
    reports pass/fail with suggested fixes for anything that failed.
#>

function New-DiagnosticResult {
    param(
        [Parameter(Mandatory)] [string] $Check,
        [Parameter(Mandatory)] [bool] $Passed,
        [string] $Suggestion = ''
    )
    [PSCustomObject]@{ Check = $Check; Passed = $Passed; Suggestion = $Suggestion }
}

function Invoke-SetupValidation {
    param([Parameter(Mandatory)] $Config)

    Write-Host ''
    Write-Host '=== Running Post-Setup Validation ===' -ForegroundColor Cyan
    $results = New-Object System.Collections.Generic.List[Object]

    # --- SMB reachable / shares exist ---
    if ($Config.ConfigureSMB) {
        foreach ($share in $Config.Shares) {
            $ok = $false
            try { $ok = [bool](Get-SmbShare -Name $share.Name -ErrorAction Stop) -and (Test-Path -LiteralPath $share.Path) } catch { $ok = $false }
            $results.Add((New-DiagnosticResult -Check "SMB share '$($share.Name)' exists and is reachable" -Passed $ok `
                -Suggestion "Re-run the SMB step, or manually check with 'Get-SmbShare -Name $($share.Name)'."))
        }
    }

    # --- RDP enabled ---
    if ($Config.EnableRDP) {
        $rdpOk = $false
        if (Get-Command -Name 'Test-RemoteDesktopEnabled' -ErrorAction SilentlyContinue) { $rdpOk = Test-RemoteDesktopEnabled }
        $results.Add((New-DiagnosticResult -Check 'Remote Desktop is enabled' -Passed $rdpOk `
            -Suggestion 'Open System Properties > Remote and verify "Allow remote connections" is checked.'))
    }

    # --- Firewall configured ---
    if ($Config.ConfigureFirewall) {
        $rules = @()
        if (Get-Command -Name 'Get-HomeServerFirewallRules' -ErrorAction SilentlyContinue) { $rules = Get-HomeServerFirewallRules }
        $fwOk = ($rules.Count -gt 0) -or (-not $Config.EnableRDP -and -not $Config.ConfigureSMB -and -not $Config.HostMinecraft -and -not $Config.PrepareJellyfin -and -not $Config.PrepareNavidrome)
        $results.Add((New-DiagnosticResult -Check 'Windows Firewall rules created' -Passed $fwOk `
            -Suggestion "Run 'Get-NetFirewallRule -DisplayName ''HomeServerWizard*''' to inspect, or re-run the Firewall step."))
    }

    # --- Tailscale connected ---
    if ($Config.UseTailscale) {
        $tsOk = $false
        $tsIp = $null
        if (Get-Command -Name 'Get-TailscaleStatusInfo' -ErrorAction SilentlyContinue) {
            $status = Get-TailscaleStatusInfo
            $tsOk = $status.Connected
            $tsIp = $status.IPv4
        }
        $results.Add((New-DiagnosticResult -Check "Tailscale connected$(if ($tsIp) { " (IP: $tsIp)" })" -Passed $tsOk `
            -Suggestion "Run 'tailscale up' manually and complete the login in your browser."))
    }

    # --- Wake-on-LAN ---
    if ($Config.EnableWakeOnLAN) {
        $wolOk = $false
        if (Get-Command -Name 'Test-WakeOnLanEnabled' -ErrorAction SilentlyContinue) { $wolOk = Test-WakeOnLanEnabled }
        $results.Add((New-DiagnosticResult -Check 'Wake-on-LAN enabled on primary adapter' -Passed $wolOk `
            -Suggestion 'Check Device Manager > Network Adapter > Power Management, and enable "Wake on LAN"/"Power On by PCIE" in BIOS/UEFI.'))
    }

    # --- Power settings ---
    $powerChecks = @()
    if ($Config.DisableHibernate) {
        $hibernFile = Test-Path -LiteralPath 'C:\hiberfil.sys'
        $powerChecks += (New-DiagnosticResult -Check 'Hibernate disabled' -Passed (-not $hibernFile) -Suggestion "Run 'powercfg /hibernate off' manually.")
    }
    if ($Config.DisableFastStartup) {
        $fs = $true
        try {
            $val = (Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power' -Name 'HiberbootEnabled' -ErrorAction Stop).HiberbootEnabled
            $fs = ($val -eq 0)
        } catch { $fs = $false }
        $powerChecks += (New-DiagnosticResult -Check 'Fast Startup disabled' -Passed $fs -Suggestion 'Control Panel > Power Options > Choose what the power buttons do > uncheck Fast Startup.')
    }
    $results.AddRange($powerChecks)

    # --- Services running ---
    $serviceChecks = @()
    if ($Config.ConfigureSMB) {
        $svc = Get-Service -Name 'LanmanServer' -ErrorAction SilentlyContinue
        $serviceChecks += (New-DiagnosticResult -Check 'SMB (Server) service running' -Passed ($svc -and $svc.Status -eq 'Running') -Suggestion "Run 'Start-Service LanmanServer'.")
    }
    if ($Config.UseTailscale) {
        $svc = Get-Service -Name 'Tailscale' -ErrorAction SilentlyContinue
        $serviceChecks += (New-DiagnosticResult -Check 'Tailscale service running' -Passed ($svc -and $svc.Status -eq 'Running') -Suggestion "Run 'Start-Service Tailscale' or reinstall Tailscale.")
    }
    if ($Config.InstallOpenSSH) {
        $svc = Get-Service -Name 'sshd' -ErrorAction SilentlyContinue
        $serviceChecks += (New-DiagnosticResult -Check 'OpenSSH (sshd) service running' -Passed ($svc -and $svc.Status -eq 'Running') -Suggestion "Run 'Start-Service sshd'.")
    }
    $results.AddRange($serviceChecks)

    foreach ($r in $results) {
        if ($r.Passed) {
            Write-Host "  [PASS] $($r.Check)" -ForegroundColor Green
        }
        else {
            Write-Host "  [FAIL] $($r.Check)" -ForegroundColor Red
            Write-Host "         Suggested fix: $($r.Suggestion)" -ForegroundColor Yellow
        }
    }

    return $results
}
