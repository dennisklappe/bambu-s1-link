# Shared code of bambu-s1-link: config, token check, the HTTP signal protocol (server and client), Wake-on-LAN and
# a small state file for the tray. Runs on Windows PowerShell 5.1 and PowerShell 7 (Windows and Linux).
# Protocol: docs/protocol.md.

Set-StrictMode -Version 2.0

$script:S1Version = '1.0.0'
$script:MaxBodyBytes = 8192

function Get-S1Version { $script:S1Version }

# ---------------------------------------------------------------------------------------------------------------
# Token

function New-S1Token {
    <# A new random shared token: 32 random bytes as base64url (43 characters). #>
    $bytes = New-Object byte[] 32
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try { $rng.GetBytes($bytes) } finally { $rng.Dispose() }
    ([Convert]::ToBase64String($bytes)).TrimEnd('=').Replace('+', '-').Replace('/', '_')
}

function Get-S1Sha256 {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { $sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($Text)) } finally { $sha.Dispose() }
}

function Test-S1Token {
    <# Constant-time comparison of the presented token with the expected one (both hashed first, so the time
       does not depend on where they differ or on their length). An empty expected token never matches. #>
    param(
        [AllowEmptyString()][AllowNull()][string]$Expected,
        [AllowEmptyString()][AllowNull()][string]$Presented
    )
    if ([string]::IsNullOrEmpty($Expected) -or $null -eq $Presented) { return $false }
    $a = Get-S1Sha256 $Expected
    $b = Get-S1Sha256 $Presented
    $diff = 0
    for ($i = 0; $i -lt $a.Length; $i++) { $diff = $diff -bor ($a[$i] -bxor $b[$i]) }
    return ($diff -eq 0)
}

function Get-S1BearerToken {
    <# The token from an Authorization header value "Bearer <token>", or $null. #>
    param([AllowNull()][AllowEmptyString()][string]$Header)
    if ([string]::IsNullOrEmpty($Header)) { return $null }
    if ($Header -match '^\s*Bearer\s+(\S+)\s*$') { return $Matches[1] }
    return $null
}

# ---------------------------------------------------------------------------------------------------------------
# Validation

function Test-S1BusId {
    <# A USB/IP bus id such as 1-2 or 3-1.4.2 (Linux usbip and usbipd-win use the same form). #>
    param([AllowNull()][AllowEmptyString()][string]$BusId)
    return ($null -ne $BusId -and $BusId -match '^\d{1,3}-\d{1,3}(\.\d{1,3}){0,6}$')
}

function Test-S1VidPid {
    <# A USB vendor and product id as VVVV:PPPP (hex). #>
    param([AllowNull()][AllowEmptyString()][string]$VidPid)
    return ($null -ne $VidPid -and $VidPid -match '^[0-9A-Fa-f]{4}:[0-9A-Fa-f]{4}$')
}

function ConvertFrom-S1InstanceId {
    <# "USB\VID_2BDF&PID_0101\5&2..." to "2bdf:0101", or $null. #>
    param([AllowNull()][AllowEmptyString()][string]$InstanceId)
    if ($InstanceId -match 'VID_([0-9A-Fa-f]{4})&PID_([0-9A-Fa-f]{4})') {
        return ('{0}:{1}' -f $Matches[1], $Matches[2]).ToLowerInvariant()
    }
    return $null
}

function ConvertTo-S1MacBytes {
    <# "AA:BB:CC:DD:EE:FF", "AA-BB-..." or "AABBCCDDEEFF" to 6 bytes; throws on anything else. #>
    param([Parameter(Mandatory)][string]$Mac)
    $hex = $Mac -replace '[:\-\.\s]', ''
    if ($hex -notmatch '^[0-9A-Fa-f]{12}$') { throw "Not a MAC address: '$Mac'" }
    $bytes = New-Object byte[] 6
    for ($i = 0; $i -lt 6; $i++) { $bytes[$i] = [Convert]::ToByte($hex.Substring($i * 2, 2), 16) }
    return , $bytes
}

