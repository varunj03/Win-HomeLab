#requires -Version 5.1
<#
    SMB.ps1
    -------
    Enables File and Printer Sharing, creates SMB shares for the folders the
    user selected, applies NTFS permissions, verifies access and prints the
    resulting UNC paths.
#>

function Enable-FileAndPrinterSharing {
    Invoke-SafeAction -Name 'Enable File and Printer Sharing' -Action {
        # "FPS" is the built-in rule group name Windows uses for this feature.
        Set-NetFirewallRule -DisplayGroup 'File and Printer Sharing' -Enabled True -ErrorAction Stop
        Write-Log -Message 'File and Printer Sharing firewall group enabled.'
        Add-RollbackAction -Description 'Disable File and Printer Sharing firewall group' `
            -Command "Set-NetFirewallRule -DisplayGroup 'File and Printer Sharing' -Enabled False"
    }
}

function New-ServerShare {
    <# Creates (or verifies) one SMB share, applies NTFS permissions, and reports its UNC path. #>
    param(
        [Parameter(Mandatory)] [string] $Path,
        [Parameter(Mandatory)] [string] $Name,
        [Parameter(Mandatory)] [ValidateSet('ReadOnly','ReadWrite')] [string] $Permission
    )

    if (-not (Test-Path -LiteralPath $Path)) {
        Write-Log -Message "Folder '$Path' does not exist yet, creating it."
        New-Item -ItemType Directory -Path $Path -Force | Out-Null
        Add-RollbackAction -Description "Remove folder created for share '$Name'" -Command "Remove-Item -LiteralPath '$Path' -Recurse -Force -ErrorAction SilentlyContinue"
    }

    # --- SMB share (idempotent: remove pre-existing share of the same name first) ---
    $existingShare = Get-SmbShare -Name $Name -ErrorAction SilentlyContinue
    if ($existingShare) {
        Write-Log -Message "SMB share '$Name' already exists, it will be reconfigured." -Level 'WARN'
        Remove-SmbShare -Name $Name -Force -ErrorAction SilentlyContinue
    }

    $accessRight = if ($Permission -eq 'ReadOnly') { 'Read' } else { 'Change' }
    New-SmbShare -Name $Name -Path $Path -FullAccess 'Administrators' -ErrorAction Stop | Out-Null

    if ($Permission -eq 'ReadOnly') {
        Grant-SmbShareAccess -Name $Name -AccountName 'Everyone' -AccessRight Read -Force | Out-Null
    }
    else {
        Grant-SmbShareAccess -Name $Name -AccountName 'Everyone' -AccessRight Change -Force | Out-Null
    }

    Add-RollbackAction -Description "Remove SMB share '$Name'" -Command "Remove-SmbShare -Name '$Name' -Force -ErrorAction SilentlyContinue"

    # --- NTFS permissions (mirrors the share-level permission) ---
    try {
        $acl = Get-Acl -LiteralPath $Path
        $ntfsRight = if ($Permission -eq 'ReadOnly') { 'ReadAndExecute' } else { 'Modify' }
        $rule = New-Object System.Security.AccessControl.FileSystemAccessRule(
            'Everyone', $ntfsRight, 'ContainerInherit,ObjectInherit', 'None', 'Allow')
        $acl.AddAccessRule($rule)
        Set-Acl -LiteralPath $Path -AclObject $acl
        Write-Log -Message "NTFS permission '$ntfsRight' applied to '$Path' for Everyone."
    }
    catch {
        Write-Log -Message "Could not set NTFS permissions on '$Path': $($_.Exception.Message)" -Level 'WARN'
    }

    $unc = "\\$env:COMPUTERNAME\$Name"
    Write-Log -Message "Share '$Name' ready. UNC path: $unc" -Level 'SUCCESS'
    return $unc
}

function Test-ShareAccess {
    <# Basic verification: the share is registered and its target path is reachable. #>
    param([Parameter(Mandatory)] [string] $Name)
    $share = Get-SmbShare -Name $Name -ErrorAction SilentlyContinue
    if (-not $share) { return $false }
    return (Test-Path -LiteralPath $share.Path)
}

function Set-SmbConfiguration {
    <#
        Top-level entry point called by the orchestrator. Enables sharing,
        creates every configured share, applies permissions, and verifies.
    #>
    param([Parameter(Mandatory)] $Config)

    $explanation = @"
This step will:
  - Enable the 'File and Printer Sharing' firewall group.
  - Create $($Config.Shares.Count) SMB share(s) with the permissions you chose.
  - Apply matching NTFS permissions on each shared folder.
No files inside the shared folders will be modified.
"@
    if (-not (Confirm-Step -Title 'Configure SMB File Sharing' -Explanation $explanation)) { return }

    Enable-FileAndPrinterSharing

    $uncPaths = @()
    foreach ($share in $Config.Shares) {
        Invoke-SafeAction -Name "Create SMB share '$($share.Name)'" -Action {
            $unc = New-ServerShare -Path $share.Path -Name $share.Name -Permission $share.Permission
            $uncPaths += $unc
            if (-not (Test-ShareAccess -Name $share.Name)) {
                throw "Verification failed: share '$($share.Name)' is not reachable."
            }
        }
    }

    if ($uncPaths.Count -gt 0) {
        Write-Host "`nYour shares are available at:" -ForegroundColor Green
        $uncPaths | ForEach-Object { Write-Host "  $_" -ForegroundColor Green }
    }
}
