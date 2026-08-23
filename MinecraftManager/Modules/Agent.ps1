#requires -Version 5.1
<#
    Agent.ps1
    ---------
    Background HTTP listener that runs on the SERVER machine and exposes the
    Minecraft management operations to remote devices over Tailscale. It is
    the thing that makes "Remote Management" possible: a GUI running on
    another PC talks to this agent's small JSON API instead of calling local
    PowerShell functions directly.

    Security:
      - Every request except /api/auth/login must present a valid
        X-Device-Id / X-Device-Token pair (see Auth.ps1). Unknown/invalid
        pairs get 401.
      - /api/auth/login validates the ServerAdmin Windows password and, on
        success, issues a new device token.
      - The listener binds to all interfaces, but Windows Firewall (a
        dedicated "HomeServerWizard - Minecraft Manager Agent" rule, scoped
        to the Tailscale range) is what actually restricts who can reach it -
        consistent with how the rest of this project scopes access.
#>

function New-AgentFirewallRule {
    param([Parameter(Mandatory)] [int] $AgentPort)
    $ruleName = 'HomeServerWizard - Minecraft Manager Agent'
    $tsRange = '100.64.0.0/10'
    Remove-NetFirewallRule -DisplayName $ruleName -ErrorAction SilentlyContinue
    New-NetFirewallRule -DisplayName $ruleName -Direction Inbound -Protocol TCP -LocalPort $AgentPort `
        -RemoteAddress $tsRange -Action Allow -Profile Any -Enabled True `
        -Description 'Minecraft Server Manager remote-control API, Tailscale only' | Out-Null
}

function Write-JsonResponse {
    param([Parameter(Mandatory)] $Response, [Parameter(Mandatory)] $Body, [int] $StatusCode = 200)
    $Response.StatusCode = $StatusCode
    $Response.ContentType = 'application/json'
    $json = $Body | ConvertTo-Json -Depth 6 -Compress
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($json)
    $Response.ContentLength64 = $bytes.Length
    $Response.OutputStream.Write($bytes, 0, $bytes.Length)
    $Response.OutputStream.Close()
}

function Read-RequestBody {
    param([Parameter(Mandatory)] $Request)
    if (-not $Request.HasEntityBody) { return $null }
    $reader = New-Object System.IO.StreamReader($Request.InputStream, [System.Text.Encoding]::UTF8)
    $raw = $reader.ReadToEnd()
    $reader.Close()
    if ([string]::IsNullOrWhiteSpace($raw)) { return $null }
    try { return ($raw | ConvertFrom-Json) } catch { return $null }
}

function Test-AgentAuth {
    param([Parameter(Mandatory)] $Request)
    $deviceId = $Request.Headers['X-Device-Id']
    $token = $Request.Headers['X-Device-Token']
    if (-not $deviceId -or -not $token) { return $false }
    return (Test-DeviceToken -DeviceId $deviceId -Token $token)
}

function Register-MinecraftAgentStartupTask {
    <#
        Registers a scheduled task that launches Start-MinecraftAgent.ps1 at
        boot, so remote management keeps working after a restart. Call this
        from the GUI's "Enable remote management on boot" checkbox.
    #>
    param([Parameter(Mandatory)] [string] $AgentScriptPath)

    $taskName = 'HomeServerWizard - Minecraft Manager Agent'
    Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue
    $action = New-ScheduledTaskAction -Execute 'powershell.exe' `
        -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$AgentScriptPath`""
    $trigger = New-ScheduledTaskTrigger -AtStartup
    $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable
    Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Force | Out-Null
    Write-Host "Scheduled task '$taskName' registered - the agent will now start automatically at boot." -ForegroundColor Green
}

function Unregister-MinecraftAgentStartupTask {
    $taskName = 'HomeServerWizard - Minecraft Manager Agent'
    Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue
}

