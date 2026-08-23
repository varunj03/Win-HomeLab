#requires -Version 5.1
<#
    Firewall.ps1
    ------------
    Creates dedicated, narrowly-scoped Windows Firewall rules for every
    service instead of relying only on the broad built-in rule groups.

    Scoping strategy:
      - Rules for SMB / RDP-over-Tailscale / Jellyfin / Navidrome are scoped
        by REMOTE ADDRESS to the Tailscale CGNAT range (100.64.0.0/10), not
        by network profile. This is deliberate: Windows frequently classifies
        a Tailscale virtual adapter as "Public", so profile-based scoping
        (Private-only) can unpredictably block legitimate Tailscale traffic.
        Address-based scoping works regardless of how the adapter is
        categorized.
      - The Public firewall profile's default inbound action is forced to
        Block, so anything not explicitly allowed is denied.
      - Minecraft is the only service ever exposed with an "Any address"
        rule, and only when the user explicitly asks for public hosting.
#>

$Script:RulePrefix = 'HomeServerWizard'

function New-ScopedFirewallRule {
    <#
        Idempotently (re)creates a single inbound allow rule.
        RemoteAddress 'Any' means unrestricted (used only for intentionally
        public services, e.g. public Minecraft).
    #>
    param(
        [Parameter(Mandatory)] [string] $Name,
        [Parameter(Mandatory)] [string] $Description,
        [Parameter(Mandatory)] [ValidateSet('TCP','UDP')] [string] $Protocol,
        [Parameter(Mandatory)] [int] $Port,
        [string[]] $RemoteAddress = @('Any')
    )

    $fullName = "$Script:RulePrefix - $Name"
    Remove-NetFirewallRule -DisplayName $fullName -ErrorAction SilentlyContinue

    New-NetFirewallRule -DisplayName $fullName -Description $Description -Direction Inbound `
        -Protocol $Protocol -LocalPort $Port -RemoteAddress $RemoteAddress -Action Allow `
        -Profile Any -Enabled True | Out-Null

    Write-Log -Message "Firewall rule created: '$fullName' ($Protocol/$Port, from $($RemoteAddress -join ', '))."
    Add-RollbackAction -Description "Remove firewall rule '$fullName'" `
        -Command "Remove-NetFirewallRule -DisplayName '$fullName' -ErrorAction SilentlyContinue"
}

function Remove-ScopedFirewallRule {
    param([Parameter(Mandatory)] [string] $Name)
    $fullName = "$Script:RulePrefix - $Name"
    Remove-NetFirewallRule -DisplayName $fullName -ErrorAction SilentlyContinue
    Write-Log -Message "Firewall rule removed: '$fullName'."
}

function Set-PublicProfileLockdown {
    <# Ensures the Public network profile blocks unsolicited inbound traffic by default. #>
    Invoke-SafeAction -Name 'Lock down Public firewall profile' -Action {
        $prevAction = (Get-NetFirewallProfile -Profile Public).DefaultInboundAction
        Set-NetFirewallProfile -Profile Public -DefaultInboundAction Block -DefaultOutboundAction Allow
        Add-RollbackAction -Description 'Restore previous Public profile default inbound action' `
            -Command "Set-NetFirewallProfile -Profile Public -DefaultInboundAction $prevAction"
        Write-Log -Message 'Public firewall profile: unsolicited inbound traffic is blocked by default.'
    }
}

