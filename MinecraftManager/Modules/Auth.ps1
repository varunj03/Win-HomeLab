#requires -Version 5.1
<#
    Auth.ps1
    --------
    Device-based authentication for the Minecraft Server Manager.

    Concepts:
      - Server ID: a GUID generated once, identifying this particular
        Minecraft Manager installation (Data\server-id.json).
      - Trusted devices: any computer that has successfully authenticated
        with the ServerAdmin Windows password is issued a random token.
        The SHA-256 hash of that token is stored server-side in
        Data\trusted-devices.json; the raw token is stored ONLY on the
        client device (under %LOCALAPPDATA%), never re-transmitted in the
        clear except over the local Tailscale-protected channel at login.
      - Subsequent connections from a device that already holds a valid
        token skip the password prompt entirely.
      - The administrator can view, rename, remove (revoke) devices, or
        force every device to re-authenticate.

    This module is used both by the Agent (server-side, validates tokens)
    and by the GUI client (local device, stores/sends its own token).
#>

$Script:MgrRoot     = Split-Path -Parent $PSScriptRoot
$Script:DataFolder  = Join-Path $Script:MgrRoot 'Data'
$Script:ServerIdFile = Join-Path $Script:DataFolder 'server-id.json'
$Script:DevicesFile  = Join-Path $Script:DataFolder 'trusted-devices.json'

if (-not (Test-Path -LiteralPath $Script:DataFolder)) {
    New-Item -ItemType Directory -Path $Script:DataFolder -Force | Out-Null
}

# The device-side token cache lives per-Windows-user on THIS computer, not
# inside the server's Data folder, because a device's identity must survive
# even when talking to the manager remotely.
$Script:ClientTokenFolder = Join-Path $env:LOCALAPPDATA 'HomeServerMinecraftManager'
$Script:ClientTokenFile   = Join-Path $Script:ClientTokenFolder 'device-token.json'

# ----------------------------------------------------------------------------
# Server identity
# ----------------------------------------------------------------------------

function Get-OrCreateServerId {
    if (Test-Path -LiteralPath $Script:ServerIdFile) {
        return (Get-Content -LiteralPath $Script:ServerIdFile -Raw | ConvertFrom-Json).ServerId
    }
    $id = [guid]::NewGuid().ToString()
    [PSCustomObject]@{ ServerId = $id; CreatedAt = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') } |
        ConvertTo-Json | Set-Content -LiteralPath $Script:ServerIdFile -Encoding UTF8
    return $id
}

# ----------------------------------------------------------------------------
# Crypto helpers
# ----------------------------------------------------------------------------

function New-SecureToken {
    $bytes = New-Object byte[] 32
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    $rng.GetBytes($bytes)
    $rng.Dispose()
    return [Convert]::ToBase64String($bytes)
}

function Get-TokenHash {
    param([Parameter(Mandatory)] [string] $Token)
    $sha256 = [System.Security.Cryptography.SHA256]::Create()
    $hashBytes = $sha256.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($Token))
    $sha256.Dispose()
    return [Convert]::ToHexString($hashBytes)
}

# ----------------------------------------------------------------------------
# Trusted-device registry (server-side)
# ----------------------------------------------------------------------------

function Get-TrustedDevices {
    if (-not (Test-Path -LiteralPath $Script:DevicesFile)) { return @() }
    $raw = Get-Content -LiteralPath $Script:DevicesFile -Raw
    if ([string]::IsNullOrWhiteSpace($raw)) { return @() }
    return @($raw | ConvertFrom-Json)
}

function Save-TrustedDevices {
    param([Parameter(Mandatory)] [array] $Devices)
    $Devices | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $Script:DevicesFile -Encoding UTF8
}

