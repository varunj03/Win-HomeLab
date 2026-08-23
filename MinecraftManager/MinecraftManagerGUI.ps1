#requires -Version 5.1
<#
.SYNOPSIS
    Minecraft Server Manager - GUI launcher.

.DESCRIPTION
    WinForms GUI to start/stop/restart a Minecraft server, toggle Public
    Access with safety checks, view the live console and latest log, manage
    the whitelist/operators/bans and server.properties, administer trusted
    devices, and connect to a remote server over Tailscale.

    Run this directly (double-click, or "powershell -File MinecraftManagerGUI.ps1").
    Administrator privileges are required for firewall/service-level actions;
    the script will offer to relaunch elevated if needed.
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$Root = $PSScriptRoot

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

# ----------------------------------------------------------------------------
# Load all backend modules
# ----------------------------------------------------------------------------
. (Join-Path $Root 'Modules\Auth.ps1')
. (Join-Path $Root 'Modules\ServerControl.ps1')
. (Join-Path $Root 'Modules\PublicAccess.ps1')
. (Join-Path $Root 'Modules\Monitor.ps1')
. (Join-Path $Root 'Modules\PlayerManagement.ps1')
. (Join-Path $Root 'Modules\RemoteClient.ps1')
. (Join-Path $Root 'Modules\ActionBridge.ps1')

function Test-IsAdministrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

if (-not (Test-IsAdministrator)) {
    $r = [System.Windows.Forms.MessageBox]::Show(
        "This manager works best with Administrator privileges (needed for firewall and process control). Relaunch elevated now?",
        'Minecraft Server Manager', [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Warning)
    if ($r -eq [System.Windows.Forms.DialogResult]::Yes) {
        Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile','-ExecutionPolicy','Bypass','-File', "`"$PSCommandPath`"") -Verb RunAs
        exit
    }
}

Get-OrCreateServerId | Out-Null

# ============================================================================
# Reusable dialog: login (ServerAdmin username/password + device name)
# ============================================================================
function Show-LoginDialog {
    param([string] $Context = 'this server')

    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text = 'Authenticate'
    $dlg.Size = New-Object System.Drawing.Size(380, 260)
    $dlg.StartPosition = 'CenterScreen'
    $dlg.FormBorderStyle = 'FixedDialog'
    $dlg.MaximizeBox = $false
    $dlg.MinimizeBox = $false

    $lblInfo = New-Object System.Windows.Forms.Label
    $lblInfo.Text = "This device is not yet trusted by $Context.`nEnter the ServerAdmin credentials to register it."
    $lblInfo.SetBounds(15, 15, 340, 40)
    $dlg.Controls.Add($lblInfo)

    $lblUser = New-Object System.Windows.Forms.Label
    $lblUser.Text = 'Username:'
    $lblUser.SetBounds(15, 65, 100, 20)
    $dlg.Controls.Add($lblUser)

    $txtUser = New-Object System.Windows.Forms.TextBox
    $txtUser.SetBounds(120, 62, 220, 20)
    $txtUser.Text = 'ServerAdmin'
    $dlg.Controls.Add($txtUser)

    $lblPass = New-Object System.Windows.Forms.Label
    $lblPass.Text = 'Password:'
    $lblPass.SetBounds(15, 95, 100, 20)
    $dlg.Controls.Add($lblPass)

    $txtPass = New-Object System.Windows.Forms.TextBox
    $txtPass.SetBounds(120, 92, 220, 20)
    $txtPass.UseSystemPasswordChar = $true
    $dlg.Controls.Add($txtPass)

    $lblDevice = New-Object System.Windows.Forms.Label
    $lblDevice.Text = 'This device name:'
    $lblDevice.SetBounds(15, 125, 100, 20)
    $dlg.Controls.Add($lblDevice)

    $txtDevice = New-Object System.Windows.Forms.TextBox
    $txtDevice.SetBounds(120, 122, 220, 20)
    $txtDevice.Text = $env:COMPUTERNAME
    $dlg.Controls.Add($txtDevice)

    $lblError = New-Object System.Windows.Forms.Label
    $lblError.SetBounds(15, 150, 340, 20)
    $lblError.ForeColor = [System.Drawing.Color]::Red
    $dlg.Controls.Add($lblError)

    $btnOk = New-Object System.Windows.Forms.Button
    $btnOk.Text = 'Authenticate'
    $btnOk.SetBounds(120, 180, 100, 28)
    $dlg.Controls.Add($btnOk)

    $btnCancel = New-Object System.Windows.Forms.Button
    $btnCancel.Text = 'Cancel'
    $btnCancel.SetBounds(230, 180, 100, 28)
    $btnCancel.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $dlg.Controls.Add($btnCancel)
    $dlg.CancelButton = $btnCancel

    $result = $null
    $btnOk.Add_Click({
        try {
            if ($Script:ManagerMode -eq 'Local') {
                Register-LocalDeviceWithPassword -Username $txtUser.Text -Password $txtPass.Text -DeviceName $txtDevice.Text
            }
            else {
                Register-RemoteDevice -Username $txtUser.Text -Password $txtPass.Text -DeviceName $txtDevice.Text
            }
            $dlg.DialogResult = [System.Windows.Forms.DialogResult]::OK
            $dlg.Close()
        }
        catch {
            $lblError.Text = $_.Exception.Message
        }
    })

    $dlg.AcceptButton = $btnOk
    return ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK)
}

