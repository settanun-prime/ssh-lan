# where the time of a launch goes, step by step (the same calls app.ps1 makes, each timed)
param([Parameter(Mandatory)][string]$AppRoot)
$ErrorActionPreference = 'Stop'
$env:SSH_LAN_UI = '1'; $env:SSH_LAN_DATA_DIR = Join-Path $env:TEMP ('sshlan-perf-' + [guid]::NewGuid().ToString('n'))
$S = Join-Path $AppRoot 'scripts'
$t0 = (Get-Date) - (Get-Process -Id $PID).StartTime
Write-Host ("{0,-26}{1,6:0}" -f 'powershell itself', $t0.TotalMilliseconds)
$w = [Diagnostics.Stopwatch]::StartNew()
function Lap($n) { Write-Host ("{0,-26}{1,6}" -f $n, $w.ElapsedMilliseconds); $w.Restart() }
Add-Type -AssemblyName PresentationFramework,PresentationCore,WindowsBase; Lap 'wpf assemblies'
Add-Type -AssemblyName System.Windows.Forms; Lap 'winforms'
. (Join-Path $S 'ssh-lan-common.ps1'); Lap 'common'
. (Join-Path $S 'ssh-lan\ssh-lan.ps1'); Lap 'core'
Add-Type -ReferencedAssemblies @('PresentationFramework', 'PresentationCore', 'WindowsBase', 'System.Xaml', [powershell].Assembly.Location) -TypeDefinition ([IO.File]::ReadAllText((Join-Path $S 'ui-draw.cs'), [Text.Encoding]::UTF8)); Lap 'csc'
$markup = [IO.File]::ReadAllText((Join-Path $S 'ssh-lan-ui.xaml'), [Text.Encoding]::UTF8)
$window = [Windows.Markup.XamlReader]::Parse($markup); Lap 'main xaml'
foreach ($f in 'audit-ui.ps1','topology-ui.ps1','device-ui.ps1','key-ui.ps1','connect-ui.ps1') { . (Join-Path $S $f) }; Lap 'ui scripts'
$res = [regex]::Match($markup, '(?s)<Window\.Resources>.*?</Window\.Resources>').Value
$x = [Windows.Markup.XamlReader]::Parse([IO.File]::ReadAllText((Join-Path $S 'ssh-lan-topology.xaml'), [Text.Encoding]::UTF8).Replace('<!--RESOURCES-->', $res)); Lap 'map xaml'
$window.Add_ContentRendered({ Lap 'show'; $window.Close() }); [void]$window.ShowDialog()
$sw = [Diagnostics.Stopwatch]::StartNew(); $rs = [runspacefactory]::CreateRunspace(); $rs.Open(); Write-Host "runspace open $($sw.ElapsedMilliseconds)"
$sw.Restart(); $p = [powershell]::Create(); $p.Runspace = $rs; [void]$p.AddScript(". '$S\ssh-lan-common.ps1'; . '$S\ssh-lan\ssh-lan.ps1'"); $h = $p.BeginInvoke(); Write-Host "begin $($sw.ElapsedMilliseconds)"; [void]$p.EndInvoke($h); Write-Host "core in a worker $($sw.ElapsedMilliseconds)"
