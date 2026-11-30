BeforeAll {
    $script:Root = Split-Path -Parent $PSScriptRoot
    Import-Module (Join-Path $script:Root 'src/common/S1Link.psm1') -Force
    $script:Token = 'test-token-0123456789abcdefghij'

    function New-TestConfig {
        $c = Get-S1DefaultConfig -Role Home
        $c.token = $script:Token
        $c.heartbeatTimeoutSec = 60
        return $c
    }
    function New-FakeActions {
        $log = New-Object System.Collections.ArrayList
        $a = @{
            Log         = $log
            Attach      = { param($h, $b) [void]$log.Add("attach $h $b"); @{ ok = $true; port = '1' } }.GetNewClosure()
            Detach      = { param($s) [void]$log.Add("detach $($s.busId)"); @{ ok = $true } }.GetNewClosure()
            AfterAttach = { param($s) [void]$log.Add('app') }.GetNewClosure()
            Probe       = { param($s) @{ scannerSeen = [bool]$s.attached; appRunning = $true; sunshineRunning = $true } }
        }
        return $a
    }
    function Invoke-Req {
        param($Method, $Path, $Body, $Auth = "Bearer $script:Token", $Remote = '100.100.1.2', $Config, $State, $Actions)
        Invoke-S1Request -Method $Method -Path $Path -Authorization $Auth -Body $Body -RemoteAddress $Remote `
            -Config $Config -State $State -Actions $Actions
    }
}

Describe 'Token' {
    It 'makes 43 character url-safe tokens that differ' {
        $a = New-S1Token; $b = New-S1Token
        $a.Length | Should -Be 43
        $a | Should -Match '^[A-Za-z0-9_-]+$'
        $a | Should -Not -Be $b
    }
    It 'accepts only the exact token' {
        Test-S1Token -Expected 'abc' -Presented 'abc' | Should -BeTrue
        Test-S1Token -Expected 'abc' -Presented 'abd' | Should -BeFalse
        Test-S1Token -Expected 'abc' -Presented 'abcd' | Should -BeFalse
        Test-S1Token -Expected 'abc' -Presented '' | Should -BeFalse
        Test-S1Token -Expected 'abc' -Presented $null | Should -BeFalse
    }
    It 'never matches an empty expected token' {
        Test-S1Token -Expected '' -Presented '' | Should -BeFalse
    }
    It 'parses bearer headers' {
        Get-S1BearerToken 'Bearer xyz' | Should -Be 'xyz'
        Get-S1BearerToken '  Bearer   xyz  ' | Should -Be 'xyz'
        Get-S1BearerToken 'Basic xyz' | Should -BeNullOrEmpty
        Get-S1BearerToken '' | Should -BeNullOrEmpty
    }
}

Describe 'Validation' {
    It 'accepts bus ids <id>' -TestCases @(@{ id = '1-2' }, @{ id = '3-1.4.2' }, @{ id = '10-11' }) {
        Test-S1BusId $id | Should -BeTrue
    }
    It 'rejects bus ids <id>' -TestCases @(@{ id = '' }, @{ id = '1' }, @{ id = '1-2;calc' }, @{ id = '1-2 -x' }, @{ id = '../1-2' }) {
        Test-S1BusId $id | Should -BeFalse
    }
    It 'checks vid:pid' {
        Test-S1VidPid '2bdf:0101' | Should -BeTrue
        Test-S1VidPid '2BDF:0101' | Should -BeTrue
        Test-S1VidPid '2bdf0101' | Should -BeFalse
        Test-S1VidPid 'zzzz:0101' | Should -BeFalse
    }
    It 'reads vid:pid from a Windows instance id' {
        ConvertFrom-S1InstanceId 'USB\VID_046D&PID_0825\ABC' | Should -Be '046d:0825'
        ConvertFrom-S1InstanceId 'PCI\VEN_8086' | Should -BeNullOrEmpty
    }
    It 'knows Tailscale addresses' {
        Test-S1TailscaleAddress '100.64.0.1' | Should -BeTrue
        Test-S1TailscaleAddress '100.127.255.254' | Should -BeTrue
        Test-S1TailscaleAddress '100.128.0.1' | Should -BeFalse
        Test-S1TailscaleAddress '192.168.1.5' | Should -BeFalse
        Test-S1TailscaleAddress 'fd7a:115c:a1e0::1' | Should -BeTrue
        Test-S1TailscaleAddress 'fd7a:115c:a1e1::1' | Should -BeFalse
        Test-S1TailscaleAddress '127.0.0.1' | Should -BeTrue
        Test-S1TailscaleAddress '::ffff:100.70.1.1' | Should -BeTrue
        Test-S1TailscaleAddress 'not-an-ip' | Should -BeFalse
    }
    It 'parses MAC addresses' {
        (ConvertTo-S1MacBytes 'aa:bb:cc:dd:ee:ff') -join ',' | Should -Be '170,187,204,221,238,255'
        (ConvertTo-S1MacBytes 'AA-BB-CC-DD-EE-FF').Length | Should -Be 6
        { ConvertTo-S1MacBytes 'aa:bb' } | Should -Throw
    }
    It 'builds a 102 byte magic packet' {
        $p = New-S1MagicPacket '01:02:03:04:05:06'
        $p.Length | Should -Be 102
        $p[0..5] | ForEach-Object { $_ | Should -Be 255 }
        $p[96..101] -join ',' | Should -Be '1,2,3,4,5,6'
    }
}

Describe 'Config' {
    BeforeEach { $script:Dir = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid()); New-Item -ItemType Directory $script:Dir | Out-Null }
    AfterEach { Remove-Item -Recurse -Force $script:Dir }

    It 'fills defaults and keeps given values' {
        $p = Join-Path $script:Dir 'home.json'
        @{ token = $script:Token; listenPort = 5000; _comment = 'x' } | ConvertTo-Json | Set-Content $p
        $c = Read-S1Config -Path $p -Role Home
        $c.listenPort | Should -Be 5000
        $c.heartbeatTimeoutSec | Should -Be 60
    }
    It 'rejects unknown keys' {
        $p = Join-Path $script:Dir 'home.json'
        @{ token = $script:Token; listnPort = 5000 } | ConvertTo-Json | Set-Content $p
        { Read-S1Config -Path $p -Role Home } | Should -Throw '*Unknown key*'
    }
    It 'rejects a short token' {
        $p = Join-Path $script:Dir 'home.json'
        @{ token = 'short' } | ConvertTo-Json | Set-Content $p
        { Read-S1Config -Path $p -Role Home } | Should -Throw '*token*'
    }
    It 'reads the token from a relative tokenFile' {
        Set-Content (Join-Path $script:Dir 'token.txt') "$script:Token`n"
        $p = Join-Path $script:Dir 'home.json'
        @{ tokenFile = 'token.txt' } | ConvertTo-Json | Set-Content $p
        (Read-S1Config -Path $p -Role Home).token | Should -Be $script:Token
    }
    It 'needs homeHost on the laptop and defaults moonlightHost to it' {
        $p = Join-Path $script:Dir 'laptop.json'
        @{ token = $script:Token } | ConvertTo-Json | Set-Content $p
        { Read-S1Config -Path $p -Role Laptop } | Should -Throw '*homeHost*'
        @{ token = $script:Token; homeHost = 'home-pc' } | ConvertTo-Json | Set-Content $p
        (Read-S1Config -Path $p -Role Laptop).moonlightHost | Should -Be 'home-pc'
    }
    It 'checks the wake settings' {
        $p = Join-Path $script:Dir 'laptop.json'
        @{ token = $script:Token; homeHost = 'h'; wakeMethod = 'broadcast' } | ConvertTo-Json | Set-Content $p
        { Read-S1Config -Path $p -Role Laptop } | Should -Throw '*wakeMac*'
        @{ token = $script:Token; homeHost = 'h'; wakeMethod = 'carrier-pigeon' } | ConvertTo-Json | Set-Content $p
        { Read-S1Config -Path $p -Role Laptop } | Should -Throw '*wakeMethod*'
    }
    It 'says which setting is wrong: <name>' -TestCases @(
        @{ name = 'listenPort'; role = 'Home'; value = 70000; match = '*listenPort*1 to 65535*' }
        @{ name = 'listenPort'; role = 'Home'; value = 'abc'; match = '*listenPort*whole number*' }
        @{ name = 'heartbeatTimeoutSec'; role = 'Home'; value = 0; match = '*heartbeatTimeoutSec*' }
        @{ name = 'listenAddress'; role = 'Home'; value = 'tailscale'; match = '*listenAddress*auto or an IP*' }
        @{ name = 'launchApp'; role = 'Home'; value = 'yes'; match = '*launchApp*true or false*' }
        @{ name = 'homePort'; role = 'Laptop'; value = 0; match = '*homePort*' }
        @{ name = 'heartbeatSec'; role = 'Laptop'; value = 45; match = '*heartbeatSec*1 to 20*' }
        @{ name = 'homeHost'; role = 'Laptop'; value = 'http://home-pc:47321'; match = '*homeHost*without http*' }
        @{ name = 'wakeMac'; role = 'Laptop'; value = 'not-a-mac'; match = '*wakeMac*AA:BB*' }
        @{ name = 'startMoonlight'; role = 'Laptop'; value = 1; match = '*startMoonlight*true or false*' }
    ) {
        $p = Join-Path $script:Dir 'c.json'
        $h = @{ token = $script:Token; homeHost = 'home-pc' }
        if ($role -eq 'Home') { $h.Remove('homeHost') }
        $h[$name] = $value
        $h | ConvertTo-Json | Set-Content $p
        { Read-S1Config -Path $p -Role $role } | Should -Throw $match
    }
    It 'accepts numbers written as text and turns them into numbers' {
        $p = Join-Path $script:Dir 'home.json'
        @{ token = $script:Token; listenPort = '5001' } | ConvertTo-Json | Set-Content $p
        $c = Read-S1Config -Path $p -Role Home
        $c.listenPort | Should -Be 5001
        $c.listenPort | Should -BeOfType [int]
    }
    It 'needs a MAC or a command for a wake over ssh' {
        $p = Join-Path $script:Dir 'laptop.json'
        @{ token = $script:Token; homeHost = 'h'; wakeMethod = 'ssh'; wakeSshHost = 'pi' } | ConvertTo-Json | Set-Content $p
        { Read-S1Config -Path $p -Role Laptop } | Should -Throw '*needs wakeMac*'
        @{ token = $script:Token; homeHost = 'h'; wakeMethod = 'ssh'; wakeSshHost = 'pi'; wakeSshCommand = 'wake-the-pc' } | ConvertTo-Json | Set-Content $p
        { Read-S1Config -Path $p -Role Laptop } | Should -Not -Throw
        @{ token = $script:Token; homeHost = 'h'; wakeMethod = 'ssh'; wakeSshHost = '-oProxyCommand=x'; wakeMac = 'aa:bb:cc:dd:ee:ff' } | ConvertTo-Json | Set-Content $p
        { Read-S1Config -Path $p -Role Laptop } | Should -Throw '*dash*'
    }
    It 'explains an empty file and a file that is not an object' {
        $p = Join-Path $script:Dir 'home.json'
        Set-Content $p ''
        { Read-S1Config -Path $p -Role Home } | Should -Throw '*empty*'
        Set-Content $p '[1, 2]'
        { Read-S1Config -Path $p -Role Home } | Should -Throw '*one JSON object*'
        Set-Content $p '{ "token": '
        { Read-S1Config -Path $p -Role Home } | Should -Throw '*not valid JSON*'
    }
    It 'accepts the shipped example configs (with a token filled in)' {
        foreach ($pair in @(@('home.example.json', 'Home'), @('laptop.example.json', 'Laptop'))) {
            $src = Join-Path $script:Root "config/$($pair[0])"
            if (-not (Test-Path $src)) { continue }
            $j = Get-Content $src -Raw | ConvertFrom-Json
            $j.token = $script:Token
            $p = Join-Path $script:Dir $pair[0]
            $j | ConvertTo-Json -Depth 5 | Set-Content $p
            { Read-S1Config -Path $p -Role $pair[1] } | Should -Not -Throw
        }
    }
}

