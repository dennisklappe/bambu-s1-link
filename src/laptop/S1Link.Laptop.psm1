# Testable functions for the laptop launcher (S1Link-Laptop.ps1). Needs src/common/S1Link.psm1 loaded first.
# Runs on Windows PowerShell 5.1 and PowerShell 7.

Set-StrictMode -Version 2.0

function Get-S1Prop {
    param($Object, [Parameter(Mandatory)][string]$Name)
    if ($null -eq $Object) { return $null }
    $p = $Object.PSObject.Properties[$Name]
    if ($null -eq $p) { return $null }
    return $p.Value
}

function ConvertFrom-S1UsbipdState {
    <# Parses the JSON of `usbipd state`. Returns one object per device that is plugged in (BusId set):
       BusId, VidPid (may be empty), Description, Shared, Attached, IsForced. #>
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Json)
    if ([string]::IsNullOrWhiteSpace($Json)) { throw 'usbipd state returned nothing' }
    try { $state = $Json | ConvertFrom-Json } catch { throw "usbipd state is not valid JSON: $($_.Exception.Message)" }
    $devices = Get-S1Prop $state 'Devices'
    $out = New-Object System.Collections.ArrayList
    foreach ($d in @($devices)) {
        $bus = Get-S1Prop $d 'BusId'
        if ([string]::IsNullOrEmpty($bus)) { continue }   # persisted but unplugged
        $instance = [string](Get-S1Prop $d 'InstanceId')
        $vp = ConvertFrom-S1InstanceId $instance
        $forced = [bool](Get-S1Prop $d 'IsForced')
        $guid = Get-S1Prop $d 'PersistedGuid'
        $client = Get-S1Prop $d 'ClientIPAddress'
        [void]$out.Add([pscustomobject]@{
                BusId       = [string]$bus
                VidPid      = [string]$vp
                Description = [string](Get-S1Prop $d 'Description')
                Shared      = ($forced -or -not [string]::IsNullOrEmpty([string]$guid))
                Attached    = (-not [string]::IsNullOrEmpty([string]$client))
                IsForced    = $forced
            })
    }
    return , @($out.ToArray())
}

function Select-S1Device {
    <# Picks the device with the given VID:PID (case-insensitive) or the given bus id. Returns $null if none. #>
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Devices, [string]$VidPid, [string]$BusId)
    foreach ($d in @($Devices)) {
        if ($BusId -and $d.BusId -eq $BusId) { return $d }
    }
    if ($VidPid) {
        foreach ($d in @($Devices)) {
            if ($d.VidPid -and $d.VidPid -eq $VidPid.ToLowerInvariant()) { return $d }
        }
    }
    return $null
}

function Format-S1DeviceLine {
    param([Parameter(Mandatory)]$Device, [int]$Number = 0)
    $flags = ''
    if ($Device.Shared) { $flags = ' [shared]' }
    if ($Device.Attached) { $flags = $flags + ' [in use]' }
    $vp = $Device.VidPid
    if (-not $vp) { $vp = '----:----' }
    $prefix = ''
    if ($Number -gt 0) { $prefix = ('{0,2}) ' -f $Number) }
    return ('{0}{1,-8} {2}  {3}{4}' -f $prefix, $Device.BusId, $vp, $Device.Description, $flags)
}

function Get-S1WakeSshCommand {
    <# The remote command for wakeMethod ssh. {mac} in a custom template is replaced by the validated MAC in
       aa:bb:cc:dd:ee:ff form. The default sends a magic packet with python3 and contains no quote characters
       except the single quotes around the program, so it survives Windows argument quoting. #>
    param([string]$Mac, [string]$Template, [int]$Port = 9)
    if ([string]::IsNullOrWhiteSpace($Mac) -and -not [string]::IsNullOrWhiteSpace($Template)) { return $Template }
    $bytes = ConvertTo-S1MacBytes $Mac
    $mac = (($bytes | ForEach-Object { $_.ToString('x2') }) -join ':')
    if (-not [string]::IsNullOrWhiteSpace($Template)) { return $Template.Replace('{mac}', $mac) }
    $hex = (($bytes | ForEach-Object { $_.ToString('x2') }) -join '')
    $n = [Convert]::ToUInt64($hex, 16)
    $py = 'import socket;m=bytes.fromhex(hex({0})[2:].zfill(12));s=socket.socket(socket.AF_INET,socket.SOCK_DGRAM);s.setsockopt(socket.SOL_SOCKET,socket.SO_BROADCAST,1);s.sendto(bytes([255])*6+m*16,(socket.inet_ntoa(bytes([255])*4),{1}))' -f $n, $Port
    return "python3 -c '$py'"
}

