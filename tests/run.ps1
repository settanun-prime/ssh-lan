# runs each tests\*.tests.ps1 in its own Windows PowerShell 5.1, the runtime the app ships on; a few at a time
param([string]$Filter = '*', [int]$Throttle = 4)
$failed = 0
$ps = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
# a script that does not parse in 5.1 fails here in a second, with its line number
foreach ($f in Get-ChildItem -LiteralPath (Split-Path -Parent $PSScriptRoot) -Recurse -Filter *.ps1) {
    $t = $null; $e = $null
    [void][Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$t, [ref]$e)
    foreach ($x in @($e)) { if ($x) { $failed++; "FAIL parse $($f.Name):$($x.Extent.StartLineNumber) $($x.Message)" } }
}
if ($failed) { "$failed failed"; exit 1 }
$queue = New-Object System.Collections.Generic.Queue[object]
foreach ($t in Get-ChildItem -LiteralPath $PSScriptRoot -Filter "$Filter.tests.ps1") { $queue.Enqueue($t) }
$live = New-Object System.Collections.Generic.List[object]
while ($queue.Count -or $live.Count) {
    while ($queue.Count -and $live.Count -lt $Throttle) {
        $t = $queue.Dequeue()
        $log = [IO.Path]::GetTempFileName()
        $p = Start-Process -FilePath $ps -ArgumentList '-NoProfile', '-STA', '-ExecutionPolicy', 'Bypass', '-File', "`"$($t.FullName)`"" -PassThru -NoNewWindow -RedirectStandardOutput $log -RedirectStandardError "$log.err"
        $null = $p.Handle
        $live.Add(@{ T = $t; P = $p; Log = $log; W = [Diagnostics.Stopwatch]::StartNew() })
    }
    for ($i = $live.Count - 1; $i -ge 0; $i--) {
        $j = $live[$i]
        if (-not $j.P.HasExited -and $j.W.Elapsed.TotalSeconds -lt 300) { continue }
        if (-not $j.P.HasExited) { $j.P.Kill(); $j.P.WaitForExit() }
        $secs = [Math]::Round($j.W.Elapsed.TotalSeconds, 1)
        if ($j.P.ExitCode -eq 0) { "PASS $($j.T.Name) ($secs s)" }
        else { $failed++; "FAIL $($j.T.Name) ($secs s)"; foreach ($f in $j.Log, "$($j.Log).err") { ([IO.File]::ReadAllText($f)).Trim() } }
        Remove-Item -LiteralPath $j.Log, "$($j.Log).err" -ErrorAction SilentlyContinue
        $live.RemoveAt($i)
    }
    Start-Sleep -Milliseconds 100
}
"$failed failed"
exit [int]($failed -gt 0)
