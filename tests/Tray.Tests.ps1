BeforeAll {
    $script:Root = Split-Path -Parent $PSScriptRoot
    Import-Module (Join-Path $script:Root 'src/tray/S1Link.Tray.psm1') -Force
    $script:Now = [datetime]::new(2026, 1, 1, 12, 0, 0, [DateTimeKind]::Utc)
    function New-St {
        param($Role = 'Home', $Age = 1, [hashtable]$Extra = @{})
        $o = [ordered]@{ role = $Role; updated = $script:Now.AddSeconds(-$Age).ToString('o') }
        foreach ($k in $Extra.Keys) { $o[$k] = $Extra[$k] }
        return ([pscustomobject]$o)
    }
}

Describe 'Get-S1TrayStatus home' {
    It 'is grey without a state' { (Get-S1TrayStatus -Role Home -State $null -Now $script:Now).color | Should -Be 'grey' }
    It 'is grey when stale' { (Get-S1TrayStatus -Role Home -State (New-St -Age 31 -Extra @{ attached = $true; scannerSeen = $true }) -Now $script:Now).color | Should -Be 'grey' }
    It 'is grey when updated is garbage' { (Get-S1TrayStatus -Role Home -State ([pscustomobject]@{ updated = 'x' }) -Now $script:Now).color | Should -Be 'grey' }
    It 'is green when attached and scanner seen' {
        $s = Get-S1TrayStatus -Role Home -State (New-St -Extra @{ attached = $true; scannerSeen = $true }) -Now $script:Now
        $s.color | Should -Be 'green'
        $s.tooltip | Should -Be 'S1 link: attached, scanner seen'
    }
    It 'is yellow when attached but no scanner' { (Get-S1TrayStatus -Role Home -State (New-St -Extra @{ attached = $true; scannerSeen = $false }) -Now $script:Now).color | Should -Be 'yellow' }
    It 'is yellow when idle' { (Get-S1TrayStatus -Role Home -State (New-St -Extra @{ attached = $false }) -Now $script:Now).color | Should -Be 'yellow' }
    It 'is red on lastError' { (Get-S1TrayStatus -Role Home -State (New-St -Extra @{ attached = $true; scannerSeen = $true; lastError = 'boom' }) -Now $script:Now).color | Should -Be 'red' }
    It 'copes with missing properties' { (Get-S1TrayStatus -Role Home -State (New-St) -Now $script:Now).color | Should -Be 'yellow' }
}

Describe 'Get-S1TrayStatus laptop' {
    It 'is green with latency in the tooltip' {
        $s = Get-S1TrayStatus -Role Laptop -State (New-St -Role Laptop -Extra @{ attached = $true; scannerSeenRemote = $true; latencyMs = 23.4; homeReachable = $true }) -Now $script:Now
        $s.color | Should -Be 'green'
        $s.tooltip | Should -Be 'S1 link: attached, scanner seen, 23 ms'
    }
    It 'ignores scannerSeen (home field) on the laptop' { (Get-S1TrayStatus -Role Laptop -State (New-St -Role Laptop -Extra @{ attached = $true; scannerSeen = $true }) -Now $script:Now).color | Should -Be 'yellow' }
    It 'is red when home is unreachable' {
        $s = Get-S1TrayStatus -Role Laptop -State (New-St -Role Laptop -Extra @{ homeReachable = $false }) -Now $script:Now
        $s.color | Should -Be 'red'
        $s.tooltip | Should -Be 'S1 link: home PC unreachable'
    }
    It 'is red when Tailscale is down' { (Get-S1TrayStatus -Role Laptop -State (New-St -Role Laptop -Extra @{ tailscaleUp = $false }) -Now $script:Now).color | Should -Be 'red' }
    It 'keeps tooltips under 64 characters' {
        $s = Get-S1TrayStatus -Role Laptop -State (New-St -Role Laptop -Extra @{ lastError = ('x' * 200) }) -Now $script:Now
        $s.tooltip.Length | Should -BeLessOrEqual 63
    }
}

Describe 'helpers' {
    It 'Get-S1Prop handles missing, hashtable and null' {
        Get-S1Prop ([pscustomobject]@{ a = 1 }) 'b' 'd' | Should -Be 'd'
        Get-S1Prop @{ a = 2 } 'a' | Should -Be 2
        Get-S1Prop $null 'a' 'z' | Should -Be 'z'
    }
    It 'parses a DateTime updated (as PowerShell 7 JSON does)' {
        Get-S1StateAgeSec -State ([pscustomobject]@{ updated = $script:Now.AddSeconds(-5) }) -Now $script:Now | Should -Be 5
    }
    It 'formats all fields' {
        $t = Format-S1StatusText -State ([pscustomobject]@{ attached = $true; lastError = $null }) -Role Home
        $t | Should -Match 'attached: True'
        $t | Should -Match 'lastError: -'
    }
    It 'explains a missing state' { Format-S1StatusText -State $null -Role Laptop | Should -Match 'No state file' }
}
