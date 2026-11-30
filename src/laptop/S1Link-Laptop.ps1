<#
.SYNOPSIS
    Connects the scanner on this laptop to the home PC (USB/IP over Tailscale) and starts Moonlight.
.DESCRIPTION
    Steps: Tailscale check, pick and share the USB device (usbipd), wake the home PC if needed, tell it to
    attach the device, start Moonlight, then send a heartbeat until you close Moonlight, press Ctrl+C or the
    tray creates laptop.stop. On exit the device is detached and unshared again.
.PARAMETER ConfigPath
    JSON config. Default: config\laptop.local.json in the repo.
.PARAMETER VidPid
    Use this device (for example 2bdf:0101) instead of scannerVidPid from the config.
.PARAMETER BusId
    Use this bus id (for example 1-4) instead of looking up by VID:PID.
.PARAMETER NoMoonlight
    Do not start Moonlight.
.PARAMETER List
    Only list the USB devices and exit.
#>
[CmdletBinding()]
param(
    [string]$ConfigPath = '',
    [string]$VidPid,
    [string]$BusId,
    [switch]$NoMoonlight,
    [switch]$List
)

Set-StrictMode -Version 2.0
# Windows PowerShell 5.1 can leave $PSScriptRoot empty (seen in parameter defaults with stdin redirected),
# so the defaults are filled in here, with the script's own path as the fallback.
$here = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Definition }
if (-not $ConfigPath) { $ConfigPath = Join-Path $here '..\..\config\laptop.local.json' }
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path $here '..\common\S1Link.psm1') -Force
Import-Module (Join-Path $here 'S1Link.Laptop.psm1') -Force

$isWindows5or7 = ([Environment]::OSVersion.Platform -eq 'Win32NT')

# usbipd bind needs admin: relaunch elevated (not needed to just list).
if ($isWindows5or7 -and -not $List) {
    $principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        Write-Host 'Administrator rights are needed to share the USB device. Asking Windows for permission...'
        $argList = Get-S1ElevationArguments -ScriptPath $PSCommandPath -ConfigPath $ConfigPath -VidPid $VidPid -BusId $BusId -NoMoonlight:$NoMoonlight
        $self = (Get-Process -Id $PID).Path
        try {
            Start-Process -FilePath $self -ArgumentList $argList -Verb RunAs
        } catch {
            Write-Host "Could not start as administrator: $($_.Exception.Message)" -ForegroundColor Red
            exit 1
        }
        exit 0
    }
}

$cfg = $null
if (-not $List -or (Test-Path -LiteralPath $ConfigPath)) {
    try { $cfg = Read-S1Config -Path $ConfigPath -Role Laptop } catch {
        Write-Host "Config problem: $($_.Exception.Message)" -ForegroundColor Red
        Write-Host 'Run src\laptop\Install-S1LinkLaptop.ps1 first.'
        exit 1
    }
}
$usbipd = 'usbipd'
$tailscale = 'tailscale'
if ($null -ne $cfg) { $usbipd = $cfg.usbipdPath; $tailscale = $cfg.tailscalePath }

$dataDir = Get-S1DataDir
$stopFile = Join-Path $dataDir 'laptop.stop'
$logFile = Join-Path $dataDir 'laptop.log'
$stateFile = Join-Path $dataDir 'laptop-state.json'
if ($null -ne $cfg) {
    if ($cfg.logFile) { $logFile = $cfg.logFile }
    if ($cfg.stateFile) { $stateFile = $cfg.stateFile }
}

function Get-Devices {
    $r = Invoke-S1Native -Path $usbipd -Arguments @('state')
    if ($r.ExitCode -ne 0) {
        throw "usbipd state failed: $($r.Output). Install usbipd-win: winget install dorssel.usbipd-win (then sign out and in)."
    }
    return (ConvertFrom-S1UsbipdState -Json $r.Output)
}

if ($List) {
    $devs = Get-Devices
    if (@($devs).Count -eq 0) { Write-Host 'No USB devices found.' }
    $i = 0
    foreach ($d in $devs) { $i++; Write-Host (Format-S1DeviceLine -Device $d -Number $i) }
    exit 0
}

# Local state that the finally block needs.
$busSelected = $null
$vidPidSelected = $null
$weBound = $false
$attached = $false
$tailUp = $false
$homeOk = $false
$lastError = $null
$latency = $null
$scannerSeen = $false
$moon = $null
$exitCode = 0
$lastAttemptAt = $null
$reattachFails = 0
$token = $cfg.token
$base = Get-S1BaseUrl -HostName $cfg.homeHost -Port ([int]$cfg.homePort)