function Test-S1TailscaleAddress {
    <# True for a Tailscale address: IPv4 in 100.64.0.0/10 or IPv6 in fd7a:115c:a1e0::/48. Loopback counts too,
       so the service can be tested on one machine. #>
    param([AllowNull()][AllowEmptyString()][string]$Address)
    $ip = $null
    if (-not [System.Net.IPAddress]::TryParse([string]$Address, [ref]$ip)) { return $false }
    if ([System.Net.IPAddress]::IsLoopback($ip)) { return $true }
    if ($ip.IsIPv4MappedToIPv6) { $ip = $ip.MapToIPv4() }
    $b = $ip.GetAddressBytes()
    if ($b.Length -eq 4) { return ($b[0] -eq 100 -and ($b[1] -band 0xC0) -eq 64) }
    return ($b[0] -eq 0xfd -and $b[1] -eq 0x7a -and $b[2] -eq 0x11 -and $b[3] -eq 0x5c -and $b[4] -eq 0xa1 -and $b[5] -eq 0xe0)
}

# ---------------------------------------------------------------------------------------------------------------
# Config

function Get-S1DefaultConfig {
    param([Parameter(Mandatory)][ValidateSet('Home', 'Laptop')][string]$Role)
    if ($Role -eq 'Home') {
        return [ordered]@{
            token                = ''
            tokenFile            = ''
            listenAddress        = 'auto'
            listenPort           = 47321
            allowNonTailscale    = $false
            heartbeatTimeoutSec  = 60
            usbipPath            = 'C:\Program Files\USBip\usbip.exe'
            scannerVidPid        = ''
            appPath              = ''
            appArgs              = ''
            appProcessName       = ''
            launchApp            = $true
            closeAppOnDetach     = $false
            testMode             = $false
            testAppPath          = 'microsoft.windows.camera:'
            testAppProcessName   = 'WindowsCamera'
            sunshineServiceName  = 'SunshineService'
            keepSunshineRunning  = $true
            stateFile            = ''
            logFile              = ''
        }
    }
    return [ordered]@{
        token                = ''
        tokenFile            = ''
        homeHost             = ''
        homePort             = 47321
        scannerVidPid        = ''
        usbipdPath           = 'usbipd'
        tailscalePath        = 'tailscale'
        moonlightPath        = 'C:\Program Files\Moonlight Game Streaming\Moonlight.exe'
        moonlightHost        = ''
        moonlightApp         = 'Desktop'
        startMoonlight       = $true
        wakeMethod           = 'none'
        wakeMac              = ''
        wakeBroadcast        = '255.255.255.255'
        wakePort             = 9
        wakeSshHost          = ''
        wakeSshCommand       = ''
        wakeTimeoutSec       = 180
        heartbeatSec         = 10
        unbindOnExit         = $true
        testMode             = $false
        stateFile            = ''
        logFile              = ''
    }
}

function Assert-S1ConfigNumber {
    <# Throws a readable message unless $Config[$Name] is a whole number between $Min and $Max. #>
    param([Parameter(Mandatory)]$Config, [Parameter(Mandatory)][string]$Name, [int]$Min, [int]$Max, [string]$Path)
    $v = $Config[$Name]
    $n = 0
    $isNumber = ($v -is [int] -or $v -is [long] -or ($v -is [double] -and $v -eq [math]::Floor($v)) -or ($v -is [string] -and $v -match '^\d{1,9}$'))
    if (-not $isNumber -or -not [int]::TryParse(([string]$v), [ref]$n) -or $n -lt $Min -or $n -gt $Max) {
        throw "$Name in $Path must be a whole number from $Min to $Max, got '$v'"
    }
    $Config[$Name] = $n
}

function Assert-S1ConfigBool {
    param([Parameter(Mandatory)]$Config, [Parameter(Mandatory)][string]$Name, [string]$Path)
    if ($Config[$Name] -isnot [bool]) { throw "$Name in $Path must be true or false (no quotes), got '$($Config[$Name])'" }
}

