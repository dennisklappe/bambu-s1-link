# Runs the two installers for real on Windows (administrator, for example a CI runner): install, install again
# (must change nothing and must keep the token), check what they made, uninstall, check it is gone.
# It creates and removes scheduled tasks, firewall rules, desktop shortcuts and config\*.local.json: only run it
# on a machine you can throw away.
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$failed = 0
function Check([string]$Name, [bool]$Ok) {
    if ($Ok) { Write-Host "PASS $Name" } else { Write-Host "FAIL $Name"; $script:failed++ }
}
function Invoke-Script([string]$File, [string[]]$Arguments = @(), [string]$StdIn) {
    $psArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $File) + $Arguments
    # Windows PowerShell 5.1 turns the child's stderr (2>&1) into error records that throw under 'Stop':
    # show them and judge by the exit code instead.
    $ErrorActionPreference = 'Continue'
    if ($PSBoundParameters.ContainsKey('StdIn')) { $out = $StdIn | & powershell.exe @psArgs 2>&1 } else { $out = & powershell.exe @psArgs 2>&1 }
    $script:lastExit = $LASTEXITCODE
    $out | ForEach-Object { Write-Host "    $_" }
    return (@($out) -join "`n")
}

$homeCfg = Join-Path $repo 'config\home.local.json'
$laptopCfg = Join-Path $repo 'config\laptop.local.json'
Remove-Item $homeCfg, $laptopCfg -ErrorAction SilentlyContinue

Write-Host '== home installer, first run'
$out1 = Invoke-Script (Join-Path $repo 'src\home\Install-S1LinkHome.ps1')
Check 'home installer exit 0' ($lastExit -eq 0)
Check 'home config created' (Test-Path $homeCfg)
$token1 = (Get-Content $homeCfg -Raw | ConvertFrom-Json).token
Check 'token of 43 characters' ($token1.Length -eq 43)
Check 'token printed once' ($out1 -match [regex]::Escape($token1))
$task = Get-ScheduledTask -TaskName 'bambu-s1-link home' -ErrorAction SilentlyContinue
Check 'service task registered' ($null -ne $task)
Check 'service task runs elevated' ($task -and "$($task.Principal.RunLevel)" -eq 'Highest')
Check 'service task starts S1Link-Home.ps1' ($task -and $task.Actions[0].Arguments -match 'S1Link-Home\.ps1')
Check 'tray task registered' ($null -ne (Get-ScheduledTask -TaskName 'bambu-s1-link home tray' -ErrorAction SilentlyContinue))
$fw = Get-NetFirewallRule -DisplayName 'bambu-s1-link home' -ErrorAction SilentlyContinue
Check 'firewall rule present' ($null -ne $fw)
# Windows reads 100.64.0.0/10 back in mask notation.
Check 'firewall rule only from Tailscale addresses' ($fw -and (@('100.64.0.0/10', '100.64.0.0/255.192.0.0') -contains ($fw | Get-NetFirewallAddressFilter).RemoteAddress))
Check 'firewall rule on the signal port' ($fw -and (($fw | Get-NetFirewallPortFilter).LocalPort -eq '47321'))

Write-Host '== home installer, second run'
$out2 = Invoke-Script (Join-Path $repo 'src\home\Install-S1LinkHome.ps1')
Check 'second run exit 0' ($lastExit -eq 0)
Check 'token kept' ((Get-Content $homeCfg -Raw | ConvertFrom-Json).token -eq $token1)
Check 'token not printed again' ($out2 -notmatch [regex]::Escape($token1))
Check 'still one firewall rule' (@(Get-NetFirewallRule -DisplayName 'bambu-s1-link home').Count -eq 1)
Check 'still one service task' (@(Get-ScheduledTask -TaskName 'bambu-s1-link home').Count -eq 1)

