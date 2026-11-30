BeforeAll {
    $script:Root = Split-Path -Parent $PSScriptRoot
    Import-Module (Join-Path $script:Root 'src/common/S1Link.psm1') -Force
    Import-Module (Join-Path $script:Root 'src/home/S1Link.Home.psm1') -Force
    # usbip-win2 0.9.8 (userspace/usbip/port.cpp in vadimgrn/usbip-win2); 0.9.7 has no serial and mode lines.
    $script:WinSample = @'
Imported USB devices
====================
Port 01: device in use at High Speed(480Mbps)
         unknown vendor : unknown product (2bdf:0101)
           -> usbip://100.64.0.5:3240/1-2
           -> remote bus/dev: 001/002
           -> serial: 
           -> mode: zero-copy
'@
    $script:WinSampleIPv6 = @'
Port 02: device in use at Super Speed(5000Mbps)
         Vendor : Scanner (2bdf:0101)
           -> usbip://fd7a:115c:a1e0::5:3240/1-2
           -> remote bus/dev: 001/002
'@
    $script:LinuxSample = @'
Imported USB devices
====================
Port 00: <Port in Use> at Full Speed(12Mbps)
       Logitech Inc. : Unifying Receiver (046d:c52b)
       7-1 -> usbip://192.168.1.10:3240/3-4.2
           -> remote bus/dev 003/005
Port 01: <Port in Use> at High Speed(480Mbps)
       Vendor : Scanner (2BDF:0101)
       8-1 -> usbip://[fd7a:115c:a1e0::5]:3240/1-2
'@
    function New-HomeCfg {
        $c = Get-S1DefaultConfig -Role Home
        $c.token = 'test-token-0123456789abcdefghij'
        return $c
    }
}

Describe 'ConvertFrom-S1UsbipPort' {
    It 'parses usbip-win2 style output' {
        $e = @(ConvertFrom-S1UsbipPort $script:WinSample)
        $e.Count | Should -Be 1
        $e[0].port | Should -Be 1
        $e[0].remoteHost | Should -Be '100.64.0.5'
        $e[0].remotePort | Should -Be 3240
        $e[0].busId | Should -Be '1-2'
        $e[0].vidPid | Should -Be '2bdf:0101'
    }
    It 'parses Linux style output with two ports and IPv6' {
        $e = @(ConvertFrom-S1UsbipPort $script:LinuxSample)
        $e.Count | Should -Be 2
        $e[0].busId | Should -Be '3-4.2'
        $e[1].remoteHost | Should -Be 'fd7a:115c:a1e0::5'
        $e[1].vidPid | Should -Be '2bdf:0101'
    }
    It 'reads an IPv6 host that usbip-win2 prints without brackets' {
        $e = @(ConvertFrom-S1UsbipPort $script:WinSampleIPv6)
        $e[0].port | Should -Be 2
        $e[0].remoteHost | Should -Be 'fd7a:115c:a1e0::5'
        $e[0].remotePort | Should -Be 3240
        $e[0].busId | Should -Be '1-2'
    }
    It 'handles CRLF and lower case' {
        $e = @(ConvertFrom-S1UsbipPort ("port 03: <port in use>`r`n  x -> USBIP://h.example:3240/2-1`r`n"))
        $e[0].port | Should -Be 3
        $e[0].busId | Should -Be '2-1'
    }
    It 'returns nothing for no devices, empty or garbage' {
        @(ConvertFrom-S1UsbipPort "Imported USB devices`n====================`n").Count | Should -Be 0
        @(ConvertFrom-S1UsbipPort '').Count | Should -Be 0
        @(ConvertFrom-S1UsbipPort $null).Count | Should -Be 0
        @(ConvertFrom-S1UsbipPort 'error: something').Count | Should -Be 0
    }
}

Describe 'Find-S1UsbipPort' {
    It 'matches host and bus id' {
        $e = ConvertFrom-S1UsbipPort $script:LinuxSample
        Find-S1UsbipPort -Entries $e -RemoteHost '192.168.1.10' -BusId '3-4.2' | Should -Be 0
        Find-S1UsbipPort -Entries $e -RemoteHost 'fd7a:115c:a1e0::5' -BusId '1-2' | Should -Be 1
    }
    It 'does not guess on a mismatch or with no criteria' {
        $e = ConvertFrom-S1UsbipPort $script:WinSample
        Find-S1UsbipPort -Entries $e -RemoteHost '100.64.0.9' -BusId '1-2' | Should -BeNullOrEmpty
        Find-S1UsbipPort -Entries $e | Should -BeNullOrEmpty
        Find-S1UsbipPort -Entries @() -RemoteHost 'x' -BusId '1-2' | Should -BeNullOrEmpty
    }
}

