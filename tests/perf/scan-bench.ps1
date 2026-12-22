# How long one full /24 sweep takes with N answering machines (see fake-lan.ps1). Writes one JSON object.
param([Parameter(Mandatory)][string]$AppRoot, [Parameter(Mandatory)][string]$Out, [int]$Runs = 3, [string]$ScanRange = '10.99.0.1-254')
# not $Range: ssh-lan.ps1 has a parameter of that name and empties it when it is dot-sourced below
$ErrorActionPreference = 'Stop'
$env:SSH_LAN_UI = '1'
$env:SSH_LAN_DATA_DIR = Join-Path $env:TEMP ('sshlan-perf-' + [guid]::NewGuid().ToString('n'))
. (Join-Path $AppRoot 'scripts\ssh-lan-common.ps1')
. (Join-Path $AppRoot 'scripts\ssh-lan\ssh-lan.ps1')
$ms = @(); $firstMs = @(); $n = 0
$live = (Get-Command Find-SshLanLanDevices).Parameters.ContainsKey('Progress')
foreach ($i in 1..$Runs) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $script:first = -1; $script:clock = $sw
    $rows = if ($live) { @(Find-SshLanLanDevices $ScanRange { param($r) if ($script:first -lt 0 -and @($r | Where-Object { $_.Online }).Count) { $script:first = [int]$script:clock.ElapsedMilliseconds } }) } else { @(Find-SshLanLanDevices $ScanRange) }
    $ms += [int]$sw.ElapsedMilliseconds
    # the first rows a person can see: with no early rows that is the end of the scan
    $firstMs += $(if ($script:first -ge 0) { $script:first } else { [int]$sw.ElapsedMilliseconds })
    $n = @($rows | Where-Object { $_.Online -and $_.Ports -contains 22 -and "$($_.Evidence)" -match 'OpenSSH' -and "$($_.Evidence)" -match 'Fake device' }).Count
}
$rows | Where-Object { $_.Ip -match '\.(1|2|30|31)$' } | ForEach-Object { Write-Host "$($_.Ip) on=$($_.Online) ports=$($_.Ports -join ',') ttl=$($_.Ttl) $($_.Evidence)" }
# and the machine's own network: whatever really answers there (on a build machine more than a hundred addresses answer)
$busy = @(); $busyRows = 0
foreach ($i in 1..2) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $busyRows = @(Find-SshLanLanDevices '' | Where-Object { $_.Online }).Count
    $busy += [int]$sw.ElapsedMilliseconds
}
[pscustomobject]@{ scan_total_ms = @($ms | Sort-Object)[[int][Math]::Floor($Runs / 2)]; scan_runs_ms = "$ms"; scan_first_rows_ms = @($firstMs | Sort-Object)[[int][Math]::Floor($Runs / 2)]; scan_first_runs_ms = "$firstMs"
    scan_found = $n; scan_rows = @($rows).Count; own_net_scan_ms = ($busy | Measure-Object -Maximum).Maximum; own_net_runs_ms = "$busy"; own_net_online = $busyRows } | ConvertTo-Json | Set-Content -LiteralPath $Out -Encoding UTF8
Get-Content -LiteralPath $Out -Raw