function Read-S1Config {
    <# Reads a JSON config file and fills in defaults. Unknown keys are an error (catches typos). Returns an
       ordered hashtable. The token comes from "token" or from the file named by "tokenFile". #>
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][ValidateSet('Home', 'Laptop')][string]$Role
    )
    if (-not (Test-Path -LiteralPath $Path)) { throw "Config file not found: $Path" }
    $raw = Get-Content -LiteralPath $Path -Raw
    if ([string]::IsNullOrWhiteSpace($raw)) { throw "Config file $Path is empty" }
    try { $json = $raw | ConvertFrom-Json } catch { throw "Config file $Path is not valid JSON: $($_.Exception.Message)" }
    if ($json -isnot [System.Management.Automation.PSCustomObject]) { throw "Config file $Path must hold one JSON object ({ ... })" }
    $cfg = Get-S1DefaultConfig -Role $Role
    foreach ($p in $json.PSObject.Properties) {
        if ($p.Name.StartsWith('_')) { continue }   # "_comment" keys are allowed
        if (-not $cfg.Contains($p.Name)) { throw "Unknown key '$($p.Name)' in $Path" }
        $cfg[$p.Name] = $p.Value
    }
    if ([string]::IsNullOrEmpty($cfg.token) -and -not [string]::IsNullOrEmpty($cfg.tokenFile)) {
        $tf = [string]$cfg.tokenFile
        if (-not [System.IO.Path]::IsPathRooted($tf)) { $tf = Join-Path (Split-Path -Parent (Resolve-Path -LiteralPath $Path).Path) $tf }
        if (-not (Test-Path -LiteralPath $tf)) { throw "tokenFile not found: $tf" }
        $cfg.token = (Get-Content -LiteralPath $tf -Raw).Trim()
    }
    if ([string]::IsNullOrEmpty($cfg.token) -or $cfg.token.Length -lt 24) {
        throw "Config $Path needs a token of at least 24 characters (see docs/setup.md, New-S1Token)"
    }
    if (-not [string]::IsNullOrEmpty($cfg.scannerVidPid) -and -not (Test-S1VidPid $cfg.scannerVidPid)) {
        throw "scannerVidPid must look like 2bdf:0101, got '$($cfg.scannerVidPid)'"
    }
    foreach ($k in @($cfg.Keys)) {
        if ((Get-S1DefaultConfig -Role $Role)[$k] -is [bool]) { Assert-S1ConfigBool -Config $cfg -Name $k -Path $Path }
    }
    if ($Role -eq 'Home') {
        Assert-S1ConfigNumber -Config $cfg -Name listenPort -Min 1 -Max 65535 -Path $Path
        Assert-S1ConfigNumber -Config $cfg -Name heartbeatTimeoutSec -Min 5 -Max 3600 -Path $Path
        if ([string]::IsNullOrEmpty([string]$cfg.listenAddress)) { throw "listenAddress in $Path must be auto or an IP address" }
        if ($cfg.listenAddress -ne 'auto') {
            $ip = $null
            if (-not [System.Net.IPAddress]::TryParse([string]$cfg.listenAddress, [ref]$ip)) { throw "listenAddress in $Path must be auto or an IP address, got '$($cfg.listenAddress)'" }
        }
    }
    if ($Role -eq 'Laptop') {
        if ([string]::IsNullOrEmpty($cfg.homeHost)) { throw "Config $Path needs homeHost (Tailscale name or IP of the home PC)" }
        if ([string]$cfg.homeHost -notmatch '^[A-Za-z0-9._:-]+$' -or ([string]$cfg.homeHost).StartsWith('-')) {
            throw "homeHost in $Path must be a machine name or IP address without http:// or a port, got '$($cfg.homeHost)'"
        }
        Assert-S1ConfigNumber -Config $cfg -Name homePort -Min 1 -Max 65535 -Path $Path
        Assert-S1ConfigNumber -Config $cfg -Name wakePort -Min 1 -Max 65535 -Path $Path
        Assert-S1ConfigNumber -Config $cfg -Name wakeTimeoutSec -Min 0 -Max 3600 -Path $Path
        # The tray calls a state file older than 30 s "not running", so the heartbeat must stay well under that.
        Assert-S1ConfigNumber -Config $cfg -Name heartbeatSec -Min 1 -Max 20 -Path $Path
        if ($cfg.wakeMethod -notin @('none', 'broadcast', 'ssh')) { throw "wakeMethod in $Path must be none, broadcast or ssh, got '$($cfg.wakeMethod)'" }
        if (-not [string]::IsNullOrEmpty($cfg.wakeMac)) {
            try { [void](ConvertTo-S1MacBytes ([string]$cfg.wakeMac)) } catch { throw "wakeMac in $Path must look like AA:BB:CC:DD:EE:FF, got '$($cfg.wakeMac)'" }
        }
        if ($cfg.wakeMethod -eq 'broadcast' -and [string]::IsNullOrEmpty($cfg.wakeMac)) { throw "wakeMethod broadcast in $Path needs wakeMac" }
        if ($cfg.wakeMethod -eq 'ssh') {
            if ([string]::IsNullOrEmpty($cfg.wakeSshHost)) { throw "wakeMethod ssh in $Path needs wakeSshHost" }
            if (([string]$cfg.wakeSshHost).StartsWith('-')) { throw "wakeSshHost in $Path must not start with a dash" }
            if ([string]::IsNullOrEmpty($cfg.wakeMac) -and [string]::IsNullOrWhiteSpace($cfg.wakeSshCommand)) { throw "wakeMethod ssh in $Path needs wakeMac (or a wakeSshCommand without {mac})" }
        }
        if ([string]::IsNullOrEmpty($cfg.moonlightHost)) { $cfg.moonlightHost = $cfg.homeHost }
    }
    return $cfg
}