Describe 'usbip wrapper with a fake usbip' {
    BeforeAll {
        # tests/fakes/usbip-fake.sh (or .cmd on Windows) behaves like usbip.exe of usbip-win2; see its header.
        $script:Dir = Join-Path ([System.IO.Path]::GetTempPath()) ("s1home-" + [guid]::NewGuid())
        New-Item -ItemType Directory -Path $script:Dir | Out-Null
        $fakeName = 'usbip-fake.sh'
        if ($env:OS -eq 'Windows_NT') { $fakeName = 'usbip-fake.cmd' }
        $script:Fake = Join-Path (Join-Path $PSScriptRoot 'fakes') $fakeName
        $script:Calls = Join-Path $script:Dir 'calls.txt'
        $script:AttachedFile = Join-Path $script:Dir 'attached'
        $env:S1_FAKE_DIR = $script:Dir
        Set-Content -LiteralPath (Join-Path $script:Dir 'port.txt') -Value $script:WinSample
        Set-Content -LiteralPath $script:Calls -Value ''
    }
    BeforeEach { Clear-S1Released }
    AfterAll { Remove-Item Env:S1_FAKE_DIR -ErrorAction SilentlyContinue; Remove-Item -Recurse -Force $script:Dir -ErrorAction SilentlyContinue }

    It 'attaches with an argument array and finds the port' {
        $r = Invoke-S1UsbipAttach -UsbipPath $script:Fake -RemoteHost '100.64.0.5' -BusId '1-2'
        $r.ok | Should -BeTrue
        $r.port | Should -Be 1
        (Get-Content $script:Calls) | Should -Contain 'attach -r 100.64.0.5 -b 1-2'
    }
    It 'detaches by port' {
        (Invoke-S1UsbipDetach -UsbipPath $script:Fake -Port 1).ok | Should -BeTrue
        (Get-Content $script:Calls) | Should -Contain 'detach -p 1'
    }
    It 'looks the port up instead of trusting a remembered one, and stops the driver retries' {
        [void](Invoke-S1UsbipAttach -UsbipPath $script:Fake -RemoteHost '100.64.0.5' -BusId '1-2')
        Clear-Content $script:Calls
        (Invoke-S1UsbipDetach -UsbipPath $script:Fake -Port 7 -RemoteHost '100.64.0.5' -BusId '1-2').ok | Should -BeTrue
        $calls = Get-Content $script:Calls
        $calls | Should -Contain 'detach -p 1'
        $calls | Should -Not -Contain 'detach -p 7'
        $calls[-1] | Should -Be 'attach -r 100.64.0.5 -b 1-2 --stop'
    }
    It 'counts a device the driver already dropped as detached (usbip-win2 unplugs it when the link dies)' {
        Clear-Content $script:Calls
        $r = Invoke-S1UsbipDetach -UsbipPath $script:Fake -Port 1 -RemoteHost '100.64.0.5' -BusId '1-2'
        $r.ok | Should -BeTrue
        $calls = Get-Content $script:Calls
        $calls | Should -Not -Contain 'detach -p 1'
        $calls | Should -Contain 'attach -r 100.64.0.5 -b 1-2 --stop'
    }
    It 'is done when the device vanishes between the lookup and the detach' {
        [void](Invoke-S1UsbipAttach -UsbipPath $script:Fake -RemoteHost '100.64.0.5' -BusId '1-2')
        $env:RACE = '1'
        try { $r = Invoke-S1UsbipDetach -UsbipPath $script:Fake -RemoteHost '100.64.0.5' -BusId '1-2' } finally { Remove-Item Env:RACE }
        $r.ok | Should -BeTrue
    }
    It 'reports a detach that fails while the device is still there' {
        [void](Invoke-S1UsbipAttach -UsbipPath $script:Fake -RemoteHost '100.64.0.5' -BusId '1-2')
        $env:STUCK = '1'
        try { $r = Invoke-S1UsbipDetach -UsbipPath $script:Fake -Port 1 -RemoteHost '100.64.0.5' -BusId '1-2' } finally { Remove-Item Env:STUCK }
        $r.ok | Should -BeFalse
        $r.error | Should -Match 'busy'
        (Invoke-S1UsbipDetach -UsbipPath $script:Fake -RemoteHost '100.64.0.5' -BusId '1-2').ok | Should -BeTrue
    }
    It 'tries again when the first detach fails, until the device is really gone' {
        [void](Invoke-S1UsbipAttach -UsbipPath $script:Fake -RemoteHost '100.64.0.5' -BusId '1-2')
        Set-Content -LiteralPath (Join-Path $script:Dir 'failonce') -Value 'x'
        Clear-Content $script:Calls
        $r = Invoke-S1UsbipDetach -UsbipPath $script:Fake -RemoteHost '100.64.0.5' -BusId '1-2' -SettleMs 10
        $r.ok | Should -BeTrue
        @(Get-Content $script:Calls | Where-Object { $_ -eq 'detach -p 1' }).Count | Should -Be 2
        Test-Path -LiteralPath $script:AttachedFile | Should -BeFalse
    }
    It 'cancels the driver retries twice, because the driver may schedule them just after the first cancel' {
        Clear-Content $script:Calls
        [void](Invoke-S1UsbipDetach -UsbipPath $script:Fake -RemoteHost '100.64.0.5' -BusId '1-2' -SettleMs 10)
        @(Get-Content $script:Calls | Where-Object { $_ -eq 'attach -r 100.64.0.5 -b 1-2 --stop' }).Count | Should -Be 2
    }
    It 'detaches a device the driver brought back by itself after the service let it go' {
        $c = New-HomeCfg; $c.usbipPath = $script:Fake
        $t0 = [datetime]::UtcNow
        Register-S1Released -RemoteHost '100.64.0.5' -BusId '1-2' -Now $t0
        $st = New-S1State
        Clear-Content $script:Calls
        Invoke-S1ReleasedCheck -Config $c -State $st -Now $t0.AddSeconds(5) | Should -BeFalse
        @(Get-Content $script:Calls | Where-Object { $_ }).Count | Should -Be 0 -Because 'not due yet'
        Invoke-S1ReleasedCheck -Config $c -State $st -Now $t0.AddSeconds(10) | Should -BeFalse
        (Get-Content $script:Calls) | Should -Contain 'attach -r 100.64.0.5 -b 1-2 --stop'
        Set-Content -LiteralPath $script:AttachedFile -Value ''      # the driver's own retry got through
        Invoke-S1ReleasedCheck -Config $c -State $st -Now $t0.AddSeconds(35) | Should -BeTrue
        Test-Path -LiteralPath $script:AttachedFile | Should -BeFalse
        Set-Content -LiteralPath $script:AttachedFile -Value ''
        Invoke-S1ReleasedCheck -Config $c -State $st -Now $t0.AddSeconds(91) | Should -BeFalse -Because 'the watch is over'
        Get-S1Released | Should -BeNullOrEmpty
        [void](Invoke-S1UsbipDetach -UsbipPath $script:Fake -RemoteHost '100.64.0.5' -BusId '1-2' -SettleMs 0)
    }
    It 'stops watching when the same device is attached on purpose again' {
        $c = New-HomeCfg; $c.usbipPath = $script:Fake
        $t0 = [datetime]::UtcNow
        Register-S1Released -RemoteHost '100.64.0.5' -BusId '1-2' -Now $t0
        $st = New-S1State; $st.attached = $true; $st.busId = '1-2'; $st.remoteHost = '100.64.0.5'
        Set-Content -LiteralPath $script:AttachedFile -Value ''
        Invoke-S1ReleasedCheck -Config $c -State $st -Now $t0.AddSeconds(20) | Should -BeFalse
        Test-Path -LiteralPath $script:AttachedFile | Should -BeTrue
        Get-S1Released | Should -BeNullOrEmpty
        [void](Invoke-S1UsbipDetach -UsbipPath $script:Fake -RemoteHost '100.64.0.5' -BusId '1-2' -SettleMs 0)
    }
    It 'the service actions watch a device after a detach and after a failed attach' {
        $c = New-HomeCfg; $c.usbipPath = $script:Fake
        $a = New-S1HomeActions -Config $c
        (& $a.Attach '100.64.0.5' '1-2').ok | Should -BeTrue
        Get-S1Released | Should -BeNullOrEmpty
        $st = New-S1State; $st.attached = $true; $st.busId = '1-2'; $st.remoteHost = '100.64.0.5'; $st.port = 1
        (& $a.Detach $st).ok | Should -BeTrue
        (Get-S1Released).busId | Should -Be '1-2'
        Clear-S1Released
        $env:FAIL = '1'
        try { (& $a.Attach '100.64.0.9' '3-1').ok | Should -BeFalse } finally { Remove-Item Env:FAIL }
        (Get-S1Released).remoteHost | Should -Be '100.64.0.9'
    }
    It 'falls back to the remembered port when usbip port fails' {
        [void](Invoke-S1UsbipAttach -UsbipPath $script:Fake -RemoteHost '100.64.0.5' -BusId '1-2')
        Clear-Content $script:Calls
        $env:PORTFAIL = '1'
        try { $r = Invoke-S1UsbipDetach -UsbipPath $script:Fake -Port 1 -RemoteHost '100.64.0.5' -BusId '1-2' } finally { Remove-Item Env:PORTFAIL }
        $r.ok | Should -BeTrue
        (Get-Content $script:Calls) | Should -Contain 'detach -p 1'
    }
    It 'detaches by looking the port up, and succeeds when nothing is attached' {
        [void](Invoke-S1UsbipAttach -UsbipPath $script:Fake -RemoteHost '100.64.0.5' -BusId '1-2')
        (Invoke-S1UsbipDetach -UsbipPath $script:Fake -RemoteHost '100.64.0.5' -BusId '1-2').ok | Should -BeTrue
        (Invoke-S1UsbipDetach -UsbipPath $script:Fake -RemoteHost '100.64.0.5' -BusId '1-2').ok | Should -BeTrue
    }
    It 'reports the usbip error on a failed attach' {
        $env:FAIL = '1'
        try { $r = Invoke-S1UsbipAttach -UsbipPath $script:Fake -RemoteHost '100.64.0.5' -BusId '1-2' } finally { Remove-Item Env:FAIL }
        $r.ok | Should -BeFalse
        $r.error | Should -Match 'no device'
        # usbip-win2 would keep retrying a failed attach in the background: it must be told to stop.
        (Get-Content $script:Calls)[-1] | Should -Be 'attach -r 100.64.0.5 -b 1-2 --stop'
    }
    It 'rejects a bad bus id or host without running anything' {
        (Invoke-S1UsbipAttach -UsbipPath $script:Fake -RemoteHost '100.64.0.5' -BusId '1-2; calc').ok | Should -BeFalse
        (Invoke-S1UsbipAttach -UsbipPath $script:Fake -RemoteHost 'a b' -BusId '1-2').ok | Should -BeFalse
        (Invoke-S1UsbipAttach -UsbipPath $script:Fake -RemoteHost '-x' -BusId '1-2').ok | Should -BeFalse
    }
    It 'returns a clean error when usbip.exe is missing' {
        $r = Invoke-S1UsbipAttach -UsbipPath '/nonexistent/usbip' -RemoteHost '100.64.0.5' -BusId '1-2'
        $r.ok | Should -BeFalse
    }
}

