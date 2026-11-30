# Runs the Pester tests on Windows, under Windows PowerShell 5.1 or PowerShell 7 (Linux: scripts/test.sh).
#   powershell -ExecutionPolicy Bypass -File scripts\test.ps1
# With S1_REAL_TOOLS=1 in the environment the tests in tests\RealTools.Tests.ps1 also run against an installed
# usbipd-win and usbip-win2 (administrator needed; they add and remove a firewall rule).
$ErrorActionPreference = 'Stop'
$PesterVersion = '5.6.1'
if (-not (Get-Module -ListAvailable Pester | Where-Object { $_.Version -eq $PesterVersion })) {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    Install-Module Pester -RequiredVersion $PesterVersion -Scope CurrentUser -Force -SkipPublisherCheck
}
Import-Module Pester -RequiredVersion $PesterVersion
$c = New-PesterConfiguration
$c.Run.Path = (Join-Path $PSScriptRoot '..\tests')
$c.Run.Exit = $true
$c.Output.Verbosity = 'Detailed'
Invoke-Pester -Configuration $c