function Ensure-Authenticated {
    if ($Script:ManagerMode -eq 'Local') {
        if (Test-LocalDeviceTrusted) { return $true }
        return (Show-LoginDialog -Context 'this server')
    }
    else {
        $identity = Get-LocalDeviceIdentity
        if ($identity) { return $true }  # remote validity is checked lazily on first request (401 -> caller handles)
        return (Show-LoginDialog -Context 'the remote server')
    }
}

# ============================================================================
# Main window
# ============================================================================
$form = New-Object System.Windows.Forms.Form
$form.Text = 'Minecraft Server Manager'
$form.Size = New-Object System.Drawing.Size(940, 680)
$form.StartPosition = 'CenterScreen'
$form.MinimumSize = New-Object System.Drawing.Size(820, 560)

$statusStrip = New-Object System.Windows.Forms.StatusStrip
$statusLabel = New-Object System.Windows.Forms.ToolStripStatusLabel
$statusLabel.Text = 'Mode: Local (this PC)'
$statusStrip.Items.Add($statusLabel) | Out-Null
$form.Controls.Add($statusStrip)

$tabs = New-Object System.Windows.Forms.TabControl
$tabs.Dock = 'Fill'
$form.Controls.Add($tabs)

# ---------------- Tab: Dashboard ----------------
$tabDash = New-Object System.Windows.Forms.TabPage
$tabDash.Text = 'Dashboard'
$tabs.TabPages.Add($tabDash)

$grpStatus = New-Object System.Windows.Forms.GroupBox
$grpStatus.Text = 'Server Status'
$grpStatus.SetBounds(15, 15, 430, 160)
$tabDash.Controls.Add($grpStatus)

$lblRunning = New-Object System.Windows.Forms.Label
$lblRunning.SetBounds(15, 25, 400, 20)
$lblRunning.Text = 'Status: Unknown'
$lblRunning.Font = New-Object System.Drawing.Font($lblRunning.Font, [System.Drawing.FontStyle]::Bold)
$grpStatus.Controls.Add($lblRunning)

$lblCpuRam = New-Object System.Windows.Forms.Label
$lblCpuRam.SetBounds(15, 50, 400, 20)
$grpStatus.Controls.Add($lblCpuRam)

$lblUptime = New-Object System.Windows.Forms.Label
$lblUptime.SetBounds(15, 75, 400, 20)
$grpStatus.Controls.Add($lblUptime)

$btnStart = New-Object System.Windows.Forms.Button
$btnStart.Text = 'Start'
$btnStart.SetBounds(15, 105, 90, 32)
$grpStatus.Controls.Add($btnStart)

$btnStop = New-Object System.Windows.Forms.Button
$btnStop.Text = 'Stop'
$btnStop.SetBounds(115, 105, 90, 32)
$grpStatus.Controls.Add($btnStop)

$btnRestart = New-Object System.Windows.Forms.Button
$btnRestart.Text = 'Restart'
$btnRestart.SetBounds(215, 105, 90, 32)
$grpStatus.Controls.Add($btnRestart)

$btnBackupNow = New-Object System.Windows.Forms.Button
$btnBackupNow.Text = 'Backup World Now'
$btnBackupNow.SetBounds(315, 105, 110, 32)
$grpStatus.Controls.Add($btnBackupNow)

$grpPublic = New-Object System.Windows.Forms.GroupBox
$grpPublic.Text = 'Public Access'
$grpPublic.SetBounds(460, 15, 430, 160)
$tabDash.Controls.Add($grpPublic)

$chkPublic = New-Object System.Windows.Forms.CheckBox
$chkPublic.Text = 'Public Access (ON = reachable from the internet)'
$chkPublic.SetBounds(15, 25, 400, 24)
$grpPublic.Controls.Add($chkPublic)

$chkUpnp = New-Object System.Windows.Forms.CheckBox
$chkUpnp.Text = 'Also try automatic router port-forwarding (UPnP)'
$chkUpnp.SetBounds(15, 55, 400, 24)
$grpPublic.Controls.Add($chkUpnp)

$lblPublicInfo = New-Object System.Windows.Forms.Label
$lblPublicInfo.SetBounds(15, 85, 400, 50)
$lblPublicInfo.Text = 'Public Access is currently OFF. Only your LAN/Tailscale can connect.'
$grpPublic.Controls.Add($lblPublicInfo)

$grpPlayers = New-Object System.Windows.Forms.GroupBox
$grpPlayers.Text = 'Online Players'
$grpPlayers.SetBounds(15, 185, 430, 200)
$tabDash.Controls.Add($grpPlayers)

