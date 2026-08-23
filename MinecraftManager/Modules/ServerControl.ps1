#requires -Version 5.1
<#
    ServerControl.ps1
    ------------------
    Starts, stops, and restarts the Minecraft server process with a
    redirected console (so the GUI can show live output and send commands),
    tails the server's own log file, and backs up the world folder.
#>

$Script:McDataFolder  = Join-Path (Split-Path -Parent $PSScriptRoot) 'Data'
$Script:StateFile     = Join-Path $Script:McDataFolder 'server-state.json'
$Script:ManagerConfigFile = Join-Path $Script:McDataFolder 'manager-config.json'
$Script:ConsoleBuffer = New-Object System.Collections.Generic.List[string]
$Script:ConsoleBufferMax = 2000
$Script:MinecraftProcess = $null

function Get-ManagerConfig {
    <# Loads (or creates with sensible defaults) the manager's own settings: server folder, java args, agent port. #>
    if (Test-Path -LiteralPath $Script:ManagerConfigFile) {
        return Get-Content -LiteralPath $Script:ManagerConfigFile -Raw | ConvertFrom-Json
    }
    $wizardRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    $default = [PSCustomObject]@{
        ServerFolder      = Join-Path $wizardRoot 'MinecraftServer\server'
        BackupFolder      = Join-Path $wizardRoot 'MinecraftServer\backups'
        LogFolder         = Join-Path $wizardRoot 'MinecraftServer\logs'
        Edition           = 'Java'
        JarFile           = 'server.jar'
        BedrockExe        = 'bedrock_server.exe'
        JavaMinMemoryGB   = 1
        JavaMaxMemoryGB   = 4
        Port              = 25565
        AgentPort         = 25575
        AutoStartOnBoot   = $false
        BackupBeforeStop  = $true
        UpnpEnabled       = $false
    }
    Save-ManagerConfig -Config $default
    return $default
}

function Save-ManagerConfig {
    param([Parameter(Mandatory)] $Config)
    if (-not (Test-Path -LiteralPath $Script:McDataFolder)) { New-Item -ItemType Directory -Path $Script:McDataFolder -Force | Out-Null }
    $Config | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $Script:ManagerConfigFile -Encoding UTF8
}

function Save-ServerState {
    param([Parameter(Mandatory)] [int] $ProcessId, [Parameter(Mandatory)] [string] $StartedAt)
    [PSCustomObject]@{ ProcessId = $ProcessId; StartedAt = $StartedAt } |
        ConvertTo-Json | Set-Content -LiteralPath $Script:StateFile -Encoding UTF8
}

function Clear-ServerState {
    Remove-Item -LiteralPath $Script:StateFile -Force -ErrorAction SilentlyContinue
}

function Get-ServerState {
    if (Test-Path -LiteralPath $Script:StateFile) {
        try { return Get-Content -LiteralPath $Script:StateFile -Raw | ConvertFrom-Json } catch { return $null }
    }
    return $null
}

function Test-MinecraftServerRunning {
    if ($Script:MinecraftProcess -and -not $Script:MinecraftProcess.HasExited) { return $true }
    $state = Get-ServerState
    if ($state) {
        $proc = Get-Process -Id $state.ProcessId -ErrorAction SilentlyContinue
        if ($proc -and $proc.ProcessName -match 'java|bedrock_server') { return $true }
    }
    return $false
}

function Add-ConsoleLine {
    param([Parameter(Mandatory)] [string] $Line)
    $Script:ConsoleBuffer.Add(("[{0}] {1}" -f (Get-Date -Format 'HH:mm:ss'), $Line))
    if ($Script:ConsoleBuffer.Count -gt $Script:ConsoleBufferMax) {
        $Script:ConsoleBuffer.RemoveAt(0)
    }
}

function Get-ConsoleTail {
    param([int] $Lines = 200)
    $count = [Math]::Min($Lines, $Script:ConsoleBuffer.Count)
    if ($count -eq 0) { return @() }
    return $Script:ConsoleBuffer.GetRange($Script:ConsoleBuffer.Count - $count, $count)
}