# ---------------------------------------------------------------------------------------------------------------
# Server side: request handling (pure, testable) and the HttpListener loop

function New-S1State {
    return @{
        attached   = $false
        busId      = $null
        remoteHost = $null
        vidPid     = $null
        port       = $null
        attachedAt = $null
        lastSeen   = $null
        lastError  = $null
        detachRetryAt = $null
        startedAt  = (Get-Date).ToUniversalTime().ToString('o')
    }
}

function Get-S1StatusBody {
    param([Parameter(Mandatory)][hashtable]$State, [Parameter(Mandatory)][hashtable]$Actions)
    $probe = @{ scannerSeen = $false; appRunning = $false; sunshineRunning = $false }
    if ($Actions.ContainsKey('Probe')) {
        try { $p = & $Actions.Probe $State; foreach ($k in @($p.Keys)) { $probe[$k] = $p[$k] } } catch { $probe.probeError = $_.Exception.Message }
    }
    $body = [ordered]@{
        ok              = $true
        version         = $script:S1Version
        attached        = [bool]$State.attached
        busId           = $State.busId
        remoteHost      = $State.remoteHost
        vidPid          = $State.vidPid
        attachedAt      = $State.attachedAt
        lastSeen        = $State.lastSeen
        lastError       = $State.lastError
        scannerSeen     = [bool]$probe.scannerSeen
        appRunning      = [bool]$probe.appRunning
        sunshineRunning = [bool]$probe.sunshineRunning
    }
    return $body
}

function Test-S1RequestAllowed {
    <# The two checks every request must pass, before anything else is looked at: source address, then token.
       Returns $null when allowed, else the @{ status; body } to answer with. #>
    param(
        [AllowNull()][AllowEmptyString()][string]$Authorization,
        [Parameter(Mandatory)][string]$RemoteAddress,
        [Parameter(Mandatory)]$Config
    )
    if (-not $Config.allowNonTailscale -and -not (Test-S1TailscaleAddress $RemoteAddress)) {
        return @{ status = 403; body = @{ ok = $false; error = 'source address is not a Tailscale address' } }
    }
    if (-not (Test-S1Token -Expected $Config.token -Presented (Get-S1BearerToken $Authorization))) {
        return @{ status = 401; body = @{ ok = $false; error = 'missing or wrong token' } }
    }
    return $null
}