$lstPlayers = New-Object System.Windows.Forms.ListBox
$lstPlayers.SetBounds(15, 25, 400, 130)
$grpPlayers.Controls.Add($lstPlayers)

$btnRefreshPlayers = New-Object System.Windows.Forms.Button
$btnRefreshPlayers.Text = 'Refresh Player List'
$btnRefreshPlayers.SetBounds(15, 160, 150, 28)
$grpPlayers.Controls.Add($btnRefreshPlayers)

$grpBroadcast = New-Object System.Windows.Forms.GroupBox
$grpBroadcast.Text = 'Broadcast Chat Message'
$grpBroadcast.SetBounds(460, 185, 430, 100)
$tabDash.Controls.Add($grpBroadcast)

$txtBroadcast = New-Object System.Windows.Forms.TextBox
$txtBroadcast.SetBounds(15, 30, 300, 22)
$grpBroadcast.Controls.Add($txtBroadcast)

$btnBroadcast = New-Object System.Windows.Forms.Button
$btnBroadcast.Text = 'Send'
$btnBroadcast.SetBounds(325, 28, 90, 26)
$grpBroadcast.Controls.Add($btnBroadcast)

# ---------------- Tab: Console ----------------
$tabConsole = New-Object System.Windows.Forms.TabPage
$tabConsole.Text = 'Console'
$tabs.TabPages.Add($tabConsole)

$txtConsole = New-Object System.Windows.Forms.TextBox
$txtConsole.Multiline = $true
$txtConsole.ScrollBars = 'Vertical'
$txtConsole.ReadOnly = $true
$txtConsole.Font = New-Object System.Drawing.Font('Consolas', 9)
$txtConsole.SetBounds(15, 15, 890, 480)
$txtConsole.Anchor = 'Top,Bottom,Left,Right'
$tabConsole.Controls.Add($txtConsole)

$txtCommand = New-Object System.Windows.Forms.TextBox
$txtCommand.SetBounds(15, 505, 700, 24)
$txtCommand.Anchor = 'Bottom,Left,Right'
$tabConsole.Controls.Add($txtCommand)

$btnSendCommand = New-Object System.Windows.Forms.Button
$btnSendCommand.Text = 'Send Command'
$btnSendCommand.SetBounds(725, 503, 120, 28)
$btnSendCommand.Anchor = 'Bottom,Right'
$tabConsole.Controls.Add($btnSendCommand)

$btnViewLatestLog = New-Object System.Windows.Forms.Button
$btnViewLatestLog.Text = 'View Latest Log'
$btnViewLatestLog.SetBounds(15, 540, 150, 28)
$btnViewLatestLog.Anchor = 'Bottom,Left'
$tabConsole.Controls.Add($btnViewLatestLog)

$btnViewLiveConsole = New-Object System.Windows.Forms.Button
$btnViewLiveConsole.Text = 'View Live Console'
$btnViewLiveConsole.SetBounds(175, 540, 150, 28)
$btnViewLiveConsole.Anchor = 'Bottom,Left'
$tabConsole.Controls.Add($btnViewLiveConsole)

# ---------------- Tab: Players & Bans ----------------
$tabPlayers = New-Object System.Windows.Forms.TabPage
$tabPlayers.Text = 'Players && Bans'
$tabs.TabPages.Add($tabPlayers)

function New-PlayerListPanel {
    param([string] $Title, [int] $X)
    $grp = New-Object System.Windows.Forms.GroupBox
    $grp.Text = $Title
    $grp.SetBounds($X, 15, 290, 500)
    $tabPlayers.Controls.Add($grp)

    $lst = New-Object System.Windows.Forms.ListBox
    $lst.SetBounds(10, 25, 265, 380)
    $grp.Controls.Add($lst)

    $txt = New-Object System.Windows.Forms.TextBox
    $txt.SetBounds(10, 415, 265, 22)
    $grp.Controls.Add($txt)

    $btnAdd = New-Object System.Windows.Forms.Button
    $btnAdd.Text = 'Add'
    $btnAdd.SetBounds(10, 445, 125, 28)
    $grp.Controls.Add($btnAdd)

    $btnRemove = New-Object System.Windows.Forms.Button
    $btnRemove.Text = 'Remove Selected'
    $btnRemove.SetBounds(145, 445, 130, 28)
    $grp.Controls.Add($btnRemove)

    return [PSCustomObject]@{ List = $lst; Input = $txt; AddButton = $btnAdd; RemoveButton = $btnRemove }
}

$whitelistPanel = New-PlayerListPanel -Title 'Whitelist' -X 15
$opsPanel       = New-PlayerListPanel -Title 'Operators' -X 315
$bansPanel      = New-PlayerListPanel -Title 'Banned Players' -X 615

# ---------------- Tab: Server Properties ----------------
$tabProps = New-Object System.Windows.Forms.TabPage
$tabProps.Text = 'Server Properties'
$tabs.TabPages.Add($tabProps)

