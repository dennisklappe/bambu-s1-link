# Windows-side helpers of the home service: usbip.exe wrapper and output parser, app and Sunshine handling,
# probes. Kept out of S1Link-Home.ps1 so tests can import them without starting the server.
# Needs src/common/S1Link.psm1 (imported by the caller).

Set-StrictMode -Version 2.0

# ---------------------------------------------------------------------------------------------------------------
# usbip.exe

function ConvertFrom-S1UsbipPort {
    <# Parses the output of "usbip.exe port" into @{ port; remoteHost; remotePort; busId; vidPid } entries.
       Shapes it is written against (tolerant: case-insensitive, extra lines ignored):
         usbip-win2 0.9.7 and later (userspace/usbip/port.cpp; ports count from 1):
           Port 01: device in use at High Speed(480Mbps)
                    vendor : product (2bdf:0101)
                      -> usbip://100.64.0.5:3240/1-2
                      -> remote bus/dev: 001/002
                      -> serial:
                      -> mode: zero-copy
         Linux usbip (ports count from 0):
           Port 00: <Port in Use> at High Speed(480Mbps)
                  vendor : product (2bdf:0101)
                  1-1 -> usbip://100.64.0.5:3240/1-2
                      -> remote bus/dev 001/002
       The bus id after the last slash is the bus id on the USB/IP server. usbip-win2 prints an IPv6 host without
       brackets (usbip://fd7a:115c:a1e0::5:3240/1-2), so the host is everything before the last ":port/". #>
    param([AllowNull()][AllowEmptyString()][string]$Text)
    $entries = New-Object System.Collections.ArrayList
    if ([string]::IsNullOrEmpty($Text)) { return }
    $cur = $null
    foreach ($line in ($Text -split "\r?\n")) {
        if ($line -match '^\s*Port\s+(\d+)\s*:') {
            $cur = @{ port = [int]$Matches[1]; remoteHost = $null; remotePort = $null; busId = $null; vidPid = $null }
            [void]$entries.Add($cur)
            continue
        }
        if ($null -eq $cur) { continue }
        if ($line -match '\(([0-9a-fA-F]{4}:[0-9a-fA-F]{4})\)') { $cur.vidPid = $Matches[1].ToLowerInvariant() }
        if ($line -match '->\s*usbip://(\S+):(\d+)/(\S+)') {
            $cur.remoteHost = $Matches[1].Trim('[', ']')
            $cur.remotePort = [int]$Matches[2]
            $cur.busId = $Matches[3]
        } elseif ($line -match '->\s*usbip://([^:/\s]+)/(\S+)') {
            $cur.remoteHost = $Matches[1]
            $cur.busId = $Matches[2]
        }
    }
    return $entries.ToArray()   # callers wrap in @() (an array returned with a leading comma breaks that)
}

function Find-S1UsbipPort {
    <# The port number of the imported device from $RemoteHost / $BusId, or $null. With no match on both, a
       lone imported device is not guessed: detaching the wrong thing is worse than reporting nothing. #>
    param([AllowEmptyCollection()][object[]]$Entries, [string]$RemoteHost, [string]$BusId)
    foreach ($e in @($Entries)) {
        if ($null -eq $e.remoteHost) { continue }
        $hostOk = ([string]::IsNullOrEmpty($RemoteHost) -or $e.remoteHost -eq $RemoteHost)
        $busOk = ([string]::IsNullOrEmpty($BusId) -or $e.busId -eq $BusId)
        if ($hostOk -and $busOk -and (-not [string]::IsNullOrEmpty($RemoteHost) -or -not [string]::IsNullOrEmpty($BusId))) { return [int]$e.port }
    }
    return $null
}

function Invoke-S1Usbip {
    <# Runs usbip.exe with an argument array (no shell, no string building). Returns @{ exitCode; output }. #>
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string[]]$Arguments)
    # Windows PowerShell 5.1 turns any stderr line of a native command into an error record; with the caller's
    # ErrorActionPreference = Stop that would abort a call that actually worked. Only the exit code counts here.
    $oldPref = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $out = & $Path @Arguments 2>&1 | ForEach-Object { "$_" }
        $code = $LASTEXITCODE
    } catch {
        return @{ exitCode = -1; output = $_.Exception.Message }
    } finally {
        $ErrorActionPreference = $oldPref
    }
    if ($null -eq $code) { $code = 0 }
    return @{ exitCode = [int]$code; output = (@($out) -join "`n").Trim() }
}