function Set-FirewallConfiguration {
    param([Parameter(Mandatory)] $Config)

    if (-not $Config.ConfigureFirewall) {
        Write-Log -Message 'Firewall configuration was not selected, skipping.'
        Add-StepResult -Name 'Windows Firewall' -Status 'Skipped'
        return
    }

    $tsRange = Get-TailscaleIPv4Range

    $explanation = @"
This step will create narrowly-scoped firewall rules so that services are only
reachable from where they should be (Tailscale-only for SMB/RDP/media servers,
public ONLY for Minecraft if you asked for that), and will block unsolicited
inbound traffic on the Public network profile by default.
"@
    if (-not (Confirm-Step -Title 'Configure Windows Firewall' -Explanation $explanation)) { return }

    Set-PublicProfileLockdown

    # ---------------- SMB ----------------
    if ($Config.ConfigureSMB) {
        Invoke-SafeAction -Name 'Firewall rule: SMB' -Action {
            if ($Config.SmbTailscaleOnly -and $Config.UseTailscale) {
                Write-Log -Message 'Restricting SMB to the Tailscale network only.'
                Set-NetFirewallRule -DisplayGroup 'File and Printer Sharing' -Enabled False -ErrorAction SilentlyContinue
                Add-RollbackAction -Description 'Re-enable default File and Printer Sharing rule group' `
                    -Command "Set-NetFirewallRule -DisplayGroup 'File and Printer Sharing' -Enabled True"
                New-ScopedFirewallRule -Name 'SMB (Tailscale)' -Description 'SMB restricted to Tailscale' -Protocol TCP -Port 445 -RemoteAddress @($tsRange)
                New-ScopedFirewallRule -Name 'SMB NetBIOS (Tailscale)' -Description 'SMB NetBIOS restricted to Tailscale' -Protocol TCP -Port 139 -RemoteAddress @($tsRange)
            }
            else {
                Write-Log -Message 'SMB remains reachable from the local network (Private profile) via the default rule group.'
            }
        }
    }

    # ---------------- RDP ----------------
    if ($Config.EnableRDP) {
        Invoke-SafeAction -Name 'Firewall rule: RDP' -Action {
            if ($Config.UseTailscale) {
                New-ScopedFirewallRule -Name 'RDP (Tailscale)' -Description 'RDP restricted to Tailscale' -Protocol TCP -Port 3389 -RemoteAddress @($tsRange)
            }
            else {
                Write-Log -Message 'Tailscale is not in use - RDP remains reachable only via the default LAN-scoped rule group.' -Level 'WARN'
            }
        }
    }

    # ---------------- Jellyfin (firewall prep only) ----------------
    if ($Config.PrepareJellyfin) {
        Invoke-SafeAction -Name 'Firewall rule: Jellyfin' -Action {
            $remote = if ($Config.UseTailscale) { @($tsRange) } else { @('192.168.0.0/16','10.0.0.0/8','172.16.0.0/12') }
            New-ScopedFirewallRule -Name 'Jellyfin' -Description 'Jellyfin HTTP' -Protocol TCP -Port 8096 -RemoteAddress $remote
        }
    }

    # ---------------- Navidrome (firewall prep only) ----------------
    if ($Config.PrepareNavidrome) {
        Invoke-SafeAction -Name 'Firewall rule: Navidrome' -Action {
            $remote = if ($Config.UseTailscale) { @($tsRange) } else { @('192.168.0.0/16','10.0.0.0/8','172.16.0.0/12') }
            New-ScopedFirewallRule -Name 'Navidrome' -Description 'Navidrome HTTP' -Protocol TCP -Port 4533 -RemoteAddress $remote
        }
    }

    # ---------------- Minecraft ----------------
    if ($Config.HostMinecraft) {
        Invoke-SafeAction -Name 'Firewall rule: Minecraft' -Action {
            $remote = if ($Config.MinecraftPublic) { @('Any') } elseif ($Config.UseTailscale) { @($tsRange) } else { @('192.168.0.0/16','10.0.0.0/8','172.16.0.0/12') }
            New-ScopedFirewallRule -Name 'Minecraft TCP' -Description 'Minecraft game traffic (TCP)' -Protocol TCP -Port $Config.MinecraftPort -RemoteAddress $remote
            if ($Config.MinecraftEdition -eq 'Bedrock') {
                # Bedrock edition uses UDP exclusively.
                New-ScopedFirewallRule -Name 'Minecraft UDP' -Description 'Minecraft Bedrock game traffic (UDP)' -Protocol UDP -Port $Config.MinecraftPort -RemoteAddress $remote
            }
            if ($Config.MinecraftPublic) {
                Write-Log -Message "Minecraft port $($Config.MinecraftPort) is now exposed publicly. No other port is exposed." -Level 'WARN'
            }
        }
    }

    # ---------------- Custom ports ----------------
    foreach ($custom in $Config.CustomFirewallPorts) {
        Invoke-SafeAction -Name "Firewall rule: custom port $($custom.Port) ($($custom.Label))" -Action {
            $remote = switch ($custom.Scope) {
                'Tailscale only'                      { @($tsRange) }
                'LAN + Tailscale (private profile)'   { @('192.168.0.0/16','10.0.0.0/8','172.16.0.0/12',$tsRange) }
                'Public (anywhere)'                   { @('Any') }
                default                                { @($tsRange) }
            }
            if ($custom.Protocol -in @('TCP','Both')) {
                New-ScopedFirewallRule -Name "$($custom.Label) TCP" -Description "Custom rule: $($custom.Label)" -Protocol TCP -Port $custom.Port -RemoteAddress $remote
            }
            if ($custom.Protocol -in @('UDP','Both')) {
                New-ScopedFirewallRule -Name "$($custom.Label) UDP" -Description "Custom rule: $($custom.Label)" -Protocol UDP -Port $custom.Port -RemoteAddress $remote
            }
        }
    }

    Write-Log -Message 'Firewall configuration complete.' -Level 'SUCCESS'
}

function Get-HomeServerFirewallRules {
    <# Returns every firewall rule created by this wizard, used by Validation.ps1 and the report. #>
    Get-NetFirewallRule | Where-Object { $_.DisplayName -like "$Script:RulePrefix*" }
}
