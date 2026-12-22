# From starting the process the way the launcher does to a visible window. Median of N runs after one warm-up run.
param([Parameter(Mandatory)][string]$AppRoot, [Parameter(Mandatory)][string]$Out, [int]$Runs = 5)
$ErrorActionPreference = 'Stop'
$env:SSH_LAN_DATA_DIR = Join-Path $env:TEMP ('sshlan-perf-' + [guid]::NewGuid().ToString('n'))
$ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$ms = @()
foreach ($i in 0..$Runs) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $p = Start-Process -FilePath $ps -ArgumentList '-NoProfile', '-STA', '-ExecutionPolicy', 'Bypass', '-File', ('"' + (Join-Path $AppRoot 'scripts\app.ps1') + '"') -PassThru -WindowStyle Hidden
    try {
        while ($sw.ElapsedMilliseconds -lt 60000) {
            Start-Sleep -Milliseconds 10
            $p.Refresh()
            if ($p.HasExited) { throw 'the app closed before showing a window' }
            if ($p.MainWindowTitle -eq 'SSH LAN') { break }
        }
        if ($i) { $ms += [int]$sw.ElapsedMilliseconds }
        Start-Sleep -Milliseconds 1500
    } finally { if (-not $p.HasExited) { $p.Kill(); $p.WaitForExit() } }
}
@{ launch_window_ms = @($ms | Sort-Object)[[int][Math]::Floor($Runs / 2)]; launch_runs_ms = $ms } | ConvertTo-Json | Set-Content -LiteralPath $Out -Encoding UTF8
Get-Content -LiteralPath $Out -Raw
