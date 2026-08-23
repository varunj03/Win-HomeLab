#requires -Version 5.1
<#
    PublicAccess.ps1
    ----------------
    One-click Public Access toggle for the Minecraft server.

    OFF (default/safe):
      - Firewall rule for the Minecraft port is scoped to LAN/Tailscale only.
      - Any UPnP port mapping this tool created is removed.

    ON (explicit opt-in):
      - Firewall rule is widened to allow "Any" remote address on the
        Minecraft port ONLY.
      - UPnP router port mapping is offered (asked first, never automatic).
      - Public IP is displayed so friends can connect.

    Safety: before turning Public Access ON, every other service's firewall
    rule is checked to make sure none of them are also exposed to "Any".
    Uses the built-in Windows UPnP COM API (HNetCfg.NATUPnP) - no
    third-party dependency.
#>

$Script:McFirewallRuleName = 'HomeServerWizard - Minecraft TCP'
$Script:McFirewallRuleNameUdp = 'HomeServerWizard - Minecraft UDP'
$Script:UpnpMappingDescription = 'HomeServerWizard Minecraft'

function Get-TailscaleRangeConst { return '100.64.0.0/10' }

function Get-PrivateLanRanges { return @('192.168.0.0/16','10.0.0.0/8','172.16.0.0/12') }

function Get-PublicAccessStatus {
    param([Parameter(Mandatory)] $ManagerConfig)

    $rule = Get-NetFirewallRule -DisplayName $Script:McFirewallRuleName -ErrorAction SilentlyContinue
    $isPublic = $false
    if ($rule) {
        $addrFilter = $rule | Get-NetFirewallAddressFilter
        $isPublic = ($addrFilter.RemoteAddress -contains 'Any') -or ($addrFilter.RemoteAddress -eq 'Any')
    }
    $upnpActive = Test-UpnpMappingExists -Port $ManagerConfig.Port
    return [PSCustomObject]@{ FirewallPublic = $isPublic; UpnpMapped = $upnpActive }
}

function Test-OnlyMinecraftExposedPublicly {
    <#
        Safety check: scans every enabled inbound Allow rule and flags any
        rule (other than the Minecraft one) that is BOTH reachable from "Any"
        remote address AND applies to the Public firewall profile - that is
        the actual internet-exposure condition. A rule scoped to
        Domain/Private only is not a public exposure even if its address
        filter is unrestricted, since Windows will not apply it on a Public
        (or Tailscale-categorized-Public) network path for other adapters.
        Returns an array of offending rule names (empty = safe).
    #>
    $offenders = @()
    $rules = Get-NetFirewallRule -Direction Inbound -Enabled True -Action Allow -ErrorAction SilentlyContinue
    foreach ($r in $rules) {
        if ($r.DisplayName -eq $Script:McFirewallRuleName -or $r.DisplayName -eq $Script:McFirewallRuleNameUdp) { continue }
        $profileText = [string] $r.Profile
        $appliesToPublic = ($profileText -match 'Public') -or ($profileText -match 'Any') -or ($profileText -eq '0')
        if (-not $appliesToPublic) { continue }
        $addrFilter = $r | Get-NetFirewallAddressFilter -ErrorAction SilentlyContinue
        if ($addrFilter -and ($addrFilter.RemoteAddress -contains 'Any')) {
            $offenders += $r.DisplayName
        }
    }
    return $offenders
}

function Enable-PublicAccess {
    param(
        [Parameter(Mandatory)] $ManagerConfig,
        [switch] $AllowUpnp
    )

    $offenders = Test-OnlyMinecraftExposedPublicly
    if ($offenders.Count -gt 0) {
        throw "Refusing to enable Public Access: the following firewall rules are ALSO exposed to 'Any' remote address and must be fixed first: $($offenders -join ', ')"
    }

    $protocol = if ($ManagerConfig.Edition -eq 'Bedrock') { 'UDP' } else { 'TCP' }
    $ruleName = if ($protocol -eq 'UDP') { $Script:McFirewallRuleNameUdp } else { $Script:McFirewallRuleName }

    Remove-NetFirewallRule -DisplayName $ruleName -ErrorAction SilentlyContinue
    New-NetFirewallRule -DisplayName $ruleName -Direction Inbound -Protocol $protocol -LocalPort $ManagerConfig.Port `
        -RemoteAddress 'Any' -Action Allow -Profile Any -Enabled True `
        -Description 'Public Minecraft access - enabled via Minecraft Server Manager' | Out-Null

    if ($AllowUpnp) {
        Add-UpnpPortMapping -Port $ManagerConfig.Port -Protocol $protocol
    }

    $publicIp = Get-PublicIPAddress
    return [PSCustomObject]@{ PublicIp = $publicIp; Port = $ManagerConfig.Port; Protocol = $protocol }
}