function Invoke-S1Request {
    <# Handles one request. Returns @{ status = <int>; body = <hashtable> }.
       Actions (scriptblocks, all optional except Attach and Detach):
         Attach  param($remoteHost, $busId)  -> @{ ok = $true; port = '1' } or @{ ok = $false; error = '...' }
         Detach  param($state)               -> @{ ok = $true } or @{ ok = $false; error = '...' }
         AfterAttach param($state)           -> nothing (launch the app, keep Sunshine running)
         AfterDetach param($state)           -> nothing
         Probe   param($state)               -> @{ scannerSeen; appRunning; sunshineRunning } #>
    param(
        [Parameter(Mandatory)][string]$Method,
        [Parameter(Mandatory)][string]$Path,
        [AllowNull()][AllowEmptyString()][string]$Authorization,
        [AllowNull()][AllowEmptyString()][string]$Body,
        [Parameter(Mandatory)][string]$RemoteAddress,
        [Parameter(Mandatory)]$Config,
        [Parameter(Mandatory)][hashtable]$State,
        [Parameter(Mandatory)][hashtable]$Actions
    )
    $now = (Get-Date).ToUniversalTime().ToString('o')

    $denied = Test-S1RequestAllowed -Authorization $Authorization -RemoteAddress $RemoteAddress -Config $Config
    if ($null -ne $denied) { return $denied }

    $State.lastSeen = $now
    $route = '{0} {1}' -f $Method.ToUpperInvariant(), $Path

    switch ($route) {
        'GET /v1/ping' {
            return @{ status = 200; body = [ordered]@{ ok = $true; version = $script:S1Version; time = $now; attached = [bool]$State.attached } }
        }
        'GET /v1/status' {
            return @{ status = 200; body = (Get-S1StatusBody -State $State -Actions $Actions) }
        }
        'POST /v1/attach' {
            $req = $null
            try { if (-not [string]::IsNullOrWhiteSpace($Body)) { $req = $Body | ConvertFrom-Json } } catch { $req = $null }
            if ($null -eq $req) { return @{ status = 400; body = @{ ok = $false; error = 'body must be JSON' } } }
            $busId = $null
            if ($req.PSObject.Properties['busId']) { $busId = [string]$req.busId }
            if (-not (Test-S1BusId $busId)) { return @{ status = 400; body = @{ ok = $false; error = 'busId missing or invalid' } } }
            $vidPid = $null
            if ($req.PSObject.Properties['vidPid'] -and -not [string]::IsNullOrEmpty([string]$req.vidPid)) {
                if (-not (Test-S1VidPid ([string]$req.vidPid))) { return @{ status = 400; body = @{ ok = $false; error = 'vidPid invalid' } } }
                $vidPid = ([string]$req.vidPid).ToLowerInvariant()
            }
            # The USB/IP server is always the machine that sent the request: no host in the body to abuse.
            $remoteHost = $RemoteAddress
            if ($State.attached -and $State.busId -eq $busId -and $State.remoteHost -eq $remoteHost) {
                return @{ status = 200; body = (Get-S1StatusBody -State $State -Actions $Actions) }
            }
            if ($State.attached) {
                $d = & $Actions.Detach $State
                if (-not $d.ok) { $State.lastError = "detach before re-attach failed: $($d.error)"; return @{ status = 500; body = @{ ok = $false; error = $State.lastError } } }
                $State.attached = $false
            }
            $a = & $Actions.Attach $remoteHost $busId
            if (-not $a.ok) {
                $State.lastError = "attach failed: $($a.error)"
                return @{ status = 502; body = @{ ok = $false; error = $State.lastError } }
            }
            $State.attached = $true
            $State.busId = $busId
            $State.remoteHost = $remoteHost
            $State.vidPid = $vidPid
            $State.port = $a.port
            $State.attachedAt = $now
            $State.lastError = $null
            if ($Actions.ContainsKey('AfterAttach')) {
                try { & $Actions.AfterAttach $State } catch { $State.lastError = "after attach: $($_.Exception.Message)" }
            }
            return @{ status = 200; body = (Get-S1StatusBody -State $State -Actions $Actions) }
        }
        'POST /v1/detach' {
            if ($State.attached) {
                $d = & $Actions.Detach $State
                if (-not $d.ok) { $State.lastError = "detach failed: $($d.error)"; return @{ status = 500; body = @{ ok = $false; error = $State.lastError } } }
                Reset-S1Attachment $State
                if ($Actions.ContainsKey('AfterDetach')) {
                    try { & $Actions.AfterDetach $State } catch { $State.lastError = "after detach: $($_.Exception.Message)" }
                }
            }
            return @{ status = 200; body = (Get-S1StatusBody -State $State -Actions $Actions) }
        }
        default {
            return @{ status = 404; body = @{ ok = $false; error = "no route $route" } }
        }
    }
}

function Reset-S1Attachment {
    param([Parameter(Mandatory)][hashtable]$State)
    $State.attached = $false
    $State.busId = $null
    $State.remoteHost = $null
    $State.vidPid = $null
    $State.port = $null
    $State.attachedAt = $null
    $State.detachRetryAt = $null
}

