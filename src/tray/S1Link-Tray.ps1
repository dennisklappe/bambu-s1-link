# Tray icon for bambu-s1-link (both sides). Shows the state file as a coloured dot. Windows only.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('Home', 'Laptop')][string]$Role,
    [string]$StateFile,
    [string]$LogFile
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

if ($PSVersionTable.PSObject.Properties['Platform'] -and $PSVersionTable.Platform -ne 'Win32NT') {
    Write-Host 'S1Link-Tray.ps1 needs Windows (System.Windows.Forms).'
    exit 1
}

Import-Module (Join-Path $PSScriptRoot '..\common\S1Link.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'S1Link.Tray.psm1') -Force
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$dataDir = Get-S1DataDir
$prefix = $Role.ToLowerInvariant()
if (-not $StateFile) { $StateFile = Join-Path $dataDir "$prefix-state.json" }
if (-not $LogFile) { $LogFile = Join-Path $dataDir "$(if ($Role -eq 'Home') { 'home' } else { 'laptop' }).log" }

function New-DotIcon {
    param([System.Drawing.Color]$Color)
    $bmp = New-Object System.Drawing.Bitmap 16, 16
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = 'AntiAlias'
    $brush = New-Object System.Drawing.SolidBrush $Color
    $g.FillEllipse($brush, 1, 1, 13, 13)
    $brush.Dispose(); $g.Dispose()
    return [System.Drawing.Icon]::FromHandle($bmp.GetHicon())
}
$icons = @{
    grey   = New-DotIcon ([System.Drawing.Color]::Gray)
    green  = New-DotIcon ([System.Drawing.Color]::FromArgb(40, 180, 70))
    yellow = New-DotIcon ([System.Drawing.Color]::FromArgb(240, 190, 20))
    red    = New-DotIcon ([System.Drawing.Color]::FromArgb(210, 45, 45))
}

$tray = New-Object System.Windows.Forms.NotifyIcon
$tray.Icon = $icons.grey
$tray.Text = 'S1 link'
$menu = New-Object System.Windows.Forms.ContextMenuStrip

$miStatus = $menu.Items.Add('Status...')
function Show-TrayError([string]$What, $ErrorRecord) {
    [void][System.Windows.Forms.MessageBox]::Show("$What failed: $($ErrorRecord.Exception.Message)", 'S1 link')
}
$miStatus.add_Click({
    try {
        $text = Format-S1StatusText -State (Read-S1State -Path $StateFile) -Role $Role
        [void][System.Windows.Forms.MessageBox]::Show($text, "S1 link ($Role)")
    } catch { Show-TrayError 'Status' $_ }
})
$miLog = $menu.Items.Add('Open log')
$miLog.add_Click({
    try {
        if (Test-Path -LiteralPath $LogFile) { Start-Process -FilePath 'notepad.exe' -ArgumentList ('"{0}"' -f $LogFile) }
        else { [void][System.Windows.Forms.MessageBox]::Show("No log yet: $LogFile", 'S1 link') }
    } catch { Show-TrayError 'Open log' $_ }
})
if ($Role -eq 'Laptop') {
    $miStop = $menu.Items.Add('Disconnect')
    $miStop.add_Click({
        try {
            $s = Get-S1TrayStatus -Role $Role -State (Read-S1State -Path $StateFile)
            if ($s.color -eq 'grey') { [void][System.Windows.Forms.MessageBox]::Show('The launcher is not running, so there is nothing to disconnect.', 'S1 link'); return }
            Set-Content -LiteralPath (Join-Path $dataDir 'laptop.stop') -Value (Get-Date).ToString('o')
        } catch { Show-TrayError 'Disconnect' $_ }
    })
}
$miExit = $menu.Items.Add('Exit')
$miExit.add_Click({ $timer.Stop(); $tray.Visible = $false; [System.Windows.Forms.Application]::Exit() })
$tray.ContextMenuStrip = $menu

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 2000
$timer.add_Tick({
    try {
        $s = Get-S1TrayStatus -Role $Role -State (Read-S1State -Path $StateFile)
        $tray.Icon = $icons[$s.color]
        $tray.Text = $s.tooltip
    } catch { $tray.Text = 'S1 link: tray error' }
})
$timer.Start()
$tray.Visible = $true
[System.Windows.Forms.Application]::Run()
$tray.Dispose()
