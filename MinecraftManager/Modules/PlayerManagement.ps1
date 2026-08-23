#requires -Version 5.1
<#
    PlayerManagement.ps1
    --------------------
    Editors for the standard Minecraft Java server management files:
    whitelist.json, ops.json, banned-players.json, banned-ips.json, and
    server.properties. Works whether the server is running (uses console
    commands, which is the safe way while it's live) or stopped (edits the
    JSON/properties files directly).
#>

function Get-ServerFilePath {
    param([Parameter(Mandatory)] [string] $FileName)
    $cfg = Get-ManagerConfig
    return Join-Path $cfg.ServerFolder $FileName
}

function Read-JsonListFile {
    param([Parameter(Mandatory)] [string] $FileName)
    $path = Get-ServerFilePath -FileName $FileName
    if (-not (Test-Path -LiteralPath $path)) { return @() }
    $raw = Get-Content -LiteralPath $path -Raw
    if ([string]::IsNullOrWhiteSpace($raw)) { return @() }
    return @($raw | ConvertFrom-Json)
}

function Write-JsonListFile {
    param([Parameter(Mandatory)] [string] $FileName, [Parameter(Mandatory)] [array] $Data)
    $path = Get-ServerFilePath -FileName $FileName
    $Data | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $path -Encoding UTF8
}

# ---------------- Whitelist ----------------

function Get-Whitelist { return Read-JsonListFile -FileName 'whitelist.json' }

function Add-WhitelistPlayer {
    param([Parameter(Mandatory)] [string] $PlayerName)
    if (Test-MinecraftServerRunning) {
        Send-MinecraftCommand -Command "whitelist add $PlayerName"
    }
    else {
        $list = @(Get-Whitelist)
        if (-not ($list | Where-Object { $_.name -eq $PlayerName })) {
            $list += [PSCustomObject]@{ uuid = ''; name = $PlayerName }
            Write-JsonListFile -FileName 'whitelist.json' -Data $list
        }
    }
}

function Remove-WhitelistPlayer {
    param([Parameter(Mandatory)] [string] $PlayerName)
    if (Test-MinecraftServerRunning) {
        Send-MinecraftCommand -Command "whitelist remove $PlayerName"
    }
    else {
        $list = @(Get-Whitelist) | Where-Object { $_.name -ne $PlayerName }
        Write-JsonListFile -FileName 'whitelist.json' -Data $list
    }
}

# ---------------- Operators ----------------

function Get-Operators { return Read-JsonListFile -FileName 'ops.json' }

function Add-Operator {
    param([Parameter(Mandatory)] [string] $PlayerName, [int] $Level = 4)
    if (Test-MinecraftServerRunning) {
        Send-MinecraftCommand -Command "op $PlayerName"
    }
    else {
        $list = @(Get-Operators)
        if (-not ($list | Where-Object { $_.name -eq $PlayerName })) {
            $list += [PSCustomObject]@{ uuid = ''; name = $PlayerName; level = $Level; bypassesPlayerLimit = $false }
            Write-JsonListFile -FileName 'ops.json' -Data $list
        }
    }
}

function Remove-Operator {
    param([Parameter(Mandatory)] [string] $PlayerName)
    if (Test-MinecraftServerRunning) {
        Send-MinecraftCommand -Command "deop $PlayerName"
    }
    else {
        $list = @(Get-Operators) | Where-Object { $_.name -ne $PlayerName }
        Write-JsonListFile -FileName 'ops.json' -Data $list
    }
}

# ---------------- Bans ----------------

function Get-BannedPlayers { return Read-JsonListFile -FileName 'banned-players.json' }

function Ban-Player {
    param([Parameter(Mandatory)] [string] $PlayerName, [string] $Reason = 'Banned by administrator')
    if (Test-MinecraftServerRunning) {
        Send-MinecraftCommand -Command "ban $PlayerName $Reason"
    }
    else {
        $list = @(Get-BannedPlayers)
        if (-not ($list | Where-Object { $_.name -eq $PlayerName })) {
            $list += [PSCustomObject]@{
                uuid = ''; name = $PlayerName
                created = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss zzz')
                source = 'Minecraft Server Manager'; expires = 'forever'; reason = $Reason
            }
            Write-JsonListFile -FileName 'banned-players.json' -Data $list
        }
    }
}

function Pardon-Player {
    param([Parameter(Mandatory)] [string] $PlayerName)
    if (Test-MinecraftServerRunning) {
        Send-MinecraftCommand -Command "pardon $PlayerName"
    }
    else {
        $list = @(Get-BannedPlayers) | Where-Object { $_.name -ne $PlayerName }
        Write-JsonListFile -FileName 'banned-players.json' -Data $list
    }
}

# ---------------- server.properties ----------------

function Get-ServerProperties {
    <# Parses server.properties into an ordered hashtable, preserving key order. #>
    $path = Get-ServerFilePath -FileName 'server.properties'
    $props = [ordered]@{}
    if (-not (Test-Path -LiteralPath $path)) { return $props }
    foreach ($line in (Get-Content -LiteralPath $path)) {
        if ($line -match '^\s*#' -or [string]::IsNullOrWhiteSpace($line)) { continue }
        $parts = $line -split '=', 2
        if ($parts.Count -eq 2) { $props[$parts[0].Trim()] = $parts[1].Trim() }
    }
    return $props
}

function Set-ServerProperty {
    <#
        Updates a single key in server.properties, preserving every other
        line (including comments) exactly as-is. Requires the server to be
        stopped, since Minecraft only reads this file at startup.
    #>
    param([Parameter(Mandatory)] [string] $Key, [Parameter(Mandatory)] [string] $Value)

    if (Test-MinecraftServerRunning) {
        throw 'Stop the server before editing server.properties (it is only read at startup).'
    }
    $path = Get-ServerFilePath -FileName 'server.properties'
    if (-not (Test-Path -LiteralPath $path)) {
        New-Item -ItemType File -Path $path -Force | Out-Null
    }
    $lines = @(Get-Content -LiteralPath $path)
    $found = $false
    $newLines = foreach ($line in $lines) {
        if ($line -match "^\s*$([regex]::Escape($Key))\s*=") {
            $found = $true
            "$Key=$Value"
        }
        else {
            $line
        }
    }
    if (-not $found) { $newLines += "$Key=$Value" }
    Set-Content -LiteralPath $path -Value $newLines -Encoding UTF8
}