function Invoke-S1Watchdog {
    <# Detaches when the laptop has not been heard from for heartbeatTimeoutSec. Returns $true when it detached.
       A detach that fails is tried again after $RetrySec, not on every tick of the server loop. #>
    param(
        [Parameter(Mandatory)]$Config,
        [Parameter(Mandatory)][hashtable]$State,
        [Parameter(Mandatory)][hashtable]$Actions,
        [datetime]$Now = (Get-Date).ToUniversalTime(),
        [int]$RetrySec = 30
    )
    if (-not $State.attached -or $null -eq $State.lastSeen) { return $false }
    if ($null -ne $State.detachRetryAt -and $Now -lt [datetime]$State.detachRetryAt) { return $false }
    $last = [datetime]::Parse($State.lastSeen, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind)
    if (($Now - $last.ToUniversalTime()).TotalSeconds -lt [double]$Config.heartbeatTimeoutSec) { return $false }
    $d = & $Actions.Detach $State
    if ($d.ok) {
        Reset-S1Attachment $State
        $State.lastError = 'laptop silent for more than {0}s: detached' -f $Config.heartbeatTimeoutSec
        if ($Actions.ContainsKey('AfterDetach')) { try { & $Actions.AfterDetach $State } catch { $State.lastError = "after detach: $($_.Exception.Message)" } }
        return $true
    }
    $State.lastError = "watchdog detach failed: $($d.error)"
    $State.detachRetryAt = $Now.AddSeconds($RetrySec)
    return $false
}

function Start-S1Server {
    <# Serves the protocol on http://<Address>:<Port>/ until StopFile exists or ShouldStop returns $true.
       OnTick runs about once a second (state file, Sunshine check). Single threaded on purpose. #>
    param(
        [Parameter(Mandatory)][string]$Address,
        [Parameter(Mandatory)][int]$Port,
        [Parameter(Mandatory)]$Config,
        [Parameter(Mandatory)][hashtable]$State,
        [Parameter(Mandatory)][hashtable]$Actions,
        [scriptblock]$OnTick,
        [scriptblock]$OnRequest,
        [string]$StopFile
    )
    $hostPart = $Address
    if ($Address.Contains(':')) { $hostPart = "[$Address]" }
    $listener = New-Object System.Net.HttpListener
    $listener.Prefixes.Add(('http://{0}:{1}/' -f $hostPart, $Port))
    $listener.Start()
    try {
        $pending = $listener.GetContextAsync()
        while ($true) {
            if ($StopFile -and (Test-Path -LiteralPath $StopFile)) { break }
            if ($pending.Wait(1000)) {
                $ctx = $pending.Result
                $pending = $listener.GetContextAsync()
                $result = $null
                try {
                    $req = $ctx.Request
                    $body = ''
                    # Address and token first: a caller without the token never gets its body read.
                    $result = Test-S1RequestAllowed -Authorization $req.Headers['Authorization'] `
                        -RemoteAddress $req.RemoteEndPoint.Address.ToString() -Config $Config
                    if ($null -eq $result -and $req.HasEntityBody) {
                        if ($req.ContentLength64 -gt $script:MaxBodyBytes) {
                            $result = @{ status = 413; body = @{ ok = $false; error = 'body too large' } }
                        } else {
                            $buf = New-Object byte[] ($script:MaxBodyBytes + 1)
                            $total = 0
                            while ($total -le $script:MaxBodyBytes) {
                                $n = $req.InputStream.Read($buf, $total, $buf.Length - $total)
                                if ($n -le 0) { break }
                                $total += $n
                            }
                            if ($total -gt $script:MaxBodyBytes) {
                                $result = @{ status = 413; body = @{ ok = $false; error = 'body too large' } }
                            } else {
                                $body = [System.Text.Encoding]::UTF8.GetString($buf, 0, $total)
                            }
                        }
                    }
                    if ($null -eq $result) {
                        $result = Invoke-S1Request -Method $req.HttpMethod -Path $req.Url.AbsolutePath `
                            -Authorization $req.Headers['Authorization'] -Body $body `
                            -RemoteAddress $req.RemoteEndPoint.Address.ToString() `
                            -Config $Config -State $State -Actions $Actions
                    }
                    if ($result.status -eq 401) { Start-Sleep -Milliseconds 300 }   # slows down token guessing
                } catch {
                    $result = @{ status = 500; body = @{ ok = $false; error = $_.Exception.Message } }
                }
                try {
                    $json = $result.body | ConvertTo-Json -Compress -Depth 5
                    $bytes = [System.Text.Encoding]::UTF8.GetBytes($json)
                    $ctx.Response.StatusCode = $result.status
                    $ctx.Response.ContentType = 'application/json; charset=utf-8'
                    $ctx.Response.ContentLength64 = $bytes.Length
                    $ctx.Response.OutputStream.Write($bytes, 0, $bytes.Length)
                } catch {
                    Write-Verbose "response failed: $($_.Exception.Message)"
                } finally {
                    try { $ctx.Response.Close() } catch { Write-Verbose 'close failed' }
                }
                if ($OnRequest) { try { & $OnRequest $ctx.Request.HttpMethod $ctx.Request.Url.AbsolutePath $result.status } catch { Write-Verbose 'OnRequest failed' } }
            }
            [void](Invoke-S1Watchdog -Config $Config -State $State -Actions $Actions)
            if ($OnTick) { try { & $OnTick } catch { Write-Verbose "OnTick failed: $($_.Exception.Message)" } }
        }
    } finally {
        $listener.Stop()
        $listener.Close()
    }
}