function Get-S1UsbipPortList {
    <# Runs "usbip port". Returns @{ ok; entries }: ok is $false when the command itself failed, which is not
       the same as "nothing attached". #>
    param([Parameter(Mandatory)][string]$UsbipPath)
    $r = Invoke-S1Usbip -Path $UsbipPath -Arguments @('port')
    if ($r.exitCode -ne 0) { return @{ ok = $false; entries = @() } }
    return @{ ok = $true; entries = @(ConvertFrom-S1UsbipPort $r.output) }
}

function Test-S1UsbipHost {
    param([AllowNull()][AllowEmptyString()][string]$RemoteHost)
    return (-not [string]::IsNullOrEmpty($RemoteHost) -and $RemoteHost -match '^[0-9A-Za-z\.\-:]+$' -and -not $RemoteHost.StartsWith('-'))
}

function Stop-S1UsbipAttachAttempts {
    <# usbip-win2 keeps trying on its own: after an attach that could not connect, and after a connection that
       dropped, the driver retries for up to two hours (first after 30 s). "usbip attach -r HOST -b BUSID --stop"
       cancels that, so a device does not come back behind the service's back. Best effort: the result is
       ignored (older builds and the Linux usbip do not know --stop and only print their usage). #>
    param([Parameter(Mandatory)][string]$UsbipPath, [string]$RemoteHost, [string]$BusId)
    if (-not (Test-S1BusId $BusId) -or -not (Test-S1UsbipHost $RemoteHost)) { return }
    [void](Invoke-S1Usbip -Path $UsbipPath -Arguments @('attach', '-r', $RemoteHost, '-b', $BusId, '--stop'))
}

function Invoke-S1UsbipAttach {
    <# usbip attach -r HOST -b BUSID, then looks up the port. Returns @{ ok; port; error }. #>
    param([Parameter(Mandatory)][string]$UsbipPath, [Parameter(Mandatory)][string]$RemoteHost, [Parameter(Mandatory)][string]$BusId)
    if (-not (Test-S1BusId $BusId)) { return @{ ok = $false; port = $null; error = 'invalid bus id' } }
    if (-not (Test-S1UsbipHost $RemoteHost)) { return @{ ok = $false; port = $null; error = 'invalid remote host' } }
    $r = Invoke-S1Usbip -Path $UsbipPath -Arguments @('attach', '-r', $RemoteHost, '-b', $BusId)
    if ($r.exitCode -ne 0) {
        # A failed attach must stay failed: without this usbip-win2 retries in the background.
        Stop-S1UsbipAttachAttempts -UsbipPath $UsbipPath -RemoteHost $RemoteHost -BusId $BusId
        return @{ ok = $false; port = $null; error = ('usbip attach exit {0}: {1}' -f $r.exitCode, $r.output) }
    }
    $port = Find-S1UsbipPort -Entries (Get-S1UsbipPortList -UsbipPath $UsbipPath).entries -RemoteHost $RemoteHost -BusId $BusId
    return @{ ok = $true; port = $port; error = $null }
}

