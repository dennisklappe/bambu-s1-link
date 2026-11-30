# Writes the tray states in data/tray.json with the real tray functions. Run with pwsh from the repo root after
# capture-launcher.sh (which provides data/laptop-state.json and data/home-status.json):
#   pwsh -File docs/images/src/tray-data.ps1
$ErrorActionPreference = 'Stop'
$d = Join-Path $PSScriptRoot 'data'
Import-Module (Join-Path $PSScriptRoot '../../../src/common/S1Link.psm1')
Import-Module (Join-Path $PSScriptRoot '../../../src/home/S1Link.Home.psm1')
Import-Module (Join-Path $PSScriptRoot '../../../src/tray/S1Link.Tray.psm1')
$now = [datetime]::Parse('2026-11-30T17:33:50Z').ToUniversalTime()
$hs = Get-Content (Join-Path $d 'home-status.json') -Raw | ConvertFrom-Json
$st = @{ attached = $hs.attached; busId = $hs.busId; remoteHost = '100.64.0.9'; lastSeen = $hs.lastSeen; lastError = $null }
$probe = @{ scannerSeen = $hs.scannerSeen; appRunning = $hs.appRunning; sunshineRunning = $hs.sunshineRunning }
$h = New-S1HomeStateObject -State $st -Probe $probe -ListenUrl 'http://100.64.0.1:47321/' -Listening $true | ConvertTo-Json | ConvertFrom-Json
$h.updated = '2026-11-30T17:33:48.5238306Z'
$lap = Get-Content (Join-Path $d 'laptop-state.json') -Raw | ConvertFrom-Json
$base = @{ role = 'laptop'; updated = '2026-11-30T17:33:48Z'; tailscaleUp = $true; homeReachable = $true; attached = $false; scannerSeenRemote = $false; latencyMs = 24.6; lastError = $null }
$red = $base.Clone(); $red.homeReachable = $false; $red.latencyMs = $null
$green = Get-S1TrayStatus -Role Laptop -State $lap -Now $now
[ordered]@{
    laptop   = $green
    home     = Get-S1TrayStatus -Role Home -State $h -Now $now
    homeText = Format-S1StatusText -State $h -Role Home
    states   = @(
        (Get-S1TrayStatus -Role Laptop -State $null -Now $now),
        (Get-S1TrayStatus -Role Laptop -State ([pscustomobject]$base) -Now $now),
        $green,
        (Get-S1TrayStatus -Role Laptop -State ([pscustomobject]$red) -Now $now)
    )
} | ConvertTo-Json -Depth 5 | Set-Content (Join-Path $d 'tray.json')