function Save-State {
    $moonRunning = ($null -ne $moon -and -not $moon.HasExited)
    $st = New-S1LaptopState -TailscaleUp $tailUp -HomeReachable $homeOk -ScannerBound $weBound -BusId $busSelected `
        -VidPid $vidPidSelected -Attached $attached -ScannerSeenRemote $scannerSeen -LatencyMs $latency `
        -MoonlightRunning $moonRunning -LastError $lastError
    try { Write-S1State -Path $stateFile -State $st } catch { Write-Verbose 'state write failed' }
}
function Log([string]$m, [string]$level = 'INFO') { Write-S1Log -Path $logFile -Message $m -Level $level }

if (Test-Path -LiteralPath $stopFile) { Remove-Item -LiteralPath $stopFile -Force -ErrorAction SilentlyContinue }

try {
    # (a) Tailscale
    $ts = Get-S1TailscaleInfo -Tailscale $tailscale
    if (-not $ts.Up) {
        $lastError = $ts.Error
        Log $ts.Error 'ERROR'
        exit 1
    }
    $tailUp = $true
    Log "Tailscale is running (this laptop: $($ts.Ip))"

    # (b) Device
    $wantVidPid = $cfg.scannerVidPid
    if ($VidPid) { $wantVidPid = $VidPid }
    $devices = @(Get-Devices)
    $dev = Select-S1Device -Devices $devices -VidPid $wantVidPid -BusId $BusId
    if ($null -eq $dev) {
        if ($wantVidPid -or $BusId) { Log "Device $wantVidPid $BusId not found. Is the scanner plugged in?" 'WARN' }
        if ($devices.Count -eq 0) { throw 'No USB devices found. Plug the scanner in and try again.' }
        if ($cfg.testMode) { Write-Host 'Test mode: pick a webcam (or any other simple USB device) from the list.' }
        else { Write-Host 'Pick the scanner from the list.' }
        $i = 0
        foreach ($d in $devices) { $i++; Write-Host (Format-S1DeviceLine -Device $d -Number $i) }
        $answer = Read-Host 'Number (empty to cancel)'
        $n = 0
        if (-not [int]::TryParse($answer, [ref]$n) -or $n -lt 1 -or $n -gt $devices.Count) { Log 'Cancelled.'; exit 0 }
        $dev = $devices[$n - 1]
    }
    $busSelected = $dev.BusId
    $vidPidSelected = $dev.VidPid
    Log "Using $(Format-S1DeviceLine -Device $dev)"
    if ($dev.Attached) { Log 'usbipd says another USB/IP client is using this device right now. The attach will fail until that client lets go.' 'WARN' }

    # (c) Share it
    if ($dev.Shared) {
        Log 'Device is already shared.'
    } else {
        $b = Invoke-S1Bind -Usbipd $usbipd -BusId $busSelected
        if (-not $b.Ok) { throw "usbipd bind failed: $($b.Output)" }
        if ($b.Forced) { Log 'A driver was holding the device, so it was shared with --force.' 'WARN' }
        $weBound = $true
        Log "Shared $busSelected over USB/IP."
    }
    Save-State

    # (d) Wake and wait
    $ping = Invoke-S1Signal -BaseUrl $base -Token $token -Path '/v1/ping' -TimeoutSec 3
    if ($ping.status -eq 401) { throw 'The home PC refused the token. Paste the token from the home installer again.' }
    if (-not $ping.ok) {
        Log "Home PC does not answer yet ($($ping.error)). Waking it ($($cfg.wakeMethod))."
        Log (Send-S1Wake -Config $cfg)
        $deadline = (Get-Date).AddSeconds([int]$cfg.wakeTimeoutSec)
        while (-not $ping.ok -and (Get-Date) -lt $deadline) {
            if (Test-Path -LiteralPath $stopFile) { Log 'Stopped.'; exit 0 }
            Start-Sleep -Seconds 3
            $ping = Invoke-S1Signal -BaseUrl $base -Token $token -Path '/v1/ping' -TimeoutSec 3
            if ($ping.status -eq 401) { break }
            Write-Host -NoNewline '.'
        }
        Write-Host ''
        if (-not $ping.ok) {
            if ($ping.status -eq 401) { throw 'The home PC refused the token. Paste the token from the home installer again.' }
            throw "The home PC did not answer within $($cfg.wakeTimeoutSec) s ($($ping.error))."
        }
    }
    $homeOk = $true
    $latency = $ping.ms
    Log "Home PC answers ($($ping.ms) ms)."

    # (e) Attach
    $body = @{ busId = $busSelected }
    if ($vidPidSelected) { $body.vidPid = $vidPidSelected }
    $att = Invoke-S1Signal -BaseUrl $base -Token $token -Method POST -Path '/v1/attach' -Body $body -TimeoutSec 60
    if (-not $att.ok) {
        $detail = $att.error
        if (-not $detail) { $detail = "HTTP $($att.status)" }
        throw "Attach failed: $detail"
    }
    $attached = $true
    $lastAttemptAt = Get-Date
    Log 'Scanner attached on the home PC.'
    Save-State

    # (f) Moonlight
    $moonExitedAt = $null
    if ($cfg.startMoonlight -and -not $NoMoonlight) {
        if (-not (Test-Path -LiteralPath $cfg.moonlightPath)) {
            Log "Moonlight not found at $($cfg.moonlightPath) (winget install MoonlightGameStreamingProject.Moonlight)" 'WARN'
        } else {
            $moon = Start-Process -FilePath $cfg.moonlightPath -ArgumentList @('stream', ('"{0}"' -f $cfg.moonlightHost), ('"{0}"' -f $cfg.moonlightApp)) -PassThru
            Log "Started Moonlight ($($cfg.moonlightHost), $($cfg.moonlightApp))."
        }
    }

    # (g) Heartbeat loop
    $loop = 0
    $stopReason = $null
    while ($null -eq $stopReason) {
        $loop++
        $p = Invoke-S1Signal -BaseUrl $base -Token $token -Path '/v1/ping' -TimeoutSec 5
        $homeOk = [bool]$p.ok
        if ($p.ok) { $latency = $p.ms; $lastError = $null } else { $latency = $null; $lastError = "Home PC not answering: $($p.error)" }
        $statusKnown = $false
        if ($loop -eq 1 -or $loop % 3 -eq 0 -or -not $attached) {
            $s = Invoke-S1Signal -BaseUrl $base -Token $token -Path '/v1/status' -TimeoutSec 5
            if ($s.ok -and $null -ne $s.data) {
                $statusKnown = $true
                $attached = [bool](Get-S1Prop $s.data 'attached')
                $scannerSeen = [bool](Get-S1Prop $s.data 'scannerSeen')
                $le = Get-S1Prop $s.data 'lastError'
                if ($le) { $lastError = [string]$le }
            }
        }
        # The home PC dropped the device (watchdog after a hotspot loss, reboot): attach again with a backoff.
        $dec = Get-S1ReattachDecision -BusId $busSelected -StatusKnown $statusKnown -Attached $attached `
            -FailedAttempts $reattachFails -LastAttemptAt $lastAttemptAt
        if ($dec.Reattach) {
            Log "The home PC no longer has the scanner attached. Attaching again (earlier failures: $reattachFails)." 'WARN'
            $lastAttemptAt = Get-Date
            $ra = Invoke-S1Signal -BaseUrl $base -Token $token -Method POST -Path '/v1/attach' -Body $body -TimeoutSec 60
            if ($ra.ok) {
                $attached = $true
                $reattachFails = 0
                $lastError = $null
                Log 'Scanner attached again on the home PC.'
            } else {
                $reattachFails++
                $rd = $ra.error
                if (-not $rd) { $rd = "HTTP $($ra.status)" }
                $lastError = "Attach again failed: $rd"
                Log "$lastError (next try in at least $((Get-S1ReattachDecision -BusId $busSelected -StatusKnown $true -Attached $false -FailedAttempts $reattachFails).GapSec) s)" 'WARN'
            }
        }
        if ($null -ne $moon -and $moon.HasExited -and $null -eq $moonExitedAt) { $moonExitedAt = Get-Date }
        Save-State
        Write-Host ("`r{0}  latency {1} ms  attached {2}  scanner seen {3}    " -f (Get-Date).ToString('HH:mm:ss'), $latency, $attached, $scannerSeen) -NoNewline
        $slept = 0
        while ($slept -lt [int]$cfg.heartbeatSec) {
            Start-Sleep -Seconds 1
            $slept++
            $stopReason = Get-S1StopReason -StopFileExists (Test-Path -LiteralPath $stopFile) -MoonlightExitedAt $moonExitedAt
            if ($null -eq $moonExitedAt -and $null -ne $moon -and $moon.HasExited) { $moonExitedAt = Get-Date }
            if ($null -ne $stopReason) { break }
        }
    }
    Write-Host ''
    Log "Stopping: $stopReason"
} catch {
    $lastError = $_.Exception.Message
    $exitCode = 1
    Log $lastError 'ERROR'
} finally {
    # (h) Clean up, also on Ctrl+C.
    if ($attached -or $null -ne $busSelected) {
        $d = Invoke-S1Signal -BaseUrl $base -Token $token -Method POST -Path '/v1/detach' -TimeoutSec 10
        if ($d.ok) { Log 'Detached on the home PC.' } else { Log "Detach request failed: $($d.error)" 'WARN' }
        $attached = $false
    }
    if ($weBound -and $cfg.unbindOnExit) {
        $u = Invoke-S1Native -Path $usbipd -Arguments @('unbind', '--busid', [string]$busSelected)
        if ($u.ExitCode -eq 0) { Log "Stopped sharing $busSelected."; $weBound = $false } else { Log "usbipd unbind failed: $($u.Output)" 'WARN' }
    }
    Save-State
    if (Test-Path -LiteralPath $stopFile) { Remove-Item -LiteralPath $stopFile -Force -ErrorAction SilentlyContinue }
}
exit $exitCode