function New-S1LaptopState {
    param(
        [bool]$TailscaleUp = $false, [bool]$HomeReachable = $false, [bool]$ScannerBound = $false,
        [string]$BusId, [string]$VidPid, [bool]$Attached = $false, [bool]$ScannerSeenRemote = $false,
        $LatencyMs, [bool]$MoonlightRunning = $false, [string]$LastError
    )
    return [ordered]@{
        role              = 'laptop'
        updated           = (Get-Date).ToUniversalTime().ToString('o')
        tailscaleUp       = $TailscaleUp
        homeReachable     = $HomeReachable
        scannerBound      = $ScannerBound
        busId             = $(if ($BusId) { $BusId } else { $null })
        vidPid            = $(if ($VidPid) { $VidPid } else { $null })
        attached          = $Attached
        scannerSeenRemote = $ScannerSeenRemote
        latencyMs         = $LatencyMs
        moonlightRunning  = $MoonlightRunning
        lastError         = $(if ($LastError) { $LastError } else { $null })
    }
}

function Get-S1StopReason {
    <# Why the heartbeat loop should end, or $null to keep going. MoonlightExitedAt is the time the Moonlight
       process was first seen gone ($null while it runs or was never started). #>
    param([bool]$StopFileExists, $MoonlightExitedAt, [datetime]$Now = (Get-Date), [int]$GraceSec = 10)
    if ($StopFileExists) { return 'stop file (Disconnect from the tray)' }
    if ($null -ne $MoonlightExitedAt -and ($Now - [datetime]$MoonlightExitedAt).TotalSeconds -gt $GraceSec) {
        return 'Moonlight was closed'
    }
    return $null
}

function Get-S1ReattachDecision {
    <# Decides whether the laptop should POST /v1/attach again. Only when we hold a bus id, the home PC answered
       /v1/status (StatusKnown) and says attached=false. Attempts back off: no wait for the first one, then 5, 10,
       20, 40 and at most 60 seconds after the last attempt (FailedAttempts = consecutive failures, 0 after a
       success; a success is still followed by a 5 s pause). Returns @{ Reattach; WaitSec; GapSec }. #>
    param(
        [string]$BusId, [bool]$StatusKnown, [bool]$Attached, [int]$FailedAttempts = 0,
        $LastAttemptAt, [datetime]$Now = (Get-Date)
    )
    $exp = [Math]::Max(0, [Math]::Min($FailedAttempts, 8) - 1)
    $gap = [int][Math]::Min(60, 5 * [Math]::Pow(2, $exp))
    $result = @{ Reattach = $false; WaitSec = 0; GapSec = $gap }
    if ([string]::IsNullOrEmpty($BusId) -or -not $StatusKnown -or $Attached) { return $result }
    $wait = 0
    if ($null -ne $LastAttemptAt) {
        $since = ($Now - [datetime]$LastAttemptAt).TotalSeconds
        if ($since -lt $gap) { $wait = [int][Math]::Ceiling($gap - $since) }
    }
    $result.WaitSec = $wait
    $result.Reattach = ($wait -eq 0)
    return $result
}

function Get-S1ElevationArguments {
    <# The powershell.exe arguments that start the launcher again as administrator. The config path is made
       absolute (the elevated window starts in another folder) and is passed on even when the file does not exist
       yet, so the elevated run can say what is missing. #>
    param(
        [Parameter(Mandatory)][string]$ScriptPath, [Parameter(Mandatory)][string]$ConfigPath,
        [string]$VidPid, [string]$BusId, [switch]$NoMoonlight
    )
    $full = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ConfigPath)
    $list = @('-NoProfile', '-NoExit', '-ExecutionPolicy', 'Bypass', '-File', ('"{0}"' -f $ScriptPath), '-ConfigPath', ('"{0}"' -f $full))
    if ($VidPid) { $list += @('-VidPid', ('"{0}"' -f $VidPid)) }
    if ($BusId) { $list += @('-BusId', ('"{0}"' -f $BusId)) }
    if ($NoMoonlight) { $list += '-NoMoonlight' }
    return , $list
}

