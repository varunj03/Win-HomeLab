#requires -Version 5.1
<#
    Accounts.ps1
    ------------
    Optionally creates a dedicated ServerAdmin account (added to
    Administrators), hides the built-in Administrator account from the login
    screen via the SpecialAccounts\UserList registry key, and can disable the
    Guest account.
#>

function New-ServerAdminAccount {
    param(
        [Parameter(Mandatory)] [string] $Username,
        [Parameter(Mandatory)] [System.Security.SecureString] $Password
    )

    Invoke-SafeAction -Name "Create ServerAdmin account '$Username'" -Action {
        $existingUser = Get-LocalUser -Name $Username -ErrorAction SilentlyContinue
        if ($existingUser) {
            Write-Log -Message "Local user '$Username' already exists; updating password and group membership only." -Level 'WARN'
            Set-LocalUser -Name $Username -Password $Password -ErrorAction Stop
        }
        else {
            New-LocalUser -Name $Username -Password $Password -FullName 'Server Administrator' `
                -Description 'Dedicated account created by Home Server Setup Wizard' `
                -PasswordNeverExpires -AccountNeverExpires -ErrorAction Stop | Out-Null
            Add-RollbackAction -Description "Remove ServerAdmin account '$Username'" `
                -Command "Remove-LocalUser -Name '$Username' -ErrorAction SilentlyContinue"
        }

        $isMember = Get-LocalGroupMember -Group 'Administrators' -ErrorAction SilentlyContinue | Where-Object { $_.Name -like "*\$Username" }
        if (-not $isMember) {
            Add-LocalGroupMember -Group 'Administrators' -Member $Username -ErrorAction Stop
            Add-RollbackAction -Description "Remove '$Username' from Administrators" `
                -Command "Remove-LocalGroupMember -Group 'Administrators' -Member '$Username' -ErrorAction SilentlyContinue"
        }
        Write-Log -Message "ServerAdmin account '$Username' is ready and is a member of Administrators."
    }
}

function Hide-BuiltInAdministratorFromLoginScreen {
    <#
        Uses the SpecialAccounts\UserList registry key, which Windows'
        logon UI reads to decide which local accounts to hide.
        Value 0 = hidden, 1 (or missing) = visible.
    #>
    Invoke-SafeAction -Name 'Hide built-in Administrator account from login screen' -Action {
        $builtInAdmin = Get-LocalUser | Where-Object { $_.SID -like '*-500' } | Select-Object -First 1
        if (-not $builtInAdmin) {
            throw 'Could not identify the built-in Administrator account (SID ending in -500).'
        }
        $path = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon\SpecialAccounts\UserList'
        if (-not (Test-Path -LiteralPath $path)) { New-Item -Path $path -Force | Out-Null }
        Set-ItemProperty -Path $path -Name $builtInAdmin.Name -Value 0 -Type DWord -Force
        Add-RollbackAction -Description 'Unhide built-in Administrator account from login screen' `
            -Command "Remove-ItemProperty -Path '$path' -Name '$($builtInAdmin.Name)' -ErrorAction SilentlyContinue"
        Write-Log -Message "Built-in Administrator account ('$($builtInAdmin.Name)') hidden from the login screen."
    }
}

function Disable-GuestAccount {
    Invoke-SafeAction -Name 'Disable Guest account' -Action {
        $guest = Get-LocalUser | Where-Object { $_.SID -like '*-501' } | Select-Object -First 1
        if (-not $guest) {
            Write-Log -Message 'No built-in Guest account (SID ending in -501) was found.' -Level 'WARN'
            return
        }
        if ($guest.Enabled) {
            Disable-LocalUser -Name $guest.Name
            Add-RollbackAction -Description 'Re-enable Guest account' -Command "Enable-LocalUser -Name '$($guest.Name)'"
            Write-Log -Message "Guest account ('$($guest.Name)') disabled."
        }
        else {
            Write-Log -Message 'Guest account was already disabled.'
        }
    }
}

function Set-AccountsConfiguration {
    param([Parameter(Mandatory)] $Config)

    if ($Config.CreateServerAdmin) {
        $explanation = @"
This step will:
  - Create a local account named '$($Config.ServerAdminUsername)' (or update its
    password if it already exists).
  - Add it to the local Administrators group.
This account is intended to be the day-to-day account you use to manage the
server, instead of the built-in Administrator account.
"@
        if (Confirm-Step -Title 'Create ServerAdmin Account' -Explanation $explanation) {
            New-ServerAdminAccount -Username $Config.ServerAdminUsername -Password $Config.ServerAdminPasswordSecure
        }
    }
    else {
        Write-Log -Message 'ServerAdmin account creation was not selected, skipping.'
        Add-StepResult -Name 'ServerAdmin Account' -Status 'Skipped'
    }

    if ($Config.HideBuiltInAdministrator) {
        $explanation = 'This step hides the built-in Administrator account from the Windows login screen (it still exists and can still be used, e.g. via "Other user").'
        if (Confirm-Step -Title 'Hide Built-in Administrator' -Explanation $explanation) {
            Hide-BuiltInAdministratorFromLoginScreen
        }
    }
    else {
        Add-StepResult -Name 'Hide Built-in Administrator' -Status 'Skipped'
    }

    if ($Config.DisableGuestAccount) {
        $explanation = 'This step disables the built-in Guest account, which is recommended for a server exposed to any remote access.'
        if (Confirm-Step -Title 'Disable Guest Account' -Explanation $explanation) {
            Disable-GuestAccount
        }
    }
    else {
        Add-StepResult -Name 'Disable Guest Account' -Status 'Skipped'
    }
}