$lblPropsWarning = New-Object System.Windows.Forms.Label
$lblPropsWarning.Text = 'server.properties is only read at startup - stop the server before saving changes here.'
$lblPropsWarning.ForeColor = [System.Drawing.Color]::DarkOrange
$lblPropsWarning.SetBounds(15, 15, 800, 20)
$tabProps.Controls.Add($lblPropsWarning)

$gridProps = New-Object System.Windows.Forms.DataGridView
$gridProps.SetBounds(15, 45, 890, 470)
$gridProps.Anchor = 'Top,Bottom,Left,Right'
$gridProps.ColumnCount = 2
$gridProps.Columns[0].Name = 'Key'
$gridProps.Columns[1].Name = 'Value'
$gridProps.Columns[0].ReadOnly = $true
$gridProps.AllowUserToAddRows = $false
$gridProps.AllowUserToDeleteRows = $false
$gridProps.RowHeadersVisible = $false
$tabProps.Controls.Add($gridProps)

$btnSaveProps = New-Object System.Windows.Forms.Button
$btnSaveProps.Text = 'Save Properties'
$btnSaveProps.SetBounds(15, 525, 150, 30)
$btnSaveProps.Anchor = 'Bottom,Left'
$tabProps.Controls.Add($btnSaveProps)

$commonPropertyKeys = @('motd','gamemode','difficulty','max-players','pvp','online-mode','white-list','view-distance','spawn-protection','allow-flight','enable-command-block','server-port')

# ---------------- Tab: Trusted Devices ----------------
$tabDevices = New-Object System.Windows.Forms.TabPage
$tabDevices.Text = 'Trusted Devices'
$tabs.TabPages.Add($tabDevices)

$lvDevices = New-Object System.Windows.Forms.ListView
$lvDevices.SetBounds(15, 15, 890, 440)
$lvDevices.View = 'Details'
$lvDevices.FullRowSelect = $true
$lvDevices.Anchor = 'Top,Bottom,Left,Right'
$lvDevices.Columns.Add('Name', 200) | Out-Null
$lvDevices.Columns.Add('Device ID', 260) | Out-Null
$lvDevices.Columns.Add('Created', 150) | Out-Null
$lvDevices.Columns.Add('Last Seen', 150) | Out-Null
$lvDevices.Columns.Add('Revoked', 80) | Out-Null
$tabDevices.Controls.Add($lvDevices)

$btnRenameDevice = New-Object System.Windows.Forms.Button
$btnRenameDevice.Text = 'Rename Selected'
$btnRenameDevice.SetBounds(15, 465, 140, 30)
$btnRenameDevice.Anchor = 'Bottom,Left'
$tabDevices.Controls.Add($btnRenameDevice)

$btnRemoveDevice = New-Object System.Windows.Forms.Button
$btnRemoveDevice.Text = 'Remove Selected'
$btnRemoveDevice.SetBounds(165, 465, 140, 30)
$btnRemoveDevice.Anchor = 'Bottom,Left'
$tabDevices.Controls.Add($btnRemoveDevice)

$btnForceReauth = New-Object System.Windows.Forms.Button
$btnForceReauth.Text = 'Force Re-authentication (All)'
$btnForceReauth.SetBounds(315, 465, 190, 30)
$btnForceReauth.Anchor = 'Bottom,Left'
$tabDevices.Controls.Add($btnForceReauth)

$btnRefreshDevices = New-Object System.Windows.Forms.Button
$btnRefreshDevices.Text = 'Refresh'
$btnRefreshDevices.SetBounds(515, 465, 100, 30)
$btnRefreshDevices.Anchor = 'Bottom,Left'
$tabDevices.Controls.Add($btnRefreshDevices)

# ---------------- Tab: Settings ----------------
$tabSettings = New-Object System.Windows.Forms.TabPage
$tabSettings.Text = 'Settings'
$tabs.TabPages.Add($tabSettings)

$grpLocalSettings = New-Object System.Windows.Forms.GroupBox
$grpLocalSettings.Text = 'This Server (local settings)'
$grpLocalSettings.SetBounds(15, 15, 430, 320)
$tabSettings.Controls.Add($grpLocalSettings)

$lblFolder = New-Object System.Windows.Forms.Label
$lblFolder.Text = 'Server folder:'
$lblFolder.SetBounds(15, 25, 100, 20)
$grpLocalSettings.Controls.Add($lblFolder)

$txtFolder = New-Object System.Windows.Forms.TextBox
$txtFolder.SetBounds(15, 47, 320, 22)
$grpLocalSettings.Controls.Add($txtFolder)

$btnBrowseFolder = New-Object System.Windows.Forms.Button
$btnBrowseFolder.Text = '...'
$btnBrowseFolder.SetBounds(345, 45, 60, 24)
$grpLocalSettings.Controls.Add($btnBrowseFolder)

$lblEdition = New-Object System.Windows.Forms.Label
$lblEdition.Text = 'Edition:'
$lblEdition.SetBounds(15, 80, 100, 20)
$grpLocalSettings.Controls.Add($lblEdition)

