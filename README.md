# Home Server Setup Wizard + Minecraft Server Manager

Turn a Windows 10/11 Pro PC into a secure home server, and manage a Minecraft
server on it locally or remotely over [Tailscale](https://tailscale.com/) —
with a one-click Public Access toggle, trusted-device authentication, and a
safety check that stops you from accidentally exposing more than the
Minecraft port to the internet.

This project has two independent tools that share the same folder tree:

- **Setup Wizard** (`Setup-HomeServer.ps1`) — a one-time (but safely re-runnable)
  interactive script that configures Windows: file sharing, Remote Desktop,
  firewall, Tailscale, Wake-on-LAN, power settings, accounts, services, and
  Minecraft-hosting prep.
- **Minecraft Server Manager** (`MinecraftManager/`) — a WinForms GUI (and
  headless remote agent) to start/stop/monitor a Minecraft server running on
  that machine, from the machine itself or from any other device on your
  Tailnet.

## Testing disclaimer (please read)

This code was written and **syntax-validated** using a portable PowerShell 7
parser (`[System.Management.Automation.Language.Parser]::ParseFile()`) running
in a Linux sandbox. Every `.ps1` file in this project parses cleanly. However,
**the sandbox has no Windows environment**, so none of the Windows-only
cmdlets (`Get-LocalUser`, `New-NetFirewallRule`, `Get-NetAdapterPowerManagement`,
the WinForms GUI, the `HNetCfg.NATUPnP` COM object, scheduled tasks, etc.)
could be functionally executed end-to-end. I reviewed the logic path-by-path
for correctness, but **you should test this on a real Windows 10/11 Pro
machine — ideally a VM or a non-critical PC first** — before relying on it for
a production home server. Every destructive step prompts for confirmation and
most are reversible via the generated rollback script, but please still read
each prompt rather than blindly accepting defaults.

## Prerequisites

- Windows 10 Pro/Enterprise or Windows 11 Pro/Enterprise (Home edition lacks
  Group Policy / some features the wizard configures — not supported).
- Run as **Administrator**. If you don't, the script detects this and
  relaunches itself elevated (you'll see a UAC prompt).
- PowerShell 5.1 (built into Windows) or later — no separate install needed.
- Internet access if you opt into installing Tailscale (downloads the
  official installer from `pkgs.tailscale.com`) or OpenSSH Server.

## Folder layout

```
HomeServerWizard/
├── Setup-HomeServer.ps1          Main entry point for the setup wizard
├── Run-Setup.bat                 Double-click launcher (Windows Batch)
├── Modules/                      One file per feature area
│   ├── Common.ps1                Logging, elevation check, prompts, config
│   │                             persistence, rollback tracking
│   ├── Configuration.ps1         All 35 interactive setup questions
│   ├── Identity.ps1               Computer name / description
│   ├── SMB.ps1                    File sharing (SMB) + NTFS permissions
│   ├── RemoteDesktop.ps1          Remote Desktop + NLA + allowed users
│   ├── Firewall.ps1               All Windows Firewall rules
│   ├── Tailscale.ps1              Tailscale install / login / status
│   ├── WakeOnLan.ps1              Wake-on-LAN hardware + NIC settings
│   ├── Power.ps1                  Sleep / hibernate / fast startup / lid / update hours
│   ├── Minecraft.ps1              Minecraft hosting *prep* (folders, firewall, task)
│   ├── Accounts.ps1               ServerAdmin account, hide Admin, disable Guest
│   ├── Services.ps1                Service auto-start, OpenSSH, maintenance tasks
│   ├── Validation.ps1              Post-setup diagnostics
│   └── Report.ps1                  Markdown summary report generator
├── Config/
│   └── config.sample.json         Example configuration (see below)
├── Rollback/                       Generated rollback scripts land here
├── Logs/                           Setup log files land here
├── Reports/                        Generated Markdown summary reports land here
└── MinecraftManager/
    ├── MinecraftManagerGUI.ps1     Main WinForms app (double-click via .bat below)
    ├── Start-MinecraftManager.ps1  Entry point that launches the GUI
    ├── Start-MinecraftAgent.ps1    Entry point for the headless remote agent
    ├── Run-MinecraftManager.bat    Double-click launcher for the GUI
    ├── Run-MinecraftAgent.bat      Double-click launcher for the headless agent
    ├── Modules/
    │   ├── Auth.ps1                 Server ID, trusted devices, token auth
    │   ├── ServerControl.ps1        Start/stop/restart, console, backups
    │   ├── PublicAccess.ps1         Public Access toggle, UPnP, safety check
    │   ├── Monitor.ps1              CPU/RAM/network stats, online players
    │   ├── PlayerManagement.ps1     Whitelist / ops / bans / server.properties
    │   ├── Agent.ps1                 HTTP listener for remote management
    │   ├── RemoteClient.ps1          Client-side calls to a remote agent
    │   └── ActionBridge.ps1          Local/Remote mode abstraction used by the GUI
    ├── Data/                         trusted-devices.json, manager-config.json
    └── Logs/                         Agent + manager log files
```

## Running the Setup Wizard

1. Copy the whole `HomeServerWizard` folder onto the Windows PC you want to
   turn into a server.
2. Double-click **`Run-Setup.bat`** (or right-click `Setup-HomeServer.ps1` →
   *Run with PowerShell*). Accept the UAC prompt — the script needs
   Administrator rights to change sharing, firewall, and power settings.
3. Answer the 35 setup questions. Every question explains what it does and
   why, has a sensible default (press Enter to accept it), and nothing is
   applied until you confirm. If you're not sure about a question, the safe
   default is usually fine — you can always re-run the wizard later to change
   your mind (it detects previous runs and offers to reuse, edit, or discard
   your saved answers).
4. At the end you get:
   - A **Markdown summary report** in `Reports/`.
   - A **log file** of every action taken, in `Logs/`.
   - A **rollback script** in `Rollback/` (timestamped) that can undo most
     changes — review it before running, since some actions are only
     "best-effort" reversible (e.g. a share you deleted manually afterward
     can't be un-deleted).
   - Your answers saved to `Config/config.json` for next time (the
     ServerAdmin password is **never** written to disk — you'll be asked
     for it again on any rerun that (re)creates the account).
5. Run **Validation** any time by re-running the wizard and choosing to just
   run diagnostics, or by dot-sourcing `Modules/Validation.ps1` and calling
   `Invoke-SetupValidation -Config (Get-SavedConfig)` from an elevated
   PowerShell prompt.

`Config/config.sample.json` shows the shape of a saved configuration with
inline comments explaining each field (strip the comments before feeding it
back to the wizard by hand — the wizard's own save/reuse flow writes and reads
strict JSON automatically, so in normal use you never need to hand-edit this).

### Re-running / idempotency

Every module checks current state before changing anything (e.g. it won't
recreate a share that already has the right path/permissions, won't reinstall
Tailscale if already installed, etc.), so it's safe to run the wizard again
after changing your mind about a setting.

## Running the Minecraft Server Manager

The Manager works in two modes, switchable from the **Settings** tab:

- **Local mode** (default): manages a Minecraft server running on the same
  PC. First-time setup (in the Dashboard tab) asks for your server JAR/folder,
  edition (Java/Bedrock), and port.
- **Remote mode**: manages a Minecraft server running on a *different* PC on
  your Tailnet, by talking to that PC's headless agent
  (`Start-MinecraftAgent.ps1`, launched via `Run-MinecraftAgent.bat` or
  registered as a startup task from the Settings tab on that machine).

### First launch

1. Double-click **`MinecraftManager/Run-MinecraftManager.bat`**.
2. You'll be asked to set a ServerAdmin password check the first time a new
   device tries to connect — this reuses the Windows **ServerAdmin** account
   created by the Setup Wizard (Q26–28), so use those same credentials. If you
   skipped creating a ServerAdmin account, create a local admin account first,
   or point the manager at any local account with the password you want to
   gate access with.
3. Once authenticated, that device is remembered (**trusted device**) and
   won't be asked again unless you revoke it from the **Trusted Devices** tab.

### Trusted device / auth model

- A unique **Server ID** is generated once per install (`Data/server-id.txt`).
- Each device that authenticates gets its own random token, stored **hashed**
  (SHA-256) server-side in `Data/trusted-devices.json` and in plaintext only
  in that device's own local cache
  (`%LOCALAPPDATA%\HomeServerMinecraftManager\device-token.json`).
- An unknown device is challenged for the ServerAdmin **Windows** password
  (validated via `PrincipalContext.ValidateCredentials` — no separate
  password store to manage or leak).
- From the **Trusted Devices** tab you can view, rename, remove, or force
  re-authentication of any device.

### Public Access toggle

The Dashboard has a single checkbox:

- **OFF** (default/safe): the Minecraft port is firewalled to LAN + Tailscale
  ranges only, and any UPnP mapping this tool created is removed.
- **ON**: before applying, the tool re-scans your firewall rules and
  **refuses to proceed** if anything other than the Minecraft port (RDP, SMB,
  Jellyfin/Navidrome prep rules, SSH, or any custom rule) is also reachable
  from "Any" address on the Public profile — you'll see exactly which rule(s)
  need fixing first. Once safe, it opens the Minecraft port publicly,
  optionally offers a UPnP router mapping (asked first, never automatic), and
  shows your public IP so you can share it with friends.

### Remote management (over Tailscale)

From another device's Manager (in Remote mode), or any HTTP client on your
Tailnet, you can: check status, start/stop/restart, toggle Public Access,
list online players, broadcast a chat message, download the latest log,
and trigger a world backup — all authenticated the same way as local access.
The agent only listens on your configured `AgentPort` (default 25575) and
that listener is itself firewalled to the Tailscale range.

### Other manager features

- Live console view + command input, latest log viewer.
- World backup (zip) before shutdown, manual backup/restore any time.
- Whitelist / operator / ban-list editors and a `server.properties` editor.
- CPU/RAM/network resource monitor, live online player count.
- Optional: auto-start after reboot, scheduled backups, auto-update the
  server jar, Vanilla/Paper/Purpur installer helper.

## Design notes (for the curious)

- **Firewall scoping**: SMB/RDP/Jellyfin-prep/Navidrome-prep rules that are
  meant to be Tailscale-only are scoped by **RemoteAddress** to Tailscale's
  CGNAT range `100.64.0.0/10`, *not* by Windows network-profile (Private vs
  Public). Tailscale's virtual adapter is frequently categorized "Public" by
  Windows, so profile-based scoping would have blocked legitimate Tailscale
  traffic.
- **No separate secret store**: the Minecraft Manager's device-auth challenge
  validates against the real Windows ServerAdmin account password rather than
  inventing a new credential system.
- **Minimal third-party footprint**: the only downloaded third-party binary
  is Tailscale's own official installer, and only if you opt in. UPnP uses
  the OS-provided `HNetCfg.NATUPnP` COM object. The remote agent uses the
  built-in `System.Net.HttpListener` — no web server framework required.
- **Rollback**: actions are appended to a timestamped script under
  `Rollback/` as they're applied. Review the script before running it — a
  couple of entries are informational/best-effort by nature (e.g. re-enabling
  a firewall display group doesn't reconstruct rules you'd manually deleted
  since setup).

## Troubleshooting

- **"This script must be run as Administrator"** loops back to itself: make
  sure UAC is enabled and you clicked **Yes** on the elevation prompt.
- **Tailscale shows "not connected"**: run `tailscale login` manually in a
  terminal and complete the browser sign-in, then re-run Validation.
- **A device can't connect to the remote agent**: confirm both machines show
  "Connected" in `tailscale status` on their own end, and that the agent's
  firewall rule for `AgentPort` was created (Validation checks this).
- **Public Access toggle refuses to turn on**: read the offending rule
  names it lists — usually it means RDP, SSH, or a custom port is also open
  on the Public profile. Fix or acknowledge those first.
