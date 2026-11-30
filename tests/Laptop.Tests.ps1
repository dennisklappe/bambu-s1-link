BeforeAll {
    $script:Root = Split-Path -Parent $PSScriptRoot
    Import-Module (Join-Path $script:Root 'src/common/S1Link.psm1') -Force
    Import-Module (Join-Path $script:Root 'src/laptop/S1Link.Laptop.psm1') -Force

    $script:Sample = @'
{
  "Devices": [
    { "BusId": "1-4", "ClientIPAddress": null, "Description": "Integrated Camera, Integrated IR Camera", "InstanceId": "USB\\VID_04F2&PID_B6D0\\5&2A1B3C4D&0&4", "IsForced": false, "PersistedGuid": null, "StubInstanceId": null },
    { "BusId": "2-1", "ClientIPAddress": null, "Description": "3D Scanner S1", "InstanceId": "USB\\VID_2BDF&PID_0101\\ABC123", "IsForced": false, "PersistedGuid": "b1c2d3e4-0000-4000-8000-000000000001", "StubInstanceId": "USB\\VID_80EE&PID_CAFE\\ABC123" },
    { "BusId": "2-3", "ClientIPAddress": "100.64.1.2", "Description": "USB Input Device", "InstanceId": "USB\\VID_046D&PID_C52B\\9&1", "IsForced": true, "PersistedGuid": "b1c2d3e4-0000-4000-8000-000000000002", "StubInstanceId": null },
    { "BusId": null, "ClientIPAddress": null, "Description": "Unplugged old device", "InstanceId": "USB\\VID_1111&PID_2222\\X", "IsForced": false, "PersistedGuid": "b1c2d3e4-0000-4000-8000-000000000003", "StubInstanceId": null }
  ]
}
'@
}

Describe 'usbipd state parsing' {
    It 'skips unplugged devices and reads vid:pid, shared and attached' {
        $d = ConvertFrom-S1UsbipdState -Json $script:Sample
        $d.Count | Should -Be 3
        $d[0].BusId | Should -Be '1-4'
        $d[0].VidPid | Should -Be '04f2:b6d0'
        $d[0].Shared | Should -BeFalse
        $d[1].VidPid | Should -Be '2bdf:0101'
        $d[1].Shared | Should -BeTrue
        $d[1].Attached | Should -BeFalse
        $d[2].Attached | Should -BeTrue
        $d[2].IsForced | Should -BeTrue
    }
    It 'handles an empty device list' {
        (ConvertFrom-S1UsbipdState -Json '{"Devices":[]}').Count | Should -Be 0
    }
    It 'throws on garbage and on empty output' {
        { ConvertFrom-S1UsbipdState -Json 'nope' } | Should -Throw '*not valid JSON*'
        { ConvertFrom-S1UsbipdState -Json '' } | Should -Throw
    }
}

Describe 'device selection' {
    BeforeAll { $script:Devs = ConvertFrom-S1UsbipdState -Json $script:Sample }
    It 'finds by vid:pid, any case' {
        (Select-S1Device -Devices $script:Devs -VidPid '2BDF:0101').BusId | Should -Be '2-1'
    }
    It 'finds by bus id first' {
        (Select-S1Device -Devices $script:Devs -BusId '1-4' -VidPid '2bdf:0101').BusId | Should -Be '1-4'
    }
    It 'returns null when nothing matches or nothing is asked' {
        Select-S1Device -Devices $script:Devs -VidPid 'ffff:ffff' | Should -BeNullOrEmpty
        Select-S1Device -Devices $script:Devs | Should -BeNullOrEmpty
    }
    It 'formats a menu line' {
        Format-S1DeviceLine -Device $script:Devs[1] -Number 2 | Should -Match '^ 2\) 2-1\s+2bdf:0101\s+3D Scanner S1 \[shared\]$'
    }
}