$cmbEdition = New-Object System.Windows.Forms.ComboBox
$cmbEdition.SetBounds(120, 77, 150, 22)
$cmbEdition.Items.AddRange(@('Java','Bedrock'))
$cmbEdition.DropDownStyle = 'DropDownList'
$grpLocalSettings.Controls.Add($cmbEdition)

$lblMinMem = New-Object System.Windows.Forms.Label
$lblMinMem.Text = 'Min RAM (GB):'
$lblMinMem.SetBounds(15, 112, 100, 20)
$grpLocalSettings.Controls.Add($lblMinMem)

$numMinMem = New-Object System.Windows.Forms.NumericUpDown
$numMinMem.SetBounds(120, 110, 60, 22)
$numMinMem.Minimum = 1
$numMinMem.Maximum = 64
$grpLocalSettings.Controls.Add($numMinMem)

$lblMaxMem = New-Object System.Windows.Forms.Label
$lblMaxMem.Text = 'Max RAM (GB):'
$lblMaxMem.SetBounds(200, 112, 100, 20)
$grpLocalSettings.Controls.Add($lblMaxMem)

$numMaxMem = New-Object System.Windows.Forms.NumericUpDown
$numMaxMem.SetBounds(305, 110, 60, 22)
$numMaxMem.Minimum = 1
$numMaxMem.Maximum = 64
$grpLocalSettings.Controls.Add($numMaxMem)

$lblPort = New-Object System.Windows.Forms.Label
$lblPort.Text = 'Port:'
$lblPort.SetBounds(15, 144, 100, 20)
$grpLocalSettings.Controls.Add($lblPort)

$numPort = New-Object System.Windows.Forms.NumericUpDown
$numPort.SetBounds(120, 142, 80, 22)
$numPort.Minimum = 1
$numPort.Maximum = 65535
$grpLocalSettings.Controls.Add($numPort)

$chkBackupBeforeStop = New-Object System.Windows.Forms.CheckBox
$chkBackupBeforeStop.Text = 'Backup world before shutdown'
$chkBackupBeforeStop.SetBounds(15, 176, 300, 22)
$grpLocalSettings.Controls.Add($chkBackupBeforeStop)

$chkAutoStartBoot = New-Object System.Windows.Forms.CheckBox
$chkAutoStartBoot.Text = 'Auto-start Minecraft server after reboot'
$chkAutoStartBoot.SetBounds(15, 202, 300, 22)
$grpLocalSettings.Controls.Add($chkAutoStartBoot)

$chkRemoteAgent = New-Object System.Windows.Forms.CheckBox
$chkRemoteAgent.Text = 'Enable remote management on boot (Tailscale)'
$chkRemoteAgent.SetBounds(15, 228, 350, 22)
$grpLocalSettings.Controls.Add($chkRemoteAgent)

$btnSaveSettings = New-Object System.Windows.Forms.Button
$btnSaveSettings.Text = 'Save Settings'
$btnSaveSettings.SetBounds(15, 265, 140, 30)
$grpLocalSettings.Controls.Add($btnSaveSettings)

$grpRemote = New-Object System.Windows.Forms.GroupBox
$grpRemote.Text = 'Connect to a Remote Server (via Tailscale)'
$grpRemote.SetBounds(460, 15, 430, 200)
$tabSettings.Controls.Add($grpRemote)

$lblRemoteAddr = New-Object System.Windows.Forms.Label
$lblRemoteAddr.Text = 'Tailscale IP or MagicDNS name:'
$lblRemoteAddr.SetBounds(15, 25, 250, 20)
$grpRemote.Controls.Add($lblRemoteAddr)

$txtRemoteAddr = New-Object System.Windows.Forms.TextBox
$txtRemoteAddr.SetBounds(15, 47, 250, 22)
$txtRemoteAddr.Text = '100.x.y.z or myserver.tailnet.ts.net'
$grpRemote.Controls.Add($txtRemoteAddr)

$lblRemotePort = New-Object System.Windows.Forms.Label
$lblRemotePort.Text = 'Agent port:'
$lblRemotePort.SetBounds(15, 78, 100, 20)
$grpRemote.Controls.Add($lblRemotePort)

$numRemotePort = New-Object System.Windows.Forms.NumericUpDown
$numRemotePort.SetBounds(120, 76, 80, 22)
$numRemotePort.Minimum = 1
$numRemotePort.Maximum = 65535
$numRemotePort.Value = 25575
$grpRemote.Controls.Add($numRemotePort)

$btnConnectRemote = New-Object System.Windows.Forms.Button
$btnConnectRemote.Text = 'Connect'
$btnConnectRemote.SetBounds(15, 110, 100, 30)
$grpRemote.Controls.Add($btnConnectRemote)

$btnGoLocal = New-Object System.Windows.Forms.Button
$btnGoLocal.Text = 'Back to Local'
$btnGoLocal.SetBounds(125, 110, 110, 30)
$grpRemote.Controls.Add($btnGoLocal)

