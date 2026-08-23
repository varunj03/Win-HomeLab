#requires -Version 5.1
<#
    RemoteClient.ps1
    -----------------
    Client-side functions for talking to a remote Minecraft Manager Agent
    (Agent.ps1) over Tailscale from another device's GUI. Handles the
    device-token authentication flow described in Auth.ps1: if this device
    has no saved token (or the server rejects it), the user is prompted for
    the ServerAdmin username/password once, a new token is issued, and it is
    cached locally for future connections.
#>

$Script:RemoteBaseUrl = $null   # e.g. "http://100.x.y.z:25575"

function Connect-RemoteAgent {
    param(
        [Parameter(Mandatory)] [string] $TailscaleAddress,
        [int] $Port = 25575
    )
    $Script:RemoteBaseUrl = "http://${TailscaleAddress}:${Port}"
}

function Invoke-AgentRequest {
    <#
        Calls the remote agent. On a 401, prompts once for ServerAdmin
        credentials, logs in, saves the new device token, and retries.
    #>
    param(
        [Parameter(Mandatory)] [string] $Path,
        [string] $Method = 'GET',
        [hashtable] $Body = $null
    )
    if (-not $Script:RemoteBaseUrl) { throw 'Not connected to a remote server. Call Connect-RemoteAgent first.' }

    $identity = Get-LocalDeviceIdentity
    $headers = @{}
    if ($identity) {
        $headers['X-Device-Id'] = $identity.DeviceId
        $headers['X-Device-Token'] = $identity.Token
    }

    $uri = "$Script:RemoteBaseUrl$Path"
    $params = @{ Uri = $uri; Method = $Method; Headers = $headers; TimeoutSec = 10; ErrorAction = 'Stop' }
    if ($Body) { $params.Body = ($Body | ConvertTo-Json -Depth 5); $params.ContentType = 'application/json' }

    try {
        return Invoke-RestMethod @params
    }
    catch {
        $status = $null
        if ($_.Exception.Response) { $status = [int]$_.Exception.Response.StatusCode }
        if ($status -eq 401) {
            Invoke-RemoteDeviceLogin
            $identity = Get-LocalDeviceIdentity
            $headers['X-Device-Id'] = $identity.DeviceId
            $headers['X-Device-Token'] = $identity.Token
            $params.Headers = $headers
            return Invoke-RestMethod @params
        }
        throw
    }
}

function Invoke-RemoteDeviceLogin {
    <#
        Prompts for the ServerAdmin username/password (GUI callers should
        show their own dialog and call Register-RemoteDevice directly instead
        - this console fallback exists for CLI usage/testing).
    #>
    $username = Read-Host 'ServerAdmin username'
    $securePwd = Read-Host 'ServerAdmin password' -AsSecureString
    $plainPwd = [Runtime.InteropServices.Marshal]::PtrToStringAuto([Runtime.InteropServices.Marshal]::SecureStringToBSTR($securePwd))
    Register-RemoteDevice -Username $username -Password $plainPwd -DeviceName $env:COMPUTERNAME
}

function Register-RemoteDevice {
    <# Performs the login handshake and caches the issued token locally. #>
    param(
        [Parameter(Mandatory)] [string] $Username,
        [Parameter(Mandatory)] [string] $Password,
        [Parameter(Mandatory)] [string] $DeviceName
    )
    $uri = "$Script:RemoteBaseUrl/api/auth/login"
    $body = @{ username = $Username; password = $Password; deviceName = $DeviceName } | ConvertTo-Json
    $result = Invoke-RestMethod -Uri $uri -Method Post -Body $body -ContentType 'application/json' -TimeoutSec 10 -ErrorAction Stop
    if (-not $result.success) { throw ($result.error) }
    Save-LocalDeviceIdentity -DeviceId $result.deviceId -Token $result.token
    return $true
}

# ---------------- High-level remote actions (mirror the local ServerControl API) ----------------

function Invoke-RemoteStatus    { return Invoke-AgentRequest -Path '/api/status' }
function Invoke-RemoteStart     { return Invoke-AgentRequest -Path '/api/start' -Method Post }
function Invoke-RemoteStop      { return Invoke-AgentRequest -Path '/api/stop' -Method Post }
function Invoke-RemoteRestart   { return Invoke-AgentRequest -Path '/api/restart' -Method Post }
function Invoke-RemotePublicOn  { param([bool]$AllowUpnp) return Invoke-AgentRequest -Path '/api/public/on' -Method Post -Body @{ allowUpnp = $AllowUpnp } }
function Invoke-RemotePublicOff { return Invoke-AgentRequest -Path '/api/public/off' -Method Post }
function Invoke-RemotePlayers   { return Invoke-AgentRequest -Path '/api/players' }
function Invoke-RemoteBroadcast { param([string]$Message) return Invoke-AgentRequest -Path '/api/broadcast' -Method Post -Body @{ message = $Message } }
function Invoke-RemoteLogs      { return Invoke-AgentRequest -Path '/api/logs/latest' }
function Invoke-RemoteConsole   { return Invoke-AgentRequest -Path '/api/console' }
function Invoke-RemoteBackup    { return Invoke-AgentRequest -Path '/api/backup' -Method Post }
