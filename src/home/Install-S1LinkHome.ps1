# Installs the home PC side: config with a fresh token, scheduled tasks (service at logon, tray at logon),
# firewall rule for Tailscale only. Run from an elevated PowerShell (it offers to elevate itself).
#   .\Install-S1LinkHome.ps1 [-ApplyPowerSettings]     install or update
#   .\Install-S1LinkHome.ps1 -Uninstall                remove tasks and firewall rule (config stays)
[CmdletBinding()]
param(
    [switch]$ApplyPowerSettings,
    [switch]$Uninstall
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

$TaskName = 'bambu-s1-link home'
$TrayTaskName = 'bambu-s1-link home tray'
$FirewallName = 'bambu-s1-link home'

if ($PSVersionTable.PSObject.Properties['Platform'] -and $PSVersionTable.Platform -ne 'Win32NT') {
    Write-Host 'Install-S1LinkHome.ps1 needs Windows.'
    exit 1
}

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    Write-Host 'Needs administrator rights, asking Windows to elevate...'
    # -NoExit keeps the elevated window open, so the new token and any error stay readable.
    $argList = @('-NoExit', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"{0}"' -f $PSCommandPath))
    if ($ApplyPowerSettings) { $argList += '-ApplyPowerSettings' }
    if ($Uninstall) { $argList += '-Uninstall' }
    try { Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList $argList } catch { throw 'Elevation was refused. Start PowerShell as administrator and run this script again.' }
    exit 0
}

$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
Import-Module (Join-Path $repo 'src\common\S1Link.psm1') -Force
$configPath = Join-Path $repo 'config\home.local.json'

if ($Uninstall) {
    foreach ($n in @($TaskName, $TrayTaskName)) {
        if (Get-ScheduledTask -TaskName $n -ErrorAction SilentlyContinue) { Unregister-ScheduledTask -TaskName $n -Confirm:$false; Write-Host "Removed task '$n'" }
    }
    if (Get-NetFirewallRule -DisplayName $FirewallName -ErrorAction SilentlyContinue) { Remove-NetFirewallRule -DisplayName $FirewallName; Write-Host "Removed firewall rule '$FirewallName'" }
    Write-Host "Done. The config ($configPath) was left in place."
    exit 0
}

# 1. Config with a fresh token
if (-not (Test-Path -LiteralPath $configPath)) {
    $example = Get-Content -LiteralPath (Join-Path $repo 'config\home.example.json') -Raw | ConvertFrom-Json
    $token = New-S1Token
    $example.token = $token
    $example | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $configPath -Encoding UTF8
    Write-Host "Created $configPath"
    Write-Host ''
    Write-Host 'Token for the laptop config (copy it now; it is also the "token" value in the file above):' -ForegroundColor Yellow
    Write-Host "  $token" -ForegroundColor Yellow
    Write-Host ''
} else {
    Write-Host "Config exists, left alone: $configPath"
}
try { $cfg = Read-S1Config -Path $configPath -Role Home } catch {
    Write-Host "The config has a problem: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host "Fix $configPath (compare it with config\home.example.json) and run this installer again. Nothing was installed."
    exit 1
}

# 2. Prerequisites (warnings only)
if (-not (Test-Path -LiteralPath $cfg.usbipPath)) { Write-Warning "usbip.exe not found at $($cfg.usbipPath). Install usbip-win2 or fix usbipPath in the config." }
if (-not (Get-Service -Name $cfg.sunshineServiceName -ErrorAction SilentlyContinue)) { Write-Warning "Sunshine service '$($cfg.sunshineServiceName)' not found. Install Sunshine (with its service) or fix sunshineServiceName." }
if (-not (Get-Command tailscale -ErrorAction SilentlyContinue) -and -not (Test-Path -LiteralPath 'C:\Program Files\Tailscale\tailscale.exe')) { Write-Warning 'Tailscale not found. Install it and log in; the service waits for the Tailscale address at start.' }

# 3. Scheduled tasks
$user = '{0}\{1}' -f $env:USERDOMAIN, $env:USERNAME
$trigger = New-ScheduledTaskTrigger -AtLogOn -User $user
$psArgs = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}"'
$homeScript = Join-Path $repo 'src\home\S1Link-Home.ps1'
$trayScript = Join-Path $repo 'src\tray\S1Link-Tray.ps1'

$action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument ($psArgs -f $homeScript) -WorkingDirectory $repo
$principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Highest
$settings = New-ScheduledTaskSettingsSet -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1) `
    -ExecutionTimeLimit ([TimeSpan]::Zero) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -MultipleInstances IgnoreNew
Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Force | Out-Null
Write-Host "Registered task '$TaskName' (at logon of $user, highest rights)"

$trayAction = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument (($psArgs -f $trayScript) + ' -Role Home') -WorkingDirectory $repo
$trayPrincipal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited
$traySettings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew
Register-ScheduledTask -TaskName $TrayTaskName -Action $trayAction -Trigger $trigger -Principal $trayPrincipal -Settings $traySettings -Force | Out-Null
Write-Host "Registered task '$TrayTaskName' (at logon, not elevated)"

# 4. Firewall: the service port, from Tailscale addresses only
if (Get-NetFirewallRule -DisplayName $FirewallName -ErrorAction SilentlyContinue) { Remove-NetFirewallRule -DisplayName $FirewallName }
$fw = @{
    DisplayName   = $FirewallName
    Direction     = 'Inbound'
    Action        = 'Allow'
    Protocol      = 'TCP'
    LocalPort     = [int]$cfg.listenPort
    RemoteAddress = '100.64.0.0/10'
    Profile       = 'Any'
}
if (Get-NetAdapter -Name 'Tailscale' -ErrorAction SilentlyContinue) { $fw.InterfaceAlias = 'Tailscale' }
else { Write-Warning 'No network adapter named "Tailscale" yet: rule limited by address only (100.64.0.0/10).' }
New-NetFirewallRule @fw | Out-Null
Write-Host "Firewall rule '$FirewallName': TCP $($cfg.listenPort) from 100.64.0.0/10"

# 5. Power
if ($ApplyPowerSettings) {
    powercfg /change standby-timeout-ac 0
    powercfg /change hibernate-timeout-ac 0
    Write-Host 'Power: sleep and hibernate on AC set to never.'
}
Write-Host ''
Write-Host 'Waking the PC remotely and starting without a keyboard (manual steps):'
Write-Host '  - BIOS/UEFI: enable Wake on LAN / PCIe wake.'
Write-Host '  - Device Manager > network adapter > Advanced: "Wake on Magic Packet" on; Power Management: allow this device to wake.'
Write-Host '  - Control Panel > Power Options > "Choose what the power buttons do": turn off Fast Startup (it breaks wake from shutdown).'
Write-Host '  - The tasks start at logon, so enable auto logon: netplwiz, or Sysinternals Autologon (stores the password encrypted).'
Write-Host ''
$running = @(Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue | Where-Object { "$($_.State)" -eq 'Running' })
if ($running.Count -gt 0) {
    Write-Host "The service is running with the old settings. Restart it: Stop-ScheduledTask -TaskName '$TaskName'; Start-ScheduledTask -TaskName '$TaskName'" -ForegroundColor Yellow
} else {
    Write-Host "Start now without logging off: Start-ScheduledTask -TaskName '$TaskName'; Start-ScheduledTask -TaskName '$TrayTaskName'"
}
Write-Host "Log: $(Join-Path (Get-S1DataDir) 'home.log')"