$lblRemoteStatus = New-Object System.Windows.Forms.Label
$lblRemoteStatus.SetBounds(15, 145, 400, 40)
$grpRemote.Controls.Add($lblRemoteStatus)

# ============================================================================
# Load current settings into the Settings tab
# ============================================================================
function Refresh-SettingsTab {
    $cfg = Get-ManagerConfig
    $txtFolder.Text = $cfg.ServerFolder
    $cmbEdition.SelectedItem = $cfg.Edition
    $numMinMem.Value = [Math]::Max(1, [int]$cfg.JavaMinMemoryGB)
    $numMaxMem.Value = [Math]::Max(1, [int]$cfg.JavaMaxMemoryGB)
    $numPort.Value = [Math]::Max(1, [int]$cfg.Port)
    $chkBackupBeforeStop.Checked = [bool]$cfg.BackupBeforeStop
    $chkAutoStartBoot.Checked = [bool]$cfg.AutoStartOnBoot
}
Refresh-SettingsTab

# ============================================================================
# Refresh / dashboard logic
# ============================================================================
function Refresh-Dashboard {
    try {
        $status = Get-McStatus
        if ($status.running) {
            $lblRunning.Text = 'Status: RUNNING'
            $lblRunning.ForeColor = [System.Drawing.Color]::DarkGreen
            if ($status.stats) {
                $lblCpuRam.Text = "CPU: $($status.stats.CpuPercent)%   RAM: $($status.stats.RamMB) MB"
                $lblUptime.Text = "Uptime: $($status.stats.Uptime)"
            }
        }
        else {
            $lblRunning.Text = 'Status: STOPPED'
            $lblRunning.ForeColor = [System.Drawing.Color]::Firebrick
            $lblCpuRam.Text = ''
            $lblUptime.Text = ''
        }

        $chkPublic.Checked = [bool]$status.publicAccess
        if ($status.publicAccess) {
            $lblPublicInfo.Text = "Public Access is ON. Friends can now connect."
            $lblPublicInfo.ForeColor = [System.Drawing.Color]::DarkGreen
        }
        else {
            $lblPublicInfo.Text = 'Public Access is currently OFF. Only your LAN/Tailscale can connect.'
            $lblPublicInfo.ForeColor = [System.Drawing.Color]::Black
        }
    }
    catch {
        $lblRunning.Text = "Status: ERROR ($($_.Exception.Message))"
        $lblRunning.ForeColor = [System.Drawing.Color]::Firebrick
    }
}

function Refresh-Console {
    try {
        $lines = Get-McConsoleLines
        $txtConsole.Text = ($lines -join "`r`n")
        $txtConsole.SelectionStart = $txtConsole.Text.Length
        $txtConsole.ScrollToCaret()
    }
    catch { }
}

# ============================================================================
# Event handlers - Dashboard
# ============================================================================
$btnStart.Add_Click({
    if (-not (Ensure-Authenticated)) { return }
    try { Start-McServer | Out-Null; Refresh-Dashboard } catch { [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, 'Start failed') }
})

$btnStop.Add_Click({
    if (-not (Ensure-Authenticated)) { return }
    try { Stop-McServer | Out-Null; Refresh-Dashboard } catch { [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, 'Stop failed') }
})

$btnRestart.Add_Click({
    if (-not (Ensure-Authenticated)) { return }
    try { Restart-McServer; Refresh-Dashboard } catch { [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, 'Restart failed') }
})

$btnBackupNow.Add_Click({
    if (-not (Ensure-Authenticated)) { return }
    try {
        $path = Backup-McWorldNow
        [System.Windows.Forms.MessageBox]::Show("Backup saved to:`n$path", 'Backup complete')
    }
    catch { [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, 'Backup failed') }
})

$btnRefreshPlayers.Add_Click({
    try {
        $players = Get-McOnlinePlayers
        $lstPlayers.Items.Clear()
        if ($players -and $players.Count -gt 0) { $lstPlayers.Items.AddRange($players) }
        else { $lstPlayers.Items.Add('(no players online, or server is stopped)') }
    }
    catch { [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, 'Could not fetch players') }
})

$btnBroadcast.Add_Click({
    if (-not (Ensure-Authenticated)) { return }
    if ([string]::IsNullOrWhiteSpace($txtBroadcast.Text)) { return }
    try { Send-McBroadcastMessage -Message $txtBroadcast.Text; $txtBroadcast.Clear() }
    catch { [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, 'Broadcast failed') }
})

