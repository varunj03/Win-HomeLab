#requires -Version 5.1
<#
    Configuration.ps1
    ------------------
    Drives the full interactive Q&A described in the spec (questions 1-35) and
    returns a single configuration object that every feature module consumes.

    Design notes:
      - Questions are grouped by feature so the flow reads naturally.
      - Follow-up questions are only asked when the parent choice makes them
        relevant (e.g. Tailscale MagicDNS is only asked if installing/using
        Tailscale).
      - If a saved config.json exists, the user can reuse it as-is, use it as
        a starting point (edit), or start completely fresh.
#>

function Get-WizardConfiguration {
    [CmdletBinding()]
    param()

    Write-Host ''
    Write-Host '=====================================================================' -ForegroundColor Magenta
    Write-Host '   Home Server Setup Wizard - Interactive Configuration' -ForegroundColor Magenta
    Write-Host '=====================================================================' -ForegroundColor Magenta

    $existing = Get-SavedConfig
    if ($existing) {
        Write-Host "A previous configuration was found from a prior run." -ForegroundColor Yellow
        $choice = Read-ChoiceValue -Question 'What would you like to do?' -Options @(
            'Reuse the saved configuration exactly as-is (no questions asked)',
            'Start from the saved configuration and edit answers',
            'Start completely fresh'
        ) -DefaultIndex 1

        if ($choice -like 'Reuse*') {
            Write-Log -Message 'Reusing saved configuration without changes.'
            return $existing
        }
        if ($choice -like 'Start from*') {
            Write-Log -Message 'Starting from saved configuration; user may edit individual answers.'
            # Fall through to the questions below, but use saved values as defaults.
        }
        else {
            $existing = $null
        }
    }

    function _def($val, $fallback) {
        if ($null -ne $val -and $val -ne '') { return $val }
        return $fallback
    }

    $cfg = [ordered]@{}

    # ---------------- General identity ----------------
    Write-Host "`n--- Server Identity ---" -ForegroundColor White
    $cfg.ServerName = Read-TextValue -Question '1. Server name (computer name, letters/numbers/hyphens, max 15 chars)' `
        -Default (_def $existing.ServerName $env:COMPUTERNAME) `
        -ValidationRegex '^[A-Za-z0-9\-]{1,15}$' `
        -ValidationMessage 'Use only letters, numbers and hyphens, 1-15 characters.'

    $cfg.ComputerDescription = Read-TextValue -Question '2. Computer description (shown on the network)' `
        -Default (_def $existing.ComputerDescription 'Home Server') -AllowEmpty

    $cfg.MachineType = Read-ChoiceValue -Question '3. Is this machine a desktop or a laptop?' -Options @('Desktop','Laptop') `
        -DefaultIndex (if ((_def $existing.MachineType 'Desktop') -eq 'Laptop') { 1 } else { 0 })

    # ---------------- SMB / file sharing ----------------
    Write-Host "`n--- File Sharing (SMB) ---" -ForegroundColor White
    $cfg.ConfigureSMB = Read-YesNo -Question '12. Configure SMB file sharing on this PC?' -DefaultYes (_def $existing.ConfigureSMB $true)

    $cfg.Shares = @()
    if ($cfg.ConfigureSMB) {
        $more = $true
        $existingShares = if ($existing -and $existing.Shares) { @($existing.Shares) } else { @() }
        $shareIdx = 0
        while ($more) {
            Write-Host "`nShare #$($shareIdx + 1)" -ForegroundColor Gray
            $defPath = if ($existingShares.Count -gt $shareIdx) { $existingShares[$shareIdx].Path } else { '' }
            $defName = if ($existingShares.Count -gt $shareIdx) { $existingShares[$shareIdx].Name } else { '' }
            $defPerm = if ($existingShares.Count -gt $shareIdx) { $existingShares[$shareIdx].Permission } else { 'ReadWrite' }

            $path = Read-TextValue -Question '4. Full folder path to share (e.g. D:\Media)' -Default $defPath
            $name = Read-TextValue -Question '5. Share name for this folder (e.g. Media)' -Default (_def $defName (Split-Path -Leaf $path))
            $perm = Read-ChoiceValue -Question '6. Permission level for this share' -Options @('ReadOnly','ReadWrite') `
                -DefaultIndex (if ($defPerm -eq 'ReadOnly') { 0 } else { 1 })

            $cfg.Shares += [ordered]@{ Path = $path; Name = $name; Permission = $perm }
            $shareIdx++
            $more = Read-YesNo -Question 'Add another share?' -DefaultYes $false
        }
    }

    # ---------------- Tailscale ----------------
    Write-Host "`n--- Tailscale (secure remote access) ---" -ForegroundColor White
    $cfg.TailscaleAlreadyInstalled = Read-YesNo -Question '8. Is Tailscale already installed on this PC?' -DefaultYes (_def $existing.TailscaleAlreadyInstalled $false)
    if ($cfg.TailscaleAlreadyInstalled) {
        $cfg.InstallTailscale = $false
    }
    else {
        $cfg.InstallTailscale = Read-YesNo -Question '7. Install Tailscale now?' -DefaultYes (_def $existing.InstallTailscale $true)
    }
    $cfg.UseTailscale = $cfg.InstallTailscale -or $cfg.TailscaleAlreadyInstalled
    if ($cfg.UseTailscale) {
        $cfg.EnableMagicDNS = Read-YesNo -Question '9. Enable MagicDNS for this Tailnet?' -DefaultYes (_def $existing.EnableMagicDNS $true)
    }
    else {
        $cfg.EnableMagicDNS = $false
    }

    # ---------------- Media servers (firewall prep only) ----------------
    Write-Host "`n--- Media Servers (firewall preparation only) ---" -ForegroundColor White
    $cfg.PrepareJellyfin  = Read-YesNo -Question '10. Prepare firewall for Jellyfin (install it yourself later)?' -DefaultYes (_def $existing.PrepareJellyfin $false)
    $cfg.PrepareNavidrome = Read-YesNo -Question '11. Prepare firewall for Navidrome (install it yourself later)?' -DefaultYes (_def $existing.PrepareNavidrome $false)

    # ---------------- Remote Desktop ----------------
    Write-Host "`n--- Remote Desktop ---" -ForegroundColor White
    $cfg.EnableRDP = Read-YesNo -Question '13. Enable Remote Desktop (RDP)?' -DefaultYes (_def $existing.EnableRDP $false)
    $cfg.RDPUsers = @()
    if ($cfg.EnableRDP) {
        $usersRaw = Read-TextValue -Question '14. Which Windows usernames may use RDP? (comma-separated)' `
            -Default (_def ($existing.RDPUsers -join ',') $env:USERNAME)
        $cfg.RDPUsers = $usersRaw -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ }
    }

    # ---------------- Firewall ----------------
    Write-Host "`n--- Windows Firewall ---" -ForegroundColor White
    $cfg.ConfigureFirewall = Read-YesNo -Question '15. Configure Windows Firewall rules (recommended)?' -DefaultYes (_def $existing.ConfigureFirewall $true)
    $cfg.SmbTailscaleOnly = Read-YesNo -Question '34. Restrict SMB to the Tailscale network only (instead of full LAN)?' -DefaultYes (_def $existing.SmbTailscaleOnly $false)

    $cfg.CustomFirewallPorts = @()
    $wantsCustomPorts = Read-YesNo -Question '35. Do you want to open any custom firewall ports?' -DefaultYes $false
    if ($wantsCustomPorts) {
        $more = $true
        while ($more) {
            $port = Read-TextValue -Question 'Port number' -ValidationRegex '^\d{1,5}$' -ValidationMessage 'Enter a valid port number.'
            $proto = Read-ChoiceValue -Question 'Protocol' -Options @('TCP','UDP','Both') -DefaultIndex 0
            $scope = Read-ChoiceValue -Question 'Allow from' -Options @('Tailscale only','LAN + Tailscale (private profile)','Public (anywhere)') -DefaultIndex 0
            $label = Read-TextValue -Question 'A short label for this rule (e.g. "MyApp")' -Default "CustomPort$port"
            $cfg.CustomFirewallPorts += [ordered]@{ Port = [int]$port; Protocol = $proto; Scope = $scope; Label = $label }
            $more = Read-YesNo -Question 'Add another custom port?' -DefaultYes $false
        }
    }

    # ---------------- Minecraft ----------------
    Write-Host "`n--- Minecraft Server ---" -ForegroundColor White
    $cfg.HostMinecraft = Read-YesNo -Question '16. Will you host a Minecraft server on this PC?' -DefaultYes (_def $existing.HostMinecraft $false)
    if ($cfg.HostMinecraft) {
        $cfg.MinecraftEdition = Read-ChoiceValue -Question '17. Minecraft edition' -Options @('Java','Bedrock') `
            -DefaultIndex (if ((_def $existing.MinecraftEdition 'Java') -eq 'Bedrock') { 1 } else { 0 })
        $defPort = if ($cfg.MinecraftEdition -eq 'Bedrock') { 19132 } else { 25565 }
        $cfg.MinecraftPort = [int](Read-TextValue -Question '18. Minecraft port' -Default (_def $existing.MinecraftPort $defPort) -ValidationRegex '^\d{1,5}$')
        $cfg.MinecraftPublic = Read-YesNo -Question '19. Should the Minecraft server be reachable from the public internet?' -DefaultYes (_def $existing.MinecraftPublic $false)
    }
    else {
        $cfg.MinecraftEdition = 'Java'
        $cfg.MinecraftPort = 25565
        $cfg.MinecraftPublic = $false
    }

    # ---------------- Wake-on-LAN ----------------
    Write-Host "`n--- Wake-on-LAN ---" -ForegroundColor White
    $cfg.EnableWakeOnLAN = Read-YesNo -Question '20. Enable Wake-on-LAN?' -DefaultYes (_def $existing.EnableWakeOnLAN $true)

    # ---------------- Power configuration (laptop-specific) ----------------
    if ($cfg.MachineType -eq 'Laptop') {
        Write-Host "`n--- Power Configuration (laptop) ---" -ForegroundColor White
        $cfg.LidCloseDoNothingOnAC = Read-YesNo -Question '21. When on AC power, should closing the lid do nothing (keep server running)?' -DefaultYes (_def $existing.LidCloseDoNothingOnAC $true)
    }
    else {
        $cfg.LidCloseDoNothingOnAC = $false
    }
    $cfg.DisableSleep     = Read-YesNo -Question '22. Disable sleep mode?' -DefaultYes (_def $existing.DisableSleep $true)
    $cfg.DisableHibernate = Read-YesNo -Question '23. Disable Hibernate?' -DefaultYes (_def $existing.DisableHibernate $true)
    $cfg.DisableFastStartup = Read-YesNo -Question '24. Disable Fast Startup (recommended for servers)?' -DefaultYes (_def $existing.DisableFastStartup $true)
    $cfg.ConfigureActiveHours = Read-YesNo -Question '25. Configure Windows Update active hours (to avoid reboots during peak use)?' -DefaultYes (_def $existing.ConfigureActiveHours $true)
    if ($cfg.ConfigureActiveHours) {
        $cfg.ActiveHoursStart = [int](Read-TextValue -Question '   Active hours start (0-23)' -Default (_def $existing.ActiveHoursStart 8) -ValidationRegex '^([0-9]|1[0-9]|2[0-3])$')
        $cfg.ActiveHoursEnd   = [int](Read-TextValue -Question '   Active hours end (0-23)'   -Default (_def $existing.ActiveHoursEnd 23) -ValidationRegex '^([0-9]|1[0-9]|2[0-3])$')
    }

    # ---------------- Accounts ----------------
    Write-Host "`n--- User Accounts ---" -ForegroundColor White
    $cfg.CreateServerAdmin = Read-YesNo -Question '26. Create a dedicated ServerAdmin account for managing this server?' -DefaultYes (_def $existing.CreateServerAdmin $true)
    if ($cfg.CreateServerAdmin) {
        $cfg.ServerAdminUsername = Read-TextValue -Question '27. Username for the ServerAdmin account' -Default (_def $existing.ServerAdminUsername 'ServerAdmin') `
            -ValidationRegex '^[A-Za-z][A-Za-z0-9_\-]{2,19}$' -ValidationMessage 'Use 3-20 chars, start with a letter.'
        Write-Host '28. Password for the ServerAdmin account (input hidden):' -ForegroundColor Gray
        $cfg.ServerAdminPasswordSecure = Read-SecureTextValue -Question 'Password' -MinLength 8
    }
    $cfg.HideBuiltInAdministrator = Read-YesNo -Question '29. Hide the built-in Administrator account from the login screen?' -DefaultYes (_def $existing.HideBuiltInAdministrator $true)
    $cfg.DisableGuestAccount = Read-YesNo -Question '30. Disable the Guest account?' -DefaultYes (_def $existing.DisableGuestAccount $true)

    # ---------------- Services ----------------
    Write-Host "`n--- Services ---" -ForegroundColor White
    $cfg.ConfigureServiceStartup = Read-YesNo -Question '31. Configure automatic startup for server-related services (Tailscale/SMB/etc.)?' -DefaultYes (_def $existing.ConfigureServiceStartup $true)
    $cfg.InstallOpenSSH = Read-YesNo -Question '32. Install OpenSSH Server (Windows optional feature)?' -DefaultYes (_def $existing.InstallOpenSSH $false)
    $cfg.CreateMaintenanceTasks = Read-YesNo -Question '33. Create scheduled maintenance tasks (log cleanup, update checks)?' -DefaultYes (_def $existing.CreateMaintenanceTasks $true)

    Write-Host "`nConfiguration complete." -ForegroundColor Green
    return [PSCustomObject]$cfg
}