function Register-TrustedDevice {
    <# Issues a brand-new device token after a successful password check. Returns the raw token (send once, never stored server-side). #>
    param([Parameter(Mandatory)] [string] $DeviceName)

    $devices = @(Get-TrustedDevices)
    $token = New-SecureToken
    $deviceId = [guid]::NewGuid().ToString()

    $devices += [PSCustomObject]@{
        DeviceId  = $deviceId
        Name      = $DeviceName
        TokenHash = Get-TokenHash -Token $token
        CreatedAt = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
        LastSeen  = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
        Revoked   = $false
    }
    Save-TrustedDevices -Devices $devices
    return [PSCustomObject]@{ DeviceId = $deviceId; Token = $token }
}

function Test-DeviceToken {
    <# Validates a DeviceId+Token pair against the registry. Updates LastSeen on success. #>
    param([Parameter(Mandatory)] [string] $DeviceId, [Parameter(Mandatory)] [string] $Token)

    $devices = @(Get-TrustedDevices)
    $match = $devices | Where-Object { $_.DeviceId -eq $DeviceId }
    if (-not $match) { return $false }
    if ($match.Revoked) { return $false }
    if ($match.TokenHash -ne (Get-TokenHash -Token $Token)) { return $false }

    $match.LastSeen = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    Save-TrustedDevices -Devices $devices
    return $true
}

function Rename-TrustedDevice {
    param([Parameter(Mandatory)] [string] $DeviceId, [Parameter(Mandatory)] [string] $NewName)
    $devices = @(Get-TrustedDevices)
    $match = $devices | Where-Object { $_.DeviceId -eq $DeviceId }
    if ($match) { $match.Name = $NewName; Save-TrustedDevices -Devices $devices; return $true }
    return $false
}

function Remove-TrustedDevice {
    param([Parameter(Mandatory)] [string] $DeviceId)
    $devices = @(Get-TrustedDevices) | Where-Object { $_.DeviceId -ne $DeviceId }
    Save-TrustedDevices -Devices $devices
}

function Invoke-ForceReauthentication {
    <# Marks every trusted device as revoked; each will be prompted for the password again on next use. #>
    $devices = @(Get-TrustedDevices)
    foreach ($d in $devices) { $d.Revoked = $true }
    Save-TrustedDevices -Devices $devices
}

# ----------------------------------------------------------------------------
# ServerAdmin password verification (server-side, uses the actual Windows
# local account created by the setup wizard - no separate secret to manage)
# ----------------------------------------------------------------------------

function Test-ServerAdminPassword {
    param(
        [Parameter(Mandatory)] [string] $Username,
        [Parameter(Mandatory)] [string] $Password
    )
    Add-Type -AssemblyName System.DirectoryServices.AccountManagement -ErrorAction SilentlyContinue
    try {
        $ctx = New-Object System.DirectoryServices.AccountManagement.PrincipalContext(
            [System.DirectoryServices.AccountManagement.ContextType]::Machine)
        return $ctx.ValidateCredentials($Username, $Password)
    }
    catch {
        return $false
    }
}

# ----------------------------------------------------------------------------
# Client-side token cache (this computer's saved identity)
# ----------------------------------------------------------------------------

function Get-LocalDeviceIdentity {
    if (Test-Path -LiteralPath $Script:ClientTokenFile) {
        try { return Get-Content -LiteralPath $Script:ClientTokenFile -Raw | ConvertFrom-Json } catch { return $null }
    }
    return $null
}

function Save-LocalDeviceIdentity {
    param([Parameter(Mandatory)] [string] $DeviceId, [Parameter(Mandatory)] [string] $Token)
    if (-not (Test-Path -LiteralPath $Script:ClientTokenFolder)) {
        New-Item -ItemType Directory -Path $Script:ClientTokenFolder -Force | Out-Null
    }
    [PSCustomObject]@{ DeviceId = $DeviceId; Token = $Token } |
        ConvertTo-Json | Set-Content -LiteralPath $Script:ClientTokenFile -Encoding UTF8
}

function Clear-LocalDeviceIdentity {
    Remove-Item -LiteralPath $Script:ClientTokenFile -Force -ErrorAction SilentlyContinue
}