function Invoke-S1UsbipDetach {
    <# Detaches the device and makes sure it stays away. Returns @{ ok; error }.
       With a known host and bus id the port is looked up in "usbip port" every time: usbip-win2 unplugs the
       device itself when the connection drops and may plug it in again on another port, so a remembered port
       number can be stale. The lookup and "usbip detach -p PORT" repeat (up to $Attempts times, $SettleMs apart)
       until the device is no longer listed; a device that is not listed is gone, which counts as done.
       The driver's own attach attempts are cancelled twice, $SettleMs apart: the driver schedules them a
       moment after it unplugs a device, so one early --stop can miss them (Invoke-S1ReleasedCheck is the
       longer safety net). $Port is only used when there is nothing to look up or "usbip port" itself fails. #>
    param(
        [Parameter(Mandatory)][string]$UsbipPath, $Port, [string]$RemoteHost, [string]$BusId,
        [int]$Attempts = 3, [int]$SettleMs = 300
    )
    $known = (-not [string]::IsNullOrEmpty($RemoteHost) -and -not [string]::IsNullOrEmpty($BusId))
    $result = @{ ok = $true; error = $null }
    if ($known) {
        $gone = $false
        $lastError = $null
        for ($i = 1; $i -le $Attempts -and -not $gone; $i++) {
            if ($i -gt 1 -and $SettleMs -gt 0) { Start-Sleep -Milliseconds $SettleMs }
            $list = Get-S1UsbipPortList -UsbipPath $UsbipPath
            if (-not $list.ok) { $lastError = 'usbip port failed'; break }
            $found = Find-S1UsbipPort -Entries $list.entries -RemoteHost $RemoteHost -BusId $BusId
            if ($null -eq $found) { $gone = $true; break }
            $r = Invoke-S1Usbip -Path $UsbipPath -Arguments @('detach', '-p', ([string][int]$found))
            if ($r.exitCode -ne 0) { $lastError = ('usbip detach exit {0}: {1}' -f $r.exitCode, $r.output) } else { $lastError = $null }
        }
        if (-not $gone -and $null -eq $lastError) {
            # The last detach said yes: one more look, to be sure.
            $list = Get-S1UsbipPortList -UsbipPath $UsbipPath
            if ($list.ok -and $null -ne (Find-S1UsbipPort -Entries $list.entries -RemoteHost $RemoteHost -BusId $BusId)) {
                $lastError = 'device is still listed by usbip port after detach'
            } else { $gone = $true }
        }
        if (-not $gone -and $lastError -eq 'usbip port failed') {
            # No list to go by: the remembered port is all there is.
            if ($null -ne $Port -and "$Port" -match '^\d{1,3}$') {
                $r = Invoke-S1Usbip -Path $UsbipPath -Arguments @('detach', '-p', ([string][int]$Port))
                if ($r.exitCode -eq 0) { $gone = $true } else { $lastError = ('usbip detach exit {0}: {1}' -f $r.exitCode, $r.output) }
            } else { $lastError = 'usbip port failed and no port number is known' }
        }
        if (-not $gone) { $result = @{ ok = $false; error = $lastError } }
        Stop-S1UsbipAttachAttempts -UsbipPath $UsbipPath -RemoteHost $RemoteHost -BusId $BusId
        if ($SettleMs -gt 0) { Start-Sleep -Milliseconds $SettleMs }
        Stop-S1UsbipAttachAttempts -UsbipPath $UsbipPath -RemoteHost $RemoteHost -BusId $BusId
        return $result
    }
    if ($null -eq $Port -or "$Port" -eq '') { return $result }
    if ("$Port" -notmatch '^\d{1,3}$') { return @{ ok = $false; error = "invalid port '$Port'" } }
    $r = Invoke-S1Usbip -Path $UsbipPath -Arguments @('detach', '-p', ([string][int]$Port))
    if ($r.exitCode -ne 0) { return @{ ok = $false; error = ('usbip detach exit {0}: {1}' -f $r.exitCode, $r.output) } }
    return $result
}

# A device the service let go of is watched for a while: usbip-win2 may bring it back on its own.
$script:Released = $null

function Register-S1Released {
    <# Remembers a device that was just detached (or failed to attach), for Invoke-S1ReleasedCheck. #>
    param([string]$RemoteHost, [string]$BusId, [datetime]$Now = [datetime]::UtcNow, [int]$WatchSec = 90, [int]$EverySec = 10)
    if (-not (Test-S1BusId $BusId) -or -not (Test-S1UsbipHost $RemoteHost)) { return }
    $script:Released = @{ remoteHost = $RemoteHost; busId = $BusId; until = $Now.AddSeconds($WatchSec); nextAt = $Now.AddSeconds($EverySec); everySec = $EverySec }
}

function Get-S1Released { return $script:Released }
function Clear-S1Released { $script:Released = $null }

