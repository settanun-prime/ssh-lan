# --- the save button on the real map window: it loads with the window, and what it writes opens again ---
. "$PSScriptRoot\assert.ps1"
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
. (Join-Path $TestRoot 'scripts\ssh-lan-common.ps1')
. (Join-Path $TestRoot 'scripts\ssh-lan\ssh-lan.ps1')
. (Join-Path $TestRoot 'scripts\topology-ui.ps1')

# load the map window the way the app does: the main window's styles slotted into the map markup
$main = [IO.File]::ReadAllText((Join-Path $TestRoot 'scripts\ssh-lan-ui.xaml'), [Text.Encoding]::UTF8)
$res = [regex]::Match($main, '(?s)<Window\.Resources>.*?</Window\.Resources>').Value
$text = [IO.File]::ReadAllText((Join-Path $TestRoot 'scripts\ssh-lan-topology.xaml'), [Text.Encoding]::UTF8).Replace('<!--RESOURCES-->', $res)
$win = [Windows.Markup.XamlReader]::Parse($text)
$btn = $win.FindName('BtnMapSvg')
Assert-True ($btn -is [Windows.Controls.Button]) 'the save button is part of the map window that really loads'
Assert-True ([bool]$btn.ToolTip) 'the button says what it writes before it is pressed'
Assert-True ([bool]$win.FindName('MapStatus')) 'the status line it reports into exists'

# the work behind the button, without a file dialog
$script:StatusBox = New-Object Windows.Controls.TextBlock
function Find-Map([string]$Name) { $script:StatusBox }
function New-UiNode([hashtable]$H) {
    $n = [ordered]@{
        Key = ''; Ip = ''; Mac = ''; Name = ''; Label = ''; Kind = 'unknown'; Os = ''; Online = $true; Color = 'gray'
        IsSelf = $false; IsRouter = $false; Alias = ''; Ports = @(); Findings = @(); Red = 0; Amber = 0; Paired = $false; LinkSpeed = 0
    }
    foreach ($k in $H.Keys) { $n[$k] = $H[$k] }
    return [pscustomobject]$n
}
$gw = New-UiNode @{ Key = 'M1'; Ip = '10.9.8.20'; Mac = '02-00-00-00-00-0B'; Name = 'BOX-A'; Label = 'BOX-A'; Kind = 'router'; Os = 'Windows'; IsRouter = $true; Color = 'green' }
$sv = New-UiNode @{ Key = 'M2'; Ip = '10.9.8.21'; Mac = '02-00-00-00-00-0C'; Name = 'BOX-B'; Label = 'BOX-B'; Kind = 'server'; Os = 'Linux'; Color = 'red'; Red = 2; Paired = $true }
$script:MapModel = [pscustomobject]@{ Nodes = @($gw, $sv); Tailscale = @(); Router = $gw; AuditTime = '2026-12-01 10:00'; HasTailscale = $false }
$script:MapLayout = Get-SshLanTopologyLayout $script:MapModel 'link' 'subnet' 1100

$out = Join-Path $env:TEMP ('sshlan-map-ui-' + [guid]::NewGuid().ToString('n') + '.svg')
try {
    Assert-True (Save-MapSvgFile $out) 'the button writes the file'
    Assert-True (Test-Path -LiteralPath $out) 'the file is on disk'
    $svg = [IO.File]::ReadAllText($out, [Text.Encoding]::UTF8)
    $doc = $null
    try { $doc = [xml]$svg } catch { }
    Assert-True ([bool]$doc) 'the saved file opens as xml (a browser can show it)'
    Assert-True ($svg -match 'BOX-A' -and $svg -match 'BOX-B') 'it shows the machines that were on the map'
    Assert-True (-not ($svg -match '10\.9\.8\.')) 'the saved file carries no real address'
    Assert-True (-not ($svg -match '`')) 'no PowerShell escape got into the file'
    Assert-True ([regex]::Matches($svg, '<polyline ').Count -ge 2) 'the cables came with it'
    Assert-True ([regex]::Matches($svg, '<text ').Count -ge 8) 'the labels came with it'

    # a name typed without an extension still ends up a .svg, and an empty map refuses instead of writing junk
    $bare = [IO.Path]::Combine($env:TEMP, 'sshlan-map-ui-bare')
    try {
        Assert-True (Save-MapSvgFile $bare) 'the folder path without an extension is accepted'
        Assert-True (Test-Path -LiteralPath ($bare + '.svg')) 'and gets .svg on the end'
    } finally { Remove-Item -LiteralPath ($bare + '.svg') -ErrorAction SilentlyContinue }
    $script:MapModel = $null
    Assert-Equal (Save-MapSvgFile ([IO.Path]::Combine($env:TEMP, 'sshlan-map-ui-empty.svg'))) $false 'no map, no file'
} finally {
    Remove-Item -LiteralPath $out -ErrorAction SilentlyContinue
}