Describe 'Invoke-S1Request' {
    BeforeEach {
        $script:Cfg = New-TestConfig
        $script:St = New-S1State
        $script:Act = New-FakeActions
    }

    It 'refuses a wrong token with 401 and does not touch state' {
        $r = Invoke-Req GET /v1/ping -Auth 'Bearer nope' -Config $Cfg -State $St -Actions $Act
        $r.status | Should -Be 401
        $St.lastSeen | Should -BeNullOrEmpty
    }
    It 'refuses a missing token' {
        (Invoke-Req GET /v1/ping -Auth $null -Config $Cfg -State $St -Actions $Act).status | Should -Be 401
    }
    It 'refuses non-Tailscale sources unless allowed' {
        (Invoke-Req GET /v1/ping -Remote '192.168.1.9' -Config $Cfg -State $St -Actions $Act).status | Should -Be 403
        $Cfg.allowNonTailscale = $true
        (Invoke-Req GET /v1/ping -Remote '192.168.1.9' -Config $Cfg -State $St -Actions $Act).status | Should -Be 200
    }
    It 'answers ping and records lastSeen' {
        $r = Invoke-Req GET /v1/ping -Config $Cfg -State $St -Actions $Act
        $r.status | Should -Be 200
        $r.body.ok | Should -BeTrue
        $St.lastSeen | Should -Not -BeNullOrEmpty
    }
    It 'returns 404 for unknown routes' {
        (Invoke-Req GET /v1/nope -Config $Cfg -State $St -Actions $Act).status | Should -Be 404
        (Invoke-Req GET /v1/attach -Config $Cfg -State $St -Actions $Act).status | Should -Be 404
    }
    It 'attaches to the requesting address, launches the app and reports status' {
        $r = Invoke-Req POST /v1/attach -Body '{"busId":"1-2","vidPid":"2BDF:0101"}' -Config $Cfg -State $St -Actions $Act
        $r.status | Should -Be 200
        $r.body.attached | Should -BeTrue
        $r.body.scannerSeen | Should -BeTrue
        $St.remoteHost | Should -Be '100.100.1.2'
        $St.vidPid | Should -Be '2bdf:0101'
        $Act.Log -join '|' | Should -Be 'attach 100.100.1.2 1-2|app'
    }
    It 'ignores a host in the body' {
        Invoke-Req POST /v1/attach -Body '{"busId":"1-2","host":"evil.example"}' -Config $Cfg -State $St -Actions $Act | Out-Null
        $St.remoteHost | Should -Be '100.100.1.2'
    }
    It 'is idempotent for the same device' {
        Invoke-Req POST /v1/attach -Body '{"busId":"1-2"}' -Config $Cfg -State $St -Actions $Act | Out-Null
        Invoke-Req POST /v1/attach -Body '{"busId":"1-2"}' -Config $Cfg -State $St -Actions $Act | Out-Null
        @($Act.Log | Where-Object { $_ -like 'attach*' }).Count | Should -Be 1
    }
    It 'detaches the old device before attaching another' {
        Invoke-Req POST /v1/attach -Body '{"busId":"1-2"}' -Config $Cfg -State $St -Actions $Act | Out-Null
        Invoke-Req POST /v1/attach -Body '{"busId":"1-3"}' -Config $Cfg -State $St -Actions $Act | Out-Null
        $Act.Log -join '|' | Should -Be 'attach 100.100.1.2 1-2|app|detach 1-2|attach 100.100.1.2 1-3|app'
    }
    It 'rejects bad bodies with 400' -TestCases @(
        @{ body = '' }, @{ body = 'not json' }, @{ body = '{}' }, @{ body = '{"busId":"1-2 & calc"}' },
        @{ body = '{"busId":"1-2","vidPid":"x"}' }
    ) {
        (Invoke-Req POST /v1/attach -Body $body -Config $Cfg -State $St -Actions $Act).status | Should -Be 400
        $Act.Log.Count | Should -Be 0
    }
    It 'reports an attach failure as 502 with the error' {
        $Act.Attach = { param($h, $b) @{ ok = $false; error = 'device busy' } }
        $r = Invoke-Req POST /v1/attach -Body '{"busId":"1-2"}' -Config $Cfg -State $St -Actions $Act
        $r.status | Should -Be 502
        $r.body.error | Should -Match 'device busy'
        $St.attached | Should -BeFalse
    }
    It 'detaches on request and is fine when nothing is attached' {
        (Invoke-Req POST /v1/detach -Config $Cfg -State $St -Actions $Act).status | Should -Be 200
        Invoke-Req POST /v1/attach -Body '{"busId":"1-2"}' -Config $Cfg -State $St -Actions $Act | Out-Null
        $r = Invoke-Req POST /v1/detach -Config $Cfg -State $St -Actions $Act
        $r.body.attached | Should -BeFalse
        $St.busId | Should -BeNullOrEmpty
    }
}