Write-Host '== home service starts with that config (no Tailscale here: fixed loopback address)'
$cfg = Get-Content $homeCfg -Raw | ConvertFrom-Json
$cfg.listenAddress = '127.0.0.1'; $cfg.launchApp = $false; $cfg.keepSunshineRunning = $false
$svcCfg = Join-Path $env:TEMP 's1-home-smoke.json'
$cfg | ConvertTo-Json | Set-Content $svcCfg -Encoding UTF8
$svc = Start-Process powershell.exe -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $repo 'src\home\S1Link-Home.ps1'), '-ConfigPath', $svcCfg -PassThru -WindowStyle Hidden
Import-Module (Join-Path $repo 'src\common\S1Link.psm1') -Force
$ping = $null
for ($i = 0; $i -lt 40; $i++) { $ping = Invoke-S1Signal -BaseUrl 'http://127.0.0.1:47321' -Token $token1 -Path '/v1/status' -TimeoutSec 2; if ($ping.ok) { break }; Start-Sleep -Milliseconds 500 }
Check 'home service answers /v1/status under Windows PowerShell 5.1' ([bool]$ping.ok)
Check 'wrong token gets 401' ((Invoke-S1Signal -BaseUrl 'http://127.0.0.1:47321' -Token ('x' * 30) -Path '/v1/ping').status -eq 401)
$stateFile = Join-Path $env:ProgramData 'bambu-s1-link\home-state.json'
Start-Sleep -Seconds 2
Check 'home state file written' (Test-Path $stateFile)
if (-not $svc.HasExited) { Stop-Process -Id $svc.Id -Force }

Write-Host '== laptop installer, twice (answers on stdin: home host, token)'
[void](Invoke-Script (Join-Path $repo 'src\laptop\Install-S1LinkLaptop.ps1') -StdIn "home-pc-test`n$token1`n")
Check 'laptop installer exit 0' ($lastExit -eq 0)
$lc = Get-Content $laptopCfg -Raw | ConvertFrom-Json
Check 'laptop config has the host and the token' ($lc.homeHost -eq 'home-pc-test' -and $lc.token -eq $token1)
$desktop = [Environment]::GetFolderPath('Desktop')
Check 'shortcuts created' ((Test-Path (Join-Path $desktop 'S1 Link.lnk')) -and (Test-Path (Join-Path $desktop 'S1 Link tray.lnk')))
Check 'usbipd firewall rule (Tailscale only) present' ($null -ne (Get-NetFirewallRule -DisplayName 'bambu-s1-link usbipd (Tailscale only)' -ErrorAction SilentlyContinue))
[void](Invoke-Script (Join-Path $repo 'src\laptop\Install-S1LinkLaptop.ps1') -StdIn "`n`n")
Check 'second laptop run exit 0' ($lastExit -eq 0)
$lc2 = Get-Content $laptopCfg -Raw | ConvertFrom-Json
Check 'empty answers keep host and token' ($lc2.homeHost -eq 'home-pc-test' -and $lc2.token -eq $token1)
Check 'still one usbipd firewall rule of ours' (@(Get-NetFirewallRule -DisplayName 'bambu-s1-link usbipd (Tailscale only)').Count -eq 1)
Import-Module (Join-Path $repo 'src\laptop\S1Link.Laptop.psm1') -Force
Check 'the laptop config loads' ((Read-S1Config -Path $laptopCfg -Role Laptop).homeHost -eq 'home-pc-test')

Write-Host '== launcher -List (needs usbipd-win)'
if (Get-Command usbipd -ErrorAction SilentlyContinue) {
    [void](Invoke-Script (Join-Path $repo 'src\laptop\S1Link-Laptop.ps1') @('-List'))
    Check 'S1Link-Laptop.ps1 -List exit 0' ($lastExit -eq 0)
} else { Write-Host 'SKIP usbipd-win is not installed' }

Write-Host '== uninstall'
[void](Invoke-Script (Join-Path $repo 'src\laptop\Install-S1LinkLaptop.ps1') @('-Uninstall'))
Check 'laptop uninstall exit 0' ($lastExit -eq 0)
Check 'our usbipd firewall rule removed' ($null -eq (Get-NetFirewallRule -DisplayName 'bambu-s1-link usbipd (Tailscale only)' -ErrorAction SilentlyContinue))
Check 'shortcuts removed' (-not (Test-Path (Join-Path $desktop 'S1 Link.lnk')))
[void](Invoke-Script (Join-Path $repo 'src\home\Install-S1LinkHome.ps1') @('-Uninstall'))
Check 'home uninstall exit 0' ($lastExit -eq 0)
Check 'tasks removed' ($null -eq (Get-ScheduledTask -TaskName 'bambu-s1-link home*' -ErrorAction SilentlyContinue))
Check 'home firewall rule removed' ($null -eq (Get-NetFirewallRule -DisplayName 'bambu-s1-link home' -ErrorAction SilentlyContinue))
Check 'config left in place' (Test-Path $homeCfg)
Remove-Item $homeCfg, $laptopCfg, $svcCfg -ErrorAction SilentlyContinue

Write-Host "installer smoke: $failed failed"
if ($failed -gt 0) { exit 1 }
