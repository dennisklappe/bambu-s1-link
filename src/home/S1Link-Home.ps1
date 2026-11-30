# Home PC service of bambu-s1-link: listens on the Tailscale address, attaches the scanner over USB/IP when the
# laptop asks, starts the scanner app and keeps Sunshine running. Protocol: docs/protocol.md.
[CmdletBinding()]
param(
    [string]$ConfigPath = ''
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
# Windows PowerShell 5.1 can leave $PSScriptRoot empty (seen in parameter defaults with stdin redirected),
# so the defaults are filled in here, with the script's own path as the fallback.
$here = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Definition }
if (-not $ConfigPath) { $ConfigPath = Join-Path $here '..\..\config\home.local.json' }

Import-Module (Join-Path $here '..\common\S1Link.psm1') -Force
Import-Module (Join-Path $here 'S1Link.Home.psm1') -Force

$dataDir = Get-S1DataDir
try { $cfg = Read-S1Config -Path $ConfigPath -Role Home } catch {
    # The scheduled task runs hidden: without this line a bad config would leave no trace at all.
    Write-S1Log -Path (Join-Path $dataDir 'home.log') -Level ERROR -Message "cannot start: $($_.Exception.Message)"
    throw
}
$stateFile = Join-Path $dataDir 'home-state.json'
if ($cfg.stateFile) { $stateFile = [string]$cfg.stateFile }
$logFile = Join-Path $dataDir 'home.log'
if ($cfg.logFile) { $logFile = [string]$cfg.logFile }
$log = { param($m) Write-S1Log -Path $logFile -Message $m }

& $log "bambu-s1-link home $(Get-S1Version) starting"
if (-not (Test-Path -LiteralPath $cfg.usbipPath)) { Write-S1Log -Path $logFile -Level WARN -Message "usbip.exe not found at $($cfg.usbipPath)" }

$address = Resolve-S1ListenAddress -Config $cfg -Log $log
$listenUrl = Get-S1BaseUrl -HostName $address -Port ([int]$cfg.listenPort)
& $log "listening on $listenUrl"

$state = New-S1State
$actions = New-S1HomeActions -Config $cfg -Log $log

# Probes (PnP scan, process list) are slow: refresh at most every 5 s. Sunshine check every 30 s.
$ctx = @{ probe = @{ scannerSeen = $false; appRunning = $false; sunshineRunning = $false }; probeAt = [datetime]::MinValue; sunAt = [datetime]::UtcNow; lastError = $null; attached = $false }
$onTick = {
    $now = [datetime]::UtcNow
    [void](Invoke-S1ReleasedCheck -Config $cfg -State $state -Now $now)
    # Log each change once: a new error (watchdog, attach, app start) and attach or detach from any cause.
    if ($state.lastError -ne $ctx.lastError) {
        $ctx.lastError = $state.lastError
        if ($state.lastError) { Write-S1Log -Path $logFile -Level WARN -Message ([string]$state.lastError) }
    }
    if ([bool]$state.attached -ne $ctx.attached) {
        $ctx.attached = [bool]$state.attached
        if ($ctx.attached) { & $log "attached: $($state.busId) from $($state.remoteHost) on port $($state.port)" } else { & $log 'not attached any more' }
    }
    if (($now - $ctx.probeAt).TotalSeconds -ge 5) { $ctx.probe = Get-S1HomeProbe -Config $cfg -State $state; $ctx.probeAt = $now }
    if (($now - $ctx.sunAt).TotalSeconds -ge 30) {
        $ctx.sunAt = $now
        if ($cfg.keepSunshineRunning -and (Start-S1ServiceIfStopped $cfg.sunshineServiceName)) { & $log 'Sunshine was stopped, started again' }
    }
    Write-S1State -Path $stateFile -State (New-S1HomeStateObject -State $state -Probe $ctx.probe -ListenUrl $listenUrl -Listening $true)
}
$onRequest = { param($method, $path, $status) if ($path -ne '/v1/ping') { & $log "$method $path -> $status" } }

try {
    Start-S1Server -Address $address -Port ([int]$cfg.listenPort) -Config $cfg -State $state -Actions $actions `
        -OnTick $onTick -OnRequest $onRequest
} catch {
    Write-S1Log -Path $logFile -Level ERROR -Message "the service stopped: $($_.Exception.Message)"
    throw
} finally {
    if ($state.attached) {
        & $log 'exiting: detaching'
        try { [void](& $actions.Detach $state) } catch { Write-S1Log -Path $logFile -Level ERROR -Message "detach failed: $($_.Exception.Message)" }
    }
    try {
        Write-S1State -Path $stateFile -State (New-S1HomeStateObject -State (New-S1State) -Probe @{} -ListenUrl $listenUrl -Listening $false)
    } catch { Write-Verbose 'final state write failed' }
}