Describe 'Tailscale address' {
    It 'takes the first IPv4' { ConvertFrom-S1TailscaleIp "100.101.102.103`n" | Should -Be '100.101.102.103' }
    It 'ignores noise' {
        ConvertFrom-S1TailscaleIp "Tailscale is stopped.`r`n" | Should -BeNullOrEmpty
        ConvertFrom-S1TailscaleIp '' | Should -BeNullOrEmpty
    }
    It 'uses a fixed listenAddress as is' {
        $c = New-HomeCfg; $c.listenAddress = '100.64.1.1'
        Resolve-S1ListenAddress -Config $c | Should -Be '100.64.1.1'
    }
    It 'gives up on auto after the wait' {
        $c = New-HomeCfg
        Mock -ModuleName S1Link.Home Get-S1TailscaleIPv4 { $null }
        { Resolve-S1ListenAddress -Config $c -WaitSec 1 } | Should -Throw '*Tailscale*'
    }
    It 'returns the address on auto when tailscale answers' {
        $c = New-HomeCfg
        Mock -ModuleName S1Link.Home Get-S1TailscaleIPv4 { '100.64.9.9' }
        Resolve-S1ListenAddress -Config $c | Should -Be '100.64.9.9'
    }
}

Describe 'App start decision' {
    It 'uses the configured app' {
        $c = New-HomeCfg; $c.appPath = 'C:\Scan\Scan.exe'; $c.appArgs = '--full'
        $t = Get-S1AppTarget -Config $c
        $t.path | Should -Be 'C:\Scan\Scan.exe'
        $t.processName | Should -Be 'Scan'
        $t.args | Should -Be '--full'
    }
    It 'uses the test app in test mode, a URI included' {
        $c = New-HomeCfg; $c.appPath = 'C:\Scan\Scan.exe'; $c.testMode = $true
        $t = Get-S1AppTarget -Config $c
        $t.path | Should -Be 'microsoft.windows.camera:'
        $t.processName | Should -Be 'WindowsCamera'
        $t.args | Should -Be ''
    }
    It 'starts when not running' {
        $c = New-HomeCfg; $c.appPath = 'C:\Scan\Scan.exe'
        Test-S1AppStartNeeded -Config $c -Target (Get-S1AppTarget -Config $c) -Running $false | Should -BeTrue
    }
    It 'does not start when running, disabled or nothing configured' {
        $c = New-HomeCfg; $c.appPath = 'C:\Scan\Scan.exe'
        Test-S1AppStartNeeded -Config $c -Target (Get-S1AppTarget -Config $c) -Running $true | Should -BeFalse
        $c.launchApp = $false
        Test-S1AppStartNeeded -Config $c -Target (Get-S1AppTarget -Config $c) -Running $false | Should -BeFalse
        $c2 = New-HomeCfg
        Test-S1AppStartNeeded -Config $c2 -Target (Get-S1AppTarget -Config $c2) -Running $false | Should -BeFalse
    }
}