Describe 'wake command' {
    It 'replaces {mac} in a custom template' {
        Get-S1WakeSshCommand -Mac 'AA-BB-CC-DD-EE-FF' -Template 'wakeonlan {mac}' | Should -Be 'wakeonlan aa:bb:cc:dd:ee:ff'
    }
    It 'builds a python3 one-liner without double quotes' {
        $c = Get-S1WakeSshCommand -Mac '01:02:03:04:05:06' -Port 9
        $c | Should -Match '^python3 -c ''import socket'
        $c | Should -Match 'SO_BROADCAST'
        $c | Should -Not -Match '"'
        $c | Should -Match '\(socket\.inet_ntoa\(bytes\(\[255\]\)\*4\),9\)'
        $c | Should -Match ([string][Convert]::ToUInt64('010203040506', 16))
    }
    It 'rejects a bad MAC' {
        { Get-S1WakeSshCommand -Mac 'zz' } | Should -Throw
    }
    It 'runs ssh.exe for wakeMethod ssh' {
        Mock -ModuleName S1Link.Laptop Invoke-S1Native { @{ ExitCode = 0; Output = '' } }
        $cfg = Get-S1DefaultConfig -Role Laptop
        $cfg.wakeMethod = 'ssh'; $cfg.wakeSshHost = 'router'; $cfg.wakeMac = 'aa:bb:cc:dd:ee:ff'; $cfg.wakeSshCommand = 'wol {mac}'
        Send-S1Wake -Config $cfg | Should -Match 'over ssh'
        Should -Invoke -ModuleName S1Link.Laptop Invoke-S1Native -Times 1 -ParameterFilter { $Path -eq 'ssh.exe' -and $Arguments[-1] -eq 'wol aa:bb:cc:dd:ee:ff' -and $Arguments[-2] -eq 'router' }
    }
    It 'does nothing for wakeMethod none' {
        $cfg = Get-S1DefaultConfig -Role Laptop
        Send-S1Wake -Config $cfg | Should -Match 'No wake method'
    }
}

Describe 'state object' {
    It 'has the fields the tray reads' {
        $s = New-S1LaptopState -TailscaleUp $true -HomeReachable $true -ScannerBound $true -BusId '2-1' -VidPid '2bdf:0101' `
            -Attached $true -ScannerSeenRemote $true -LatencyMs 12.5 -MoonlightRunning $true
        $s.role | Should -Be 'laptop'
        foreach ($k in 'updated', 'tailscaleUp', 'homeReachable', 'scannerBound', 'busId', 'vidPid', 'attached', 'scannerSeenRemote', 'latencyMs', 'moonlightRunning', 'lastError') {
            $s.Contains($k) | Should -BeTrue -Because $k
        }
        $s.busId | Should -Be '2-1'
        $s.lastError | Should -BeNullOrEmpty
    }
    It 'round trips through Write-S1State and Read-S1State' {
        $p = Join-Path ([IO.Path]::GetTempPath()) "s1laptop-$([guid]::NewGuid()).json"
        try {
            Write-S1State -Path $p -State (New-S1LaptopState -TailscaleUp $true -LastError 'boom')
            $r = Read-S1State -Path $p
            $r.tailscaleUp | Should -BeTrue
            $r.lastError | Should -Be 'boom'
            $r.attached | Should -BeFalse
        } finally { Remove-Item $p -ErrorAction SilentlyContinue }
    }
}

Describe 'stop conditions' {
    It 'keeps going normally' {
        Get-S1StopReason -StopFileExists $false -MoonlightExitedAt $null | Should -BeNullOrEmpty
    }
    It 'stops on the stop file' {
        Get-S1StopReason -StopFileExists $true -MoonlightExitedAt $null | Should -Match 'stop file'
    }
    It 'waits 10 s after Moonlight exits' {
        $t = Get-Date
        Get-S1StopReason -StopFileExists $false -MoonlightExitedAt $t.AddSeconds(-5) -Now $t | Should -BeNullOrEmpty
        Get-S1StopReason -StopFileExists $false -MoonlightExitedAt $t.AddSeconds(-11) -Now $t | Should -Match 'Moonlight'
    }
}

Describe 'tailscale check' {
    It 'is up when BackendState is Running' {
        Mock -ModuleName S1Link.Laptop Invoke-S1Native {
            if ($Arguments[0] -eq 'status') { return @{ ExitCode = 0; Output = '{"BackendState":"Running"}' } }
            return @{ ExitCode = 0; Output = "100.64.0.5`n" }
        }
        $i = Get-S1TailscaleInfo
        $i.Up | Should -BeTrue
        $i.Ip | Should -Be '100.64.0.5'
    }
    It 'explains when it is stopped' {
        Mock -ModuleName S1Link.Laptop Invoke-S1Native { @{ ExitCode = 0; Output = '{"BackendState":"NeedsLogin"}' } }
        $i = Get-S1TailscaleInfo
        $i.Up | Should -BeFalse
        $i.Error | Should -Match 'NeedsLogin'
    }
    It 'explains when it is not installed' {
        Mock -ModuleName S1Link.Laptop Invoke-S1Native { @{ ExitCode = 127; Output = 'not recognized' } }
        (Get-S1TailscaleInfo).Error | Should -Match 'winget install tailscale.tailscale'
    }
}