# ---------------------------------------------------------------------------------------------------------------
# Client side

function Invoke-S1Signal {
    <# Sends one request to the home PC. Never throws for HTTP or network errors: returns
       @{ ok; status (0 when unreachable); data; error; ms }. #>
    param(
        [Parameter(Mandatory)][string]$BaseUrl,
        [Parameter(Mandatory)][string]$Token,
        [ValidateSet('GET', 'POST')][string]$Method = 'GET',
        [Parameter(Mandatory)][string]$Path,
        $Body,
        [int]$TimeoutSec = 10
    )
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $out = @{ ok = $false; status = 0; data = $null; error = $null; ms = $null }
    try {
        $req = [System.Net.HttpWebRequest]::Create($BaseUrl.TrimEnd('/') + $Path)
        $req.Method = $Method
        $req.Timeout = $TimeoutSec * 1000
        $req.ReadWriteTimeout = $TimeoutSec * 1000
        $req.Headers.Add('Authorization', "Bearer $Token")
        $req.Accept = 'application/json'
        $req.KeepAlive = $false
        # Never through a proxy: the home PC is only reachable inside the tailnet, and a system or environment
        # proxy would be handed the token.
        $req.Proxy = $null
        if ($Method -eq 'POST') {
            $json = '{}'
            if ($null -ne $Body) { $json = $Body | ConvertTo-Json -Compress -Depth 5 }
            $bytes = [System.Text.Encoding]::UTF8.GetBytes($json)
            $req.ContentType = 'application/json'
            $req.ContentLength = $bytes.Length
            $s = $req.GetRequestStream()
            try { $s.Write($bytes, 0, $bytes.Length) } finally { $s.Close() }
        }
        $resp = $null
        try {
            $resp = $req.GetResponse()
        } catch [System.Net.WebException] {
            if ($null -eq $_.Exception.Response) { throw }
            $resp = $_.Exception.Response
        }
        try {
            $out.status = [int]$resp.StatusCode
            $reader = New-Object System.IO.StreamReader($resp.GetResponseStream())
            $text = $reader.ReadToEnd()
            $reader.Close()
            if (-not [string]::IsNullOrWhiteSpace($text)) { $out.data = $text | ConvertFrom-Json }
        } finally { $resp.Close() }
        $out.ok = ($out.status -ge 200 -and $out.status -lt 300)
        if (-not $out.ok -and $null -ne $out.data -and $out.data.PSObject.Properties['error']) { $out.error = [string]$out.data.error }
    } catch {
        $out.error = $_.Exception.Message
    }
    $sw.Stop()
    $out.ms = [math]::Round($sw.Elapsed.TotalMilliseconds, 1)
    return $out
}

function Get-S1BaseUrl {
    param([Parameter(Mandatory)][string]$HostName, [Parameter(Mandatory)][int]$Port)
    $h = $HostName
    if ($h.Contains(':') -and -not $h.StartsWith('[')) { $h = "[$h]" }
    return ('http://{0}:{1}' -f $h, $Port)
}

# ---------------------------------------------------------------------------------------------------------------
# Wake-on-LAN

function New-S1MagicPacket {
    param([Parameter(Mandatory)][string]$Mac)
    $macBytes = ConvertTo-S1MacBytes $Mac
    $packet = New-Object byte[] 102
    for ($i = 0; $i -lt 6; $i++) { $packet[$i] = 0xFF }
    for ($r = 0; $r -lt 16; $r++) { [Array]::Copy($macBytes, 0, $packet, 6 + $r * 6, 6) }
    return , $packet
}

