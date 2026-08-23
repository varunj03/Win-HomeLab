#requires -Version 5.1
<#
    Monitor.ps1
    -----------
    Lightweight resource monitor for the running Minecraft process: CPU %,
    RAM usage, and network I/O counters. Also reports live player count by
    parsing the "/list" command's console response.
#>

function Get-MinecraftProcessStats {
    <# Returns CPU%, RAM (MB), and uptime for the running server process, or $null if not running. #>
    $state = Get-ServerState
    if (-not $state) { return $null }
    $proc = Get-Process -Id $state.ProcessId -ErrorAction SilentlyContinue
    if (-not $proc) { return $null }

    # CPU% via two samples of TotalProcessorTime, 500ms apart (avoids needing perf counters).
    $t0 = $proc.TotalProcessorTime
    $s0 = Get-Date
    Start-Sleep -Milliseconds 500
    $proc.Refresh()
    $t1 = $proc.TotalProcessorTime
    $s1 = Get-Date

    $cpuMs = ($t1 - $t0).TotalMilliseconds
    $wallMs = ($s1 - $s0).TotalMilliseconds
    $cpuPercent = [Math]::Round((($cpuMs / $wallMs) / [Environment]::ProcessorCount) * 100, 1)

    $ramMb = [Math]::Round($proc.WorkingSet64 / 1MB, 1)
    $uptime = (Get-Date) - $proc.StartTime

    return [PSCustomObject]@{
        ProcessId  = $proc.Id
        CpuPercent = $cpuPercent
        RamMB      = $ramMb
        Uptime     = $uptime.ToString('dd\.hh\:mm\:ss')
    }
}

function Get-NetworkThroughputSample {
    <# Best-effort total bytes sent/received across active adapters over a 1-second window. #>
    try {
        $before = Get-NetAdapterStatistics -ErrorAction Stop | Measure-Object -Property ReceivedBytes,SentBytes -Sum
        Start-Sleep -Seconds 1
        $after = Get-NetAdapterStatistics -ErrorAction Stop | Measure-Object -Property ReceivedBytes,SentBytes -Sum
        return [PSCustomObject]@{
            ReceivedKBps = [Math]::Round((($after | Where-Object Property -eq 'ReceivedBytes').Sum) / 1KB, 1)
            SentKBps     = [Math]::Round((($after | Where-Object Property -eq 'SentBytes').Sum) / 1KB, 1)
        }
    }
    catch {
        return [PSCustomObject]@{ ReceivedKBps = $null; SentKBps = $null }
    }
}

function Get-OnlinePlayerNames {
    <#
        Asks the running server for its player list via the console ("/list"
        for Java, not natively supported the same way on Bedrock console) and
        parses the response out of the console buffer.
    #>
    if (-not (Test-MinecraftServerRunning)) { return @() }
    try {
        $beforeCount = (Get-ConsoleTail -Lines 1).Count
        Send-MinecraftCommand -Command 'list'
        Start-Sleep -Milliseconds 800
        $tail = Get-ConsoleTail -Lines 20
        $listLine = $tail | Where-Object { $_ -match 'players online' } | Select-Object -Last 1
        if ($listLine -and $listLine -match ':\s*(.*)$') {
            $names = $matches[1].Trim()
            if ($names) { return ($names -split ',\s*') }
        }
        return @()
    }
    catch {
        return @()
    }
}
