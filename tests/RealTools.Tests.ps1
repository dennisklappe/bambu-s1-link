# Runs the code against the real usbipd-win and usbip-win2 command line tools on Windows. Only with
# S1_REAL_TOOLS=1 (the Windows CI job sets it after installing both), as administrator. No USB device is needed:
# these tests prove that the commands, options, exit codes and output shapes the scripts rely on are real.
BeforeDiscovery {
    $script:Real = ($env:S1_REAL_TOOLS -eq '1' -and $env:OS -eq 'Windows_NT')
    $script:HasUsbipd = $script:Real -and [bool](Get-Command usbipd -ErrorAction SilentlyContinue)
    $script:UsbipExe = 'C:\Program Files\USBip\usbip.exe'
    $script:HasUsbip = $script:Real -and (Test-Path -LiteralPath $script:UsbipExe)
}
BeforeAll {
    $script:Root = Split-Path -Parent $PSScriptRoot
    Import-Module (Join-Path $script:Root 'src/common/S1Link.psm1') -Force
    Import-Module (Join-Path $script:Root 'src/laptop/S1Link.Laptop.psm1') -Force
    Import-Module (Join-Path $script:Root 'src/home/S1Link.Home.psm1') -Force
    $script:UsbipExe = 'C:\Program Files\USBip\usbip.exe'
}

Describe 'usbipd-win, the real tool' -Skip:(-not $script:HasUsbipd) {
    It 'usbipd state prints JSON that the launcher can read' {
        $r = Invoke-S1Native -Path 'usbipd' -Arguments @('state')
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $r.Output | Should -Match '"Devices"'
        # These functions return their array whole (return , @(...)); @() around the call would nest it.
        $devices = ConvertFrom-S1UsbipdState -Json $r.Output
        Write-Host "usbipd state lists $($devices.Count) device(s)"
        foreach ($d in $devices) { Test-S1BusId $d.BusId | Should -BeTrue -Because "bus id '$($d.BusId)'" }
    }
    It 'a bind of a bus id that is not there fails without throwing, also with --force' {
        $r = Invoke-S1Bind -Usbipd 'usbipd' -BusId '250-250'
        $r.Ok | Should -BeFalse
        $r.Forced | Should -BeTrue
        $r.Output | Should -Not -Match 'Unrecognized|Unknown option|was not expected' -Because 'bind, --busid and --force must be real options'
    }
    It 'unbind --busid is a real command' {
        $r = Invoke-S1Native -Path 'usbipd' -Arguments @('unbind', '--busid', '250-250')
        $r.Output | Should -Not -Match 'Unrecognized|Unknown option|was not expected'
    }
    It 'the installer made a firewall rule that the laptop installer finds, disables and restores' {
        $before = Get-S1ForeignUsbipdRules
        Write-Host "usbipd firewall rules: $(($before | ForEach-Object { $_.DisplayName }) -join ', ')"
        $before.Count | Should -BeGreaterThan 0 -Because 'usbipd-win adds a rule named usbipd'
        $stateFile = Join-Path ([IO.Path]::GetTempPath()) ("s1fw-" + [guid]::NewGuid() + '.json')
        try {
            $off = Set-S1UsbipdFirewall -StateFile $stateFile
            $off.Count | Should -Be $before.Count
            (Get-S1ForeignUsbipdRules).Count | Should -Be 0
            $ours = Get-NetFirewallRule -DisplayName (Get-S1UsbipdFirewallName)
            "$($ours.Enabled)" | Should -Be 'True'
            # Windows stores the prefix as a mask: 100.64.0.0/10 reads back as 100.64.0.0/255.192.0.0.
            ($ours | Get-NetFirewallAddressFilter).RemoteAddress | Should -BeIn @('100.64.0.0/10', '100.64.0.0/255.192.0.0')
            ($ours | Get-NetFirewallPortFilter).LocalPort | Should -Be '3240'
            # A second run changes nothing and does not forget what the first one disabled.
            $again = Set-S1UsbipdFirewall -StateFile $stateFile
            $again.Count | Should -Be $before.Count
            @(Get-NetFirewallRule -DisplayName (Get-S1UsbipdFirewallName)).Count | Should -Be 1
        } finally {
            $back = Restore-S1UsbipdFirewall -StateFile $stateFile
        }
        $back.Count | Should -Be $before.Count
        (Get-S1ForeignUsbipdRules).Count | Should -Be $before.Count
        @(Get-NetFirewallRule -DisplayName (Get-S1UsbipdFirewallName) -ErrorAction SilentlyContinue).Count | Should -Be 0
    }
}

Describe 'usbip-win2, the real tool' -Skip:(-not $script:HasUsbip) {
    It 'usbip port works with nothing attached' {
        $r = Invoke-S1Usbip -Path $script:UsbipExe -Arguments @('port')
        $r.exitCode | Should -Be 0 -Because $r.output
        $list = Get-S1UsbipPortList -UsbipPath $script:UsbipExe
        $list.ok | Should -BeTrue
        @($list.entries).Count | Should -Be 0
    }
    It 'attach --stop is accepted and does nothing when nothing is pending' {
        $r = Invoke-S1Usbip -Path $script:UsbipExe -Arguments @('attach', '-r', '127.0.0.1', '-b', '1-1', '--stop')
        $r.exitCode | Should -Be 0 -Because $r.output
    }
    It 'detach of an empty port is an error, and the wrapper still counts an absent device as detached' {
        $r = Invoke-S1Usbip -Path $script:UsbipExe -Arguments @('detach', '-p', '1')
        $r.exitCode | Should -Not -Be 0
        (Invoke-S1UsbipDetach -UsbipPath $script:UsbipExe -Port 1 -RemoteHost '127.0.0.1' -BusId '1-1' -SettleMs 50).ok | Should -BeTrue
    }
    It 'an attach nobody answers fails, and its background retries are cancelled' {
        # Port 3240 on loopback: usbipd-win answers there when installed, but exports no such device.
        $r = Invoke-S1UsbipAttach -UsbipPath $script:UsbipExe -RemoteHost '127.0.0.1' -BusId '250-250'
        $r.ok | Should -BeFalse
        $r.error | Should -Match 'usbip attach exit'
        Write-Host "attach error text: $($r.error)"
        @((Get-S1UsbipPortList -UsbipPath $script:UsbipExe).entries).Count | Should -Be 0
    }
}
