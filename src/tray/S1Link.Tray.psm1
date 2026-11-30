# Pure pieces of the tray icon (state to colour, tooltip and status text), so they can be unit tested without
# Windows. State files: docs/protocol.md.

Set-StrictMode -Version 2.0

function Get-S1Prop {
    <# An optional property of a parsed JSON object (or hashtable), or $Default. Safe under strict mode. #>
    param($Object, [string]$Name, $Default = $null)
    if ($null -eq $Object) { return $Default }
    if ($Object -is [System.Collections.IDictionary]) {
        if ($Object.Contains($Name)) { return $Object[$Name] }
        return $Default
    }
    $p = $Object.PSObject.Properties[$Name]
    if ($null -eq $p) { return $Default }
    return $p.Value
}

function Get-S1StateAgeSec {
    <# Seconds since "updated" in the state, or $null when missing or unreadable. #>
    param($State, [datetime]$Now = (Get-Date).ToUniversalTime())
    $u = Get-S1Prop $State 'updated'
    if ($null -eq $u) { return $null }
    if ($u -is [datetime]) { $t = $u.ToUniversalTime() }
    else {
        $t = [datetime]::MinValue
        if (-not [datetime]::TryParse([string]$u, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind, [ref]$t)) { return $null }
        $t = $t.ToUniversalTime()
    }
    return [math]::Max(0, ($Now - $t).TotalSeconds)
}

function Get-S1TrayStatus {
    <# @{ color = grey|green|yellow|red; tooltip; summary } for a role and its parsed state file.
       grey: no file or older than $StaleSec. red: lastError set (or laptop: home unreachable or Tailscale down).
       green: attached and the scanner is seen. yellow: running, but not attached or scanner not seen. #>
    param(
        [Parameter(Mandatory)][ValidateSet('Home', 'Laptop')][string]$Role,
        $State,
        [datetime]$Now = (Get-Date).ToUniversalTime(),
        [int]$StaleSec = 30
    )
    $age = Get-S1StateAgeSec -State $State -Now $Now
    if ($null -eq $State -or $null -eq $age -or $age -gt $StaleSec) {
        return @{ color = 'grey'; tooltip = 'S1 link: not running'; summary = 'not running' }
    }
    $attached = [bool](Get-S1Prop $State 'attached' $false)
    $err = Get-S1Prop $State 'lastError'
    $ms = Get-S1Prop $State 'latencyMs'
    if ($Role -eq 'Home') { $seen = [bool](Get-S1Prop $State 'scannerSeen' $false) } else { $seen = [bool](Get-S1Prop $State 'scannerSeenRemote' $false) }

    $unreachable = $false
    if ($Role -eq 'Laptop') {
        if ((Get-S1Prop $State 'homeReachable' $true) -eq $false -or (Get-S1Prop $State 'tailscaleUp' $true) -eq $false) { $unreachable = $true }
    }
    $parts = New-Object System.Collections.ArrayList
    if ($attached) { [void]$parts.Add('attached') } else { [void]$parts.Add('not attached') }
    if ($attached) { if ($seen) { [void]$parts.Add('scanner seen') } else { [void]$parts.Add('no scanner') } }
    if ($null -ne $ms -and $ms -ne '') { [void]$parts.Add(('{0} ms' -f [math]::Round([double]$ms))) }
    $summary = $parts -join ', '

    if ($err) { $color = 'red'; $summary = 'error: ' + [string]$err }
    elseif ($unreachable) { $color = 'red'; $summary = 'home PC unreachable' }
    elseif ($attached -and $seen) { $color = 'green' }
    else { $color = 'yellow' }
    return @{ color = $color; tooltip = (Limit-S1Tooltip ('S1 link: ' + $summary)); summary = $summary }
}

function Limit-S1Tooltip {
    <# NotifyIcon text is limited to 63 characters. #>
    param([string]$Text, [int]$Max = 63)
    if ($Text.Length -le $Max) { return $Text }
    return $Text.Substring(0, $Max - 3) + '...'
}

function Format-S1StatusText {
    <# All fields of the state, one "name: value" per line, for the Status... box. #>
    param($State, [string]$Role)
    if ($null -eq $State) { return "No state file for $Role yet. Is the service running?" }
    $lines = foreach ($p in $State.PSObject.Properties) {
        $v = $p.Value
        if ($null -eq $v -or "$v" -eq '') { $v = '-' }
        '{0}: {1}' -f $p.Name, $v
    }
    return ($lines -join "`n")
}

Export-ModuleMember -Function *-S1*
