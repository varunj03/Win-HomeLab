#requires -Version 5.1
<#
    Report.ps1
    ----------
    Generates the final Markdown summary report, combining the step results
    recorded throughout the run (Add-StepResult) with the validation
    diagnostics, and lists where the log / rollback / config files live.
#>

function New-SetupSummaryReport {
    param(
        [Parameter(Mandatory)] $Config,
        [Parameter(Mandatory)] [System.Collections.Generic.List[Object]] $ValidationResults
    )

    $reportPath = Join-Path $Script:ReportFolder ("SetupSummary_{0}.md" -f (Get-Date -Format 'yyyyMMdd_HHmmss'))

    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add("# Home Server Setup Summary")
    $lines.Add('')
    $lines.Add("**Server name:** $($Config.ServerName)  ")
    $lines.Add("**Generated:** $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  ")
    $lines.Add("**Machine type:** $($Config.MachineType)")
    $lines.Add('')
    $lines.Add('## Steps Executed')
    $lines.Add('')
    $lines.Add('| Step | Status | Details |')
    $lines.Add('|------|--------|---------|')
    foreach ($r in $Script:StepResults) {
        $badge = switch ($r.Status) {
            'Success' { 'Success' }
            'Failed'  { 'Failed' }
            'Skipped' { 'Skipped' }
            'Warning' { 'Warning' }
            default   { $r.Status }
        }
        $details = if ($r.Details) { $r.Details -replace '\|','/' } else { '' }
        $lines.Add("| $($r.Name) | $badge | $details |")
    }

    $lines.Add('')
    $lines.Add('## Validation Results')
    $lines.Add('')
    $lines.Add('| Check | Result | Suggested Fix |')
    $lines.Add('|-------|--------|----------------|')
    foreach ($v in $ValidationResults) {
        $result = if ($v.Passed) { 'PASS' } else { 'FAIL' }
        $suggestion = if ($v.Passed) { '' } else { $v.Suggestion }
        $lines.Add("| $($v.Check) | $result | $suggestion |")
    }

    $lines.Add('')
    $lines.Add('## Shares')
    $lines.Add('')
    if ($Config.ConfigureSMB -and $Config.Shares.Count -gt 0) {
        $lines.Add('| Share Name | Path | Permission | UNC Path |')
        $lines.Add('|------------|------|------------|----------|')
        foreach ($share in $Config.Shares) {
            $lines.Add("| $($share.Name) | $($share.Path) | $($share.Permission) | \\\\$($Config.ServerName)\$($share.Name) |")
        }
    }
    else {
        $lines.Add('No SMB shares were configured.')
    }

    $lines.Add('')
    $lines.Add('## Network Access Summary')
    $lines.Add('')
    $lines.Add("- Tailscale in use: $($Config.UseTailscale)")
    $lines.Add("- MagicDNS requested: $($Config.EnableMagicDNS)")
    $lines.Add("- Remote Desktop enabled: $($Config.EnableRDP)$(if ($Config.EnableRDP) { " (users: $($Config.RDPUsers -join ', '))" })")
    $lines.Add("- SMB restricted to Tailscale only: $($Config.SmbTailscaleOnly)")
    if ($Config.HostMinecraft) {
        $lines.Add("- Minecraft ($($Config.MinecraftEdition)) on port $($Config.MinecraftPort): $(if ($Config.MinecraftPublic) { 'PUBLIC' } else { 'private (LAN/Tailscale only)' })")
    }

    $lines.Add('')
    $lines.Add('## Generated Files')
    $lines.Add('')
    $lines.Add("- Log file: ``$Script:LogFile``")
    $lines.Add("- Rollback script: ``$Script:RollbackFile``")
    $lines.Add("- Configuration (for reruns): ``$Script:ConfigFile``")
    $lines.Add("- This report: ``$reportPath``")

    $lines.Add('')
    $lines.Add('## Next Steps')
    $lines.Add('')
    $lines.Add('- Review any FAILED validation checks above and apply the suggested fix.')
    $lines.Add('- If you installed Minecraft prep, place your server jar / bedrock_server.exe in the `MinecraftServer\server` folder, then use the Minecraft Server Manager to start it.')
    $lines.Add('- Keep the rollback script for this run in case you need to undo changes.')

    Set-Content -LiteralPath $reportPath -Value ($lines -join "`n") -Encoding UTF8
    Write-Log -Message "Summary report written to $reportPath" -Level 'SUCCESS'
    return $reportPath
}