function Invoke-S1Native {
    <# Runs an external program and returns @{ ExitCode; Output } (stdout and stderr as one string). #>
    param([Parameter(Mandatory)][string]$Path, [string[]]$Arguments = @())
    $old = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $lines = & $Path @Arguments 2>&1 | ForEach-Object { "$_" }
        $code = $LASTEXITCODE
    } catch {
        return @{ ExitCode = 127; Output = $_.Exception.Message }
    } finally { $ErrorActionPreference = $old }
    if ($null -eq $code) { $code = 0 }
    return @{ ExitCode = [int]$code; Output = (@($lines) -join "`n").Trim() }
}

function Get-S1TailscaleInfo {
    <# Checks `tailscale status --json` (BackendState must be Running) and reads the own IPv4 address. #>
    param([string]$Tailscale = 'tailscale')
    $r = Invoke-S1Native -Path $Tailscale -Arguments @('status', '--json')
    $info = @{ Up = $false; Ip = $null; State = $null; Error = $null }
    if ($r.ExitCode -ne 0 -and -not $r.Output.StartsWith('{')) {
        $info.Error = "Could not run '$Tailscale status': $($r.Output). Install Tailscale (winget install tailscale.tailscale) and sign in."
        return $info
    }
    try { $j = $r.Output | ConvertFrom-Json } catch {
        $info.Error = "Tailscale gave unreadable output: $($r.Output)"
        return $info
    }
    $info.State = [string](Get-S1Prop $j 'BackendState')
    if ($info.State -ne 'Running') {
        $info.Error = "Tailscale is not connected (state: $($info.State)). Open Tailscale and sign in, then run this again."
        return $info
    }
    $ip = Invoke-S1Native -Path $Tailscale -Arguments @('ip', '-4')
    if ($ip.ExitCode -eq 0 -and $ip.Output) { $info.Ip = ($ip.Output -split "`n")[0].Trim() }
    $info.Up = $true
    return $info
}

function Invoke-S1Bind {
    <# usbipd bind; if a driver holds the device retries with --force. Returns @{ Ok; Forced; Output }. #>
    param([Parameter(Mandatory)][string]$Usbipd, [Parameter(Mandatory)][string]$BusId)
    if (-not (Test-S1BusId $BusId)) { throw "Invalid bus id '$BusId'" }
    $r = Invoke-S1Native -Path $Usbipd -Arguments @('bind', '--busid', $BusId)
    if ($r.ExitCode -eq 0) { return @{ Ok = $true; Forced = $false; Output = $r.Output } }
    $r2 = Invoke-S1Native -Path $Usbipd -Arguments @('bind', '--busid', $BusId, '--force')
    return @{ Ok = ($r2.ExitCode -eq 0); Forced = $true; Output = $(if ($r2.ExitCode -eq 0) { $r2.Output } else { "$($r.Output)`n$($r2.Output)".Trim() }) }
}

function Send-S1Wake {
    <# Wakes the home PC per config (wakeMethod none, broadcast or ssh). Returns a text of what was done. #>
    param([Parameter(Mandatory)]$Config)
    switch ($Config.wakeMethod) {
        'broadcast' {
            Send-S1WakeOnLan -Mac $Config.wakeMac -Broadcast $Config.wakeBroadcast -Port ([int]$Config.wakePort)
            return "Sent a Wake-on-LAN packet to $($Config.wakeBroadcast):$($Config.wakePort)"
        }
        'ssh' {
            $cmd = Get-S1WakeSshCommand -Mac $Config.wakeMac -Template $Config.wakeSshCommand -Port ([int]$Config.wakePort)
            $r = Invoke-S1Native -Path 'ssh.exe' -Arguments @('-o', 'BatchMode=yes', '-o', 'ConnectTimeout=10', $Config.wakeSshHost, $cmd)
            if ($r.ExitCode -ne 0) { return "Wake over ssh to $($Config.wakeSshHost) failed: $($r.Output)" }
            return "Sent the wake command over ssh to $($Config.wakeSshHost)"
        }
        default { return 'No wake method configured (wakeMethod none)' }
    }
}

