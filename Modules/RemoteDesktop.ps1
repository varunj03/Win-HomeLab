#requires -Version 5.1
<#
    RemoteDesktop.ps1
    -----------------
    Enables Remote Desktop, turns on Network Level Authentication, grants RDP
    access to the selected users, and verifies the firewall rule is active.
#>

function Set-RemoteDesktopConfiguration {
    param([Parameter(Mandatory)] $Config)

    if (-not $Config.EnableRDP) {
        Write-Log -Message 'Remote Desktop was not selected, skipping.'
        Add-StepResult -Name 'Remote Desktop' -Status 'Skipped'
        return
    }

    $userList = if ($Config.RDPUsers.Count) { $Config.RDPUsers -join ', ' } else { '(none specified)' }
    $explanation = @"
This step will:
  - Enable Remote Desktop connections to this PC.
  - Require Network Level Authentication (more secure, recommended).
  - Add the following user(s) to the 'Remote Desktop Users' group: $userList
  - Enable the built-in 'Remote Desktop' firewall rule group.
"@
    if (-not (Confirm-Step -Title 'Configure Remote Desktop' -Explanation $explanation)) { return }

    Invoke-SafeAction -Name 'Enable Remote Desktop' -Action {
        $tsPath = 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server'
        $prevDeny = (Get-ItemProperty -Path $tsPath -Name 'fDenyTSConnections' -ErrorAction SilentlyContinue).fDenyTSConnections
        Set-ItemProperty -Path $tsPath -Name 'fDenyTSConnections' -Value 0 -Force
        Add-RollbackAction -Description 'Re-disable Remote Desktop' `
            -Command "Set-ItemProperty -Path '$tsPath' -Name 'fDenyTSConnections' -Value $(if ($null -eq $prevDeny) {1} else {$prevDeny}) -Force"
    }

    Invoke-SafeAction -Name 'Enable Network Level Authentication' -Action {
        $nlaPath = 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server\WinStations\RDP-Tcp'
        $prevNLA = (Get-ItemProperty -Path $nlaPath -Name 'UserAuthentication' -ErrorAction SilentlyContinue).UserAuthentication
        Set-ItemProperty -Path $nlaPath -Name 'UserAuthentication' -Value 1 -Force
        Add-RollbackAction -Description 'Revert Network Level Authentication setting' `
            -Command "Set-ItemProperty -Path '$nlaPath' -Name 'UserAuthentication' -Value $(if ($null -eq $prevNLA) {0} else {$prevNLA}) -Force"
    }

    foreach ($user in $Config.RDPUsers) {
        Invoke-SafeAction -Name "Add '$user' to Remote Desktop Users" -Action {
            $member = Get-LocalGroupMember -Group 'Remote Desktop Users' -ErrorAction SilentlyContinue |
                Where-Object { $_.Name -like "*\$user" -or $_.Name -eq $user }
            if (-not $member) {
                Add-LocalGroupMember -Group 'Remote Desktop Users' -Member $user -ErrorAction Stop
                Add-RollbackAction -Description "Remove '$user' from Remote Desktop Users" `
                    -Command "Remove-LocalGroupMember -Group 'Remote Desktop Users' -Member '$user' -ErrorAction SilentlyContinue"
            }
            else {
                Write-Log -Message "'$user' is already a member of Remote Desktop Users."
            }
        }
    }

    Invoke-SafeAction -Name 'Enable Remote Desktop firewall rule group' -Action {
        Set-NetFirewallRule -DisplayGroup 'Remote Desktop' -Enabled True -ErrorAction Stop
        Add-RollbackAction -Description 'Disable Remote Desktop firewall rule group' `
            -Command "Set-NetFirewallRule -DisplayGroup 'Remote Desktop' -Enabled False"
    }
}

function Test-RemoteDesktopEnabled {
    <# Used by Validation.ps1 - returns $true if RDP is on. #>
    try {
        $val = (Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server' -Name 'fDenyTSConnections' -ErrorAction Stop).fDenyTSConnections
        return ($val -eq 0)
    }
    catch { return $false }
}
