#requires -Version 5.1
<#
    Common.ps1
    ----------
    Shared utility functions used by every module in the Home Server Setup Wizard:
      - Administrator elevation check / relaunch
      - Logging (console + file)
      - Interactive prompt helpers (Yes/No, choice, free text, secure text)
      - "Explain, then confirm" step wrapper used before every risky change
      - JSON configuration load / save (enables reruns without re-answering everything)
      - Rollback script recorder (every reversible action appends an "undo" line)
      - Small filesystem / registry helpers reused across feature modules

    Nothing in this file makes system changes by itself - it only provides the
    plumbing that the feature modules and the main orchestrator use.
#>

# ----------------------------------------------------------------------------
# Global paths (relative to the wizard root, one level above /Modules)
# ----------------------------------------------------------------------------
$Script:WizardRoot   = Split-Path -Parent $PSScriptRoot
$Script:LogFolder    = Join-Path $WizardRoot 'Logs'
$Script:ReportFolder = Join-Path $WizardRoot 'Reports'
$Script:ConfigFolder = Join-Path $WizardRoot 'Config'
$Script:RollbackFolder = Join-Path $WizardRoot 'Rollback'

foreach ($folder in @($LogFolder, $ReportFolder, $ConfigFolder, $RollbackFolder)) {
    if (-not (Test-Path -LiteralPath $folder)) {
        New-Item -ItemType Directory -Path $folder -Force | Out-Null
    }
}

$Script:LogFile      = Join-Path $LogFolder ("HomeServerSetup_{0}.log" -f (Get-Date -Format 'yyyyMMdd_HHmmss'))
$Script:RollbackFile = Join-Path $RollbackFolder ("Rollback_{0}.ps1" -f (Get-Date -Format 'yyyyMMdd_HHmmss'))
$Script:ConfigFile   = Join-Path $ConfigFolder 'config.json'

# Collected at runtime, used for the final Markdown summary report.
$Script:StepResults  = New-Object System.Collections.Generic.List[Object]

# ----------------------------------------------------------------------------
# Administrator / elevation
# ----------------------------------------------------------------------------

