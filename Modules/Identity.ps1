#requires -Version 5.1
<#
    Identity.ps1
    ------------
    Applies the server's computer name and description (questions 1 & 2).
    Renaming a computer requires a reboot to fully take effect, so the user
    is warned and a reboot is scheduled only with explicit consent.
#>

function Set-ServerIdentity {
    param([Parameter(Mandatory)] $Config)

    $currentName = $env:COMPUTERNAME
    $needsRename = ($Config.ServerName -and $Config.ServerName -ne $currentName)

    $explanation = @"
This step will:
  - Set the computer description to: "$($Config.ComputerDescription)"
$(if ($needsRename) { "  - Rename this computer from '$currentName' to '$($Config.ServerName)' (requires a REBOOT to take full effect)." } else { "  - Computer name already matches '$($Config.ServerName)', no rename needed." })
"@
    if (-not (Confirm-Step -Title 'Set Server Name & Description' -Explanation $explanation)) { return }

    Invoke-SafeAction -Name 'Set computer description' -Action {
        Set-CimInstance -Query "SELECT * FROM Win32_OperatingSystem" -Property @{ } -ErrorAction SilentlyContinue | Out-Null
        # Description lives on Win32_ComputerSystem's srvcomment via WMI/registry:
        $regPath = 'HKLM:\SYSTEM\CurrentControlSet\Services\lanmanserver\parameters'
        $prev = (Get-ItemProperty -Path $regPath -Name 'srvcomment' -ErrorAction SilentlyContinue).srvcomment
        Set-ItemProperty -Path $regPath -Name 'srvcomment' -Value $Config.ComputerDescription -Force
        Add-RollbackAction -Description 'Restore previous computer description' `
            -Command "Set-ItemProperty -Path '$regPath' -Name 'srvcomment' -Value '$prev' -Force"
        Write-Log -Message "Computer description set to '$($Config.ComputerDescription)'."
    }

    if ($needsRename) {
        Invoke-SafeAction -Name "Rename computer to '$($Config.ServerName)'" -Action {
            Rename-Computer -NewName $Config.ServerName -Force -ErrorAction Stop
            Add-RollbackAction -Description 'Rename computer back to its previous name (manual step - run after rollback)' `
                -Command "Write-Warning 'Run: Rename-Computer -NewName ''$currentName'' -Force, then restart.'"
            Write-Log -Message "Computer renamed to '$($Config.ServerName)'. A restart is required for this to fully apply." -Level 'WARN'
            Add-StepResult -Name 'Rename Computer' -Status 'Warning' -Details 'Restart required to fully apply the new computer name.'
        }
    }
}