$chkPublic.Add_CheckedChanged({
    if (-not (Ensure-Authenticated)) { $chkPublic.Checked = -not $chkPublic.Checked; return }
    if ($chkPublic.Checked) {
        $confirm = [System.Windows.Forms.MessageBox]::Show(
            "This will make your Minecraft server reachable from the public internet on its configured port.`n`nWindows Firewall will be checked to make sure NO other service (RDP, SMB, Jellyfin, SSH, etc.) is also exposed.`n`nContinue?",
            'Confirm Public Access', [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Warning)
        if ($confirm -ne [System.Windows.Forms.DialogResult]::Yes) { $chkPublic.Checked = $false; return }
        try {
            $result = Enable-McPublicAccess -AllowUpnp:$chkUpnp.Checked
            $ipMsg = if ($result.PublicIp) { "Your public IP: $($result.PublicIp)" } else { 'Could not determine your public IP automatically - check whatismyip.com.' }
            [System.Windows.Forms.MessageBox]::Show("Public Access is ON.`nFriends can now connect on port $($result.Port).`n$ipMsg", 'Public Access Enabled')
        }
        catch {
            [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, 'Could not enable Public Access', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Error)
            $chkPublic.Checked = $false
        }
    }
    else {
        try { Disable-McPublicAccess } catch { [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, 'Could not disable Public Access') }
    }
    Refresh-Dashboard
})

# ============================================================================
# Event handlers - Console
# ============================================================================
$btnSendCommand.Add_Click({
    if (-not (Ensure-Authenticated)) { return }
    if ([string]::IsNullOrWhiteSpace($txtCommand.Text)) { return }
    try { Send-McConsoleCommand -Command $txtCommand.Text; $txtCommand.Clear(); Start-Sleep -Milliseconds 300; Refresh-Console }
    catch { [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, 'Command failed') }
})
$txtCommand.Add_KeyDown({
    if ($_.KeyCode -eq 'Enter') { $btnSendCommand.PerformClick(); $_.SuppressKeyPress = $true }
})

$btnViewLatestLog.Add_Click({
    try {
        $lines = Get-McLatestLogLines
        $txtConsole.Text = ($lines -join "`r`n")
    }
    catch { [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, 'Could not read log') }
})
$btnViewLiveConsole.Add_Click({ Refresh-Console })

# ============================================================================
# Event handlers - Players & Bans
# ============================================================================
function Wire-PlayerPanel {
    param($Panel, [scriptblock] $GetList, [scriptblock] $AddAction, [scriptblock] $RemoveAction)

    $refresh = {
        $Panel.List.Items.Clear()
        $items = & $GetList
        foreach ($i in $items) {
            $name = if ($i.PSObject.Properties.Match('name').Count -gt 0) { $i.name } else { $i.ToString() }
            $Panel.List.Items.Add($name)
        }
    }
    & $refresh

    $Panel.AddButton.Add_Click({
        if (-not (Ensure-Authenticated)) { return }
        if ([string]::IsNullOrWhiteSpace($Panel.Input.Text)) { return }
        try { & $AddAction $Panel.Input.Text; $Panel.Input.Clear(); & $refresh }
        catch { [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, 'Action failed') }
    })
    $Panel.RemoveButton.Add_Click({
        if (-not (Ensure-Authenticated)) { return }
        if ($Panel.List.SelectedItem) {
            try { & $RemoveAction $Panel.List.SelectedItem; & $refresh }
            catch { [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, 'Action failed') }
        }
    })
    return $refresh
}

Wire-PlayerPanel -Panel $whitelistPanel `
    -GetList { Get-Whitelist } `
    -AddAction { param($n) Add-WhitelistPlayer -PlayerName $n } `
    -RemoveAction { param($n) Remove-WhitelistPlayer -PlayerName $n } | Out-Null

Wire-PlayerPanel -Panel $opsPanel `
    -GetList { Get-Operators } `
    -AddAction { param($n) Add-Operator -PlayerName $n } `
    -RemoveAction { param($n) Remove-Operator -PlayerName $n } | Out-Null

Wire-PlayerPanel -Panel $bansPanel `
    -GetList { Get-BannedPlayers } `
    -AddAction { param($n) Ban-Player -PlayerName $n } `
    -RemoveAction { param($n) Pardon-Player -PlayerName $n } | Out-Null

# ============================================================================
# Event handlers - Server Properties
# ============================================================================
function Refresh-PropertiesGrid {
    $gridProps.Rows.Clear()
    $props = Get-ServerProperties
    foreach ($key in $commonPropertyKeys) {
        $value = if ($props.Contains($key)) { $props[$key] } else { '' }
        $gridProps.Rows.Add($key, $value) | Out-Null
    }
}
Refresh-PropertiesGrid

$btnSaveProps.Add_Click({
    if (-not (Ensure-Authenticated)) { return }
    try {
        foreach ($row in $gridProps.Rows) {
            if ($row.IsNewRow) { continue }
            Set-ServerProperty -Key $row.Cells[0].Value -Value $row.Cells[1].Value
        }
        [System.Windows.Forms.MessageBox]::Show('server.properties saved. Restart the server to apply.', 'Saved')
    }
    catch { [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, 'Save failed') }
})

# ============================================================================
# Event handlers - Trusted Devices
# ============================================================================
function Refresh-DevicesList {
    $lvDevices.Items.Clear()
    foreach ($d in (Get-TrustedDevices)) {
        $item = New-Object System.Windows.Forms.ListViewItem($d.Name)
        $item.SubItems.Add($d.DeviceId) | Out-Null
        $item.SubItems.Add($d.CreatedAt) | Out-Null
        $item.SubItems.Add($d.LastSeen) | Out-Null
        $item.SubItems.Add([string]$d.Revoked) | Out-Null
        $lvDevices.Items.Add($item) | Out-Null
    }
}
Refresh-DevicesList

$btnRefreshDevices.Add_Click({ Refresh-DevicesList })

$btnRenameDevice.Add_Click({
    if (-not $lvDevices.SelectedItems.Count) { return }
    $deviceId = $lvDevices.SelectedItems[0].SubItems[1].Text
    $newName = [Microsoft.VisualBasic.Interaction]::InputBox('New device name:', 'Rename Device', $lvDevices.SelectedItems[0].Text)
    if ($newName) { Rename-TrustedDevice -DeviceId $deviceId -NewName $newName; Refresh-DevicesList }
})

$btnRemoveDevice.Add_Click({
    if (-not $lvDevices.SelectedItems.Count) { return }
    $deviceId = $lvDevices.SelectedItems[0].SubItems[1].Text
    $confirm = [System.Windows.Forms.MessageBox]::Show('Remove (revoke) this device? It will need to re-authenticate to use the manager again.', 'Confirm', [System.Windows.Forms.MessageBoxButtons]::YesNo)
    if ($confirm -eq [System.Windows.Forms.DialogResult]::Yes) { Remove-TrustedDevice -DeviceId $deviceId; Refresh-DevicesList }
})

$btnForceReauth.Add_Click({
    $confirm = [System.Windows.Forms.MessageBox]::Show('Force ALL devices (including this one) to re-authenticate?', 'Confirm', [System.Windows.Forms.MessageBoxButtons]::YesNo)
    if ($confirm -eq [System.Windows.Forms.DialogResult]::Yes) { Invoke-ForceReauthentication; Clear-LocalDeviceIdentity; Refresh-DevicesList }
})

Add-Type -AssemblyName Microsoft.VisualBasic -ErrorAction SilentlyContinue

# ============================================================================
# Event handlers - Settings
# ============================================================================
$btnBrowseFolder.Add_Click({
    $fbd = New-Object System.Windows.Forms.FolderBrowserDialog
    if ($fbd.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) { $txtFolder.Text = $fbd.SelectedPath }
})

$btnSaveSettings.Add_Click({
    try {
        $cfg = Get-ManagerConfig
        $cfg.ServerFolder = $txtFolder.Text
        $cfg.Edition = $cmbEdition.SelectedItem
        $cfg.JavaMinMemoryGB = [int]$numMinMem.Value
        $cfg.JavaMaxMemoryGB = [int]$numMaxMem.Value
        $cfg.Port = [int]$numPort.Value
        $cfg.BackupBeforeStop = $chkBackupBeforeStop.Checked
        $cfg.AutoStartOnBoot = $chkAutoStartBoot.Checked
        Save-ManagerConfig -Config $cfg

        . (Join-Path $Root 'Modules\Agent.ps1')
        if ($chkRemoteAgent.Checked) {
            Register-MinecraftAgentStartupTask -AgentScriptPath (Join-Path $Root 'Start-MinecraftAgent.ps1')
        }
        else {
            Unregister-MinecraftAgentStartupTask
        }

        [System.Windows.Forms.MessageBox]::Show('Settings saved.', 'Saved')
    }
    catch { [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, 'Save failed') }
})

$btnConnectRemote.Add_Click({
    Set-ManagerMode -Mode 'Remote'
    Connect-RemoteAgent -TailscaleAddress $txtRemoteAddr.Text -Port ([int]$numRemotePort.Value)
    $statusLabel.Text = "Mode: Remote ($($txtRemoteAddr.Text):$($numRemotePort.Value))"
    if (Ensure-Authenticated) {
        $lblRemoteStatus.Text = 'Connected.'
        $lblRemoteStatus.ForeColor = [System.Drawing.Color]::DarkGreen
        Refresh-Dashboard
        Refresh-Console
    }
    else {
        $lblRemoteStatus.Text = 'Authentication cancelled.'
        $lblRemoteStatus.ForeColor = [System.Drawing.Color]::Firebrick
    }
})

$btnGoLocal.Add_Click({
    Set-ManagerMode -Mode 'Local'
    $statusLabel.Text = 'Mode: Local (this PC)'
    $lblRemoteStatus.Text = ''
    Refresh-Dashboard
    Refresh-Console
})

# ============================================================================
# Auto-refresh timer
# ============================================================================
$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 3000
$timer.Add_Tick({
    Refresh-Dashboard
    if ($tabs.SelectedTab -eq $tabConsole) { Refresh-Console }
})
$timer.Start()

$form.Add_Shown({ Refresh-Dashboard; Refresh-Console })
$form.Add_FormClosing({ $timer.Stop() })

[void]$form.ShowDialog()