function Test-IsAdministrator {
    <# Returns $true if the current process token has the Administrator role. #>
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Assert-Administrator {
    <#
        Ensures the script is running elevated. If not, relaunches itself with
        "Run as administrator" and exits the current (non-elevated) process.
    #>
    param(
        [Parameter(Mandatory)] [string] $ScriptPath,
        [string[]] $ScriptArgs = @()
    )

    if (Test-IsAdministrator) {
        return
    }

    Write-Host "This wizard needs to run with Administrator privileges." -ForegroundColor Yellow
    Write-Host "Relaunching an elevated PowerShell window now..." -ForegroundColor Yellow

    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$ScriptPath`"") + $ScriptArgs
    try {
        Start-Process -FilePath 'powershell.exe' -ArgumentList $argList -Verb RunAs | Out-Null
    }
    catch {
        Write-Host "Elevation was cancelled or failed. Please right-click the script and choose 'Run as administrator'." -ForegroundColor Red
    }
    exit
}

# ----------------------------------------------------------------------------
# Logging
# ----------------------------------------------------------------------------

function Write-Log {
    <#
        Writes a timestamped line to both the console (color-coded) and the
        session log file. Levels: INFO, WARN, ERROR, SUCCESS, STEP.
    #>
    param(
        [Parameter(Mandatory)] [string] $Message,
        [ValidateSet('INFO','WARN','ERROR','SUCCESS','STEP')] [string] $Level = 'INFO'
    )

    $timestamp = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    $line = "[{0}] [{1}] {2}" -f $timestamp, $Level, $Message

    $color = switch ($Level) {
        'WARN'    { 'Yellow' }
        'ERROR'   { 'Red' }
        'SUCCESS' { 'Green' }
        'STEP'    { 'Cyan' }
        default   { 'Gray' }
    }
    Write-Host $line -ForegroundColor $color

    try {
        Add-Content -LiteralPath $Script:LogFile -Value $line -Encoding UTF8
    }
    catch {
        # Logging must never crash the wizard - fall back to console only.
        Write-Host "(log file write failed: $($_.Exception.Message))" -ForegroundColor DarkYellow
    }
}

function Add-StepResult {
    <# Records the outcome of a step for the final summary report. #>
    param(
        [Parameter(Mandatory)] [string] $Name,
        [Parameter(Mandatory)] [ValidateSet('Success','Failed','Skipped','Warning')] [string] $Status,
        [string] $Details = ''
    )
    $Script:StepResults.Add([PSCustomObject]@{
        Name    = $Name
        Status  = $Status
        Details = $Details
        Time    = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    })
}

# ----------------------------------------------------------------------------
# Interactive prompt helpers
# ----------------------------------------------------------------------------

function Read-YesNo {
    <# Prompts a Yes/No question. Returns $true/$false. Supports a default. #>
    param(
        [Parameter(Mandatory)] [string] $Question,
        [bool] $DefaultYes = $true
    )
    $suffix = if ($DefaultYes) { '[Y/n]' } else { '[y/N]' }
    while ($true) {
        $answer = Read-Host "$Question $suffix"
        if ([string]::IsNullOrWhiteSpace($answer)) { return $DefaultYes }
        switch -Regex ($answer.Trim().ToLower()) {
            '^(y|yes)$' { return $true }
            '^(n|no)$'  { return $false }
            default     { Write-Host "Please answer 'y' or 'n'." -ForegroundColor Yellow }
        }
    }
}

function Read-TextValue {
    <# Prompts for free text, with an optional default and optional validation regex. #>
    param(
        [Parameter(Mandatory)] [string] $Question,
        [string] $Default = '',
        [string] $ValidationRegex = '',
        [string] $ValidationMessage = 'Invalid value, please try again.',
        [switch] $AllowEmpty
    )
    while ($true) {
        $promptText = if ($Default) { "$Question [$Default]" } else { $Question }
        $answer = Read-Host $promptText
        if ([string]::IsNullOrWhiteSpace($answer)) {
            if ($Default) { return $Default }
            if ($AllowEmpty) { return '' }
            Write-Host "A value is required." -ForegroundColor Yellow
            continue
        }
        if ($ValidationRegex -and ($answer -notmatch $ValidationRegex)) {
            Write-Host $ValidationMessage -ForegroundColor Yellow
            continue
        }
        return $answer
    }
}

function Read-SecureTextValue {
    <# Prompts for a password (masked) and confirms it twice. #>
    param(
        [Parameter(Mandatory)] [string] $Question,
        [int] $MinLength = 8
    )
    while ($true) {
        $s1 = Read-Host -AsSecureString "$Question (min $MinLength chars)"
        $p1 = [Runtime.InteropServices.Marshal]::PtrToStringAuto([Runtime.InteropServices.Marshal]::SecureStringToBSTR($s1))
        if ($p1.Length -lt $MinLength) {
            Write-Host "Password too short." -ForegroundColor Yellow
            continue
        }
        $s2 = Read-Host -AsSecureString "Confirm password"
        $p2 = [Runtime.InteropServices.Marshal]::PtrToStringAuto([Runtime.InteropServices.Marshal]::SecureStringToBSTR($s2))
        if ($p1 -ne $p2) {
            Write-Host "Passwords do not match, please try again." -ForegroundColor Yellow
            continue
        }
        return $s1
    }
}

function Read-ChoiceValue {
    <# Presents a numbered menu and returns the chosen option string. #>
    param(
        [Parameter(Mandatory)] [string] $Question,
        [Parameter(Mandatory)] [string[]] $Options,
        [int] $DefaultIndex = 0
    )
    Write-Host $Question -ForegroundColor White
    for ($i = 0; $i -lt $Options.Count; $i++) {
        $marker = if ($i -eq $DefaultIndex) { '*' } else { ' ' }
        Write-Host ("  [{0}] {1} {2}" -f ($i + 1), $Options[$i], $marker)
    }
    while ($true) {
        $answer = Read-Host "Choose a number [default: $($DefaultIndex + 1)]"
        if ([string]::IsNullOrWhiteSpace($answer)) { return $Options[$DefaultIndex] }
        if ($answer -match '^\d+$') {
            $idx = [int]$answer - 1
            if ($idx -ge 0 -and $idx -lt $Options.Count) { return $Options[$idx] }
        }
        Write-Host "Please enter a number between 1 and $($Options.Count)." -ForegroundColor Yellow
    }
}

function Confirm-Step {
    <#
        Standard "explain what will happen, then ask for confirmation" gate.
        Every feature module should call this immediately before it makes any
        system change. Returns $true only if the user explicitly agrees.
    #>
    param(
        [Parameter(Mandatory)] [string] $Title,
        [Parameter(Mandatory)] [string] $Explanation,
        [bool] $DefaultYes = $true
    )
    Write-Host ''
    Write-Host "==== $Title ====" -ForegroundColor Cyan
    Write-Host $Explanation -ForegroundColor Gray
    $go = Read-YesNo -Question "Proceed with this step?" -DefaultYes $DefaultYes
    if (-not $go) {
        Write-Log -Message "$Title - user chose to skip." -Level 'WARN'
        Add-StepResult -Name $Title -Status 'Skipped' -Details 'User declined.'
    }
    return $go
}

# ----------------------------------------------------------------------------
# Configuration persistence (JSON) - enables re-running without re-answering
# ----------------------------------------------------------------------------

function Get-SavedConfig {
    <# Returns the previously saved configuration object, or $null if none exists. #>
    if (Test-Path -LiteralPath $Script:ConfigFile) {
        try {
            return Get-Content -LiteralPath $Script:ConfigFile -Raw | ConvertFrom-Json
        }
        catch {
            Write-Log -Message "Existing config.json could not be parsed, ignoring it: $($_.Exception.Message)" -Level 'WARN'
            return $null
        }
    }
    return $null
}

function Save-Config {
    <#
        Persists the configuration object as pretty JSON for future reruns.
        SECURITY: secrets (e.g. the ServerAdmin password, which is held only
        as an in-memory SecureString for the duration of this run) are NEVER
        written to disk. They are stripped from a shallow clone before
        serializing. On a rerun the wizard simply asks for the password again
        if a new/changed ServerAdmin account setup is requested.
    #>
    param([Parameter(Mandatory)] $Config)
    try {
        $exportable = [ordered]@{}
        foreach ($prop in $Config.PSObject.Properties) {
            if ($prop.Name -like '*Password*' -or $prop.Name -like '*Secure*') { continue }
            $exportable[$prop.Name] = $prop.Value
        }
        $exportable | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $Script:ConfigFile -Encoding UTF8
        Write-Log -Message "Configuration saved to $Script:ConfigFile (secrets excluded)"
    }
    catch {
        Write-Log -Message "Failed to save configuration: $($_.Exception.Message)" -Level 'ERROR'
    }
}

# ----------------------------------------------------------------------------
# Rollback recorder
# ----------------------------------------------------------------------------

function Initialize-Rollback {
    <# Creates the rollback script header. #>
    $header = @(
        '# ==========================================================================',
        '# Rollback script generated by Home Server Setup Wizard',
        "# Generated: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')",
        '# Run this script as Administrator to undo changes made during setup.',
        '# Actions are listed in reverse order of application (most recent first is',
        '# NOT guaranteed - review before running on a production machine).',
        '# ==========================================================================',
        '#requires -Version 5.1',
        '#requires -RunAsAdministrator',
        ''
    )
    Set-Content -LiteralPath $Script:RollbackFile -Value $header -Encoding UTF8
}

function Add-RollbackAction {
    <#
        Appends a single reversible PowerShell command to the rollback script,
        with a comment describing what it undoes.
    #>
    param(
        [Parameter(Mandatory)] [string] $Description,
        [Parameter(Mandatory)] [string] $Command
    )
    $block = @(
        "# --- Undo: $Description",
        "try { $Command } catch { Write-Warning `"Rollback step failed ($Description): `$($_.Exception.Message)`" }",
        ''
    )
    Add-Content -LiteralPath $Script:RollbackFile -Value $block -Encoding UTF8
}