function Disable-PublicAccess {
    param([Parameter(Mandatory)] $ManagerConfig)

    $protocol = if ($ManagerConfig.Edition -eq 'Bedrock') { 'UDP' } else { 'TCP' }
    $ruleName = if ($protocol -eq 'UDP') { $Script:McFirewallRuleNameUdp } else { $Script:McFirewallRuleName }

    # Fall back scope: Tailscale if present, otherwise plain LAN.
    $remote = if (Get-Command -Name 'tailscale' -ErrorAction SilentlyContinue) { @(Get-TailscaleRangeConst) } else { Get-PrivateLanRanges }

    Remove-NetFirewallRule -DisplayName $ruleName -ErrorAction SilentlyContinue
    New-NetFirewallRule -DisplayName $ruleName -Direction Inbound -Protocol $protocol -LocalPort $ManagerConfig.Port `
        -RemoteAddress $remote -Action Allow -Profile Any -Enabled True `
        -Description 'Minecraft access restricted to LAN/Tailscale - Public Access is OFF' | Out-Null

    Remove-UpnpPortMapping -Port $ManagerConfig.Port
}

# ----------------------------------------------------------------------------
# UPnP (built-in Windows COM API, no third-party dependency)
# ----------------------------------------------------------------------------

function Get-UpnpNat {
    try {
        return New-Object -ComObject HNetCfg.NATUPnP
    }
    catch {
        return $null
    }
}

function Test-UpnpMappingExists {
    param([Parameter(Mandatory)] [int] $Port)
    $nat = Get-UpnpNat
    if (-not $nat -or -not $nat.StaticPortMappingCollection) { return $false }
    foreach ($m in $nat.StaticPortMappingCollection) {
        if ($m.ExternalPort -eq $Port -and $m.Description -eq $Script:UpnpMappingDescription) { return $true }
    }
    return $false
}

function Add-UpnpPortMapping {
    param([Parameter(Mandatory)] [int] $Port, [Parameter(Mandatory)] [ValidateSet('TCP','UDP')] [string] $Protocol)
    $nat = Get-UpnpNat
    if (-not $nat -or -not $nat.StaticPortMappingCollection) {
        Add-ConsoleLine 'UPnP is not available on this router/network - port mapping was skipped. Forward the port manually if needed.'
        return $false
    }
    $localIp = (Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object { $_.IPAddress -notlike '169.254.*' -and $_.IPAddress -ne '127.0.0.1' } | Select-Object -First 1).IPAddress
    try {
        $nat.StaticPortMappingCollection.Add($Port, $Protocol, $Port, $localIp, $true, $Script:UpnpMappingDescription)
        Add-ConsoleLine "UPnP port mapping added: external $Port/$Protocol -> $localIp`:$Port"
        return $true
    }
    catch {
        Add-ConsoleLine "UPnP mapping failed: $($_.Exception.Message)"
        return $false
    }
}

function Remove-UpnpPortMapping {
    param([Parameter(Mandatory)] [int] $Port)
    $nat = Get-UpnpNat
    if (-not $nat -or -not $nat.StaticPortMappingCollection) { return }
    foreach ($proto in @('TCP','UDP')) {
        try { $nat.StaticPortMappingCollection.Remove($Port, $proto) } catch { }
    }
    Add-ConsoleLine "UPnP port mapping removed for port $Port (if it existed)."
}

function Get-PublicIPAddress {
    <# Best-effort external IP lookup; returns $null if offline or blocked. #>
    try {
        return (Invoke-RestMethod -Uri 'https://api.ipify.org' -TimeoutSec 5 -ErrorAction Stop)
    }
    catch {
        try {
            return (Invoke-RestMethod -Uri 'https://ifconfig.me/ip' -TimeoutSec 5 -ErrorAction Stop)
        }
        catch {
            return $null
        }
    }
}
