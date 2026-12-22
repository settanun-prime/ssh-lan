# How long one full /24 sweep takes with N answering machines (see fake-lan.ps1). Writes one JSON object.
param([Parameter(Mandatory)][string]$AppRoot, [Parameter(Mandatory)][string]$Out, [int]$Runs = 3, [string]$Range = '10.99.0.1-254')
$ErrorActionPreference = 'Stop'
$env:SSH_LAN_UI = '1'
$env:SSH_LAN_DATA_DIR = Join-Path $env:TEMP ('sshlan-perf-' + [guid]::NewGuid().ToString('n'))
. (Join-Path $AppRoot 'scripts\ssh-lan-common.ps1')
. (Join-Path $AppRoot 'scripts\ssh-lan\ssh-lan.ps1')
$ms = @(); $n = 0
foreach ($i in 1..$Runs) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $rows = @(Find-SshLanLanDevices $Range)
    $ms += [int]$sw.ElapsedMilliseconds
    $n = @($rows | Where-Object { $_.Online -and $_.Ports -contains 22 -and "$($_.Evidence)" -match 'OpenSSH' -and "$($_.Evidence)" -match 'Fake device' }).Count
}
$rows | Where-Object { $_.Ip -match '\.(1|2|3|29|30|31|32|100|101|200)$' } | ForEach-Object { Write-Host "$($_.Ip) on=$($_.Online) ports=$($_.Ports -join ',') ttl=$($_.Ttl) $($_.Evidence)" }
@{ scan_total_ms = @($ms | Sort-Object)[[int][Math]::Floor($Runs / 2)]; scan_runs_ms = $ms; scan_found = $n; scan_rows = $rows.Count } | ConvertTo-Json | Set-Content -LiteralPath $Out -Encoding UTF8
Get-Content -LiteralPath $Out -Raw