function Invoke-S1ReleasedCheck {
    <# Called about once a second by the service. For 90 s after a detach it looks every 10 s whether the
       usbip-win2 driver brought the device back by itself (its first own attempt comes after 30 s), detaches it
       again if so, and cancels pending attempts. Stops watching when the same device is attached on purpose.
       Returns $true when it had to detach. #>
    param([Parameter(Mandatory)]$Config, [Parameter(Mandatory)][hashtable]$State, [datetime]$Now = [datetime]::UtcNow)
    $rel = $script:Released
    if ($null -eq $rel) { return $false }
    if ($State.attached -and $State.busId -eq $rel.busId -and $State.remoteHost -eq $rel.remoteHost) { $script:Released = $null; return $false }
    if ($Now -ge $rel.until) { $script:Released = $null; return $false }
    if ($Now -lt $rel.nextAt) { return $false }
    $rel.nextAt = $Now.AddSeconds($rel.everySec)
    $usbip = [string]$Config.usbipPath
    $list = Get-S1UsbipPortList -UsbipPath $usbip
    if ($list.ok -and $null -ne (Find-S1UsbipPort -Entries $list.entries -RemoteHost $rel.remoteHost -BusId $rel.busId)) {
        Write-S1HomeLog "the usbip driver attached $($rel.busId) from $($rel.remoteHost) again by itself: detaching it"
        $d = Invoke-S1UsbipDetach -UsbipPath $usbip -RemoteHost $rel.remoteHost -BusId $rel.busId
        if (-not $d.ok) { Write-S1HomeLog "detach of the returned device failed: $($d.error)" }
        return $true
    }
    Stop-S1UsbipAttachAttempts -UsbipPath $usbip -RemoteHost $rel.remoteHost -BusId $rel.busId
    return $false
}

# ---------------------------------------------------------------------------------------------------------------
# Tailscale address

function ConvertFrom-S1TailscaleIp {
    <# First IPv4 address in the output of "tailscale ip -4", or $null. #>
    param([AllowNull()][AllowEmptyString()][string]$Text)
    foreach ($line in ($Text -split "\r?\n")) {
        if ($line.Trim() -match '^(\d{1,3}\.){3}\d{1,3}$') { return $line.Trim() }
    }
    return $null
}

function Get-S1TailscaleIPv4 {
    param([string]$TailscalePath = 'tailscale')
    $exe = $TailscalePath
    if (-not (Get-Command $exe -ErrorAction SilentlyContinue)) {
        $alt = 'C:\Program Files\Tailscale\tailscale.exe'
        if (Test-Path -LiteralPath $alt) { $exe = $alt } else { return $null }
    }
    $r = Invoke-S1Usbip -Path $exe -Arguments @('ip', '-4')
    if ($r.exitCode -ne 0) { return $null }
    return (ConvertFrom-S1TailscaleIp $r.output)
}

function Resolve-S1ListenAddress {
    <# "auto" waits for the Tailscale IPv4 address; anything else is returned as is. WaitSec 0 (the service
       default) waits as long as it takes, since a scheduled task that exits is not restarted reliably. #>
    param([Parameter(Mandatory)]$Config, [int]$WaitSec = 0, [scriptblock]$Log)
    if ($Config.listenAddress -ne 'auto') { return [string]$Config.listenAddress }
    $deadline = (Get-Date).AddSeconds($WaitSec)
    $tries = 0
    while ($true) {
        $ip = Get-S1TailscaleIPv4
        if ($ip) { return $ip }
        if ($WaitSec -gt 0 -and (Get-Date) -ge $deadline) { throw "No Tailscale IPv4 address after $WaitSec s (is Tailscale running and logged in?)" }
        # Log the first try, then once a minute, so a long wait does not fill the log.
        if ($Log -and ($tries % 12) -eq 0) { & $Log 'waiting for the Tailscale address (is Tailscale running and logged in?)' }
        $tries++
        Start-Sleep -Seconds 5
    }
}

# ---------------------------------------------------------------------------------------------------------------
# Scanner app, Sunshine, probes

