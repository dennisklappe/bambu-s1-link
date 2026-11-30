<#
.SYNOPSIS
    Hotspot test: measures the connection to the home PC for a few minutes and says if USB/IP will work.
.PARAMETER ConfigPath
    Laptop JSON config. Default: config\laptop.local.json in the repo.
.PARAMETER Minutes
    How long to measure (default 5).
.PARAMETER IntervalMs
    Time between pings (default 1000).
.PARAMETER OutDir
    Where the CSV goes (default results\ in the repo root).
#>
[CmdletBinding()]
param(
    [string]$ConfigPath = '',
    [double]$Minutes = 5,
    [int]$IntervalMs = 1000,
    [string]$OutDir = ''
)

Set-StrictMode -Version 2.0
# Windows PowerShell 5.1 can leave $PSScriptRoot empty (seen in parameter defaults with stdin redirected),
# so the defaults are filled in here, with the script's own path as the fallback.
$here = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Definition }
if (-not $ConfigPath) { $ConfigPath = Join-Path $here '..\..\config\laptop.local.json' }
if (-not $OutDir) { $OutDir = Join-Path $here '..\..\results' }
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $here '..\common\S1Link.psm1') -Force
Import-Module (Join-Path $here 'S1Link.Laptop.psm1') -Force

if ($Minutes -le 0) { Write-Host '-Minutes must be more than 0.' -ForegroundColor Red; exit 2 }
if ($IntervalMs -lt 10) { Write-Host '-IntervalMs must be 10 or more.' -ForegroundColor Red; exit 2 }
try { $cfg = Read-S1Config -Path $ConfigPath -Role Laptop } catch {
    Write-Host "Config problem: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host 'Run src\laptop\Install-S1LinkLaptop.ps1 first.'
    exit 2
}
$base = Get-S1BaseUrl -HostName $cfg.homeHost -Port ([int]$cfg.homePort)
if (-not (Test-Path -LiteralPath $OutDir)) { [void](New-Item -ItemType Directory -Path $OutDir -Force) }
$stamp = (Get-Date).ToString('yyyyMMdd-HHmmss')
$csv = Join-Path $OutDir "hotspot-$stamp.csv"

$ts = Get-S1TailscaleInfo -Tailscale $cfg.tailscalePath
if (-not $ts.Up) { Write-Host $ts.Error -ForegroundColor Red; exit 1 }

Write-Host "Measuring $($cfg.homeHost) for $Minutes minute(s), one ping every $IntervalMs ms. Ctrl+C stops early."
$rows = New-Object System.Collections.ArrayList
$samples = New-Object System.Collections.ArrayList
$derp = 0
$direct = 0
$end = (Get-Date).AddMinutes($Minutes)
$nextPing = Get-Date
$sw = [System.Diagnostics.Stopwatch]::StartNew()
$lastTs = -1
$verdict = 'FAIL: no answers at all'
try {
    while ((Get-Date) -lt $end) {
        $now = Get-Date
        $r = Invoke-S1Signal -BaseUrl $base -Token $cfg.token -Path '/v1/ping' -TimeoutSec 2
        $ms = $null
        if ($r.ok) { $ms = $r.ms }
        [void]$samples.Add($ms)
        $msText = ''
        if ($null -ne $ms) { $msText = ([double]$ms).ToString('0.0', [Globalization.CultureInfo]::InvariantCulture) }
        [void]$rows.Add(('{0},{1},{2}' -f $now.ToString('yyyy-MM-dd HH:mm:ss.fff'), $msText, ([int]($null -ne $ms))))

        $slot = [int][math]::Floor($sw.Elapsed.TotalSeconds / 30)
        if ($slot -ne $lastTs) {
            $lastTs = $slot
            $t = Invoke-S1Native -Path $cfg.tailscalePath -Arguments @('ping', '-c', '1', '--timeout', '3s', [string]$cfg.homeHost)
            if ($t.Output -match 'via DERP') { $derp++ } elseif ($t.Output -match 'pong from') { $direct++ }
        }
        $stats = Get-S1LatencyStats -Samples $samples.ToArray()
        Write-Host ("`r{0,4} samples  drops {1}  p50 {2}  p95 {3}  max {4}  direct {5}  relayed {6}   " -f $stats.samples, $stats.drops, $stats.p50, $stats.p95, $stats.max, $direct, $derp) -NoNewline
        $nextPing = $nextPing.AddMilliseconds($IntervalMs)
        $wait = ($nextPing - (Get-Date)).TotalMilliseconds
        if ($wait -gt 0) { Start-Sleep -Milliseconds ([int]$wait) } else { $nextPing = Get-Date }
    }
} finally {
    # Runs on Ctrl+C too, so the CSV and the summary are always written.
    Write-Host ''
    Set-Content -LiteralPath $csv -Value (@('timestamp,ms,ok') + $rows.ToArray()) -Encoding UTF8
    $stats = Get-S1LatencyStats -Samples $samples.ToArray()
    $script:verdict = Get-S1LatencyVerdict -Stats $stats
    Write-Host ''
    Write-Host "Samples: $($stats.samples)   drops: $($stats.drops) ($($stats.dropPercent) %)   longest outage: $($stats.longestOutage)"
    Write-Host "Latency ms: min $($stats.min)  avg $($stats.avg)  p50 $($stats.p50)  p95 $($stats.p95)  max $($stats.max)"
    Write-Host "Tailscale path: direct $direct, via DERP (relayed) $derp"
    if ($derp -gt 0) { Write-Host 'Relayed traffic adds delay: USB/IP works poorly through DERP. Try another network or wait for a direct path.' -ForegroundColor Yellow }
    Write-Host "Verdict: $verdict"
    Write-Host "CSV: $csv"
}
if ($verdict -eq 'GOOD' -or $verdict.StartsWith('OK')) { exit 0 }
exit 1
