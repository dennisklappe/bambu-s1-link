<#
.SYNOPSIS
    One-time setup on the laptop: config, tool checks and two desktop shortcuts.
.PARAMETER ConfigPath
    Where to write the config. Default: config\laptop.local.json in the repo.
.PARAMETER NoShortcuts
    Do not create the desktop shortcuts.
.PARAMETER RestoreFirewall
    Only undo the firewall change: remove our Tailscale-only usbipd rule and re-enable the usbipd-win rules this
    installer disabled. Needs administrator rights.
.PARAMETER Uninstall
    Same as -RestoreFirewall, and removes the desktop shortcuts.
#>
[CmdletBinding()]
param(
    [string]$ConfigPath = '',
    [switch]$NoShortcuts,
    [switch]$RestoreFirewall,
    [switch]$Uninstall
)

Set-StrictMode -Version 2.0
# Windows PowerShell 5.1 can leave $PSScriptRoot empty (seen in parameter defaults with stdin redirected),
# so the defaults are filled in here, with the script's own path as the fallback.
$here = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Definition }
if (-not $ConfigPath) { $ConfigPath = Join-Path $here '..\..\config\laptop.local.json' }
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path $here '..\common\S1Link.psm1') -Force
Import-Module (Join-Path $here 'S1Link.Laptop.psm1') -Force

function Test-IsAdmin {
    $principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}
$fwState = Join-Path (Get-S1DataDir) 'usbipd-firewall-disabled.json'

if ($RestoreFirewall -or $Uninstall) {
    if (-not (Test-IsAdmin)) { Write-Host 'Run this in an administrator PowerShell to change the firewall.' -ForegroundColor Red; exit 1 }
    $back = Restore-S1UsbipdFirewall -StateFile $fwState   # returns its array whole; @() would nest it
    Write-Host 'Removed the rule "bambu-s1-link usbipd (Tailscale only)".'
    foreach ($n in $back) { Write-Host "Re-enabled firewall rule $n" }
    if ($Uninstall) {
        $desktop = [Environment]::GetFolderPath('Desktop')
        foreach ($n in @('S1 Link', 'S1 Link tray')) {
            $f = Join-Path $desktop ($n + '.lnk')
            if (Test-Path -LiteralPath $f) { Remove-Item -LiteralPath $f -Force; Write-Host "Removed shortcut $n" }
        }
    }
    exit 0
}

$repo = (Resolve-Path (Join-Path $here '..\..')).Path
$example = Join-Path $repo 'config\laptop.example.json'

# 1. Config
if (-not (Test-Path -LiteralPath $ConfigPath)) {
    Copy-Item -LiteralPath $example -Destination $ConfigPath
    Write-Host "Created $ConfigPath"
}
try { $cfg = Get-Content -LiteralPath $ConfigPath -Raw | ConvertFrom-Json } catch { $cfg = $null }
if ($cfg -isnot [System.Management.Automation.PSCustomObject]) {
    Write-Host "$ConfigPath is not valid JSON. Fix it, or delete it and run this installer again to start from the example." -ForegroundColor Red
    exit 1
}

function Set-ConfigValue([string]$Name, $Value) {
    if ($null -eq $cfg.PSObject.Properties[$Name]) { $cfg | Add-Member -NotePropertyName $Name -NotePropertyValue $Value }
    else { $cfg.$Name = $Value }
}

$changed = $false
$home1 = Read-Host ("Tailscale name or IP of the home PC [{0}]" -f $cfg.homeHost)
if ($home1.Trim()) { Set-ConfigValue 'homeHost' $home1.Trim(); $changed = $true }
$token = Read-Host 'Token (paste it from the home installer, empty keeps the current one)'
if ($token.Trim()) {
    if ($token.Trim().Length -lt 24) { Write-Host 'That token is too short (at least 24 characters). Not saved.' -ForegroundColor Yellow }
    else { Set-ConfigValue 'token' $token.Trim(); $changed = $true }
}
if ($changed) {
    $cfg | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $ConfigPath -Encoding UTF8
    Write-Host "Saved $ConfigPath"
}

# 2. Tools
function Test-Tool([string]$Name, [string]$Command, [string]$Winget) {
    if (Get-Command $Command -ErrorAction SilentlyContinue) { Write-Host "OK       $Name"; return }
    Write-Host "MISSING  $Name. Install: winget install $Winget" -ForegroundColor Yellow
}
Test-Tool 'usbipd-win' $cfg.usbipdPath 'dorssel.usbipd-win'
Test-Tool 'Tailscale' $cfg.tailscalePath 'tailscale.tailscale'
if (Test-Path -LiteralPath $cfg.moonlightPath) { Write-Host 'OK       Moonlight' }
else { Write-Host 'MISSING  Moonlight. Install: winget install MoonlightGameStreamingProject.Moonlight' -ForegroundColor Yellow }

# 3. Firewall: USB/IP has no login, so only Tailscale may reach tcp 3240.
if (Test-IsAdmin) {
    try {
        $off = Set-S1UsbipdFirewall -StateFile $fwState   # returns its array whole; @() would nest it
        Write-Host 'OK       Firewall: tcp 3240 (usbipd) is open to Tailscale (100.64.0.0/10) only.'
        foreach ($n in $off) { Write-Host "         Disabled the broader rule $n. Undo: Install-S1LinkLaptop.ps1 -RestoreFirewall" }
    } catch {
        Write-Host "WARNING  Could not set the usbipd firewall rule: $($_.Exception.Message)" -ForegroundColor Yellow
    }
} else {
    Write-Host 'WARNING  Not an administrator: the usbipd firewall rule was NOT set. USB/IP (tcp 3240) may be reachable from your LAN or hotspot. Run this installer again as administrator.' -ForegroundColor Yellow
}

# 4. Shortcuts
if (-not $NoShortcuts) {
    $desktop = [Environment]::GetFolderPath('Desktop')
    $shell = New-Object -ComObject WScript.Shell
    $items = @(
        @{ Name = 'S1 Link'; Script = (Join-Path $repo 'src\laptop\S1Link-Laptop.ps1'); Extra = '' },
        @{ Name = 'S1 Link tray'; Script = (Join-Path $repo 'src\tray\S1Link-Tray.ps1'); Extra = ' -Role Laptop' }
    )
    foreach ($it in $items) {
        $lnk = $shell.CreateShortcut((Join-Path $desktop ($it.Name + '.lnk')))
        $lnk.TargetPath = 'powershell.exe'
        $lnk.Arguments = ('-ExecutionPolicy Bypass -File "{0}"{1}' -f $it.Script, $it.Extra)
        $lnk.WorkingDirectory = $repo
        $lnk.Save()
        Write-Host "Shortcut on the desktop: $($it.Name)"
    }
}
try {
    [void](Read-S1Config -Path $ConfigPath -Role Laptop)
    Write-Host 'Done. Start "S1 Link" when the scanner is plugged in.'
} catch {
    Write-Host "Not ready yet: $($_.Exception.Message)" -ForegroundColor Yellow
    Write-Host "Edit $ConfigPath or run this installer again, then start `"S1 Link`"."
}
