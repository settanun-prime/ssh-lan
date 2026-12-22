# runs every measurement for the old and the new code on this machine, one after the other
param([string]$Old = '', [Parameter(Mandatory)][string]$New, [Parameter(Mandatory)][string]$OutDir, [ValidateSet('launch', 'scan', 'ui')][string[]]$Kinds = @('launch', 'scan', 'ui'))
$ErrorActionPreference = 'Stop'
$ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$lan = if ('scan' -in $Kinds) { Start-Process -FilePath $ps -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSScriptRoot\fake-lan.ps1`"" -PassThru -WindowStyle Hidden }
if ('scan' -in $Kinds) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.Elapsed.TotalSeconds -lt 90) {
        try { $c = New-Object Net.Sockets.TcpClient; if ($c.ConnectAsync('10.99.0.30', 80).Wait(500)) { break } } catch { } finally { $c.Close() }
        Start-Sleep -Milliseconds 500
    }
    Write-Host "pretend LAN ready after $([int]$sw.Elapsed.TotalSeconds) s"
}
try {
    if ('launch' -in $Kinds) { foreach ($i in 1..2) { "== launch profile $i"; & $ps -NoProfile -STA -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'launch-profile.ps1') -AppRoot $New 2>&1 | ForEach-Object { "$_" } } }
    foreach ($side in @(@{ N = 'old'; R = $Old }, @{ N = 'new'; R = $New })) {
        if (-not $side.R) { continue }
        $shots = Join-Path $OutDir "$($side.N)-shots"; New-Item -ItemType Directory -Force -Path $shots | Out-Null
        # powershell.exe with the settings that side's own launcher (scripts\launcher.cs) starts it with
        $env:COMPlus_gcConcurrent = $(if ([IO.File]::ReadAllText((Join-Path $side.R 'scripts\launcher.cs')) -match '\["COMPlus_gcConcurrent"\] = "1"') { '1' })
        foreach ($job in @('launch-bench.ps1', @()), @('scan-bench.ps1', @()), @('ui-bench.ps1', @('-Shots', $shots))) {
            if (($job[0] -replace '-bench.ps1', '') -notin $Kinds) { continue }
            Write-Host "== $($side.N) $($job[0])"
            $extra = @($job[1])
            & $ps -NoProfile -STA -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot $job[0]) -AppRoot $side.R -Out (Join-Path $OutDir "$($side.N)-$($job[0]).json") @extra 2>&1 | ForEach-Object { "$_" }
        }
    }
} finally { if ($lan) { try { $lan.Kill() } catch { } } }
Get-ChildItem $OutDir -Filter *.json | ForEach-Object { "--- $($_.Name)"; Get-Content $_.FullName -Raw }