function Start-MinecraftManagerAgent {
    <#
        Blocking loop - run this from a dedicated background process/scheduled
        task (Start-MinecraftAgent.ps1), not from the interactive GUI thread.
    #>
    $cfg = Get-ManagerConfig
    New-AgentFirewallRule -AgentPort $cfg.AgentPort
    Get-OrCreateServerId | Out-Null

    $listener = New-Object System.Net.HttpListener
    $listener.Prefixes.Add("http://+:$($cfg.AgentPort)/")
    try {
        $listener.Start()
    }
    catch {
        Write-Host "Could not bind port $($cfg.AgentPort). Try running as Administrator, or reserve the URL with:" -ForegroundColor Red
        Write-Host "  netsh http add urlacl url=http://+:$($cfg.AgentPort)/ user=Everyone" -ForegroundColor Yellow
        throw
    }

    Write-Host "Minecraft Manager Agent listening on port $($cfg.AgentPort) (Tailscale-only)." -ForegroundColor Green

    while ($listener.IsListening) {
        try {
            $context = $listener.GetContext()
            $request = $context.Request
            $response = $context.Response
            $path = $request.Url.AbsolutePath.ToLower()

            if ($path -eq '/api/auth/login' -and $request.HttpMethod -eq 'POST') {
                $body = Read-RequestBody -Request $request
                if ($body -and (Test-ServerAdminPassword -Username $body.username -Password $body.password)) {
                    $issued = Register-TrustedDevice -DeviceName $body.deviceName
                    Write-JsonResponse -Response $response -Body @{ success = $true; deviceId = $issued.DeviceId; token = $issued.Token }
                }
                else {
                    Write-JsonResponse -Response $response -Body @{ success = $false; error = 'Invalid username or password.' } -StatusCode 401
                }
                continue
            }

            if (-not (Test-AgentAuth -Request $request)) {
                Write-JsonResponse -Response $response -Body @{ success = $false; error = 'Unauthorized - device not trusted.' } -StatusCode 401
                continue
            }

            switch -Regex ($path) {
                '^/api/status$' {
                    $running = Test-MinecraftServerRunning
                    $stats = if ($running) { Get-MinecraftProcessStats } else { $null }
                    $pub = Get-PublicAccessStatus -ManagerConfig $cfg
                    Write-JsonResponse -Response $response -Body @{ success = $true; running = $running; stats = $stats; publicAccess = $pub.FirewallPublic }
                }
                '^/api/start$' {
                    $ok = Start-MinecraftServerProcess
                    Write-JsonResponse -Response $response -Body @{ success = $ok }
                }
                '^/api/stop$' {
                    $ok = Stop-MinecraftServerGracefully
                    Write-JsonResponse -Response $response -Body @{ success = $ok }
                }
                '^/api/restart$' {
                    Restart-MinecraftServerProcess
                    Write-JsonResponse -Response $response -Body @{ success = $true }
                }
                '^/api/public/on$' {
                    $body = Read-RequestBody -Request $request
                    $result = Enable-PublicAccess -ManagerConfig $cfg -AllowUpnp:([bool]$body.allowUpnp)
                    Write-JsonResponse -Response $response -Body @{ success = $true; publicIp = $result.PublicIp; port = $result.Port }
                }
                '^/api/public/off$' {
                    Disable-PublicAccess -ManagerConfig $cfg
                    Write-JsonResponse -Response $response -Body @{ success = $true }
                }
                '^/api/players$' {
                    $players = Get-OnlinePlayerNames
                    Write-JsonResponse -Response $response -Body @{ success = $true; players = $players }
                }
                '^/api/broadcast$' {
                    $body = Read-RequestBody -Request $request
                    Send-MinecraftCommand -Command "say $($body.message)"
                    Write-JsonResponse -Response $response -Body @{ success = $true }
                }
                '^/api/logs/latest$' {
                    $tail = Get-LatestServerLogTail -Lines 300
                    Write-JsonResponse -Response $response -Body @{ success = $true; lines = $tail }
                }
                '^/api/console$' {
                    $tail = Get-ConsoleTail -Lines 300
                    Write-JsonResponse -Response $response -Body @{ success = $true; lines = $tail }
                }
                '^/api/backup$' {
                    $path = Backup-MinecraftWorld
                    Write-JsonResponse -Response $response -Body @{ success = [bool]$path; path = $path }
                }
                default {
                    Write-JsonResponse -Response $response -Body @{ success = $false; error = 'Unknown endpoint.' } -StatusCode 404
                }
            }
        }
        catch {
            try { Write-JsonResponse -Response $response -Body @{ success = $false; error = $_.Exception.Message } -StatusCode 500 } catch { }
        }
    }
}