Describe 'PnP matching and probe' {
    It 'matches VID and PID case-insensitively' {
        Test-S1InstanceIdMatch -InstanceIds @('USB\VID_046D&PID_C52B\5&1', 'USB\VID_2BDF&PID_0101\ABC') -VidPid '2bdf:0101' | Should -BeTrue
        Test-S1InstanceIdMatch -InstanceIds @('usb\vid_2bdf&pid_0101\x') -VidPid '2BDF:0101' | Should -BeTrue
    }
    It 'does not match another device, empty list or bad vidPid' {
        Test-S1InstanceIdMatch -InstanceIds @('USB\VID_2BDF&PID_0202\1') -VidPid '2bdf:0101' | Should -BeFalse
        Test-S1InstanceIdMatch -InstanceIds @() -VidPid '2bdf:0101' | Should -BeFalse
        Test-S1InstanceIdMatch -InstanceIds @('USB\VID_2BDF&PID_0101\1') -VidPid '' | Should -BeFalse
    }
    It 'is false off Windows for the scanner and the service' -Skip:($env:OS -eq 'Windows_NT') {
        Test-S1ScannerSeen '2bdf:0101' | Should -BeFalse
        Test-S1ServiceRunning 'SunshineService' | Should -BeFalse
    }
    It 'reports scannerSeen false when not attached' {
        $c = New-HomeCfg
        $p = Get-S1HomeProbe -Config $c -State (New-S1State)
        $p.scannerSeen | Should -BeFalse
    }
    It 'falls back to the imported port without a VID/PID' {
        $c = New-HomeCfg; $s = New-S1State; $s.attached = $true; $s.port = 1
        (Get-S1HomeProbe -Config $c -State $s).scannerSeen | Should -BeTrue
    }
}

