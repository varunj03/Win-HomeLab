#requires -Version 5.1
<#
    ActionBridge.ps1
    ----------------
    Thin abstraction layer used by the GUI so every button click works the
    same way whether the GUI is managing the LOCAL machine (direct function
    calls) or a REMOTE machine over Tailscale (HTTP calls to Agent.ps1 via
    RemoteClient.ps1). $Script:ManagerMode is 'Local' or 'Remote'.
#>

$Script:ManagerMode = 'Local'

function Set-ManagerMode {
    param([Parameter(Mandatory)] [ValidateSet('Local','Remote')] [string] $Mode)
    $Script:ManagerMode = $Mode
}

function Get-McStatus {
    if ($Script:ManagerMode -eq 'Local') {
        $running = Test-MinecraftServerRunning
        $stats = if ($running) { Get-MinecraftProcessStats } else { $null }
        $cfg = Get-ManagerConfig
        $pub = Get-PublicAccessStatus -ManagerConfig $cfg
        return [PSCustomObject]@{ running = $running; stats = $stats; publicAccess = $pub.FirewallPublic }
    }
    else {
        return Invoke-RemoteStatus
    }
}

function Start-McServer {
    if ($Script:ManagerMode -eq 'Local') { return Start-MinecraftServerProcess }
    else { return (Invoke-RemoteStart).success }
}

function Stop-McServer {
    if ($Script:ManagerMode -eq 'Local') { return Stop-MinecraftServerGracefully }
    else { return (Invoke-RemoteStop).success }
}

function Restart-McServer {
    if ($Script:ManagerMode -eq 'Local') { Restart-MinecraftServerProcess }
    else { Invoke-RemoteRestart | Out-Null }
}

function Enable-McPublicAccess {
    param([bool] $AllowUpnp)
    if ($Script:ManagerMode -eq 'Local') {
        $cfg = Get-ManagerConfig
        return Enable-PublicAccess -ManagerConfig $cfg -AllowUpnp:$AllowUpnp
    }
    else {
        $r = Invoke-RemotePublicOn -AllowUpnp $AllowUpnp
        return [PSCustomObject]@{ PublicIp = $r.publicIp; Port = $r.port }
    }
}

function Disable-McPublicAccess {
    if ($Script:ManagerMode -eq 'Local') {
        $cfg = Get-ManagerConfig
        Disable-PublicAccess -ManagerConfig $cfg
    }
    else {
        Invoke-RemotePublicOff | Out-Null
    }
}

function Get-McOnlinePlayers {
    if ($Script:ManagerMode -eq 'Local') { return Get-OnlinePlayerNames }
    else { return (Invoke-RemotePlayers).players }
}

function Send-McBroadcastMessage {
    param([Parameter(Mandatory)] [string] $Message)
    if ($Script:ManagerMode -eq 'Local') { Send-MinecraftCommand -Command "say $Message" }
    else { Invoke-RemoteBroadcast -Message $Message | Out-Null }
}

function Get-McConsoleLines {
    if ($Script:ManagerMode -eq 'Local') { return Get-ConsoleTail -Lines 300 }
    else { return (Invoke-RemoteConsole).lines }
}

function Get-McLatestLogLines {
    if ($Script:ManagerMode -eq 'Local') { return Get-LatestServerLogTail -Lines 300 }
    else { return (Invoke-RemoteLogs).lines }
}

function Backup-McWorldNow {
    if ($Script:ManagerMode -eq 'Local') { return Backup-MinecraftWorld }
    else { return (Invoke-RemoteBackup).path }
}

function Send-McConsoleCommand {
    param([Parameter(Mandatory)] [string] $Command)
    if ($Script:ManagerMode -eq 'Local') { Send-MinecraftCommand -Command $Command }
    else { Invoke-AgentRequest -Path '/api/console/send' -Method Post -Body @{ command = $Command } | Out-Null }
}

# ---------------- Authentication bridge ----------------

function Test-LocalDeviceTrusted {
    <# For LOCAL mode: checks this machine's cached token against the local trusted-devices registry. #>
    $identity = Get-LocalDeviceIdentity
    if (-not $identity) { return $false }
    return (Test-DeviceToken -DeviceId $identity.DeviceId -Token $identity.Token)
}

function Register-LocalDeviceWithPassword {
    param([Parameter(Mandatory)] [string] $Username, [Parameter(Mandatory)] [string] $Password, [Parameter(Mandatory)] [string] $DeviceName)
    if (-not (Test-ServerAdminPassword -Username $Username -Password $Password)) {
        throw 'Invalid username or password.'
    }
    $issued = Register-TrustedDevice -DeviceName $DeviceName
    Save-LocalDeviceIdentity -DeviceId $issued.DeviceId -Token $issued.Token
}