function Get-S1AppTarget {
    <# What to start and which process name means "already running". testMode swaps in the test app. #>
    param([Parameter(Mandatory)]$Config)
    $path = [string]$Config.appPath; $args1 = [string]$Config.appArgs; $name = [string]$Config.appProcessName
    if ($Config.testMode) { $path = [string]$Config.testAppPath; $args1 = ''; $name = [string]$Config.testAppProcessName }
    if ([string]::IsNullOrEmpty($name) -and -not [string]::IsNullOrEmpty($path) -and $path -match '\.exe$') {
        $name = ($path -replace '^.*[\\/]', '') -replace '\.exe$', ''
    }
    return @{ path = $path; args = $args1; processName = $name }
}

function Test-S1AppStartNeeded {
    <# Start only when launching is on, there is something to start and it is not already running. #>
    param([Parameter(Mandatory)]$Config, [Parameter(Mandatory)]$Target, [bool]$Running)
    if (-not $Config.launchApp) { return $false }
    if ([string]::IsNullOrEmpty($Target.path)) { return $false }
    return (-not $Running)
}

function Test-S1ProcessRunning {
    param([string]$ProcessName)
    if ([string]::IsNullOrEmpty($ProcessName)) { return $false }
    return (@(Get-Process -Name $ProcessName -ErrorAction SilentlyContinue).Count -gt 0)
}

function Start-S1App {
    param([Parameter(Mandatory)]$Config)
    $t = Get-S1AppTarget -Config $Config
    if (-not (Test-S1AppStartNeeded -Config $Config -Target $t -Running (Test-S1ProcessRunning $t.processName))) { return $false }
    if ([string]::IsNullOrEmpty($t.args)) { Start-Process -FilePath $t.path } else { Start-Process -FilePath $t.path -ArgumentList $t.args }
    return $true
}

function Stop-S1App {
    <# Graceful close, then a hard stop after $GraceSec. #>
    param([Parameter(Mandatory)]$Config, [int]$GraceSec = 10)
    $t = Get-S1AppTarget -Config $Config
    if ([string]::IsNullOrEmpty($t.processName)) { return }
    $procs = @(Get-Process -Name $t.processName -ErrorAction SilentlyContinue)
    foreach ($p in $procs) { try { [void]$p.CloseMainWindow() } catch { Write-Verbose 'CloseMainWindow failed' } }
    $deadline = (Get-Date).AddSeconds($GraceSec)
    while ((Get-Date) -lt $deadline -and (Test-S1ProcessRunning $t.processName)) { Start-Sleep -Milliseconds 500 }
    Get-Process -Name $t.processName -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
}

function Test-S1ServiceRunning {
    param([string]$Name)
    if ([string]::IsNullOrEmpty($Name) -or -not (Get-Command Get-Service -ErrorAction SilentlyContinue)) { return $false }
    $s = Get-Service -Name $Name -ErrorAction SilentlyContinue
    return ($null -ne $s -and "$($s.Status)" -eq 'Running')
}

function Start-S1ServiceIfStopped {
    <# Returns $true when it had to start the service. Missing service or no rights: $false, never throws. #>
    param([string]$Name)
    if ([string]::IsNullOrEmpty($Name) -or -not (Get-Command Start-Service -ErrorAction SilentlyContinue)) { return $false }
    if (Test-S1ServiceRunning $Name) { return $false }
    try { Start-Service -Name $Name -ErrorAction Stop; return $true } catch { return $false }
}

function Test-S1InstanceIdMatch {
    <# True when one of the PnP instance ids contains VID_xxxx&PID_yyyy of $VidPid (2bdf:0101). #>
    param([AllowEmptyCollection()][string[]]$InstanceIds, [AllowNull()][AllowEmptyString()][string]$VidPid)
    if (-not (Test-S1VidPid $VidPid)) { return $false }
    $v, $p = $VidPid.Split(':')
    $needle = ('VID_{0}&PID_{1}' -f $v, $p).ToUpperInvariant()
    foreach ($id in @($InstanceIds)) { if ($id -and $id.ToUpperInvariant().Contains($needle)) { return $true } }
    return $false
}

function Test-S1ScannerSeen {
    <# A present PnP device with the scanner's VID and PID. False off Windows. #>
    param([string]$VidPid)
    if (-not (Test-S1VidPid $VidPid)) { return $false }
    if (-not (Get-Command Get-PnpDevice -ErrorAction SilentlyContinue)) { return $false }
    try {
        $ids = @(Get-PnpDevice -PresentOnly -ErrorAction Stop | ForEach-Object { $_.InstanceId })
    } catch { return $false }
    return (Test-S1InstanceIdMatch -InstanceIds $ids -VidPid $VidPid)
}