Describe 'Invoke-S1Watchdog' {
    It 'detaches after the heartbeat timeout and not before' {
        $cfg = New-TestConfig; $st = New-S1State; $act = New-FakeActions
        Invoke-Req POST /v1/attach -Body '{"busId":"1-2"}' -Config $cfg -State $st -Actions $act | Out-Null
        $seen = [datetime]::Parse($st.lastSeen, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
        Invoke-S1Watchdog -Config $cfg -State $st -Actions $act -Now $seen.AddSeconds(30) | Should -BeFalse
        $st.attached | Should -BeTrue
        Invoke-S1Watchdog -Config $cfg -State $st -Actions $act -Now $seen.AddSeconds(61) | Should -BeTrue
        $st.attached | Should -BeFalse
        $st.lastError | Should -Match 'silent'
    }
    It 'does nothing when not attached' {
        Invoke-S1Watchdog -Config (New-TestConfig) -State (New-S1State) -Actions (New-FakeActions) | Should -BeFalse
    }
    It 'tries a failed detach again after 30 s, not on every tick' {
        $cfg = New-TestConfig; $st = New-S1State; $act = New-FakeActions
        Invoke-Req POST /v1/attach -Body '{"busId":"1-2"}' -Config $cfg -State $st -Actions $act | Out-Null
        $tries = New-Object System.Collections.ArrayList
        $act.Detach = { param($s) [void]$tries.Add('x'); @{ ok = ($tries.Count -ge 2); error = 'busy' } }.GetNewClosure()
        $t0 = [datetime]::Parse($st.lastSeen, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime().AddSeconds(61)
        Invoke-S1Watchdog -Config $cfg -State $st -Actions $act -Now $t0 | Should -BeFalse
        $st.lastError | Should -Match 'watchdog detach failed: busy'
        Invoke-S1Watchdog -Config $cfg -State $st -Actions $act -Now $t0.AddSeconds(1) | Should -BeFalse
        Invoke-S1Watchdog -Config $cfg -State $st -Actions $act -Now $t0.AddSeconds(29) | Should -BeFalse
        $tries.Count | Should -Be 1
        Invoke-S1Watchdog -Config $cfg -State $st -Actions $act -Now $t0.AddSeconds(30) | Should -BeTrue
        $tries.Count | Should -Be 2
        $st.attached | Should -BeFalse
        $st.detachRetryAt | Should -BeNullOrEmpty
    }
}

Describe 'Latency statistics' {
    It 'summarises samples with drops' {
        $s = Get-S1LatencyStats @(10, 20, $null, $null, 30, 40, 50, $null, 60, 70, 80)
        $s.samples | Should -Be 11
        $s.drops | Should -Be 3
        $s.longestOutage | Should -Be 2
        $s.min | Should -Be 10
        $s.max | Should -Be 80
        $s.p50 | Should -Be 40
    }
    It 'handles no answers at all' {
        $s = Get-S1LatencyStats @($null, $null)
        $s.p95 | Should -BeNullOrEmpty
        Get-S1LatencyVerdict $s | Should -Match '^FAIL'
    }
    It 'gives verdicts' {
        Get-S1LatencyVerdict (Get-S1LatencyStats @(10, 12, 15, 20)) | Should -Be 'GOOD'
        Get-S1LatencyVerdict (Get-S1LatencyStats @(60, 70, 75, 78)) | Should -Match '^OK'
        Get-S1LatencyVerdict (Get-S1LatencyStats @(150, 160, 170, 200)) | Should -Match '^POOR'
    }
}

Describe 'State file' {
    It 'round trips' {
        $p = Join-Path ([IO.Path]::GetTempPath()) "s1state-$([guid]::NewGuid()).json"
        try {
            Write-S1State -Path $p -State @{ attached = $true; latencyMs = 12.5 }
            $r = Read-S1State -Path $p
            $r.attached | Should -BeTrue
            $r.latencyMs | Should -Be 12.5
        } finally { Remove-Item $p -ErrorAction SilentlyContinue }
    }
    It 'returns null for a missing file' {
        Read-S1State -Path '/nonexistent/s1.json' | Should -BeNullOrEmpty
    }
}

Describe 'HTTP round trip on loopback' {
    BeforeAll {
        $listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
        $listener.Start(); $script:Port = $listener.LocalEndpoint.Port; $listener.Stop()
        $script:Work = Join-Path ([IO.Path]::GetTempPath()) "s1srv-$([guid]::NewGuid())"
        New-Item -ItemType Directory $script:Work | Out-Null
        $script:StopFile = Join-Path $script:Work 'stop'
        $script:CallLog = Join-Path $script:Work 'calls.log'
        $script:Job = Start-Job -ArgumentList (Join-Path $script:Root 'src/common/S1Link.psm1'), $script:Port, $script:Token, $script:StopFile, $script:CallLog -ScriptBlock {
            param($mod, $port, $token, $stop, $calls)
            Import-Module $mod
            $cfg = Get-S1DefaultConfig -Role Home
            $cfg.token = $token
            $cfg.heartbeatTimeoutSec = 3
            $st = New-S1State
            $act = @{
                Attach = { param($h, $b) Add-Content $calls "attach $h $b"; @{ ok = $true; port = '1' } }.GetNewClosure()
                Detach = { param($s) Add-Content $calls "detach $($s.busId)"; @{ ok = $true } }.GetNewClosure()
            }
            Start-S1Server -Address '127.0.0.1' -Port $port -Config $cfg -State $st -Actions $act -StopFile $stop
        }
        $script:Base = Get-S1BaseUrl -HostName '127.0.0.1' -Port $script:Port
        $deadline = (Get-Date).AddSeconds(20)
        do {
            $r = Invoke-S1Signal -BaseUrl $script:Base -Token $script:Token -Path '/v1/ping' -TimeoutSec 2
            if ($r.ok) { break }
            Start-Sleep -Milliseconds 200
        } while ((Get-Date) -lt $deadline)
    }
    AfterAll {
        Set-Content $script:StopFile 'x'
        Wait-Job $script:Job -Timeout 10 | Out-Null
        Receive-Job $script:Job -ErrorAction SilentlyContinue | Out-Null
        Remove-Job $script:Job -Force
        Remove-Item -Recurse -Force $script:Work
    }

    It 'answers ping with the right token' {
        $r = Invoke-S1Signal -BaseUrl $script:Base -Token $script:Token -Path '/v1/ping'
        $r.ok | Should -BeTrue
        $r.status | Should -Be 200
        $r.data.version | Should -Be (Get-S1Version)
        $r.ms | Should -BeGreaterThan 0
    }
    It 'returns 401 for a wrong token' {
        $r = Invoke-S1Signal -BaseUrl $script:Base -Token 'wrong-token-wrong-token-wrong' -Path '/v1/ping'
        $r.ok | Should -BeFalse
        $r.status | Should -Be 401
    }
    It 'attaches with the loopback address as USB/IP host, then the watchdog detaches when silent' {
        $r = Invoke-S1Signal -BaseUrl $script:Base -Token $script:Token -Method POST -Path '/v1/attach' -Body @{ busId = '2-1' }
        $r.status | Should -Be 200
        $r.data.attached | Should -BeTrue
        Get-Content $script:CallLog | Should -Contain 'attach 127.0.0.1 2-1'
        Start-Sleep -Seconds 5
        Get-Content $script:CallLog | Should -Contain 'detach 2-1'
    }
    It 'refuses a body over 8 KB with 413' {
        $r = Invoke-S1Signal -BaseUrl $script:Base -Token $script:Token -Method POST -Path '/v1/attach' -Body @{ busId = '1-1'; pad = ('x' * 9000) }
        $r.status | Should -Be 413
    }
    It 'checks the token before it reads the body' {
        $r = Invoke-S1Signal -BaseUrl $script:Base -Token 'wrong-token-wrong-token-wrong' -Method POST -Path '/v1/attach' -Body @{ busId = '1-1'; pad = ('x' * 9000) }
        $r.status | Should -Be 401
    }
    It 'does not send the request (and the token) through a proxy from the environment' {
        # A fresh process: .NET reads the proxy variables once. Port 1 has no proxy, so a proxied request fails.
        $child = Join-Path $script:Work 'ping.ps1'
        Set-Content -LiteralPath $child -Value 'param($Module, $Base, $Token) Import-Module $Module; (Invoke-S1Signal -BaseUrl $Base -Token $Token -Path /v1/ping -TimeoutSec 5).status'
        $old = $env:http_proxy, $env:HTTP_PROXY, $env:no_proxy, $env:NO_PROXY
        $env:http_proxy = 'http://127.0.0.1:1'; $env:HTTP_PROXY = 'http://127.0.0.1:1'; $env:no_proxy = ''; $env:NO_PROXY = ''
        try {
            $status = & (Get-Process -Id $PID).Path -NoProfile -NonInteractive -File $child (Join-Path $script:Root 'src/common/S1Link.psm1') $script:Base $script:Token
        } finally { $env:http_proxy, $env:HTTP_PROXY, $env:no_proxy, $env:NO_PROXY = $old }
        "$status" | Should -Be '200'
    }
    It 'reports an unreachable server as status 0 without throwing' {
        $r = Invoke-S1Signal -BaseUrl 'http://127.0.0.1:1' -Token $script:Token -Path '/v1/ping' -TimeoutSec 2
        $r.ok | Should -BeFalse
        $r.status | Should -Be 0
        $r.error | Should -Not -BeNullOrEmpty
    }
    It 'works with curl too (what the Linux launcher uses)' -Skip:($env:OS -eq 'Windows_NT' -or -not (Get-Command curl -CommandType Application -ErrorAction SilentlyContinue)) {
        $out = & curl -s -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $script:Token" "$script:Base/v1/status"
        $out | Should -Be '200'
        $out = & curl -s -o /dev/null -w '%{http_code}' "$script:Base/v1/status"
        $out | Should -Be '401'
    }
}
