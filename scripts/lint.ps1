# Parses every PowerShell file and runs PSScriptAnalyzer with the repo settings. Exit 1 on any finding.
$ErrorActionPreference = 'Stop'
Set-Location (Join-Path $PSScriptRoot '..')

$files = git ls-files --cached --others --exclude-standard '*.ps1' '*.psm1' '*.psd1'
$failed = $false

foreach ($f in $files) {
    $tokens = $null
    $errors = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile((Resolve-Path $f).Path, [ref]$tokens, [ref]$errors)
    foreach ($e in $errors) {
        Write-Host ("{0}:{1}: parse error: {2}" -f $f, $e.Extent.StartLineNumber, $e.Message)
        $failed = $true
    }
}

Import-Module PSScriptAnalyzer
$settings = Join-Path $PSScriptRoot 'PSScriptAnalyzerSettings.psd1'
foreach ($f in $files) {
    $results = Invoke-ScriptAnalyzer -Path $f -Settings $settings
    # Start-Job in tests passes values with -ArgumentList on purpose.
    if ($f -like 'tests/*') { $results = @($results | Where-Object { $_.RuleName -ne 'PSUseUsingScopeModifierInNewRunspaces' }) }
    foreach ($r in $results) {
        Write-Host ("{0}:{1}: {2} {3}: {4}" -f $f, $r.Line, $r.Severity, $r.RuleName, $r.Message)
        $failed = $true
    }
}

if ($failed) { exit 1 }
Write-Host ("pwsh lint: {0} files OK" -f @($files).Count)