Describe 'Home service script' {
    It 'writes the reason to home.log when the config is bad (the task runs hidden)' {
        $dir = Join-Path ([IO.Path]::GetTempPath()) ("s1svc-" + [guid]::NewGuid())
        New-Item -ItemType Directory -Path $dir | Out-Null
        $cfg = Join-Path $dir 'home.json'
        Set-Content -LiteralPath $cfg -Value '{ "token": "short" }'
        $old = $env:ProgramData
        $env:ProgramData = $dir
        try {
            # Windows PowerShell 5.1 turns redirected stderr of a native command into error records, which
            # throw under the 'Stop' preference of scripts/test.ps1. Only the exit code and the log matter here.
            $ErrorActionPreference = 'Continue'
            & (Get-Process -Id $PID).Path -NoProfile -NonInteractive -File (Join-Path $script:Root 'src/home/S1Link-Home.ps1') -ConfigPath $cfg *> $null
            $LASTEXITCODE | Should -Not -Be 0
        } finally { $env:ProgramData = $old }
        $log = Get-Content -LiteralPath (Join-Path (Join-Path $dir 'bambu-s1-link') 'home.log') -Raw
        $log | Should -Match 'ERROR cannot start: .*token of at least 24'
        Remove-Item -Recurse -Force $dir
    }
}