# ----------------------------------------------------------------------------
# Misc helpers
# ----------------------------------------------------------------------------

function Invoke-SafeAction {
    <#
        Wraps a scriptblock with a try/catch, standardized logging and step
        result tracking. Returns $true on success, $false on failure.
    #>
    param(
        [Parameter(Mandatory)] [string] $Name,
        [Parameter(Mandatory)] [scriptblock] $Action
    )
    try {
        & $Action
        Write-Log -Message "$Name completed." -Level 'SUCCESS'
        Add-StepResult -Name $Name -Status 'Success'
        return $true
    }
    catch {
        Write-Log -Message "$Name failed: $($_.Exception.Message)" -Level 'ERROR'
        Add-StepResult -Name $Name -Status 'Failed' -Details $_.Exception.Message
        return $false
    }
}

function New-RandomPassword {
    <# Generates a random, reasonably strong password (used only if the user asks for a suggestion). #>
    param([int] $Length = 16)
    $chars = 'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnpqrstuvwxyz23456789!@#$%^&*'
    -join (1..$Length | ForEach-Object { $chars[(Get-Random -Maximum $chars.Length)] })
}

function Get-TailscaleIPv4Range {
    <# Tailscale's CGNAT range - used to scope firewall rules to "Tailscale only". #>
    return '100.64.0.0/10'
}

function Test-CommandExists {
    param([Parameter(Mandatory)] [string] $Name)
    return [bool](Get-Command -Name $Name -ErrorAction SilentlyContinue)
}

Write-Verbose "Common.ps1 loaded. Log: $Script:LogFile | Rollback: $Script:RollbackFile"