function Get-S1UsbipdFirewallName { return 'bambu-s1-link usbipd (Tailscale only)' }

function Get-S1ForeignUsbipdRules {
    <# Enabled inbound firewall rules of usbipd-win (and similar) that are not ours. Windows only. #>
    $ours = Get-S1UsbipdFirewallName
    $rules = @(Get-NetFirewallRule -ErrorAction SilentlyContinue | Where-Object {
            $_.DisplayName -like '*usbipd*' -and $_.DisplayName -ne $ours -and "$($_.Enabled)" -eq 'True'
        })
    return , $rules
}

function Set-S1UsbipdFirewall {
    <# Allows tcp 3240 only from Tailscale and disables the usbipd-win installer's own rules.
       Returns the display names it disabled (saved to StateFile so Restore can undo it). Windows only, admin. #>
    param([Parameter(Mandatory)][string]$StateFile)
    $ours = Get-S1UsbipdFirewallName
    $old = @(Get-NetFirewallRule -DisplayName $ours -ErrorAction SilentlyContinue)
    if ($old.Count -gt 0) { $old | Remove-NetFirewallRule }
    $params = @{
        DisplayName = $ours; Direction = 'Inbound'; Action = 'Allow'; Protocol = 'TCP'; LocalPort = 3240
        RemoteAddress = '100.64.0.0/10'; Profile = 'Any'
    }
    $adapter = @(Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object { $_.Name -like '*Tailscale*' }) | Select-Object -First 1
    if ($null -ne $adapter) { $params.InterfaceAlias = [string]$adapter.Name }
    [void](New-NetFirewallRule @params)
    $disabled = New-Object System.Collections.ArrayList
    $previous = @()
    if (Test-Path -LiteralPath $StateFile) {
        # Assign first, then @(): Windows PowerShell 5.1 emits a JSON array as one object, so
        # @(... | ConvertFrom-Json) would nest it and [string] would join every name into one.
        try { $parsed = Get-Content -LiteralPath $StateFile -Raw | ConvertFrom-Json; $previous = @($parsed) } catch { $previous = @() }
    }
    foreach ($n in $previous) { [void]$disabled.Add([string]$n) }
    foreach ($r in (Get-S1ForeignUsbipdRules)) {
        Disable-NetFirewallRule -Name $r.Name
        if (-not $disabled.Contains([string]$r.Name)) { [void]$disabled.Add([string]$r.Name) }
    }
    ConvertTo-Json -InputObject @($disabled.ToArray()) | Set-Content -LiteralPath $StateFile -Encoding UTF8
    return , @($disabled.ToArray())
}

function Restore-S1UsbipdFirewall {
    <# Re-enables the rules Set-S1UsbipdFirewall disabled and removes our own rule. Returns the re-enabled names. #>
    param([Parameter(Mandatory)][string]$StateFile)
    $names = @()
    if (Test-Path -LiteralPath $StateFile) {
        try { $parsed = Get-Content -LiteralPath $StateFile -Raw | ConvertFrom-Json; $names = @($parsed) } catch { $names = @() }
    }
    $done = New-Object System.Collections.ArrayList
    foreach ($n in $names) {
        $r = @(Get-NetFirewallRule -Name ([string]$n) -ErrorAction SilentlyContinue)
        if ($r.Count -gt 0) { Enable-NetFirewallRule -Name ([string]$n); [void]$done.Add([string]$n) }
    }
    $mine = @(Get-NetFirewallRule -DisplayName (Get-S1UsbipdFirewallName) -ErrorAction SilentlyContinue)
    if ($mine.Count -gt 0) { $mine | Remove-NetFirewallRule }
    if (Test-Path -LiteralPath $StateFile) { Remove-Item -LiteralPath $StateFile -Force -ErrorAction SilentlyContinue }
    return , @($done.ToArray())
}

Export-ModuleMember -Function *-S1*