Describe 'Home actions and state' {
    It 'attach and detach go through the usbip wrapper' {
        $c = New-HomeCfg
        Mock -ModuleName S1Link.Home Invoke-S1UsbipAttach { @{ ok = $true; port = 2; error = $null } }
        Mock -ModuleName S1Link.Home Invoke-S1UsbipDetach { @{ ok = $true; error = $null } }
        $a = New-S1HomeActions -Config $c
        (& $a.Attach '100.64.0.5' '1-2').port | Should -Be 2
        $st = New-S1State; $st.port = 2; $st.busId = '1-2'; $st.remoteHost = '100.64.0.5'
        (& $a.Detach $st).ok | Should -BeTrue
        Should -Invoke -ModuleName S1Link.Home Invoke-S1UsbipDetach -ParameterFilter { $Port -eq 2 }
    }
    It 'AfterDetach closes the app only when asked' {
        $c = New-HomeCfg
        Mock -ModuleName S1Link.Home Stop-S1App { }
        $a = New-S1HomeActions -Config $c
        & $a.AfterDetach (New-S1State)
        Should -Invoke -ModuleName S1Link.Home Stop-S1App -Times 0
        $c.closeAppOnDetach = $true
        $a = New-S1HomeActions -Config $c
        & $a.AfterDetach (New-S1State)
        Should -Invoke -ModuleName S1Link.Home Stop-S1App -Times 1
    }
    It 'AfterAttach starts the app and Sunshine' {
        $c = New-HomeCfg
        Mock -ModuleName S1Link.Home Start-S1App { $true }
        Mock -ModuleName S1Link.Home Start-S1ServiceIfStopped { $true }
        $a = New-S1HomeActions -Config $c
        & $a.AfterAttach (New-S1State)
        Should -Invoke -ModuleName S1Link.Home Start-S1App -Times 1
        Should -Invoke -ModuleName S1Link.Home Start-S1ServiceIfStopped -Times 1 -ParameterFilter { $Name -eq 'SunshineService' }
    }
    It 'builds the state file object with the documented fields' {
        $st = New-S1State; $st.attached = $true; $st.busId = '1-2'
        $o = New-S1HomeStateObject -State $st -Probe @{ scannerSeen = $true; appRunning = $false; sunshineRunning = $true } -ListenUrl 'http://100.64.0.1:47321' -Listening $true
        foreach ($k in 'role', 'updated', 'listening', 'listenUrl', 'attached', 'busId', 'remoteHost', 'scannerSeen', 'appRunning', 'sunshineRunning', 'lastSeen', 'lastError') {
            $o.Contains($k) | Should -BeTrue -Because $k
        }
        $o.role | Should -Be 'Home'
        $o.scannerSeen | Should -BeTrue
    }
    It 'works as Actions for Invoke-S1Request' {
        $c = New-HomeCfg
        Mock -ModuleName S1Link.Home Invoke-S1UsbipAttach { @{ ok = $true; port = 1; error = $null } }
        Mock -ModuleName S1Link.Home Start-S1App { $false }
        Mock -ModuleName S1Link.Home Start-S1ServiceIfStopped { $false }
        $a = New-S1HomeActions -Config $c
        $st = New-S1State
        $r = Invoke-S1Request -Method POST -Path '/v1/attach' -Authorization "Bearer $($c.token)" -Body '{"busId":"1-2"}' `
            -RemoteAddress '100.100.1.2' -Config $c -State $st -Actions $a
        $r.status | Should -Be 200
        $st.port | Should -Be 1
        $st.attached | Should -BeTrue
    }
}