function Start-MinecraftServerProcess {
    <# Launches java (or bedrock_server.exe) with redirected stdio so the GUI can show live output and send commands. #>
    if (Test-MinecraftServerRunning) {
        Add-ConsoleLine 'Server is already running.'
        return $false
    }

    $cfg = Get-ManagerConfig
    if ($cfg.Edition -eq 'Java') {
        $jarPath = Join-Path $cfg.ServerFolder $cfg.JarFile
        if (-not (Test-Path -LiteralPath $jarPath)) {
            throw "Server jar not found at '$jarPath'. Place your Paper/Purpur/Vanilla jar there first."
        }
        if (-not (Get-Command -Name 'java' -ErrorAction SilentlyContinue)) {
            throw 'Java was not found on PATH. Install a Java Runtime (matching your Minecraft version) first.'
        }
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = 'java'
        $psi.Arguments = "-Xms$($cfg.JavaMinMemoryGB)G -Xmx$($cfg.JavaMaxMemoryGB)G -jar `"$($cfg.JarFile)`" nogui"
        $psi.WorkingDirectory = $cfg.ServerFolder
    }
    else {
        $exePath = Join-Path $cfg.ServerFolder $cfg.BedrockExe
        if (-not (Test-Path -LiteralPath $exePath)) {
            throw "bedrock_server.exe not found at '$exePath'. Place the Bedrock dedicated server there first."
        }
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $exePath
        $psi.WorkingDirectory = $cfg.ServerFolder
    }

    $psi.UseShellExecute = $false
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true

    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $psi
    $proc.EnableRaisingEvents = $true

    Register-ObjectEvent -InputObject $proc -EventName 'OutputDataReceived' -Action {
        if ($EventArgs.Data) { Add-ConsoleLine -Line $EventArgs.Data }
    } | Out-Null
    Register-ObjectEvent -InputObject $proc -EventName 'ErrorDataReceived' -Action {
        if ($EventArgs.Data) { Add-ConsoleLine -Line "[stderr] $($EventArgs.Data)" }
    } | Out-Null

    [void]$proc.Start()
    $proc.BeginOutputReadLine()
    $proc.BeginErrorReadLine()

    $Script:MinecraftProcess = $proc
    Save-ServerState -ProcessId $proc.Id -StartedAt (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
    Add-ConsoleLine "Server process started (PID $($proc.Id))."
    return $true
}

function Send-MinecraftCommand {
    <# Sends a single line to the running server's console (e.g. "say Hello", "whitelist add Name", "stop"). #>
    param([Parameter(Mandatory)] [string] $Command)
    if (-not $Script:MinecraftProcess -or $Script:MinecraftProcess.HasExited) {
        throw 'The server is not running in this manager session, so it cannot accept console commands. (If it was started by a different session, restart it from here to regain console control.)'
    }
    $Script:MinecraftProcess.StandardInput.WriteLine($Command)
    $Script:MinecraftProcess.StandardInput.Flush()
    Add-ConsoleLine "> $Command"
}

function Stop-MinecraftServerGracefully {
    param([switch] $SkipBackup, [int] $TimeoutSeconds = 30)

    if (-not (Test-MinecraftServerRunning)) {
        Add-ConsoleLine 'Server is not running.'
        return $true
    }

    $cfg = Get-ManagerConfig
    if (-not $SkipBackup -and $cfg.BackupBeforeStop) {
        Add-ConsoleLine 'Backing up world before shutdown...'
        Backup-MinecraftWorld | Out-Null
    }

    if ($Script:MinecraftProcess -and -not $Script:MinecraftProcess.HasExited) {
        try {
            Send-MinecraftCommand -Command 'stop'
        }
        catch { }
        $exited = $Script:MinecraftProcess.WaitForExit($TimeoutSeconds * 1000)
        if (-not $exited) {
            Add-ConsoleLine 'Server did not stop gracefully in time; forcing termination.'
            $Script:MinecraftProcess.Kill()
        }
    }
    else {
        # Started by a different session - fall back to the saved PID.
        $state = Get-ServerState
        if ($state) {
            $proc = Get-Process -Id $state.ProcessId -ErrorAction SilentlyContinue
            if ($proc) {
                $proc.CloseMainWindow() | Out-Null
                Start-Sleep -Seconds 5
                if (-not $proc.HasExited) { Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue }
            }
        }
    }

    Clear-ServerState
    Add-ConsoleLine 'Server stopped.'
    return $true
}

function Restart-MinecraftServerProcess {
    Stop-MinecraftServerGracefully
    Start-Sleep -Seconds 2
    Start-MinecraftServerProcess
}

function Get-LatestServerLogPath {
    $cfg = Get-ManagerConfig
    $latest = Join-Path $cfg.ServerFolder 'logs\latest.log'
    if (Test-Path -LiteralPath $latest) { return $latest }
    return $null
}

function Get-LatestServerLogTail {
    param([int] $Lines = 200)
    $path = Get-LatestServerLogPath
    if (-not $path) { return @('No log file found yet - has the server been started at least once?') }
    return Get-Content -LiteralPath $path -Tail $Lines
}

function Backup-MinecraftWorld {
    <# Zips the world folder(s) into the backups directory. Returns the backup file path. #>
    $cfg = Get-ManagerConfig
    if (-not (Test-Path -LiteralPath $cfg.BackupFolder)) { New-Item -ItemType Directory -Path $cfg.BackupFolder -Force | Out-Null }

    $worldFolders = Get-ChildItem -LiteralPath $cfg.ServerFolder -Directory -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match '^(world|world_nether|world_the_end|worlds|Bedrock level)' -or (Test-Path (Join-Path $_.FullName 'level.dat')) }

    if (-not $worldFolders -or $worldFolders.Count -eq 0) {
        Add-ConsoleLine 'No world folder found to back up yet.'
        return $null
    }

    $backupPath = Join-Path $cfg.BackupFolder ("world-backup_{0}.zip" -f (Get-Date -Format 'yyyyMMdd_HHmmss'))
    Compress-Archive -Path ($worldFolders | ForEach-Object { $_.FullName }) -DestinationPath $backupPath -Force
    Add-ConsoleLine "World backed up to $backupPath"
    return $backupPath
}

function Get-WorldBackups {
    $cfg = Get-ManagerConfig
    if (-not (Test-Path -LiteralPath $cfg.BackupFolder)) { return @() }
    return Get-ChildItem -LiteralPath $cfg.BackupFolder -Filter '*.zip' | Sort-Object LastWriteTime -Descending
}

function Restore-MinecraftWorldBackup {
    param([Parameter(Mandatory)] [string] $BackupZipPath)
    if (Test-MinecraftServerRunning) {
        throw 'Stop the server before restoring a backup.'
    }
    $cfg = Get-ManagerConfig
    Expand-Archive -LiteralPath $BackupZipPath -DestinationPath $cfg.ServerFolder -Force
    Add-ConsoleLine "World restored from $BackupZipPath"
}