Describe 'bind' {
    It 'binds without force when it works' {
        Mock -ModuleName S1Link.Laptop Invoke-S1Native { @{ ExitCode = 0; Output = '' } }
        $r = Invoke-S1Bind -Usbipd 'usbipd' -BusId '2-1'
        $r.Ok | Should -BeTrue
        $r.Forced | Should -BeFalse
        Should -Invoke -ModuleName S1Link.Laptop Invoke-S1Native -Times 1
    }
    It 'retries with --force when the first bind fails' {
        Mock -ModuleName S1Link.Laptop Invoke-S1Native {
            if ($Arguments -contains '--force') { return @{ ExitCode = 0; Output = '' } }
            return @{ ExitCode = 1; Output = 'a driver is using the device' }
        }
        $r = Invoke-S1Bind -Usbipd 'usbipd' -BusId '2-1'
        $r.Ok | Should -BeTrue
        $r.Forced | Should -BeTrue
    }
    It 'refuses a bad bus id' {
        { Invoke-S1Bind -Usbipd 'usbipd' -BusId '1-2;calc' } | Should -Throw '*Invalid bus id*'
    }
}

Describe 'elevation arguments' {
    It 'passes an absolute config path, also for a file that does not exist yet' {
        $missing = Join-Path ([IO.Path]::GetTempPath()) ("s1-missing-" + [guid]::NewGuid() + '.json')
        $a = Get-S1ElevationArguments -ScriptPath '/x/S1Link-Laptop.ps1' -ConfigPath $missing
        $i = [array]::IndexOf($a, '-ConfigPath')
        $a[$i + 1] | Should -Be ('"{0}"' -f $missing)
        Push-Location ([IO.Path]::GetTempPath())
        try { $rel = Get-S1ElevationArguments -ScriptPath '/x/S1Link-Laptop.ps1' -ConfigPath 'some.json' } finally { Pop-Location }
        [IO.Path]::IsPathRooted($rel[[array]::IndexOf($rel, '-ConfigPath') + 1].Trim('"')) | Should -BeTrue
    }
    It 'passes the device and Moonlight choices on' {
        $a = Get-S1ElevationArguments -ScriptPath '/x/S1Link-Laptop.ps1' -ConfigPath 'c.json' -VidPid '2bdf:0101' -BusId '1-4' -NoMoonlight
        ($a -join ' ') | Should -Match '-File "/x/S1Link-Laptop.ps1" -ConfigPath ".+c\.json" -VidPid "2bdf:0101" -BusId "1-4" -NoMoonlight$'
        (Get-S1ElevationArguments -ScriptPath '/x/a.ps1' -ConfigPath 'c.json') | Should -Not -Contain '-NoMoonlight'
    }
}

Describe 're-attach decision' {
    BeforeAll { $script:T0 = [datetime]'2026-01-01T12:00:00' }
    It 'attaches at once when there was no attempt yet' {
        $d = Get-S1ReattachDecision -BusId '2-1' -StatusKnown $true -Attached $false -FailedAttempts 0 -LastAttemptAt $null -Now $script:T0
        $d.Reattach | Should -BeTrue
    }
    It 'does nothing while attached, without a bus id or without a status' {
        (Get-S1ReattachDecision -BusId '2-1' -StatusKnown $true -Attached $true -Now $script:T0).Reattach | Should -BeFalse
        (Get-S1ReattachDecision -BusId '' -StatusKnown $true -Attached $false -Now $script:T0).Reattach | Should -BeFalse
        (Get-S1ReattachDecision -BusId '2-1' -StatusKnown $false -Attached $false -Now $script:T0).Reattach | Should -BeFalse
    }
    It 'waits 5 s after a success and reports the time left' {
        $d = Get-S1ReattachDecision -BusId '2-1' -StatusKnown $true -Attached $false -FailedAttempts 0 -LastAttemptAt $script:T0.AddSeconds(-2) -Now $script:T0
        $d.Reattach | Should -BeFalse
        $d.WaitSec | Should -Be 3
        (Get-S1ReattachDecision -BusId '2-1' -StatusKnown $true -Attached $false -FailedAttempts 0 -LastAttemptAt $script:T0.AddSeconds(-5) -Now $script:T0).Reattach | Should -BeTrue
    }
    It 'backs off 5, 10, 20, 40 and at most 60 s' {
        $gaps = foreach ($n in 1, 2, 3, 4, 5, 6, 20) {
            (Get-S1ReattachDecision -BusId '2-1' -StatusKnown $true -Attached $false -FailedAttempts $n -LastAttemptAt $script:T0 -Now $script:T0).GapSec
        }
        ($gaps -join ',') | Should -Be '5,10,20,40,60,60,60'
    }
    It 'respects the backoff after failures' {
        $d = Get-S1ReattachDecision -BusId '2-1' -StatusKnown $true -Attached $false -FailedAttempts 3 -LastAttemptAt $script:T0.AddSeconds(-15) -Now $script:T0
        $d.Reattach | Should -BeFalse
        $d.WaitSec | Should -Be 5
        (Get-S1ReattachDecision -BusId '2-1' -StatusKnown $true -Attached $false -FailedAttempts 3 -LastAttemptAt $script:T0.AddSeconds(-20) -Now $script:T0).Reattach | Should -BeTrue
    }
}