function Send-S1WakeOnLan {
    <# Sends a magic packet by UDP broadcast. Only reaches a PC on the same LAN (or through a router that forwards
       directed broadcasts); see docs/setup.md for waking over the internet. #>
    param(
        [Parameter(Mandatory)][string]$Mac,
        [string]$Broadcast = '255.255.255.255',
        [int]$Port = 9
    )
    $packet = New-S1MagicPacket $Mac
    $udp = New-Object System.Net.Sockets.UdpClient
    try {
        $udp.EnableBroadcast = $true
        [void]$udp.Send($packet, $packet.Length, $Broadcast, $Port)
    } finally { $udp.Close() }
}

# ---------------------------------------------------------------------------------------------------------------
# State file (read by the tray) and log

function Get-S1DataDir {
    if ($env:ProgramData) { $d = Join-Path $env:ProgramData 'bambu-s1-link' }
    elseif ($env:LOCALAPPDATA) { $d = Join-Path $env:LOCALAPPDATA 'bambu-s1-link' }
    else { $d = Join-Path ([System.IO.Path]::GetTempPath()) 'bambu-s1-link' }
    if (-not (Test-Path -LiteralPath $d)) { [void](New-Item -ItemType Directory -Path $d -Force) }
    return $d
}

function Write-S1State {
    <# Writes the state as JSON, atomically (temp file plus rename), so the tray never reads half a file. #>
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)]$State)
    $tmp = "$Path.tmp"
    $State | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $tmp -Encoding UTF8
    Move-Item -LiteralPath $tmp -Destination $Path -Force
}

function Read-S1State {
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    try { return (Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json) } catch { return $null }
}

function Write-S1Log {
    param([string]$Path, [Parameter(Mandatory)][string]$Message, [ValidateSet('INFO', 'WARN', 'ERROR')][string]$Level = 'INFO')
    $line = '{0} {1} {2}' -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'), $Level, $Message
    if ($Path) { try { Add-Content -LiteralPath $Path -Value $line -Encoding UTF8 } catch { Write-Verbose 'log write failed' } }
    $color = 'Gray'
    if ($Level -eq 'WARN') { $color = 'Yellow' } elseif ($Level -eq 'ERROR') { $color = 'Red' }
    Write-Host $line -ForegroundColor $color
}

# ---------------------------------------------------------------------------------------------------------------
# Latency statistics (hotspot test and tray)

function Get-S1LatencyStats {
    <# Summary of a list of round trip times in ms ($null entries are drops). #>
    param([AllowEmptyCollection()][object[]]$Samples)
    $all = @($Samples)
    $ok = @($all | Where-Object { $null -ne $_ } | ForEach-Object { [double]$_ } | Sort-Object)
    $drops = $all.Count - $ok.Count
    $longest = 0; $run = 0
    foreach ($s in $all) { if ($null -eq $s) { $run++; if ($run -gt $longest) { $longest = $run } } else { $run = 0 } }
    $pct = {
        param($p)
        if ($ok.Count -eq 0) { return $null }
        $idx = [math]::Ceiling($p / 100.0 * $ok.Count) - 1
        if ($idx -lt 0) { $idx = 0 }
        return $ok[[int]$idx]
    }
    $avg = $null
    if ($ok.Count -gt 0) { $avg = [math]::Round((($ok | Measure-Object -Average).Average), 1) }
    $dropPct = 0
    if ($all.Count -gt 0) { $dropPct = [math]::Round(100.0 * $drops / $all.Count, 2) }
    $max = $null
    if ($ok.Count -gt 0) { $max = $ok[-1] }
    return [ordered]@{
        samples         = $all.Count
        drops           = $drops
        dropPercent     = $dropPct
        longestOutage   = $longest
        min             = $(if ($ok.Count -gt 0) { $ok[0] } else { $null })
        avg             = $avg
        p50             = (& $pct 50)
        p95             = (& $pct 95)
        max             = $max
    }
}

function Get-S1LatencyVerdict {
    <# Rough rule of thumb for USB/IP with a scanner (bulk transfers, chatty): see docs/test-plan.md. #>
    param([Parameter(Mandatory)]$Stats)
    if ($null -eq $Stats.p95) { return 'FAIL: no answers at all' }
    if ($Stats.dropPercent -gt 2 -or $Stats.longestOutage -ge 5) { return 'FAIL: too many drops for USB/IP' }
    if ($Stats.p95 -le 40) { return 'GOOD' }
    if ($Stats.p95 -le 80) { return 'OK: usable, expect slower scanning' }
    return 'POOR: USB/IP will likely time out'
}

Export-ModuleMember -Function *-S1*