function Get-S1HomeProbe {
    param([Parameter(Mandatory)]$Config, [Parameter(Mandatory)][hashtable]$State)
    $vp = $null
    if ($State.vidPid) { $vp = [string]$State.vidPid } elseif ($Config.scannerVidPid) { $vp = [string]$Config.scannerVidPid }
    $seen = $false
    if ($State.attached) {
        if ($vp) { $seen = Test-S1ScannerSeen $vp } else { $seen = ($null -ne $State.port) }   # no VID/PID known: imported port is the best hint
    }
    $t = Get-S1AppTarget -Config $Config
    return @{
        scannerSeen     = $seen
        appRunning      = (Test-S1ProcessRunning $t.processName)
        sunshineRunning = (Test-S1ServiceRunning $Config.sunshineServiceName)
    }
}

# ---------------------------------------------------------------------------------------------------------------
# Actions for Invoke-S1Request / Start-S1Server and the state file

$script:HomeConfig = $null
$script:HomeLog = $null

function Write-S1HomeLog {
    param([string]$Message)
    if ($script:HomeLog) { & $script:HomeLog $Message }
}

function New-S1HomeActions {
    <# One home service per process: config and log callback live in module variables, so the scriptblocks
       stay bound to this module (and tests can mock the module functions). #>
    param([Parameter(Mandatory)]$Config, [scriptblock]$Log)
    $script:HomeConfig = $Config
    $script:HomeLog = $Log
    return @{
        Attach      = {
            param($remoteHost, $busId)
            Write-S1HomeLog "attach $busId from $remoteHost"
            $a = Invoke-S1UsbipAttach -UsbipPath ([string]$script:HomeConfig.usbipPath) -RemoteHost $remoteHost -BusId $busId
            if ($a.ok) { Clear-S1Released } else { Write-S1HomeLog "attach failed: $($a.error)"; Register-S1Released -RemoteHost $remoteHost -BusId $busId }
            $a
        }
        Detach      = {
            param($state)
            Write-S1HomeLog "detach $($state.busId)"
            $d = Invoke-S1UsbipDetach -UsbipPath ([string]$script:HomeConfig.usbipPath) -Port $state.port -RemoteHost $state.remoteHost -BusId $state.busId
            if (-not $d.ok) { Write-S1HomeLog "detach failed: $($d.error)" }
            Register-S1Released -RemoteHost $state.remoteHost -BusId $state.busId
            $d
        }
        AfterAttach = {
            param($state)
            if (Start-S1App -Config $script:HomeConfig) { Write-S1HomeLog 'scanner app started' }
            if ($script:HomeConfig.keepSunshineRunning -and (Start-S1ServiceIfStopped $script:HomeConfig.sunshineServiceName)) { Write-S1HomeLog 'Sunshine started' }
        }
        AfterDetach = {
            param($state)
            if ($script:HomeConfig.closeAppOnDetach) { Stop-S1App -Config $script:HomeConfig; Write-S1HomeLog 'scanner app closed' }
        }
        Probe       = { param($state) Get-S1HomeProbe -Config $script:HomeConfig -State $state }
    }
}

function New-S1HomeStateObject {
    param([Parameter(Mandatory)][hashtable]$State, [Parameter(Mandatory)]$Probe, [string]$ListenUrl, [bool]$Listening)
    return [ordered]@{
        role            = 'Home'
        updated         = (Get-Date).ToUniversalTime().ToString('o')
        listening       = $Listening
        listenUrl       = $ListenUrl
        attached        = [bool]$State.attached
        busId           = $State.busId
        remoteHost      = $State.remoteHost
        scannerSeen     = [bool]$Probe.scannerSeen
        appRunning      = [bool]$Probe.appRunning
        sunshineRunning = [bool]$Probe.sunshineRunning
        lastSeen        = $State.lastSeen
        lastError       = $State.lastError
    }
}

Export-ModuleMember -Function *-S1*
